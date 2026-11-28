import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../../../database/supabase_providers.dart';
import '../../../../database/repositories/supabase_devices_repository.dart';
import '../../domain/models/device_alarm_config.dart';
import '../../data/alarm_settings_repository.dart';
import '../../services/reading_alarm_service.dart';

final alarmSettingsNotifierProvider =
    StateNotifierProvider<AlarmSettingsNotifier, AsyncValue<PlantAlarmSettings>>((ref) {
  final repo = ref.watch(alarmSettingsRepositoryProvider);
  final alarmService = ref.watch(readingAlarmServiceProvider);
  final devicesRepo = ref.watch(supabaseDevicesRepoProvider);
  return AlarmSettingsNotifier(repo, alarmService, devicesRepo);
});

class AlarmSettingsNotifier extends StateNotifier<AsyncValue<PlantAlarmSettings>> {
  final AlarmSettingsRepository _repo;
  final ReadingAlarmService _alarmService;
  final SupabaseDevicesRepository _devicesRepo;

  AlarmSettingsNotifier(this._repo, this._alarmService, this._devicesRepo)
      : super(const AsyncValue.loading()) {
    loadSettings();
  }

  Future<void> loadSettings() async {
    state = const AsyncValue.loading();
    try {
      final settings = await _repo.loadSettings();
      final List<SupabaseDevice> devices = await _devicesRepo.getAll();

      // Ensure every scheduled device has an entry in deviceConfigs
      final updatedConfigs = Map<String, DeviceAlarmConfig>.from(settings.deviceConfigs);

      for (final d in devices) {
        // Exclude devices that only take heat readings (no day matrix)
        final isHeatOnly = d.matrix.isNotEmpty && d.dayMatrix.isEmpty && !d.requiresHeatDay;
        if (isHeatOnly) continue;

        if (!updatedConfigs.containsKey(d.id)) {
          final is132kv = d.name.toUpperCase().contains('132KV');
          final defaultTimes = is132kv
              ? ['06:00', '10:00', '12:00', '18:00', '22:00']
              : ['08:00'];

          updatedConfigs[d.id] = DeviceAlarmConfig(
            deviceId: d.id,
            deviceName: d.name,
            isEnabled: false, // Disabled by default until Admin enables
            scheduledTimes: defaultTimes,
            repeatIntervalMinutes: settings.defaultRepeatIntervalMinutes,
          );
        }
      }

      state = AsyncValue.data(settings.copyWith(deviceConfigs: updatedConfigs));
    } catch (e, st) {
      state = AsyncValue.error(e, st);
    }
  }

  void toggleMasterEnabled(bool value) {
    state.whenData((settings) {
      state = AsyncValue.data(settings.copyWith(masterEnabled: value));
    });
  }

  void updateDefaultRepeatInterval(int minutes) {
    state.whenData((settings) {
      state = AsyncValue.data(settings.copyWith(defaultRepeatIntervalMinutes: minutes));
    });
  }

  void toggleDeviceAlarm(String deviceId, bool enabled) {
    state.whenData((settings) {
      final configs = Map<String, DeviceAlarmConfig>.from(settings.deviceConfigs);
      if (configs.containsKey(deviceId)) {
        configs[deviceId] = configs[deviceId]!.copyWith(isEnabled: enabled);
        state = AsyncValue.data(settings.copyWith(deviceConfigs: configs));
      }
    });
  }

  void updateDeviceTimes(String deviceId, List<String> times) {
    state.whenData((settings) {
      final configs = Map<String, DeviceAlarmConfig>.from(settings.deviceConfigs);
      if (configs.containsKey(deviceId)) {
        configs[deviceId] = configs[deviceId]!.copyWith(scheduledTimes: times);
        state = AsyncValue.data(settings.copyWith(deviceConfigs: configs));
      }
    });
  }

  void updateDeviceRepeatInterval(String deviceId, int interval) {
    state.whenData((settings) {
      final configs = Map<String, DeviceAlarmConfig>.from(settings.deviceConfigs);
      if (configs.containsKey(deviceId)) {
        configs[deviceId] = configs[deviceId]!.copyWith(repeatIntervalMinutes: interval);
        state = AsyncValue.data(settings.copyWith(deviceConfigs: configs));
      }
    });
  }

  void updateDeviceOperators(String deviceId, List<String> operatorUsernames) {
    state.whenData((settings) {
      final configs = Map<String, DeviceAlarmConfig>.from(settings.deviceConfigs);
      if (configs.containsKey(deviceId)) {
        configs[deviceId] = configs[deviceId]!.copyWith(targetOperatorUsernames: operatorUsernames);
        state = AsyncValue.data(settings.copyWith(deviceConfigs: configs));
      }
    });
  }

  Future<void> saveSettings() async {
    final current = state.valueOrNull;
    if (current == null) return;

    try {
      await _repo.saveSettings(current);
      if (!current.masterEnabled) {
        await _alarmService.cancelAll();
      }
    } catch (e, st) {
      state = AsyncValue.error(e, st);
    }
  }
}
