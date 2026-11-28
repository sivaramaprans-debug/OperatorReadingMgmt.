import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:timezone/data/latest_all.dart' as tz;
import 'package:timezone/timezone.dart' as tz;
import '../../../core/utils/app_date_utils.dart';
import '../../../database/repositories/supabase_readings_repository.dart';
import '../../auth/domain/entities/app_user.dart';
import '../data/alarm_settings_repository.dart';
import '../domain/models/device_alarm_config.dart';

final readingAlarmServiceProvider = Provider<ReadingAlarmService>((ref) {
  return ReadingAlarmService();
});

class ReadingAlarmService {
  static final ReadingAlarmService _instance = ReadingAlarmService._internal();
  factory ReadingAlarmService() => _instance;
  ReadingAlarmService._internal();

  final FlutterLocalNotificationsPlugin _notifications = FlutterLocalNotificationsPlugin();
  bool _isInitialized = false;

  static const String reminderChannelId = 'reading_reminders';
  static const String alarmChannelId = 'reading_alarms';

  Future<void> initialize() async {
    if (_isInitialized) return;

    try {
      tz.initializeTimeZones();
      // Set default local timezone (Asia/Kolkata for IST, or system local)
      try {
        final location = tz.getLocation('Asia/Kolkata');
        tz.setLocalLocation(location);
      } catch (_) {
        tz.setLocalLocation(tz.local);
      }

      const androidInit = AndroidInitializationSettings('@mipmap/launcher_icon');
      const initSettings = InitializationSettings(android: androidInit);

      await _notifications.initialize(
        settings: initSettings,
        onDidReceiveNotificationResponse: (details) {
          debugPrint('Notification tapped: ${details.payload}');
        },
      );

      // Create Android Notification Channels
      if (!kIsWeb && Platform.isAndroid) {
        final androidPlugin = _notifications.resolvePlatformSpecificImplementation<
            AndroidFlutterLocalNotificationsPlugin>();

        if (androidPlugin != null) {
          // Channel 1: Gentle Pre-reading Reminder (-15 min)
          const reminderChannel = AndroidNotificationChannel(
            reminderChannelId,
            'Reading Reminders (-15 Min)',
            description: 'Advance 15-minute reminders before scheduled meter reading time',
            importance: Importance.high,
            playSound: true,
            enableVibration: true,
          );

          // Channel 2: Loud Overdue Alarm (+15 min, repeating)
          final alarmChannel = AndroidNotificationChannel(
            alarmChannelId,
            'Overdue Reading Alarms',
            description: 'High-priority alarms when a scheduled meter reading is missing',
            importance: Importance.max,
            playSound: true,
            enableVibration: true,
            vibrationPattern: Int64List.fromList([0, 1000, 500, 1000, 500, 1000]),
          );

          await androidPlugin.createNotificationChannel(reminderChannel);
          await androidPlugin.createNotificationChannel(alarmChannel);

          // Request notification permissions for Android 13+
          await androidPlugin.requestNotificationsPermission();
          await androidPlugin.requestExactAlarmsPermission();
        }
      }

      _isInitialized = true;
      debugPrint('✅ ReadingAlarmService initialized successfully.');
    } catch (e) {
      debugPrint('Error initializing ReadingAlarmService: $e');
    }
  }

  /// Calculates a deterministic notification ID for a device, slot index, and repeat index.
  int _generateId(String deviceId, int slotIndex, int repeatIndex) {
    final baseId = (deviceId.hashCode.abs() % 10000);
    return baseId * 100 + (slotIndex * 10) + repeatIndex;
  }

