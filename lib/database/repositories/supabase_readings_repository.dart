import 'package:uuid/uuid.dart';
import '../supabase_client.dart';
import '../../core/utils/app_date_utils.dart';

/// Plain Dart model for a reading.
class SupabaseReading {
  const SupabaseReading({
    required this.id,
    required this.operatorId,
    required this.deviceId,
    required this.readingDate,
    required this.readingType,
    required this.heatNumber,
    required this.readingValues,
    required this.createdAt,
  });

  final String id;
  final String operatorId;
  final String deviceId;
  final int readingDate;
  final String readingType;
  final String heatNumber;
  final String readingValues; // JSON
  final int createdAt;

  factory SupabaseReading.fromMap(Map<String, dynamic> m) => SupabaseReading(
        id: m['id'] as String,
        operatorId: m['operator_id'] as String,
        deviceId: m['device_id'] as String,
        readingDate: m['reading_date'] as int,
        readingType: m['reading_type'] as String? ?? 'standard',
        heatNumber: m['heat_number'] as String? ?? '',
        readingValues: m['reading_values'] as String? ?? '{}',
        createdAt: m['created_at'] as int? ?? 0,
      );

  Map<String, dynamic> toMap() => {
        'id': id,
        'operator_id': operatorId,
        'device_id': deviceId,
        'reading_date': readingDate,
        'reading_type': readingType,
        'heat_number': heatNumber,
        'reading_values': readingValues,
        'created_at': createdAt,
      };
}

/// Joined reading with device and operator names.
class SupabaseReadingWithDetails {
  const SupabaseReadingWithDetails({
    required this.reading,
    required this.operatorName,
    required this.deviceName,
    required this.deviceMatrix,
    required this.deviceDayMatrix,
    required this.deviceRequiresHeatDay,
    required this.deviceHeatUnitFactors,
    required this.deviceDayUnitFactors,
    this.deviceCategory = 'energy',
    this.deviceMf = 1.0,
  });

  final SupabaseReading reading;
  final String operatorName;
  final String deviceName;
  final String deviceMatrix;
  final String deviceDayMatrix;
  final bool deviceRequiresHeatDay;
  final String deviceHeatUnitFactors;
  final String deviceDayUnitFactors;
  /// 'energy' | 'dedusting' | 'water'
  final String deviceCategory;
  /// Device-level multiplication factor (used for dedusting/water single-metric calc)
  final double deviceMf;

  bool get isDedusting => deviceCategory == 'dedusting';
  bool get isWater     => deviceCategory == 'water';
  bool get isEnergy    => deviceCategory == 'energy';
}

class SupabaseReadingsRepository {
  static const _table = 'readings';
  final _uuid = const Uuid();

  Future<String> insert({
    required String operatorId,
    required String deviceId,
    required int readingDate,
    required String readingType,
    required String heatNumber,
    required String readingValues,
  }) async {
    final id = _uuid.v4();
    final now = AppDateUtils.nowUtcMs();
    await supabase.from(_table).insert({
      'id': id,
      'operator_id': operatorId,
      'device_id': deviceId,
      'reading_date': readingDate,
      'reading_type': readingType,
      'heat_number': heatNumber,
      'reading_values': readingValues,
      'created_at': now,
    });
    return id;
  }

  Future<void> update(String id, {
    required int readingDate,
    required String readingType,
    required String heatNumber,
    required String readingValues,
  }) async {
    await supabase.from(_table).update({
      'reading_date': readingDate,
      'reading_type': readingType,
      'heat_number': heatNumber,
      'reading_values': readingValues,
    }).eq('id', id);
  }

  Future<void> delete(String id) async {
    await supabase.from(_table).delete().eq('id', id);
  }

  Future<void> deleteByDeviceId(String deviceId) async {
    await supabase.from(_table).delete().eq('device_id', deviceId);
  }

  Future<SupabaseReading?> findById(String id) async {
    final data = await supabase.from(_table).select().eq('id', id).maybeSingle();
    if (data == null) return null;
    return SupabaseReading.fromMap(data);
  }

  Future<List<SupabaseReading>> getForOperator(String operatorId, {int limit = 100}) async {
    final data = await supabase
        .from(_table)
        .select()
        .eq('operator_id', operatorId)
        .order('reading_date', ascending: false)
        .limit(limit);
    return (data as List).map((m) => SupabaseReading.fromMap(m as Map<String, dynamic>)).toList();
  }

