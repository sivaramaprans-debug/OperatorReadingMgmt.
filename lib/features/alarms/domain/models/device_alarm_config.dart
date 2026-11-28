class DeviceAlarmConfig {
  final String deviceId;
  final String deviceName;
  final bool isEnabled;
  final List<String> targetOperatorUsernames;
  final List<String> scheduledTimes; // e.g. ["08:00"] or ["06:00", "10:00", "12:00", "18:00", "22:00"]
  final int preAlarmMinutes; // Default 15 minutes before reading time
  final int overdueDelayMinutes; // Default 15 minutes after reading time
  final int repeatIntervalMinutes; // Default 15 minutes repeat
  final int maxRepeats; // Maximum number of repeats (default 4 times)

  const DeviceAlarmConfig({
    required this.deviceId,
    required this.deviceName,
    this.isEnabled = false,
    this.targetOperatorUsernames = const [],
    this.scheduledTimes = const ['08:00'],
    this.preAlarmMinutes = 15,
    this.overdueDelayMinutes = 15,
    this.repeatIntervalMinutes = 15,
    this.maxRepeats = 4,
  });

  DeviceAlarmConfig copyWith({
    String? deviceId,
    String? deviceName,
    bool? isEnabled,
    List<String>? targetOperatorUsernames,
    List<String>? scheduledTimes,
    int? preAlarmMinutes,
    int? overdueDelayMinutes,
    int? repeatIntervalMinutes,
    int? maxRepeats,
  }) {
    return DeviceAlarmConfig(
      deviceId: deviceId ?? this.deviceId,
      deviceName: deviceName ?? this.deviceName,
      isEnabled: isEnabled ?? this.isEnabled,
      targetOperatorUsernames: targetOperatorUsernames ?? this.targetOperatorUsernames,
      scheduledTimes: scheduledTimes ?? this.scheduledTimes,
      preAlarmMinutes: preAlarmMinutes ?? this.preAlarmMinutes,
      overdueDelayMinutes: overdueDelayMinutes ?? this.overdueDelayMinutes,
      repeatIntervalMinutes: repeatIntervalMinutes ?? this.repeatIntervalMinutes,
      maxRepeats: maxRepeats ?? this.maxRepeats,
    );
  }

  Map<String, dynamic> toJson() {
    return {
      'deviceId': deviceId,
      'deviceName': deviceName,
      'isEnabled': isEnabled,
      'targetOperatorUsernames': targetOperatorUsernames,
      'scheduledTimes': scheduledTimes,
      'preAlarmMinutes': preAlarmMinutes,
      'overdueDelayMinutes': overdueDelayMinutes,
      'repeatIntervalMinutes': repeatIntervalMinutes,
      'maxRepeats': maxRepeats,
    };
  }

  factory DeviceAlarmConfig.fromJson(Map<String, dynamic> json) {
    return DeviceAlarmConfig(
      deviceId: json['deviceId'] as String? ?? '',
      deviceName: json['deviceName'] as String? ?? '',
      isEnabled: json['isEnabled'] as bool? ?? false,
      targetOperatorUsernames: (json['targetOperatorUsernames'] as List?)?.map((e) => e.toString()).toList() ?? const [],
      scheduledTimes: (json['scheduledTimes'] as List?)?.map((e) => e.toString()).toList() ?? const ['08:00'],
      preAlarmMinutes: json['preAlarmMinutes'] as int? ?? 15,
      overdueDelayMinutes: json['overdueDelayMinutes'] as int? ?? 15,
      repeatIntervalMinutes: json['repeatIntervalMinutes'] as int? ?? 15,
      maxRepeats: json['maxRepeats'] as int? ?? 4,
    );
  }
}

class PlantAlarmSettings {
  final bool masterEnabled;
  final int defaultRepeatIntervalMinutes;
  final Map<String, DeviceAlarmConfig> deviceConfigs;

  const PlantAlarmSettings({
    this.masterEnabled = true,
    this.defaultRepeatIntervalMinutes = 15,
    this.deviceConfigs = const {},
  });

  PlantAlarmSettings copyWith({
    bool? masterEnabled,
    int? defaultRepeatIntervalMinutes,
    Map<String, DeviceAlarmConfig>? deviceConfigs,
  }) {
    return PlantAlarmSettings(
      masterEnabled: masterEnabled ?? this.masterEnabled,
      defaultRepeatIntervalMinutes: defaultRepeatIntervalMinutes ?? this.defaultRepeatIntervalMinutes,
      deviceConfigs: deviceConfigs ?? this.deviceConfigs,
    );
  }

  Map<String, dynamic> toJson() {
    return {
      'masterEnabled': masterEnabled,
      'defaultRepeatIntervalMinutes': defaultRepeatIntervalMinutes,
      'deviceConfigs': deviceConfigs.map((k, v) => MapEntry(k, v.toJson())),
    };
  }

  factory PlantAlarmSettings.fromJson(Map<String, dynamic> json) {
    final rawConfigs = json['deviceConfigs'] as Map<String, dynamic>? ?? {};
    final configs = rawConfigs.map(
      (k, v) => MapEntry(k, DeviceAlarmConfig.fromJson(Map<String, dynamic>.from(v as Map))),
    );
    return PlantAlarmSettings(
      masterEnabled: json['masterEnabled'] as bool? ?? true,
      defaultRepeatIntervalMinutes: json['defaultRepeatIntervalMinutes'] as int? ?? 15,
      deviceConfigs: configs,
    );
  }
}