  /// Evaluates whether a reading has already been recorded for this device and time slot today.
  bool _isReadingAlreadyPosted(
    String deviceId,
    String timeStr,
    List<SupabaseReading> todayReadings,
  ) {
    // Check against today's readings
    for (final r in todayReadings) {
      if (r.deviceId != deviceId) continue;

      final type = (r.readingType).toLowerCase();
      final heat = (r.heatNumber).toLowerCase();
      final dt = DateTime.fromMillisecondsSinceEpoch(r.readingDate, isUtc: true).toLocal();
      final hour = dt.hour;
      final minute = dt.minute;

      final parts = timeStr.split(':');
      final targetHour = int.tryParse(parts[0]) ?? 8;

      // 1. Day reading at 08:00
      if (targetHour == 8 && (type == 'day' || type == 'standard')) {
        return true;
      }

      // 2. TOD reading matches slot time
      if (type == 'tod') {
        if (targetHour == 6 && (heat.contains('6:00') || heat.contains('6 am') || hour == 6)) {
          return true;
        }
        if (targetHour == 10 && (heat.contains('10:00') || heat.contains('10 am') || hour == 10)) {
          return true;
        }
        if (targetHour == 12 && (heat.contains('12:00') || heat.contains('12') || hour == 12)) {
          return true;
        }
        if (targetHour == 18 && (heat.contains('6:00 pm') || heat.contains('18:00') || hour == 18)) {
          return true;
        }
        if (targetHour == 22 && (heat.contains('10:00 pm') || heat.contains('22:00') || hour == 22)) {
          return true;
        }
      }

      // Exact hour/minute match
      if (hour == targetHour && (minute - (int.tryParse(parts.length > 1 ? parts[1] : '0') ?? 0)).abs() <= 30) {
        return true;
      }
    }
    return false;
  }

  /// Schedules pre-reminders and overdue repeating alarms for all enabled devices assigned to this operator.
  Future<void> scheduleAlarmsForToday({
    required PlantAlarmSettings settings,
    required AppUser currentUser,
    required List<SupabaseReading> todayReadings,
  }) async {
    if (!settings.masterEnabled) {
      debugPrint('Alarms are master-disabled by admin.');
      await cancelAll();
      return;
    }

    await initialize();

    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);