  Future<List<SupabaseReadingWithDetails>> search({
    String? operatorId,
    List<String>? deviceIds,
    String? readingType,
    int? fromDateMs,
    int? toDateMs,
    int limit = 100,
  }) async {
    // Fetch readings with filter
    var query = supabase.from(_table).select(
      '*, operators(username, full_name), devices(name, matrix, day_matrix, requires_heat_day, heat_unit_factors, day_unit_factors, device_category, multiplication_factor)',
    );

    if (operatorId != null) query = query.eq('operator_id', operatorId) as dynamic;
    if (deviceIds != null && deviceIds.isNotEmpty) query = query.inFilter('device_id', deviceIds) as dynamic;
    if (readingType != null) query = query.eq('reading_type', readingType) as dynamic;
    if (fromDateMs != null) query = query.gte('reading_date', fromDateMs) as dynamic;
    if (toDateMs != null) query = query.lte('reading_date', toDateMs) as dynamic;

    final data = await (query as dynamic).order('reading_date', ascending: false).limit(limit);

    return (data as List).map((m) {
      final map = m as Map<String, dynamic>;
      final opMap = map['operators'] as Map<String, dynamic>? ?? {};
      final devMap = map['devices'] as Map<String, dynamic>? ?? {};
      return SupabaseReadingWithDetails(
        reading: SupabaseReading.fromMap(map),
        operatorName: opMap['full_name'] as String? ?? opMap['username'] as String? ?? '—',
        deviceName: devMap['name'] as String? ?? '—',
        deviceMatrix: devMap['matrix'] as String? ?? '',
        deviceDayMatrix: devMap['day_matrix'] as String? ?? '',
        deviceRequiresHeatDay: devMap['requires_heat_day'] as bool? ?? false,
        deviceHeatUnitFactors: devMap['heat_unit_factors'] as String? ?? '{}',
        deviceDayUnitFactors: devMap['day_unit_factors'] as String? ?? '{}',
        deviceCategory: devMap['device_category'] as String? ?? 'energy',
        deviceMf: (devMap['multiplication_factor'] as num?)?.toDouble() ?? 1.0,
      );
    }).toList();
  }

  Future<bool> existsDuplicate({
    required String deviceId,
    required int readingDateMs,
    required String readingType,
    required String heatNumber,
    String? excludeId,
  }) async {
    var query = supabase
        .from(_table)
        .select('id')
        .eq('device_id', deviceId)
        .eq('reading_date', readingDateMs)
        .eq('reading_type', readingType)
        .eq('heat_number', heatNumber);
    if (excludeId != null) query = query.neq('id', excludeId);
    final data = await query.limit(1);
    return (data as List).isNotEmpty;
  }

  Future<int> countTodayReadings(int startMs) async {
    final data = await supabase
        .from(_table)
        .select('id')
        .gte('reading_date', startMs);
    return (data as List).length;
  }

  Future<List<SupabaseReading>> getTodayReadings(int startMs) async {
    final data = await supabase
        .from(_table)
        .select()
        .gte('reading_date', startMs);
    return (data as List).map((m) => SupabaseReading.fromMap(m as Map<String, dynamic>)).toList();
  }

  Future<int> countTodayByType(int startMs, String type) async {
    final data = await supabase
        .from(_table)
        .select('id')
        .gte('reading_date', startMs)
        .eq('reading_type', type);
    return (data as List).length;
  }

  Future<int> countOperatorTodayReadings(String operatorId, int startMs) async {
    final data = await supabase
        .from(_table)
        .select('id')
        .eq('operator_id', operatorId)
        .gte('reading_date', startMs);
    return (data as List).length;
  }

