import 'dart:convert';
import 'package:flutter_test/flutter_test.dart';
import 'package:operator_reading_mgmt/features/alarms/domain/models/device_alarm_config.dart';
import 'package:operator_reading_mgmt/features/alarms/services/reading_alarm_service.dart';

void main() {
  group('DeviceAlarmConfig and PlantAlarmSettings Tests', () {
    test('Default PlantAlarmSettings has expected values', () {
      const settings = PlantAlarmSettings();
      expect(settings.masterEnabled, isTrue);
      expect(settings.defaultRepeatIntervalMinutes, equals(15));
      expect(settings.deviceConfigs, isEmpty);
    });

    test('DeviceAlarmConfig default properties are correct', () {
      final config = DeviceAlarmConfig(
        deviceId: 'dev-1',
        deviceName: '132 KV Incomer',
        isEnabled: true,
        scheduledTimes: ['06:00', '10:00', '12:00', '18:00', '22:00'],
      );

      expect(config.preAlarmMinutes, equals(15));
      expect(config.overdueDelayMinutes, equals(15));
      expect(config.repeatIntervalMinutes, equals(15));
      expect(config.maxRepeats, equals(4));
      expect(config.scheduledTimes.length, equals(5));
    });

    test('PlantAlarmSettings serialization and deserialization roundtrip', () {
      final initial = PlantAlarmSettings(
        masterEnabled: true,
        defaultRepeatIntervalMinutes: 20,
        deviceConfigs: {
          'dev-1': DeviceAlarmConfig(
            deviceId: 'dev-1',
            deviceName: '132 KV Incomer',
            isEnabled: true,
            scheduledTimes: ['06:00', '10:00', '18:00'],
            repeatIntervalMinutes: 20,
            targetOperatorUsernames: ['operator1'],
          ),
        },
      );

      final jsonMap = initial.toJson();
      final encoded = jsonEncode(jsonMap);
      final decoded = jsonDecode(encoded) as Map<String, dynamic>;
      final restored = PlantAlarmSettings.fromJson(decoded);

      expect(restored.masterEnabled, isTrue);
      expect(restored.defaultRepeatIntervalMinutes, equals(20));
      expect(restored.deviceConfigs.containsKey('dev-1'), isTrue);

      final restoredConfig = restored.deviceConfigs['dev-1']!;
      expect(restoredConfig.deviceName, equals('132 KV Incomer'));
      expect(restoredConfig.isEnabled, isTrue);
      expect(restoredConfig.scheduledTimes, equals(['06:00', '10:00', '18:00']));
      expect(restoredConfig.repeatIntervalMinutes, equals(20));
      expect(restoredConfig.targetOperatorUsernames, equals(['operator1']));
    });

    test('ReadingAlarmService strictly ignores heat reading submissions', () async {
      final service = ReadingAlarmService();
      // Should not throw and should safely return early for heat readings
      await service.onReadingSubmitted(
        deviceId: 'dev-heat-1',
        readingType: 'heat',
        heatOrSlot: 'Heat 1',
      );
    });
  });
}