    for (final entry in settings.deviceConfigs.entries) {
      final config = entry.value;
      if (!config.isEnabled) continue;

      // Check if this alarm applies to the current operator
      if (currentUser.role == 'operator') {
        final targets = config.targetOperatorUsernames;
        if (targets.isNotEmpty && !targets.contains(currentUser.username)) {
          // Alarm is designated for another operator
          continue;
        }
      }

      for (int slotIdx = 0; slotIdx < config.scheduledTimes.length; slotIdx++) {
        final timeStr = config.scheduledTimes[slotIdx];
        final parts = timeStr.split(':');
        final hour = int.tryParse(parts[0]) ?? 8;
        final minute = int.tryParse(parts.length > 1 ? parts[1] : '0') ?? 0;

        final scheduledDateTime = DateTime(today.year, today.month, today.day, hour, minute);

        // Check if reading is ALREADY posted today
        final alreadyPosted = _isReadingAlreadyPosted(config.deviceId, timeStr, todayReadings);
        if (alreadyPosted) {
          debugPrint('Reading already posted for ${config.deviceName} at $timeStr. Cancelling alarms.');
          await cancelAlarmsForDeviceSlot(config.deviceId, slotIdx);
          continue;
        }

        // 1. PRE-REMINDER (-15 minutes)
        final preAlarmTime = scheduledDateTime.subtract(Duration(minutes: config.preAlarmMinutes));
        if (preAlarmTime.isAfter(now)) {
          final preId = _generateId(config.deviceId, slotIdx, 0);
          await _scheduleNotification(
            id: preId,
            scheduledDate: preAlarmTime,
            channelId: reminderChannelId,
            channelName: 'Reading Reminders',
            channelDesc: 'Advance 15-minute reminders',
            importance: Importance.high,
            priority: Priority.high,
            title: '🔔 Reading Reminder: ${config.deviceName}',
            body: '$timeStr reading is due in ${config.preAlarmMinutes} minutes. Please take readings on time.',
          );
          debugPrint('Scheduled pre-reminder for ${config.deviceName} at $preAlarmTime (ID: $preId)');
        }

        // 2. OVERDUE REPEATING ALARMS (+15 minutes, then repeating)
        final overdueBaseTime = scheduledDateTime.add(Duration(minutes: config.overdueDelayMinutes));
        final repeatInterval = config.repeatIntervalMinutes > 0 ? config.repeatIntervalMinutes : 15;

        for (int rep = 1; rep <= config.maxRepeats; rep++) {
          final alarmTime = overdueBaseTime.add(Duration(minutes: (rep - 1) * repeatInterval));
          if (alarmTime.isAfter(now)) {
            final alarmId = _generateId(config.deviceId, slotIdx, rep);
            final minutesLate = config.overdueDelayMinutes + ((rep - 1) * repeatInterval);

            await _scheduleNotification(
              id: alarmId,
              scheduledDate: alarmTime,
              channelId: alarmChannelId,
              channelName: 'Overdue Reading Alarms',
              channelDesc: 'Alarms when reading is missing',
              importance: Importance.max,
              priority: Priority.max,
              title: '🚨 OVERDUE: ${config.deviceName} Reading Missing!',
              body: '$timeStr reading is $minutesLate mins overdue! Please enter reading immediately.',
            );
            debugPrint('Scheduled overdue alarm #$rep for ${config.deviceName} at $alarmTime (ID: $alarmId)');
          }
        }
      }
    }
  }

  Future<void> _scheduleNotification({
    required int id,
    required DateTime scheduledDate,
    required String channelId,
    required String channelName,
    required String channelDesc,
    required Importance importance,
    required Priority priority,
    required String title,
    required String body,
  }) async {
    try {
      final tzDateTime = tz.TZDateTime.from(scheduledDate, tz.local);

      final androidDetails = AndroidNotificationDetails(
        channelId,
        channelName,
        channelDescription: channelDesc,
        importance: importance,
        priority: priority,
        playSound: true,
        enableVibration: true,
        category: AndroidNotificationCategory.alarm,
        fullScreenIntent: importance == Importance.max,
        visibility: NotificationVisibility.public,
      );

      final details = NotificationDetails(android: androidDetails);

      await _notifications.zonedSchedule(
        id: id,
        title: title,
        body: body,
        scheduledDate: tzDateTime,
        notificationDetails: details,
        androidScheduleMode: AndroidScheduleMode.exactAllowWhileIdle,
      );
    } catch (e) {
      debugPrint('Error in zonedSchedule: $e');
    }
  }

  /// Cancels all alarms (pre-reminder and all overdue repeats) for a specific device and slot.
  Future<void> cancelAlarmsForDeviceSlot(String deviceId, int slotIndex) async {
    for (int rep = 0; rep <= 6; rep++) {
      final id = _generateId(deviceId, slotIndex, rep);
      try {
        await _notifications.cancel(id: id);
      } catch (_) {}
    }
    debugPrint('Cancelled all alarms for device $deviceId at slotIndex $slotIndex');
  }

  /// Helper called when a reading is saved in the app to immediately silence/cancel alarms.
  Future<void> onReadingSubmitted({
    required String deviceId,
    required String readingType,
    String? heatOrSlot,
  }) async {
    // Strictly skip heat readings
    if (readingType.toLowerCase() == 'heat') return;

    // Cancel all slots for this device today
    for (int slotIdx = 0; slotIdx < 6; slotIdx++) {
      await cancelAlarmsForDeviceSlot(deviceId, slotIdx);
    }
    debugPrint('✅ Reading submitted for $deviceId. Alarms auto-silenced.');
  }

  /// Synchronizes alarm configuration from repository and schedules pending alarms for today.
  Future<void> syncAndSchedule({
    required AlarmSettingsRepository settingsRepo,
    required SupabaseReadingsRepository readingsRepo,
    required AppUser currentUser,
  }) async {
    try {
      final settings = await settingsRepo.loadSettings();
      final startOfTodayMs = AppDateUtils.todayLocalMidnightUtcMs();
      final todayReadings = await readingsRepo.getTodayReadings(startOfTodayMs);
      await scheduleAlarmsForToday(
        settings: settings,
        currentUser: currentUser,
        todayReadings: todayReadings,
      );
    } catch (e) {
      debugPrint('Error during syncAndSchedule: $e');
    }
  }

  /// Cancels all scheduled alarms for all devices.
  Future<void> cancelAll() async {
    try {
      await _notifications.cancelAll();
      debugPrint('Cancelled all scheduled notifications.');
    } catch (e) {
      debugPrint('Error cancelling all notifications: $e');
    }
  }
}