  Future<SupabaseReading?> getPreviousReading({
    required String deviceId,
    required String readingType,
    required int readingDateMs,
    required String heatNumber,
    String? excludeReadingId,
  }) async {
    if (readingType == 'day' || readingType == 'standard') {
      var query = supabase
          .from(_table)
          .select()
          .eq('device_id', deviceId)
          .inFilter('reading_type', ['day', 'standard'])
          .lt('reading_date', readingDateMs);
      if (excludeReadingId != null && excludeReadingId.isNotEmpty) {
        query = query.neq('id', excludeReadingId);
      }
      final data = await query
          .order('reading_date', ascending: false)
          .order('created_at', ascending: false)
          .limit(1)
          .maybeSingle();
      if (data == null) return null;
      return SupabaseReading.fromMap(data);
    } 

    if (readingType == 'tod') {
      var query = supabase
          .from(_table)
          .select()
          .eq('device_id', deviceId)
          .eq('reading_type', 'tod')
          .lt('reading_date', readingDateMs);
      if (excludeReadingId != null && excludeReadingId.isNotEmpty) {
        query = query.neq('id', excludeReadingId);
      }
      final data = await query
          .order('reading_date', ascending: false)
          .order('created_at', ascending: false)
          .limit(1)
          .maybeSingle();
      if (data != null) return SupabaseReading.fromMap(data);

      // Fallback: previous reading of any type on this device (e.g. baseline day reading)
      var fallbackQuery = supabase
          .from(_table)
          .select()
          .eq('device_id', deviceId)
          .lt('reading_date', readingDateMs);
      if (excludeReadingId != null && excludeReadingId.isNotEmpty) {
        fallbackQuery = fallbackQuery.neq('id', excludeReadingId);
      }
      final fallbackData = await fallbackQuery
          .order('reading_date', ascending: false)
          .order('created_at', ascending: false)
          .limit(1)
          .maybeSingle();
      if (fallbackData != null) return SupabaseReading.fromMap(fallbackData);
      return null;
    }

    // For heat readings:
    var query = supabase
        .from(_table)
        .select()
        .eq('device_id', deviceId)
        .eq('reading_type', 'heat');
    if (excludeReadingId != null && excludeReadingId.isNotEmpty) {
      query = query.neq('id', excludeReadingId);
    }
    final data = await query
        .lte('reading_date', readingDateMs)
        .order('reading_date', ascending: false)
        .order('created_at', ascending: false)
        .limit(100);

    final readings = (data as List)
        .map((m) => SupabaseReading.fromMap(m as Map<String, dynamic>))
        .where((r) => r.id != excludeReadingId)
        .toList();
    if (readings.isEmpty) return null;

    // Both crucibles in an SMS furnace share the exact same physical energy meter.
    // Therefore, the previous physical meter baseline is always the immediate previous reading
    // recorded on this device in chronological sequence.
    return readings.first;
  }

  /// Returns the most recently submitted heat reading for a device (by created_at).
  Future<SupabaseReading?> getLastHeatReading({required String deviceId}) async {
    final data = await supabase
        .from(_table)
        .select()
        .eq('device_id', deviceId)
        .eq('reading_type', 'heat')
        .order('created_at', ascending: false)
        .limit(1)
        .maybeSingle();
    if (data == null) return null;
    return SupabaseReading.fromMap(data);
  }

  /// Returns the most recently submitted numbered heat reading for a device
  /// (skipping non-numbered entries like 'R/F').
  Future<SupabaseReading?> getLastNumberedHeatReading({required String deviceId}) async {
    final data = await supabase
        .from(_table)
        .select()
        .eq('device_id', deviceId)
        .eq('reading_type', 'heat')
        .order('created_at', ascending: false)
        .limit(20);
    if (data == null) return null;
    final list = (data as List).map((m) => SupabaseReading.fromMap(m as Map<String, dynamic>)).toList();
    for (final r in list) {
      final h = r.heatNumber.trim().toUpperCase();
      if (h != 'R/F' && h != 'RF' && int.tryParse(h) != null) {
        return r;
      }
    }
    return null;
  }

  /// Checks if a heat number already exists for a device within the same 24-hour business day.
  /// Ignores 'R/F' entries since re-furnacing can legitimately occur multiple times in a cycle.
  Future<bool> existsHeatNumberInBusinessDay({
    required String deviceId,
    required String heatNumber,
    required int readingDateMs,
    String? excludeId,
  }) async {
    final cleanHeat = heatNumber.trim();
    if (cleanHeat.toUpperCase() == 'R/F' || cleanHeat.toUpperCase() == 'RF') {
      return false;
    }
    final dt = DateTime.fromMillisecondsSinceEpoch(readingDateMs, isUtc: true).toLocal();
    final DateTime bizStart;
    final DateTime bizEnd;
    if (dt.hour < 8) {
      bizStart = DateTime(dt.year, dt.month, dt.day - 1, 8, 0, 0);
      bizEnd = DateTime(dt.year, dt.month, dt.day, 8, 0, 0);
    } else {
      bizStart = DateTime(dt.year, dt.month, dt.day, 8, 0, 0);
      bizEnd = DateTime(dt.year, dt.month, dt.day + 1, 8, 0, 0);
    }
    final startMs = bizStart.toUtc().millisecondsSinceEpoch;
    final endMs = bizEnd.toUtc().millisecondsSinceEpoch;

    var query = supabase
        .from(_table)
        .select('id')
        .eq('device_id', deviceId)
        .eq('reading_type', 'heat')
        .eq('heat_number', cleanHeat)
        .gte('reading_date', startMs)
        .lt('reading_date', endMs);

    if (excludeId != null && excludeId.isNotEmpty) {
      query = query.neq('id', excludeId);
    }
    final data = await query.limit(1);
    return (data as List).isNotEmpty;
  }

