import 'dart:convert';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../../../database/supabase_client.dart';
import '../domain/models/device_alarm_config.dart';

final alarmSettingsRepositoryProvider = Provider<AlarmSettingsRepository>((ref) {
  return AlarmSettingsRepository();
});

class AlarmSettingsRepository {
  static const _storageKey = 'cached_plant_reading_alarms';
  static const _supabaseKey = 'plant_reading_alarms';

  Future<PlantAlarmSettings> loadSettings() async {
    // 1. Try fetching from Supabase settings
    try {
      final res = await supabase
          .from('settings')
          .select('value')
          .eq('key', _supabaseKey)
          .maybeSingle();

      if (res != null && res['value'] != null) {
        final rawJson = res['value'] as String;
        final decoded = jsonDecode(rawJson) as Map<String, dynamic>;
        final settings = PlantAlarmSettings.fromJson(decoded);
        // Cache locally for offline use
        final prefs = await SharedPreferences.getInstance();
        await prefs.setString(_storageKey, rawJson);
        return settings;
      }
    } catch (_) {
      // Fallback to local cache if offline or error
    }

    // 2. Fallback to local SharedPreferences
    try {
      final prefs = await SharedPreferences.getInstance();
      final localJson = prefs.getString(_storageKey);
      if (localJson != null) {
        final decoded = jsonDecode(localJson) as Map<String, dynamic>;
        return PlantAlarmSettings.fromJson(decoded);
      }
    } catch (_) {}

    return const PlantAlarmSettings();
  }

  Future<void> saveSettings(PlantAlarmSettings settings) async {
    final rawJson = jsonEncode(settings.toJson());

    // 1. Save to local SharedPreferences immediately
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(_storageKey, rawJson);
    } catch (_) {}

    // 2. Sync to Supabase cloud
    try {
      await supabase.from('settings').upsert({
        'key': _supabaseKey,
        'value': rawJson,
        'scope': 'app',
      });
    } catch (_) {
      // Offline mode - saved in local cache
    }
  }
}