  /// Returns the most recent heat reading where heat_number == '1' for a device,
  /// filtered to only readings on the given local calendar date (midnight UTC ms).
  Future<SupabaseReading?> getLastHeatNumberOneOnDate({
    required String deviceId,
    required int dayMidnightMs,
  }) async {
    // dayMidnightMs is start of local day in UTC ms.
    // Next day midnight = dayMidnightMs + 86400000
    final nextDayMs = dayMidnightMs + 86400000;
    final data = await supabase
        .from(_table)
        .select()
        .eq('device_id', deviceId)
        .eq('reading_type', 'heat')
        .eq('heat_number', '1')
        .gte('reading_date', dayMidnightMs)
        .lt('reading_date', nextDayMs)
        .order('created_at', ascending: false)
        .limit(1)
        .maybeSingle();
    if (data == null) return null;
    return SupabaseReading.fromMap(data);
  }

  /// Returns the most recently submitted reading for a device within a specific
  /// reading stream ('heat', 'tod', or 'day'/'standard').
  Future<SupabaseReading?> getLatestReadingForStream({
    required String deviceId,
    required String readingType,
  }) async {
    var query = supabase
        .from(_table)
        .select()
        .eq('device_id', deviceId);

    if (readingType == 'heat') {
      query = query.eq('reading_type', 'heat');
    } else if (readingType == 'tod') {
      query = query.eq('reading_type', 'tod');
    } else {
      query = query.inFilter('reading_type', ['day', 'standard']);
    }

    final data = await query
        .order('reading_date', ascending: false)
        .order('created_at', ascending: false)
        .limit(1)
        .maybeSingle();
    if (data == null) return null;
    return SupabaseReading.fromMap(data);
  }

  /// Checks if a reading is the latest (most recent) reading entered for its device
  /// within the same reading stream ('heat' vs 'tod' vs 'day'/'standard').
  /// Used to allow operators to edit the most recent reading of each stream independently
  /// (e.g., entering a fixed-time Day reading does not lock editing the last Heat reading).
  Future<bool> isLatestReadingForDevice({
    required String deviceId,
    required String readingId,
  }) async {
    final targetData = await supabase
        .from(_table)
        .select()
        .eq('id', readingId)
        .maybeSingle();
    if (targetData == null) return false;
    final target = SupabaseReading.fromMap(targetData);

    // Scope comparison to the same reading stream so Day/TOD/Heat edits stay independent
    var newerQuery = supabase
        .from(_table)
        .select()
        .eq('device_id', deviceId);

    if (target.readingType == 'heat') {
      newerQuery = newerQuery.eq('reading_type', 'heat');
    } else if (target.readingType == 'tod') {
      newerQuery = newerQuery.eq('reading_type', 'tod');
    } else {
      newerQuery = newerQuery.inFilter('reading_type', ['day', 'standard']);
    }

    // Fetch readings in the same stream that are newer or equal date
    final newerData = await newerQuery
        .neq('id', readingId)
        .gte('reading_date', target.readingDate)
        .order('reading_date', ascending: false)
        .order('created_at', ascending: false)
        .limit(20);

    final newerList = (newerData as List).map((m) => SupabaseReading.fromMap(m as Map<String, dynamic>)).toList();
    for (final r in newerList) {
      if (r.readingDate > target.readingDate) {
        return false;
      }
      if (r.readingDate == target.readingDate) {
        if (target.readingType == 'heat' && r.readingType == 'heat') {
          final tHeat = int.tryParse(target.heatNumber) ?? 0;
          final rHeat = int.tryParse(r.heatNumber) ?? 0;
          if (rHeat > tHeat || (rHeat == tHeat && r.createdAt > target.createdAt)) {
            return false;
          }
        } else if (r.createdAt > target.createdAt) {
          return false;
        }
      }
    }
    return true;
  }
}

