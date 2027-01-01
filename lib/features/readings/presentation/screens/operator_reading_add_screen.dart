import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:intl/intl.dart';
import '../../../../database/repositories/supabase_devices_repository.dart';
import '../../../../database/supabase_providers.dart';
import '../../../../shared/widgets/app_button.dart';
import '../../../../shared/widgets/form_container.dart';
import '../../../../shared/widgets/snackbar_helper.dart';
import '../../../../core/utils/app_date_utils.dart';
import '../../../../core/utils/reading_calculation_utils.dart';
import '../../../../core/utils/whatsapp_share_helper.dart';
import '../../../../core/theme/app_colors.dart';
import '../../../../database/repositories/supabase_meter_replacement_repository.dart';
import '../../../auth/presentation/notifiers/auth_notifier.dart';
import '../notifiers/operator_readings_notifier.dart';
import '../notifiers/reading_form_notifier.dart';
import '../notifiers/previous_reading_provider.dart';
import '../notifiers/heat_validation_provider.dart';
import '../widgets/heat_hint_widget.dart';
import '../widgets/readings_calculated_table.dart';
import 'operator_reading_edit_screen.dart';
import '../../../../database/repositories/supabase_readings_repository.dart';
import '../../../dashboard/presentation/notifiers/operator_dashboard_notifier.dart';
import '../../../dashboard/presentation/notifiers/admin_dashboard_notifier.dart';
import '../../../alarms/services/reading_alarm_service.dart';

/// Provider to load previous readings for all assigned devices in a specific category.
final previousReadingsMapProvider = FutureProvider.autoDispose.family<Map<String, SupabaseReading>, String>((ref, category) async {
  final operator = ref.watch(authNotifierProvider.notifier).currentUser;
  if (operator == null) return {};

  final devicesRepo = ref.read(supabaseDevicesRepoProvider);
  final readingsRepo = ref.read(supabaseReadingsRepoProvider);

  final allAssigned = await devicesRepo.getAssignedToOperator(operator.id);
  final catDevices = allAssigned.where((d) => d.deviceCategory == category).toList();

  final Map<String, SupabaseReading> results = {};
  for (final d in catDevices) {
    final prev = await readingsRepo.getLatestReadingForStream(
      deviceId: d.id,
      readingType: 'day',
    );
    if (prev != null) {
      results[d.id] = prev;
    }
  }
  return results;
});

class OperatorReadingAddScreen extends ConsumerStatefulWidget {
  const OperatorReadingAddScreen({super.key});

  @override
  ConsumerState<OperatorReadingAddScreen> createState() => _OperatorReadingAddScreenState();
}

class _OperatorReadingAddScreenState extends ConsumerState<OperatorReadingAddScreen> {
  String? _selectedDeviceId;
  String _readingType = 'day'; // 'heat' | 'day'
  final _heatNumberController = TextEditingController();
  // Map of unit -> TextEditingController for dynamic unit fields in Energy tab
  final Map<String, TextEditingController> _unitControllers = {};
  // Track current device to know when to reset controllers in Energy tab
  SupabaseDevice? _currentDevice;
  late DateTime _selectedDate;
  late TimeOfDay _selectedTime;

  // Map of deviceId -> TextEditingController for batch entry tabs (Pollution, Water)
  final Map<String, TextEditingController> _batchControllers = {};
  final Set<String> _maintenanceDeviceIds = {};
  bool _isSubmittingBatch = false;
  bool _isSubmitting = false;
  bool _isCrucibleSwitchover = false;

  // Live Last Heat Anchor for SMS Furnaces
  SupabaseReading? _lastHeatReading;
  Map<String, double> _lastHeatValues = {};
  DateTime? _lastHeatDateTime;
  bool _isLoadingLastHeat = false;

  Future<TimeOfDay?> _showHeat24HrTimePicker(BuildContext context) async {
    final now = DateTime.now();
    final twelveHoursAgo = now.subtract(const Duration(hours: 12));
    final maxAllowed = now.add(const Duration(minutes: 30));

    DateTime resolveCandidateDate(int hour) {
      if (_lastHeatDateTime != null &&
          _lastHeatDateTime!.hour >= 20 &&
          hour < 6 &&
          _selectedDate.year == _lastHeatDateTime!.year &&
          _selectedDate.month == _lastHeatDateTime!.month &&
          _selectedDate.day == _lastHeatDateTime!.day) {
        return DateTime(_selectedDate.year, _selectedDate.month, _selectedDate.day).add(const Duration(days: 1));
      }
      return DateTime(_selectedDate.year, _selectedDate.month, _selectedDate.day);
    }

    bool isHourAllowed(int hour) {
      final base = resolveCandidateDate(hour);
      final hourStart = DateTime(base.year, base.month, base.day, hour, 0);
      final hourEnd = DateTime(base.year, base.month, base.day, hour, 59);
      if (hourStart.isAfter(maxAllowed)) return false;
      if (hourEnd.isBefore(twelveHoursAgo)) return false;
      if (_lastHeatDateTime != null && hourEnd.isBefore(_lastHeatDateTime!)) return false;
      return true;
    }

    bool isExactAllowed(int hour, int minute) {
      final base = resolveCandidateDate(hour);
      final dt = DateTime(base.year, base.month, base.day, hour, minute);
      if (dt.isAfter(maxAllowed)) return false;
      if (dt.isBefore(twelveHoursAgo)) return false;
      if (_lastHeatDateTime != null && dt.isBefore(_lastHeatDateTime!)) return false;
      return true;
    }

    String hourLabel(int h) {
      final h24 = h.toString().padLeft(2, '0');
      if (h == 0) return '$h24  (12 Midnight)';
      if (h == 12) return '$h24  (12 Noon)';
      if (h < 12) return '$h24  ($h AM)';
      return '$h24  (${h - 12} PM)';
    }

    int selHour = _selectedTime.hour;
    int selMin = _selectedTime.minute;
    if (!isExactAllowed(selHour, selMin)) {
      selHour = now.hour;
      selMin = now.minute;
      if (!isExactAllowed(selHour, selMin)) {
        for (int h = 23; h >= 0; h--) {
          if (isHourAllowed(h)) {
            for (int m = 59; m >= 0; m--) {
              if (isExactAllowed(h, m)) {
                selHour = h;
                selMin = m;
                break;
              }
            }
            break;
          }
        }
      }
    }

    final hourCtrl = ScrollController(
      initialScrollOffset: (selHour * 44.0 - 88.0).clamp(0.0, 24 * 44.0),
    );
    final minCtrl = ScrollController(
      initialScrollOffset: (selMin * 40.0 - 80.0).clamp(0.0, 60 * 40.0),
    );

    final result = await showDialog<TimeOfDay>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setModalState) {
          final validExact = isExactAllowed(selHour, selMin);
          return AlertDialog(
            titlePadding: const EdgeInsets.fromLTRB(20, 18, 20, 6),
            contentPadding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
            title: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text('Select Heat Time (24-Hr)', style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold)),
                const SizedBox(height: 4),
                Text(
                  _lastHeatDateTime != null
                      ? 'Allowed: After ${DateFormat('HH:mm').format(_lastHeatDateTime!)} & within last 12 hrs'
                      : 'Allowed: Within last 12 hrs (24-hour clock)',
                  style: TextStyle(fontSize: 12, color: Theme.of(ctx).colorScheme.onSurfaceVariant),
                ),
              ],
            ),
            content: SizedBox(
              width: 340,
              height: 310,
              child: Column(
                children: [
                  Container(
                    padding: const EdgeInsets.symmetric(vertical: 8, horizontal: 12),
                    decoration: BoxDecoration(
                      color: AppColors.primaryContainer.withOpacity(0.45),
                      borderRadius: BorderRadius.circular(10),
                    ),
                    child: Row(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        const Icon(Icons.schedule_rounded, size: 18, color: AppColors.primary),
                        const SizedBox(width: 8),
                        Text(
                          '${hourLabel(selHour).split('  ').first}:${selMin.toString().padLeft(2, '0')} hrs  (${selHour == 0 ? '12:${selMin.toString().padLeft(2, '0')} AM' : selHour == 12 ? '12:${selMin.toString().padLeft(2, '0')} PM' : selHour < 12 ? '$selHour:${selMin.toString().padLeft(2, '0')} AM' : '${selHour - 12}:${selMin.toString().padLeft(2, '0')} PM'})',
                          style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 15),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 10),
                  Expanded(
                    child: Row(
                      children: [
                        // Hour List
                        Expanded(
                          flex: 3,
                          child: Container(
                            decoration: BoxDecoration(
                              border: Border.all(color: Colors.grey.shade300),
                              borderRadius: BorderRadius.circular(10),
                            ),
                            child: ListView.builder(
                              controller: hourCtrl,
                              itemExtent: 44,
                              itemCount: 24,
                              itemBuilder: (_, h) {
                                final allowed = isHourAllowed(h);
                                final isSel = h == selHour;
                                return InkWell(
                                  onTap: allowed
                                      ? () {
                                          setModalState(() {
                                            selHour = h;
                                            if (!isExactAllowed(selHour, selMin)) {
                                              for (int m = 0; m < 60; m++) {
                                                if (isExactAllowed(selHour, m)) {
                                                  selMin = m;
                                                  break;
                                                }
                                              }
                                            }
                                          });
                                        }
                                      : null,
                                  child: Container(
                                    alignment: Alignment.centerLeft,
                                    padding: const EdgeInsets.symmetric(horizontal: 10),
                                    color: isSel
                                        ? AppColors.primary
                                        : (!allowed
                                            ? Theme.of(ctx).colorScheme.surfaceContainerHighest.withOpacity(0.45)
                                            : null),
                                    child: Row(
                                      children: [
                                        Expanded(
                                          child: Text(
                                            hourLabel(h),
                                            style: TextStyle(
                                              fontSize: 13,
                                              fontWeight: isSel ? FontWeight.bold : FontWeight.w500,
                                              color: isSel
                                                  ? Colors.white
                                                  : (!allowed
                                                      ? Theme.of(ctx).colorScheme.onSurface.withOpacity(0.35)
                                                      : Theme.of(ctx).colorScheme.onSurface),
                                            ),
                                          ),
                                        ),
                                        if (!allowed)
                                          Icon(Icons.lock_outline_rounded, size: 13, color: Colors.grey.shade400),
                                      ],
                                    ),
                                  ),
                                );
                              },
                            ),
                          ),
                        ),
                        const SizedBox(width: 8),
                        // Minute List
                        Expanded(
                          flex: 2,
                          child: Container(
                            decoration: BoxDecoration(
                              border: Border.all(color: Colors.grey.shade300),
                              borderRadius: BorderRadius.circular(10),
                            ),
                            child: ListView.builder(
                              controller: minCtrl,
                              itemExtent: 40,
                              itemCount: 60,
                              itemBuilder: (_, m) {
                                final allowed = isExactAllowed(selHour, m);
                                final isSel = m == selMin;
                                return InkWell(
                                  onTap: allowed
                                      ? () => setModalState(() => selMin = m)
                                      : null,
                                  child: Container(
                                    alignment: Alignment.center,
                                    color: isSel
                                        ? AppColors.primary
                                        : (!allowed
                                            ? Theme.of(ctx).colorScheme.surfaceContainerHighest.withOpacity(0.45)
                                            : null),
                                    child: Text(
                                      ':${m.toString().padLeft(2, '0')}',
                                      style: TextStyle(
                                        fontSize: 14,
                                        fontWeight: isSel ? FontWeight.bold : FontWeight.w500,
                                        color: isSel
                                            ? Colors.white
                                            : (!allowed
                                                ? Theme.of(ctx).colorScheme.onSurface.withOpacity(0.35)
                                                : Theme.of(ctx).colorScheme.onSurface),
                                      ),
                                    ),
                                  ),
                                );
                              },
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                  if (!validExact)
                    Padding(
                      padding: const EdgeInsets.only(top: 6),
                      child: Text(
                        'Selected minute is outside the allowed window.',
                        style: TextStyle(color: Colors.red.shade700, fontSize: 11, fontWeight: FontWeight.w600),
                      ),
                    ),
                ],
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(ctx),
                child: const Text('Cancel'),
              ),
              ElevatedButton(
                style: ElevatedButton.styleFrom(backgroundColor: AppColors.primary, foregroundColor: Colors.white),
                onPressed: validExact ? () => Navigator.pop(ctx, TimeOfDay(hour: selHour, minute: selMin)) : null,
                child: const Text('Confirm Time'),
              ),
            ],
          );
        },
      ),
    );

    hourCtrl.dispose();
    minCtrl.dispose();
    return result;
  }

  Future<void> _loadLastHeatForDevice(String deviceId) async {
    setState(() => _isLoadingLastHeat = true);
    try {
      final repo = ref.read(supabaseReadingsRepoProvider);
      final lastHeat = await repo.getLastHeatReading(deviceId: deviceId);
      if (lastHeat != null && mounted) {
        final dt = DateTime.fromMillisecondsSinceEpoch(lastHeat.readingDate, isUtc: true).toLocal();
        final vals = ReadingCalculationUtils.parseValues(lastHeat.readingValues);
        setState(() {
          _lastHeatReading = lastHeat;
          _lastHeatDateTime = dt;
          _lastHeatValues = vals;
          // Auto-suggest next heat number if empty
          if (_heatNumberController.text.trim().isEmpty && lastHeat.heatNumber.isNotEmpty) {
            final lastNum = int.tryParse(lastHeat.heatNumber.trim());
            if (lastNum != null) {
              _heatNumberController.text = (lastNum + 1).toString();
            }
          }
        });
      } else if (mounted) {
        setState(() {
          _lastHeatReading = null;
          _lastHeatDateTime = null;
          _lastHeatValues.clear();
        });
      }
    } catch (_) {
    } finally {
      if (mounted) setState(() => _isLoadingLastHeat = false);
    }
  }

  String _formatTimeDisplay(TimeOfDay time) {
    final hh = time.hour.toString().padLeft(2, '0');
    final mm = time.minute.toString().padLeft(2, '0');
    final formatted = '$hh:$mm';
    if (_readingType == 'heat') {
      if (time.hour == 0) {
        return '$formatted (Midnight)';
      } else if (time.hour == 12) {
        return '$formatted (Noon / Daytime)';
      } else if (time.hour >= 20 || time.hour < 6) {
        return '$formatted (Night Shift)';
      } else {
        return '$formatted (Day Shift)';
      }
    }
    return '$formatted hrs';
  }

  @override
  void initState() {
    super.initState();
    _selectedDate = DateTime.now();
    _selectedTime = TimeOfDay.now();
    _heatNumberController.addListener(() => setState(() {}));
  }

  @override
  void dispose() {
    _heatNumberController.dispose();
    for (final c in _unitControllers.values) {
      c.dispose();
    }
    for (final c in _batchControllers.values) {
      c.dispose();
    }
    super.dispose();
  }

  TextEditingController _getBatchController(String deviceId) {
    return _batchControllers.putIfAbsent(deviceId, () => TextEditingController());
  }

  void _setupControllersForDevice(SupabaseDevice device) {
    if (_currentDevice?.id == device.id) return;
    // Dispose old controllers
    for (final c in _unitControllers.values) {
      c.dispose();
    }
    _unitControllers.clear();
    // Create new controllers for each unit in both device matrices
    final heatUnits = device.matrix.isEmpty
        ? <String>[]
        : device.matrix.split(',').map((e) => e.trim()).where((e) => e.isNotEmpty).toList();
    final dayUnits = device.dayMatrix.isEmpty
        ? <String>[]
        : device.dayMatrix.split(',').map((e) => e.trim()).where((e) => e.isNotEmpty).toList();
    final allUnits = {...heatUnits, ...dayUnits};
    for (final unit in allUnits) {
      final controller = TextEditingController();
      controller.addListener(_onUnitValuesChanged);
      _unitControllers[unit] = controller;
    }
    // Reset reading type and crucible switchover flag
    _readingType = device.requiresHeatDay ? 'heat' : 'day';
    _isCrucibleSwitchover = false;
    _heatNumberController.clear();
    _currentDevice = device;
    if (device.requiresHeatDay) {
      _loadLastHeatForDevice(device.id);
    } else {
      _lastHeatReading = null;
      _lastHeatDateTime = null;
      _lastHeatValues.clear();
    }
  }

  Future<void> _onSubmit(SupabaseDevice device) async {
    if (_isSubmitting) return;
    setState(() => _isSubmitting = true);

    try {
      // Validate heat number first if this is a heat reading
      String finalHeat = '';
      if (_readingType == 'heat' && device.requiresHeatDay) {
        final heatText = _heatNumberController.text.trim();
        if (heatText.isEmpty) {
          SnackbarHelper.showError(context, 'Please enter a Heat Number or select R/F.');
          return;
        }
        final isRf = heatText.toUpperCase() == 'R/F' || heatText.toUpperCase() == 'RF';
        finalHeat = isRf ? 'R/F' : heatText;

        final useCase = ref.read(validateHeatNumberUseCaseProvider);
        var result = await useCase.call(
          deviceId: device.id,
          heatNumberText: finalHeat,
          isCrucibleSwitchover: _isCrucibleSwitchover,
        );

        if (!result.isValid && result.canSwitchover && !_isCrucibleSwitchover) {
          if (!mounted) return;
          final expected = result.expectedNext ?? 1;
          final confirm = await showDialog<bool>(
            context: context,
            builder: (ctx) => AlertDialog(
              icon: Icon(Icons.swap_horiz_rounded, size: 36, color: Colors.orange.shade700),
              title: const Text('Crucible Switchover?'),
              content: Text(
                'Next regular heat is Heat #$expected, but you entered Heat #$finalHeat.\n\n'
                'Is this a Crucible Switchover or resuming an alternate crucible due to breakdown / maintenance?',
              ),
              actions: [
                TextButton(
                  onPressed: () => Navigator.pop(ctx, false),
                  child: const Text('Cancel / Review'),
                ),
                FilledButton.icon(
                  style: FilledButton.styleFrom(backgroundColor: Colors.orange.shade700),
                  icon: const Icon(Icons.check_rounded),
                  label: Text('Yes, Continue Heat #$finalHeat'),
                  onPressed: () => Navigator.pop(ctx, true),
                ),
              ],
            ),
          );

          if (confirm == true) {
            setState(() => _isCrucibleSwitchover = true);
            result = await useCase.call(
              deviceId: device.id,
              heatNumberText: finalHeat,
              isCrucibleSwitchover: true,
            );
          }
        }

        if (!result.isValid) {
          if (!mounted) return;
          SnackbarHelper.showError(context, result.error!);
          return;
        }
      } else if (_readingType == 'tod') {
        final slotText = _heatNumberController.text.trim();
        if (slotText.isEmpty) {
          SnackbarHelper.showError(context, 'Please select a TOD time slot (e.g. 6:00 AM, 10:00 AM, 12:00 PM, 6:00 PM, 10:00 PM).');
          return;
        }
        finalHeat = slotText;
      }

    // Collect all unit values
    final Map<String, double> values = {};
    final currentUnits = _readingType == 'heat' && device.requiresHeatDay
        ? (device.matrix.isEmpty ? [] : device.matrix.split(',').map((e) => e.trim()).where((e) => e.isNotEmpty).toList())
        : (device.dayMatrix.isEmpty ? [] : device.dayMatrix.split(',').map((e) => e.trim()).where((e) => e.isNotEmpty).toList());

    for (final unit in currentUnits) {
      final controller = _unitControllers[unit];
      if (controller == null) continue;
      final parsed = double.tryParse(controller.text.trim());
      if (parsed == null) {
        SnackbarHelper.showError(context, 'Please enter a valid number for $unit.');
        return;
      }
      values[unit] = parsed;
    }

    if (values.isEmpty) {
      SnackbarHelper.showError(context, 'No units configured for this device. Contact admin.');
      return;
    }

    // Power Factor validation checks
    final directPfKey = values.keys.firstWhere((k) => k.toUpperCase() == 'PF', orElse: () => '');
    if (directPfKey.isNotEmpty && (values[directPfKey] ?? 0) > 1.0) {
      if (!mounted) return;
      await showDialog(
        context: context,
        builder: (context) => AlertDialog(
          title: const Row(
            children: [
              Icon(Icons.warning_amber_rounded, color: Colors.red),
              SizedBox(width: 8),
              Text('Invalid Power Factor (PF)'),
            ],
          ),
          content: Text(
            'Entered Power Factor (${values[directPfKey]}) is greater than 1.0!\n\nPower Factor must be less than or equal to 1.0. Please check your reading.',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('Check Readings'),
            ),
          ],
        ),
      );
      return;
    }

    final kwhKey = values.keys.firstWhere((k) => k.toUpperCase() == 'KWH', orElse: () => '');
    final kvahKey = values.keys.firstWhere((k) => k.toUpperCase() == 'KVAH', orElse: () => '');

    if (kwhKey.isNotEmpty && kvahKey.isNotEmpty) {
      final repo = ref.read(supabaseReadingsRepoProvider);
      final prevReading = (_readingType == 'heat' && _lastHeatReading != null)
          ? _lastHeatReading
          : await repo.getPreviousReading(
              deviceId: device.id,
              readingType: _readingType,
              readingDateMs: AppDateUtils.nowUtcMs(),
              heatNumber: (_readingType == 'heat' || _readingType == 'tod') ? finalHeat : '',
            );

      if (prevReading != null) {
        try {
          final prevMap = jsonDecode(prevReading.readingValues) as Map<String, dynamic>;
          final prevKwh = (prevMap[kwhKey] ?? prevMap['KWH'] ?? prevMap['kwh']) as num?;
          final prevKvah = (prevMap[kvahKey] ?? prevMap['KVAH'] ?? prevMap['kvah']) as num?;

          if (prevKwh != null && prevKvah != null) {
            Map<String, double> factorMap = {};
            try {
              final rawJson = (_readingType == 'heat' && device.requiresHeatDay) ? device.heatUnitFactors : device.dayUnitFactors;
              if (rawJson.isNotEmpty && rawJson != '{}') {
                factorMap = (jsonDecode(rawJson) as Map<String, dynamic>)
                    .map((k, v) => MapEntry(k, (v as num).toDouble()));
              }
            } catch (_) {}

            final kwhFactor = factorMap[kwhKey] ?? factorMap['KWH'] ?? 1.0;
            final kvahFactor = factorMap[kvahKey] ?? factorMap['KVAH'] ?? 1.0;

            final kwhDiff = values[kwhKey]! - prevKwh.toDouble();
            final kvahDiff = values[kvahKey]! - prevKvah.toDouble();
            final kwhCons = kwhDiff * kwhFactor;
            final kvahCons = kvahDiff * kvahFactor;

            if (kvahCons > 0) {
              final calculatedPf = kwhCons / kvahCons;
              if (calculatedPf > 1.0) {
                if (!mounted) return;
                await showDialog(
                  context: context,
                  builder: (context) => AlertDialog(
                    title: const Row(
                      children: [
                        Icon(Icons.warning_amber_rounded, color: Colors.red),
                        SizedBox(width: 8),
                        Text('Power Factor Error'),
                      ],
                    ),
                    content: Text(
                      'Auto-calculated Power Factor (PF = ${calculatedPf.toStringAsFixed(3)}) from consumption '
                      '(${kwhCons.toStringAsFixed(2)} KWH / ${kvahCons.toStringAsFixed(2)} KVAH) is greater than 1.0!\n\n'
                      'Power Factor must be less than or equal to 1.0. Please check your readings.',
                    ),
                    actions: [
                      TextButton(
                        onPressed: () => Navigator.pop(context),
                        child: const Text('Check Readings'),
                      ),
                    ],
                  ),
                );
                return;
              }
              values['PF'] = double.parse(calculatedPf.toStringAsFixed(3));
            }
          }
        } catch (_) {}
      }
    }

    var selectedDateTime = DateTime(
      _selectedDate.year,
      _selectedDate.month,
      _selectedDate.day,
      _selectedTime.hour,
      _selectedTime.minute,
    );

    // Midnight rollover sanity check before submission
    if (_readingType == 'heat' && _lastHeatDateTime != null) {
      final lastH = _lastHeatDateTime!.hour;
      final curH = selectedDateTime.hour;

      if (lastH >= 20 && curH < 6 && _selectedDate.year == _lastHeatDateTime!.year &&
          _selectedDate.month == _lastHeatDateTime!.month &&
          _selectedDate.day == _lastHeatDateTime!.day) {
        // Auto-advance date
        _selectedDate = _selectedDate.add(const Duration(days: 1));
        selectedDateTime = DateTime(
          _selectedDate.year,
          _selectedDate.month,
          _selectedDate.day,
          _selectedTime.hour,
          _selectedTime.minute,
        );
      }

      final nowCheck = DateTime.now();
      final twelveHoursAgo = nowCheck.subtract(const Duration(hours: 12));
      final isBeforePrevHeat = selectedDateTime.isBefore(_lastHeatDateTime!);
      final isOlderThan12Hrs = selectedDateTime.isBefore(twelveHoursAgo);

      if (isBeforePrevHeat || isOlderThan12Hrs) {
        // Check if adding +12 hours (e.g. 08:00 -> 20:00) resolves an accidental morning selection
        if (_selectedTime.hour < 12) {
          final shiftedDt = selectedDateTime.add(const Duration(hours: 12));
          final shiftedValid = !shiftedDt.isBefore(_lastHeatDateTime!) &&
              !shiftedDt.isBefore(twelveHoursAgo) &&
              !shiftedDt.isAfter(nowCheck.add(const Duration(minutes: 30)));
          if (shiftedValid) {
            if (!mounted) return;
            final newHour = _selectedTime.hour + 12;
            final newHStr = '${newHour.toString().padLeft(2, '0')}:${_selectedTime.minute.toString().padLeft(2, '0')}';
            final oldHStr = '${_selectedTime.hour.toString().padLeft(2, '0')}:${_selectedTime.minute.toString().padLeft(2, '0')}';
            final pmHour = newHour > 12 ? newHour - 12 : 12;
            final pmLabel = '$pmHour:${_selectedTime.minute.toString().padLeft(2, '0')} PM';

            final switchToEvening = await showDialog<bool>(
              context: context,
              builder: (ctx) => AlertDialog(
                icon: const Icon(Icons.access_time_filled_rounded, size: 38, color: Colors.orange),
                title: Text('Did you mean $newHStr ($pmLabel)?'),
                content: Text(
                  'You selected $oldHStr (Morning), which is '
                  '${isBeforePrevHeat ? 'earlier than Previous Heat #${_lastHeatReading?.heatNumber} (${DateFormat('dd MMM, HH:mm').format(_lastHeatDateTime!)})' : 'more than 12 hours ago'}.\n\n'
                  'Switch time to $newHStr ($pmLabel)?',
                ),
                actions: [
                  TextButton(
                    onPressed: () => Navigator.pop(ctx, false),
                    child: const Text('Change Time'),
                  ),
                  ElevatedButton(
                    style: ElevatedButton.styleFrom(backgroundColor: AppColors.primary, foregroundColor: Colors.white),
                    onPressed: () => Navigator.pop(ctx, true),
                    child: Text('Use $newHStr ($pmLabel)'),
                  ),
                ],
              ),
            );
            if (switchToEvening == true && mounted) {
              setState(() => _selectedTime = TimeOfDay(hour: newHour, minute: _selectedTime.minute));
              SnackbarHelper.showInfo(context, 'Time updated to $newHStr ($pmLabel). Tap Submit again to confirm.');
            }
            return;
          }
        }

        // Hard block: Heat reading cannot be before previous heat or > 12 hours old
        if (!mounted) return;
        await showDialog<void>(
          context: context,
          builder: (ctx) => AlertDialog(
            icon: const Icon(Icons.block_rounded, size: 38, color: Colors.red),
            title: const Text('Invalid Heat Reading Time'),
            content: Text(
              isBeforePrevHeat
                  ? 'Selected time (${DateFormat('dd MMM yyyy, HH:mm').format(selectedDateTime)}) '
                      'cannot be earlier than Previous Heat #${_lastHeatReading?.heatNumber} '
                      '(${DateFormat('dd MMM yyyy, HH:mm').format(_lastHeatDateTime!)}).\n\n'
                      'Please select the correct 24-hour time (e.g. 20:00 for 8 PM).'
                  : 'Selected time (${DateFormat('dd MMM yyyy, HH:mm').format(selectedDateTime)}) '
                      'is more than 12 hours earlier than the current time (${DateFormat('HH:mm').format(nowCheck)}).\n\n'
                      'Operators cannot enter Heat readings more than 12 hours in the past. Please check the 24-hour time (e.g. 20:00 for 8 PM).',
            ),
            actions: [
              ElevatedButton(
                onPressed: () => Navigator.pop(ctx),
                child: const Text('Fix Time'),
              ),
            ],
          ),
        );
        return;
      }
    } else if (_readingType == 'heat') {
      // Even if no previous heat exists, still prevent >12 hours old heat time
      final nowCheck = DateTime.now();
      if (selectedDateTime.isBefore(nowCheck.subtract(const Duration(hours: 12)))) {
        if (!mounted) return;
        await showDialog<void>(
          context: context,
          builder: (ctx) => AlertDialog(
            icon: const Icon(Icons.block_rounded, size: 38, color: Colors.red),
            title: const Text('Invalid Heat Reading Time'),
            content: Text(
              'Selected time (${DateFormat('dd MMM yyyy, HH:mm').format(selectedDateTime)}) '
              'is more than 12 hours in the past (${DateFormat('HH:mm').format(nowCheck)} now).\n\n'
              'Please select a valid 24-hour time (e.g. 20:00 for 8 PM).',
            ),
            actions: [
              ElevatedButton(
                onPressed: () => Navigator.pop(ctx),
                child: const Text('Fix Time'),
              ),
            ],
          ),
        );
        return;
      }
    }

    // Future-time safeguard: prevents accidental wrong 24-hour selection (e.g. 23:05 instead of 11:05)
    final nowLocal = DateTime.now();
    if (selectedDateTime.isAfter(nowLocal.add(const Duration(minutes: 30)))) {
      if (!mounted) return;
      final confirmFuture = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          icon: const Icon(Icons.schedule_rounded, size: 36, color: Colors.red),
          title: const Text('Future Time Warning'),
          content: Text(
            'Selected Reading Time (${DateFormat('dd MMM yyyy, HH:mm').format(selectedDateTime)}) '
            'is ahead of the current clock (${DateFormat('dd MMM yyyy, HH:mm').format(nowLocal)}).\n\n'
            'Please verify the 24-hour time (e.g. 11:05 for morning vs 23:05 for night) and date.',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('Check Time'),
            ),
            ElevatedButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('Submit Anyway'),
            ),
          ],
        ),
      );
      if (confirmFuture != true) return;
    }

    // Decimal Point & High Consumption Anomaly Check
    if (kwhKey.isNotEmpty) {
      final currentKwh = values[kwhKey]!;
      final prevKwh = (_readingType == 'heat' && _lastHeatValues.containsKey(kwhKey))
          ? _lastHeatValues[kwhKey]
          : null;

      if (prevKwh != null && prevKwh > 0) {
        final kwhDiff = currentKwh - prevKwh;
        final currentIntDigits = currentKwh.truncate().toString().length;
        final prevIntDigits = prevKwh.truncate().toString().length;
        final hasExtraDigits = currentIntDigits > prevIntDigits;
        final isMassiveDiff = kwhDiff > 5000;

        if (kwhDiff > 0 && (hasExtraDigits || isMassiveDiff)) {
          if (!mounted) return;
          final confirmDecimal = await showDialog<bool>(
            context: context,
            builder: (ctx) => AlertDialog(
              icon: const Icon(Icons.warning_amber_rounded, size: 40, color: Colors.red),
              title: const Text('⚠️ High Reading Warning!'),
              content: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text('Current reading: ${NumberFormat('#,##0.##').format(currentKwh)}'),
                  Text('Previous reading: ${NumberFormat('#,##0.##').format(prevKwh)}'),
                  const SizedBox(height: 8),
                  Text(
                    'Difference: ${NumberFormat('#,##0.##').format(kwhDiff)} Units',
                    style: const TextStyle(fontWeight: FontWeight.bold, color: Colors.red, fontSize: 16),
                  ),
                  const SizedBox(height: 12),
                  const Text(
                    'Did you forget a decimal point?\n'
                    '(e.g. did you enter a whole number instead of decimal?)',
                    style: TextStyle(fontWeight: FontWeight.w600),
                  ),
                  const SizedBox(height: 8),
                  const Text('Please verify the meter display before submitting.'),
                ],
              ),
              actions: [
                TextButton(
                  onPressed: () => Navigator.pop(ctx, false),
                  child: const Text('Check Reading'),
                ),
                ElevatedButton(
                  style: ElevatedButton.styleFrom(backgroundColor: Colors.red.shade700, foregroundColor: Colors.white),
                  onPressed: () => Navigator.pop(ctx, true),
                  child: const Text('Confirm Reading is Correct'),
                ),
              ],
            ),
          );
          if (confirmDecimal != true) return;
        }
      }
    }
    final readingDateMs = selectedDateTime.toUtc().millisecondsSinceEpoch;

    // Zero-difference / Maintenance check before submission
    bool isMaintenanceConfirmed = false;
    final repoForDup = ref.read(supabaseReadingsRepoProvider);
    final prevForDup = (_readingType == 'heat' && _lastHeatReading != null)
        ? _lastHeatReading
        : await repoForDup.getPreviousReading(
            deviceId: device.id,
            readingType: _readingType,
            readingDateMs: readingDateMs,
            heatNumber: (_readingType == 'heat' || _readingType == 'tod') ? finalHeat : '',
          );

    if (prevForDup != null) {
      try {
        final prevMap = (jsonDecode(prevForDup.readingValues) as Map<String, dynamic>)
            .map((k, v) => MapEntry(k.toUpperCase(), (v as num).toDouble()));
        const cumulativeUnits = ['KWH', 'KWHLT', 'KVAH', 'KVARH', 'LTRS'];
        final presentCumulative =
            values.keys.where((k) => cumulativeUnits.contains(k.toUpperCase())).toList();

        if (presentCumulative.isNotEmpty) {
          bool allIdentical = true;
          for (final u in presentCumulative) {
            final curVal = values[u]!;
            final prevVal = prevMap[u.toUpperCase()];
            if (prevVal == null || (curVal - prevVal).abs() > 0.0001) {
              allIdentical = false;
              break;
            }
          }
          if (allIdentical) {
            if (!mounted) return;
            final prevDateStr = DateFormat('dd MMM yyyy, HH:mm').format(
              DateTime.fromMillisecondsSinceEpoch(prevForDup.readingDate, isUtc: true).toLocal(),
            );
            final confirmedMaint = await showDialog<bool>(
              context: context,
              builder: (ctx) => AlertDialog(
                icon: const Icon(Icons.build_circle_outlined, size: 40, color: Colors.orange),
                title: const Text('Confirm Unit Maintenance?'),
                content: Text(
                  'All meter values are identical to the previous reading ($prevDateStr) — 0 consumption.\n\n'
                  'Accidental duplicate readings are blocked. Only proceed if ${device.name} is under Maintenance / Shutdown.',
                ),
                actions: [
                  TextButton(
                    onPressed: () => Navigator.pop(ctx, false),
                    child: const Text('Fix Reading'),
                  ),
                  ElevatedButton(
                    style: ElevatedButton.styleFrom(backgroundColor: Colors.orange.shade800, foregroundColor: Colors.white),
                    onPressed: () => Navigator.pop(ctx, true),
                    child: const Text('Confirm Maintenance (0 Cons.)'),
                  ),
                ],
              ),
            );
            if (confirmedMaint != true) return;
            isMaintenanceConfirmed = true;
          }
        }
      } catch (_) {}
    }

    final notifier = ref.read(readingFormNotifierProvider.notifier);
    await notifier.submitReading(
      deviceId: device.id,
      readingType: _readingType,
      heatNumber: (_readingType == 'heat' || _readingType == 'tod') ? finalHeat : '',
      values: values,
      readingDate: readingDateMs,
      isMaintenance: isMaintenanceConfirmed,
    );

    if (!mounted) return;

    final state = ref.read(readingFormNotifierProvider);
    if (state.success) {
      SnackbarHelper.showSuccess(context, 'Reading added successfully');
      ref.invalidate(previousReadingProvider);
      ref.invalidate(latestReadingForStreamProvider);
      ref.read(readingAlarmServiceProvider).onReadingSubmitted(
        deviceId: device.id,
        readingType: _readingType,
        heatOrSlot: (_readingType == 'heat' || _readingType == 'tod') ? finalHeat : '',
      );
      if (WhatsAppShareHelper.isSmsHeatReading(
        deviceName: device.name,
        requiresHeatDay: device.requiresHeatDay,
        readingType: _readingType,
      )) {
        List<SupabaseMeterReplacement> replacements = const [];
        try {
          final allReps = await ref.read(allMeterReplacementsProvider.future);
          replacements = allReps.where((rep) => rep.deviceId == device.id).toList();
        } catch (_) {}
        if (mounted) {
          final waMsg = WhatsAppShareHelper.buildSmsHeatMessage(
            device: device,
            heatNumber: finalHeat,
            readingDateTime: selectedDateTime,
            currentValues: values,
            prevReading: prevForDup,
            replacements: replacements,
          );
          await WhatsAppShareHelper.openWhatsAppWithFallback(
            context,
            message: waMsg,
            deviceTitle: WhatsAppShareHelper.formatSmsDeviceTitle(device.name),
          );
        }
      }
      if (mounted) context.pop();
    } else if (state.error != null) {
      SnackbarHelper.showError(context, state.error!);
    }
    } finally {
      if (mounted) setState(() => _isSubmitting = false);
    }
  }

  Future<void> _onSubmitBatch(
    List<SupabaseDevice> devices,
    String category,
    Map<String, SupabaseReading> prevMap,
  ) async {
    final user = ref.read(authNotifierProvider.notifier).currentUser;
    if (user == null) return;

    final List<({SupabaseDevice device, double value, String unitKey, bool isZeroDiff})> entries = [];
    for (final d in devices) {
      final controller = _batchControllers[d.id];
      if (controller == null) continue;
      final text = controller.text.trim();
      if (text.isEmpty) continue;

      final parsed = double.tryParse(text);
      if (parsed == null) {
        SnackbarHelper.showError(context, 'Please enter a valid number for ${d.name}.');
        return;
      }
      if (parsed < 0) {
        SnackbarHelper.showError(context, 'Readings cannot be negative (${d.name}).');
        return;
      }
      final unitKey = d.singleMetric.isNotEmpty ? d.singleMetric : (d.dayMatrix.split(',').firstOrNull?.trim() ?? 'KWH');

      double? prevVal;
      final prevReading = prevMap[d.id];
      if (prevReading != null) {
        try {
          final decoded = jsonDecode(prevReading.readingValues) as Map<String, dynamic>;
          prevVal = ((decoded[unitKey] ?? decoded.values.firstOrNull) as num?)?.toDouble();
        } catch (_) {}
      }
      final isZeroDiff = prevVal != null && (parsed - prevVal).abs() <= 0.0001;
      entries.add((device: d, value: parsed, unitKey: unitKey, isZeroDiff: isZeroDiff));
    }

    if (entries.isEmpty) {
      SnackbarHelper.showError(context, 'Please enter at least one reading.');
      return;
    }

    // Require explicit Maintenance confirmation for any unchanged (0-diff) device not already marked
    final unconfirmedMaint = entries
        .where((e) => e.isZeroDiff && !_maintenanceDeviceIds.contains(e.device.id))
        .toList();

    final Set<String> confirmedMaintIds = {
      for (final e in entries)
        if (_maintenanceDeviceIds.contains(e.device.id) && e.isZeroDiff) e.device.id,
    };

    if (unconfirmedMaint.isNotEmpty) {
      final confirmed = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          icon: const Icon(Icons.build_circle_outlined, size: 40, color: Colors.orange),
          title: const Text('Confirm Unit Maintenance?'),
          content: SingleChildScrollView(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                const Text(
                  'The following equipment show the EXACT same reading as previous (0 consumption). '
                  'Accidental duplicates are blocked.\n\nConfirm they are under Maintenance / Shutdown?',
                ),
                const SizedBox(height: 10),
                ...unconfirmedMaint.map(
                  (e) => Padding(
                    padding: const EdgeInsets.only(top: 4),
                    child: Text(
                      '• ${e.device.name}: ${NumberFormat('#,##0.##').format(e.value)} ${e.unitKey}',
                      style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 13),
                    ),
                  ),
                ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('Cancel & Edit'),
            ),
            ElevatedButton(
              style: ElevatedButton.styleFrom(backgroundColor: Colors.orange.shade800, foregroundColor: Colors.white),
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('Confirm Maintenance'),
            ),
          ],
        ),
      );
      if (confirmed != true) return;
      for (final e in unconfirmedMaint) {
        confirmedMaintIds.add(e.device.id);
      }
    }

    setState(() {
      _isSubmittingBatch = true;
    });

    final useCase = ref.read(addReadingUseCaseProvider);
    final nowMs = AppDateUtils.nowUtcMs();
    int successCount = 0;
    List<String> errors = [];

    for (final entry in entries) {
      final isMaint = confirmedMaintIds.contains(entry.device.id);
      final (_, failure) = await useCase.call(
        operatorId: user.id,
        deviceId: entry.device.id,
        readingType: 'day',
        heatNumber: '',
        values: {entry.unitKey: entry.value},
        readingDate: nowMs,
        isMaintenance: isMaint,
      );
      if (failure != null) {
        errors.add('${entry.device.name}: ${failure.message}');
      } else {
        successCount++;
        _maintenanceDeviceIds.remove(entry.device.id);
        ref.read(readingAlarmServiceProvider).onReadingSubmitted(
          deviceId: entry.device.id,
          readingType: 'day',
        );
      }
    }

    setState(() {
      _isSubmittingBatch = false;
    });

    if (!mounted) return;

    if (errors.isNotEmpty) {
      showDialog(
        context: context,
        builder: (context) => AlertDialog(
          title: const Text('Batch Submission Results'),
          content: SingleChildScrollView(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text('Successfully added $successCount readings.', style: const TextStyle(fontWeight: FontWeight.bold)),
                const SizedBox(height: 12),
                const Text('Errors:', style: TextStyle(color: Colors.red, fontWeight: FontWeight.bold)),
                ...errors.map((e) => Padding(
                  padding: const EdgeInsets.only(top: 4),
                  child: Text('• $e', style: const TextStyle(fontSize: 12, color: Colors.red)),
                )),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () {
                Navigator.pop(context);
                if (successCount > 0) {
                  ref.invalidate(operatorDashboardStatsProvider);
                  ref.invalidate(adminDashboardStatsProvider);
                  ref.invalidate(previousReadingsMapProvider(category));
                  context.pop();
                }
              },
              child: const Text('Close'),
            ),
          ],
        ),
      );
    } else {
      SnackbarHelper.showSuccess(context, 'Successfully added all $successCount readings.');
      ref.invalidate(operatorDashboardStatsProvider);
      ref.invalidate(adminDashboardStatsProvider);
      ref.invalidate(previousReadingsMapProvider(category));
      context.pop();
    }
  }

  Widget _buildEnergyTab(List<SupabaseDevice> allDevices, ThemeData theme, ReadingFormState formState) {
    final devices = allDevices.where((d) => d.isEnergy || d.requiresHeatDay).toList();
    if (devices.isEmpty) {
      return const Center(
        child: Padding(
          padding: EdgeInsets.all(32),
          child: Text('No Energy devices assigned to you.', textAlign: TextAlign.center),
        ),
      );
    }

    _selectedDeviceId ??= devices.first.id;
    final selectedDevice = devices.firstWhere(
      (d) => d.id == _selectedDeviceId,
      orElse: () => devices.first,
    );

    // Setup controllers
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) {
        if (_currentDevice?.id != selectedDevice.id) {
          setState(() {
            _setupControllersForDevice(selectedDevice);
          });
        }
        _onUnitValuesChanged();
      }
    });
    if (_currentDevice == null) {
      _setupControllersForDevice(selectedDevice);
    }

    final heatUnits = selectedDevice.matrix.isEmpty
        ? <String>[]
        : selectedDevice.matrix.split(',').map((e) => e.trim()).where((e) => e.isNotEmpty).toList();
    final dayUnits = selectedDevice.dayMatrix.isEmpty
        ? <String>[]
        : selectedDevice.dayMatrix.split(',').map((e) => e.trim()).where((e) => e.isNotEmpty).toList();

    final currentUnits = _readingType == 'heat' && selectedDevice.requiresHeatDay ? heatUnits : dayUnits;
    final heatFactors = parseFactorMap(selectedDevice.heatUnitFactors);
    final dayFactors = parseFactorMap(selectedDevice.dayUnitFactors);
    final currentFactors = _readingType == 'heat' && selectedDevice.requiresHeatDay ? heatFactors : dayFactors;

    final selectedDateTime = DateTime(
      _selectedDate.year,
      _selectedDate.month,
      _selectedDate.day,
      _selectedTime.hour,
      _selectedTime.minute,
    );
    final readingDateMs = selectedDateTime.toUtc().millisecondsSinceEpoch;

    final prevReadingAsync = ref.watch(previousReadingProvider((
      deviceId: selectedDevice.id,
      readingType: _readingType,
      readingDateMs: readingDateMs,
      heatNumber: _heatNumberController.text,
      excludeReadingId: null,
    )));
    final latestStreamAsync = ref.watch(latestReadingForStreamProvider((
      deviceId: selectedDevice.id,
      readingType: _readingType,
    )));
    final latestEditableReading = _readingType == 'heat'
        ? (_lastHeatReading ?? latestStreamAsync.value)
        : (latestStreamAsync.value ?? prevReadingAsync.value);

    Map<String, double> prevValues = {};
    if (prevReadingAsync.value != null) {
      try {
        final decoded = jsonDecode(prevReadingAsync.value!.readingValues) as Map<String, dynamic>;
        prevValues = decoded.map((k, v) => MapEntry(k, (v as num).toDouble()));
      } catch (_) {}
    }

    return FormContainer(
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(24),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            DropdownButtonFormField<String>(
              value: _selectedDeviceId,
              isExpanded: true,
              decoration: const InputDecoration(
                labelText: 'Device',
                prefixIcon: Icon(Icons.settings_input_component_outlined),
              ),
              items: devices.map((d) => DropdownMenuItem(
                value: d.id,
                child: Text(d.name, overflow: TextOverflow.ellipsis),
              )).toList(),
              onChanged: (val) {
                if (val == null) return;
                setState(() {
                  _selectedDeviceId = val;
                  final newDevice = devices.firstWhere((d) => d.id == val);
                  _setupControllersForDevice(newDevice);
                });
              },
            ),
            const SizedBox(height: 16),

            // Date & Time selection
            Row(
              children: [
                Expanded(
                  child: ListTile(
                    contentPadding: EdgeInsets.zero,
                    leading: const Icon(Icons.calendar_today_rounded),
                    title: const Text('Date'),
                    subtitle: Text(DateFormat('dd MMM yyyy').format(_selectedDate)),
                    onTap: () async {
                      final picked = await showDatePicker(
                        context: context,
                        initialDate: _selectedDate,
                        firstDate: DateTime(2020),
                        lastDate: DateTime(2101),
                      );
                      if (picked != null) {
                        setState(() => _selectedDate = picked);
                      }
                    },
                  ),
                ),
                Expanded(
                  child: ListTile(
                    contentPadding: EdgeInsets.zero,
                    leading: const Icon(Icons.access_time_rounded),
                    title: const Text('Time'),
                    subtitle: Text(_formatTimeDisplay(_selectedTime)),
                    onTap: () async {
                      final picked = _readingType == 'heat'
                          ? await _showHeat24HrTimePicker(context)
                          : await showTimePicker(
                              context: context,
                              initialTime: _selectedTime,
                              builder: (context, child) {
                                return MediaQuery(
                                  data: MediaQuery.of(context).copyWith(alwaysUse24HourFormat: true),
                                  child: child!,
                                );
                              },
                            );
                      if (picked != null) {
                        var finalPicked = picked;
                        if (_readingType == 'heat' && _lastHeatDateTime != null) {
                          final lastH = _lastHeatDateTime!.hour;
                          final pickedH = finalPicked.hour;
                          final pickedM = finalPicked.minute;
                          final mStr = pickedM.toString().padLeft(2, '0');

                          // Case 1: Selected 12:xx (Noon) when previous heat was in Night Shift
                          if (lastH >= 18 && pickedH == 12) {
                            final switchMidnight = await showDialog<bool>(
                              context: context,
                              builder: (ctx) => AlertDialog(
                                icon: const Icon(Icons.access_time_rounded, size: 36, color: Colors.orange),
                                title: const Text('Did you mean 00:xx Midnight?'),
                                content: Text(
                                  'Previous Heat (#${_lastHeatReading?.heatNumber}) was at ${DateFormat('HH:mm').format(_lastHeatDateTime!)} (Night Shift).\n\n'
                                  'You selected 12:$mStr (Noon / Daytime).\n\n'
                                  'Did this heat finish around Midnight (00:$mStr)?',
                                ),
                                actions: [
                                  TextButton(
                                    onPressed: () => Navigator.pop(ctx, false),
                                    child: Text('Keep 12:$mStr Noon'),
                                  ),
                                  ElevatedButton(
                                    style: ElevatedButton.styleFrom(backgroundColor: AppColors.primary, foregroundColor: Colors.white),
                                    onPressed: () => Navigator.pop(ctx, true),
                                    child: Text('Switch to 00:$mStr Midnight'),
                                  ),
                                ],
                              ),
                            );
                            if (switchMidnight == true) {
                              finalPicked = TimeOfDay(hour: 0, minute: pickedM);
                            }
                          }

                          // Case 2: Midnight Rollover (previous heat >= 20:00, picked < 06:00 on same date)
                          if (lastH >= 20 && finalPicked.hour < 6) {
                            if (_selectedDate.year == _lastHeatDateTime!.year &&
                                _selectedDate.month == _lastHeatDateTime!.month &&
                                _selectedDate.day == _lastHeatDateTime!.day) {
                              _selectedDate = _lastHeatDateTime!.add(const Duration(days: 1));
                              SnackbarHelper.showInfo(
                                context,
                                '🕒 Midnight rollover: Date auto-set to ${DateFormat('dd MMM').format(_selectedDate)} (after Heat #${_lastHeatReading?.heatNumber})',
                              );
                            }
                          }
                        }
                        setState(() => _selectedTime = finalPicked);
                      }
                    },
                  ),
                ),
              ],
            ),
            const Divider(),
            const SizedBox(height: 16),

            if (currentUnits.isNotEmpty) ...[
              Text('${_readingType == 'heat' && selectedDevice.requiresHeatDay ? 'Heat' : (_readingType == 'tod' ? 'TOD' : 'Day')} Units', style: theme.textTheme.titleSmall),
              const SizedBox(height: 8),
              Wrap(
                spacing: 6,
                children: currentUnits.map((u) => Chip(
                  label: Text(u, style: const TextStyle(fontSize: 12)),
                  visualDensity: VisualDensity.compact,
                  materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                )).toList(),
              ),
              const SizedBox(height: 20),
            ] else ...[
              Container(
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: theme.colorScheme.errorContainer.withOpacity(0.3),
                  borderRadius: BorderRadius.circular(8),
                ),
                child: Text(
                  'No matrix units assigned to this device. Contact admin.',
                  style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.error),
                ),
              ),
              const SizedBox(height: 20),
            ],

            if (selectedDevice.name.toLowerCase().contains('132')) ...[
              Text('Reading Type (132 KV)', style: theme.textTheme.titleSmall),
              const SizedBox(height: 8),
              Row(
                children: [
                  Expanded(
                    child: RadioListTile<String>(
                      title: const Text('Daily (8 AM)'),
                      value: 'day',
                      groupValue: _readingType,
                      contentPadding: EdgeInsets.zero,
                      onChanged: (val) {
                        setState(() {
                          _readingType = val!;
                          _heatNumberController.clear();
                          _selectedTime = const TimeOfDay(hour: 8, minute: 0);
                        });
                      },
                    ),
                  ),
                  Expanded(
                    child: RadioListTile<String>(
                      title: const Text('TOD (Time of Day)'),
                      value: 'tod',
                      groupValue: _readingType,
                      contentPadding: EdgeInsets.zero,
                      onChanged: (val) {
                        setState(() {
                          _readingType = val!;
                          if (_heatNumberController.text.isEmpty) {
                            _heatNumberController.text = '6 AM – 10 AM';
                            _selectedTime = const TimeOfDay(hour: 10, minute: 0);
                          }
                        });
                      },
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              if (_readingType == 'tod') ...[
                Text('Select TOD Time Slot', style: theme.textTheme.bodyMedium?.copyWith(fontWeight: FontWeight.w600)),
                const SizedBox(height: 8),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    (
                      chipLabel: '10:00 AM (6 AM – 10 AM)',
                      tag: '6 AM – 10 AM',
                      hour: 10,
                      minute: 0,
                      color: const Color(0xFFD97706),
                    ),
                    (
                      chipLabel: '6:00 PM (10 AM – 6 PM)',
                      tag: '10 AM – 6 PM',
                      hour: 18,
                      minute: 0,
                      color: const Color(0xFF0284C7),
                    ),
                    (
                      chipLabel: '10:00 PM (6 PM – 10 PM)',
                      tag: '6 PM – 10 PM',
                      hour: 22,
                      minute: 0,
                      color: const Color(0xFF9333EA),
                    ),
                    (
                      chipLabel: '6:00 AM (10 PM – 6 AM)',
                      tag: '10 PM – 6 AM',
                      hour: 6,
                      minute: 0,
                      color: const Color(0xFF475569),
                    ),
                  ].map((slot) {
                    final label = slot.chipLabel;
                    final tag = slot.tag;
                    final hour = slot.hour;
                    final minute = slot.minute;
                    final isSelected = _heatNumberController.text.trim() == tag ||
                        _heatNumberController.text.trim() == label ||
                        _heatNumberController.text.trim().toLowerCase() == tag.toLowerCase();
                    return ChoiceChip(
                      label: Text(label),
                      selected: isSelected,
                      selectedColor: slot.color,
                      labelStyle: TextStyle(
                        color: isSelected ? Colors.white : theme.colorScheme.onSurface,
                        fontWeight: FontWeight.bold,
                      ),
                      onSelected: (selected) {
                        if (selected) {
                          setState(() {
                            _heatNumberController.text = tag;
                            _selectedTime = TimeOfDay(hour: hour, minute: minute);
                          });
                        }
                      },
                    );
                  }).toList(),
                ),
                const SizedBox(height: 12),
                TextField(
                  controller: _heatNumberController,
                  decoration: const InputDecoration(
                    labelText: 'TOD Slot / Label',
                    hintText: 'e.g. 6 AM – 10 AM, 10 AM – 6 PM, 6 PM – 10 PM, 10 PM – 6 AM',
                    prefixIcon: Icon(Icons.schedule_rounded),
                  ),
                ),
                const SizedBox(height: 16),
              ],
            ] else if (selectedDevice.requiresHeatDay) ...[
              Text('Reading Type', style: theme.textTheme.titleSmall),
              const SizedBox(height: 8),
              Row(
                children: [
                  Expanded(
                    child: RadioListTile<String>(
                      title: const Text('Heat'),
                      value: 'heat',
                      groupValue: _readingType,
                      contentPadding: EdgeInsets.zero,
                      onChanged: (val) => setState(() => _readingType = val!),
                    ),
                  ),
                  Expanded(
                    child: RadioListTile<String>(
                      title: const Text('Day'),
                      value: 'day',
                      groupValue: _readingType,
                      contentPadding: EdgeInsets.zero,
                      onChanged: (val) => setState(() => _readingType = val!),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              if (_readingType == 'heat') ...[
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Expanded(
                      child: TextField(
                        controller: _heatNumberController,
                        decoration: InputDecoration(
                          labelText: 'Heat Number',
                          hintText: 'e.g. 7 or R/F',
                          prefixIcon: const Icon(Icons.tag_rounded),
                          suffixIcon: _heatNumberController.text.isNotEmpty
                              ? IconButton(
                                  icon: const Icon(Icons.clear_rounded, size: 18),
                                  onPressed: () => _heatNumberController.clear(),
                                )
                              : null,
                        ),
                        textCapitalization: TextCapitalization.characters,
                        keyboardType: TextInputType.text,
                        textInputAction: TextInputAction.next,
                      ),
                    ),
                    const SizedBox(width: 8),
                    Padding(
                      padding: const EdgeInsets.only(top: 4),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Builder(
                            builder: (context) {
                              final isRf = _heatNumberController.text.trim().toUpperCase() == 'R/F' ||
                                  _heatNumberController.text.trim().toUpperCase() == 'RF';
                              return FilterChip(
                                selected: isRf,
                                label: const Text('R/F (Re-Furnace)', style: TextStyle(fontWeight: FontWeight.bold)),
                                avatar: Icon(
                                  isRf ? Icons.check_circle_rounded : Icons.autorenew_rounded,
                                  size: 16,
                                  color: isRf ? Colors.white : theme.colorScheme.primary,
                                ),
                                selectedColor: theme.colorScheme.primary,
                                checkmarkColor: Colors.white,
                                labelStyle: TextStyle(
                                  color: isRf ? Colors.white : theme.colorScheme.onSurface,
                                  fontSize: 12,
                                ),
                                onSelected: (selected) {
                                  if (selected) {
                                    _heatNumberController.text = 'R/F';
                                  } else {
                                    _heatNumberController.clear();
                                  }
                                },
                              );
                            },
                          ),
                          const SizedBox(height: 4),
                          FilterChip(
                            selected: _isCrucibleSwitchover,
                            label: const Text('Crucible Switch', style: TextStyle(fontWeight: FontWeight.bold)),
                            avatar: Icon(
                              _isCrucibleSwitchover ? Icons.check_circle_rounded : Icons.swap_horiz_rounded,
                              size: 16,
                              color: _isCrucibleSwitchover ? Colors.white : Colors.orange.shade800,
                            ),
                            selectedColor: Colors.orange.shade700,
                            checkmarkColor: Colors.white,
                            labelStyle: TextStyle(
                              color: _isCrucibleSwitchover ? Colors.white : theme.colorScheme.onSurface,
                              fontSize: 12,
                            ),
                            onSelected: (selected) {
                              setState(() => _isCrucibleSwitchover = selected);
                            },
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
                if (_isCrucibleSwitchover) ...[
                  const SizedBox(height: 6),
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                    decoration: BoxDecoration(
                      color: Colors.orange.shade50,
                      borderRadius: BorderRadius.circular(6),
                      border: Border.all(color: Colors.orange.shade300),
                    ),
                    child: Row(
                      children: [
                        Icon(Icons.info_outline_rounded, size: 16, color: Colors.orange.shade800),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            'Crucible Switchover / Breakdown Active: You can enter any heat number (e.g. 1 to start standby crucible, or resume an interrupted cycle like 2, 5, etc.).',
                            style: TextStyle(
                              fontSize: 11,
                              color: Colors.orange.shade900,
                              fontWeight: FontWeight.w500,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
                HeatHintWidget(
                  deviceId: selectedDevice.id,
                  heatNumberController: _heatNumberController,
                  isCrucibleSwitchover: _isCrucibleSwitchover,
                  onEnableSwitchover: () => setState(() => _isCrucibleSwitchover = true),
                ),
                const SizedBox(height: 20),
              ],
            ],

            // --- Live Previous Heat Anchor Card for SMS Heats ---
            if (_readingType == 'heat' && _isLoadingLastHeat) ...[
              const Center(
                child: Padding(
                  padding: EdgeInsets.symmetric(vertical: 8),
                  child: SizedBox(
                    width: 20,
                    height: 20,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  ),
                ),
              ),
            ] else if (_readingType == 'heat' && _lastHeatReading != null) ...[
              Container(
                margin: const EdgeInsets.only(bottom: 16),
                padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
                decoration: BoxDecoration(
                  color: AppColors.primaryContainer.withOpacity(0.3),
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(color: AppColors.primary.withOpacity(0.35)),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        const Icon(Icons.bolt_rounded, size: 22, color: AppColors.primary),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            'Previous Heat (#${_lastHeatReading!.heatNumber}): ${DateFormat('dd MMM yyyy, HH:mm').format(_lastHeatDateTime!)}',
                            style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 13),
                          ),
                        ),
                        if (selectedDateTime.isAfter(_lastHeatDateTime!)) ...[
                          Container(
                            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                            decoration: BoxDecoration(
                              color: Colors.green.shade100,
                              borderRadius: BorderRadius.circular(6),
                            ),
                            child: Text(
                              '+${selectedDateTime.difference(_lastHeatDateTime!).inMinutes}m',
                              style: TextStyle(color: Colors.green.shade900, fontWeight: FontWeight.bold, fontSize: 11),
                            ),
                          ),
                        ],
                        TextButton.icon(
                          icon: const Icon(Icons.edit_outlined, size: 16),
                          label: const Text('Edit Last', style: TextStyle(fontSize: 12, fontWeight: FontWeight.bold)),
                          style: TextButton.styleFrom(
                            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                            visualDensity: VisualDensity.compact,
                            tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                          ),
                          onPressed: () async {
                            final updated = await Navigator.of(context).push<bool>(
                              MaterialPageRoute(
                                builder: (_) => OperatorReadingEditScreen(
                                  readingId: _lastHeatReading!.id,
                                  reading: _lastHeatReading,
                                ),
                              ),
                            );
                            if (updated == true) {
                              await _loadLastHeatForDevice(selectedDevice.id);
                              ref.invalidate(previousReadingProvider);
                              ref.invalidate(latestReadingForStreamProvider);
                              ref.invalidate(operatorReadingsForDeviceProvider(selectedDevice.id));
                            }
                          },
                        ),
                      ],
                    ),
                    const SizedBox(height: 6),
                    Text(
                      'Baseline Readings: KWH: ${NumberFormat('#,##0.##').format(_lastHeatValues['KWH'] ?? 0)}'
                      '${_lastHeatValues.containsKey('KWHLT') ? '  |  KWHLT: ${NumberFormat('#,##0.##').format(_lastHeatValues['KWHLT'] ?? 0)}' : ''}',
                      style: TextStyle(fontSize: 12, color: Colors.grey.shade800, fontWeight: FontWeight.w500),
                    ),
                  ],
                ),
              ),
            ] else if (latestEditableReading != null) ...[
              Container(
                margin: const EdgeInsets.only(bottom: 16),
                padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                decoration: BoxDecoration(
                  color: theme.colorScheme.surfaceContainerHighest.withOpacity(0.4),
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(color: theme.colorScheme.outlineVariant.withOpacity(0.5)),
                ),
                child: Row(
                  children: [
                    Icon(Icons.history_rounded, size: 20, color: theme.colorScheme.primary),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            'Last ${_readingType == 'tod' ? 'TOD' : (_readingType == 'heat' ? 'Heat' : 'Day')} Entry: '
                            '${DateFormat('dd MMM yyyy, HH:mm').format(DateTime.fromMillisecondsSinceEpoch(latestEditableReading.readingDate, isUtc: true).toLocal())}'
                            '${latestEditableReading.heatNumber.isNotEmpty ? ' (${_readingType == 'tod' ? latestEditableReading.heatNumber : 'Heat #${latestEditableReading.heatNumber}'})' : ''}',
                            style: const TextStyle(fontSize: 12, fontWeight: FontWeight.bold),
                          ),
                          Text(
                            'Need to correct previous entry? Edit before submitting.',
                            style: TextStyle(fontSize: 11, color: theme.colorScheme.onSurfaceVariant),
                          ),
                        ],
                      ),
                    ),
                    TextButton.icon(
                      icon: const Icon(Icons.edit_outlined, size: 16),
                      label: const Text('Edit Last', style: TextStyle(fontSize: 12, fontWeight: FontWeight.bold)),
                      style: TextButton.styleFrom(
                        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                        visualDensity: VisualDensity.compact,
                      ),
                      onPressed: () async {
                        final updated = await Navigator.of(context).push<bool>(
                          MaterialPageRoute(
                            builder: (_) => OperatorReadingEditScreen(
                              readingId: latestEditableReading.id,
                              reading: latestEditableReading,
                            ),
                          ),
                        );
                        if (updated == true) {
                          ref.invalidate(previousReadingProvider);
                          ref.invalidate(latestReadingForStreamProvider);
                          ref.invalidate(operatorReadingsForDeviceProvider(selectedDevice.id));
                        }
                      },
                    ),
                  ],
                ),
              ),
            ],

            ...currentUnits.map((unit) {
              final controller = _unitControllers[unit] ?? TextEditingController();
              final prevVal = (_readingType == 'heat' && _lastHeatValues.containsKey(unit))
                  ? _lastHeatValues[unit]
                  : prevValues[unit];
              final mf = currentFactors[unit] ?? 1.0;
              final isCumulative = _isCumulativeUnit(unit);
              final isPfField = unit.toUpperCase() == 'PF';
              final hasKwhAndKvah = _unitControllers.keys.any((k) => k.toUpperCase() == 'KWH') &&
                  _unitControllers.keys.any((k) => k.toUpperCase() == 'KVAH');

              return Padding(
                padding: const EdgeInsets.only(bottom: 16),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    TextField(
                      controller: controller,
                      readOnly: isPfField && hasKwhAndKvah,
                      decoration: InputDecoration(
                        labelText: unit,
                        prefixIcon: const Icon(Icons.electric_meter_outlined),
                        suffixText: unit,
                        filled: isPfField && hasKwhAndKvah,
                      ),
                      keyboardType: const TextInputType.numberWithOptions(decimal: true),
                      textInputAction: TextInputAction.next,
                    ),
                    if (prevVal != null)
                      Padding(
                        padding: const EdgeInsets.only(top: 4, left: 12),
                        child: ValueListenableBuilder<TextEditingValue>(
                          valueListenable: controller,
                          builder: (context, value, child) {
                            final currentVal = double.tryParse(value.text.trim());
                            if (currentVal == null || !isCumulative) {
                              return Text('Prev: ${NumberFormat('#,##0.##').format(prevVal)}',
                                  style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.onSurfaceVariant));
                            }
                            final diff = currentVal - prevVal;
                            final consump = diff * mf;

                            final isHighAlert = diff > 5000 || (currentVal.truncate().toString().length > prevVal.truncate().toString().length);
                            final Color diffColor = diff < 0
                                ? theme.colorScheme.error
                                : (isHighAlert ? Colors.amber.shade900 : theme.colorScheme.primary);
                            return Wrap(
                              crossAxisAlignment: WrapCrossAlignment.center,
                              children: [
                                Text('Prev: ${NumberFormat('#,##0.##').format(prevVal)}  |  ',
                                    style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.onSurfaceVariant)),
                                Text('Diff: ${NumberFormat('#,##0.##').format(diff)}',
                                    style: theme.textTheme.bodySmall?.copyWith(color: diffColor, fontWeight: FontWeight.bold)),
                                Text('  |  Consump: ${NumberFormat('#,##0.##').format(consump)}',
                                    style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.primary)),
                                if (isHighAlert && diff > 0)
                                  Padding(
                                    padding: const EdgeInsets.only(left: 6),
                                    child: Container(
                                      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1),
                                      decoration: BoxDecoration(
                                        color: Colors.amber.shade100,
                                        borderRadius: BorderRadius.circular(4),
                                      ),
                                      child: Text(
                                        'Check Decimal!',
                                        style: TextStyle(color: Colors.amber.shade900, fontSize: 10, fontWeight: FontWeight.bold),
                                      ),
                                    ),
                                  ),
                              ],
                            );
                          },
                        ),
                      ),
                  ],
                ),
              );
            }),

            _LivePowerFactorWidget(
              unitControllers: _unitControllers,
              prevValues: prevValues,
              currentFactors: currentFactors,
            ),
            const SizedBox(height: 8),

            AppButton(
              label: 'Submit Reading',
              isLoading: formState.isLoading || _isSubmitting,
              onPressed: currentUnits.isEmpty || _isSubmitting || formState.isLoading
                  ? null
                  : () => _onSubmit(selectedDevice),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildBatchEntryTab(List<SupabaseDevice> allDevices, String category, ThemeData theme) {
    final devices = allDevices.where((d) => d.deviceCategory == category).toList();
    if (devices.isEmpty) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(32),
          child: Text('No ${DeviceCategory.label(category)} devices assigned to you.', textAlign: TextAlign.center),
        ),
      );
    }

    final prevReadingsAsync = ref.watch(previousReadingsMapProvider(category));

    return prevReadingsAsync.when(
      loading: () => const Center(child: CircularProgressIndicator()),
      error: (e, _) => Center(child: Text('Error loading previous readings: $e')),
      data: (prevMap) {
        return Column(
          children: [
            Expanded(
              child: ListView.builder(
                padding: const EdgeInsets.all(16),
                itemCount: devices.length,
                itemBuilder: (context, index) {
                  final d = devices[index];
                  final controller = _getBatchController(d.id);
                  final unitKey = d.singleMetric.isNotEmpty ? d.singleMetric : (d.dayMatrix.split(',').firstOrNull?.trim() ?? 'KWH');
                  final factors = parseFactorMap(d.dayUnitFactors);
                  final mf = factors[unitKey] ?? d.multiplicationFactor;

                  double? prevVal;
                  final prevReading = prevMap[d.id];
                  if (prevReading != null) {
                    try {
                      final decoded = jsonDecode(prevReading.readingValues) as Map<String, dynamic>;
                      prevVal = ((decoded[unitKey] ?? decoded.values.firstOrNull) as num?)?.toDouble();
                    } catch (_) {}
                  }
                  final isMaint = _maintenanceDeviceIds.contains(d.id);

                  return Card(
                    margin: const EdgeInsets.only(bottom: 16),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(16),
                      side: BorderSide(
                        color: isMaint
                            ? Colors.orange.shade400
                            : theme.colorScheme.outlineVariant.withOpacity(0.5),
                        width: isMaint ? 1.5 : 1.0,
                      ),
                    ),
                    elevation: 0,
                    child: Padding(
                      padding: const EdgeInsets.all(16),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Row(
                            children: [
                              Icon(
                                category == DeviceCategory.water ? Icons.water_drop_rounded : Icons.air_rounded,
                                color: category == DeviceCategory.water ? Colors.blue : AppColors.secondary,
                              ),
                              const SizedBox(width: 8),
                              Expanded(
                                child: Text(
                                  d.name,
                                  style: theme.textTheme.titleMedium?.copyWith(fontWeight: FontWeight.bold),
                                ),
                              ),
                              if (mf != 1.0)
                                Padding(
                                  padding: const EdgeInsets.only(right: 6),
                                  child: Container(
                                    padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                                    decoration: BoxDecoration(
                                      color: theme.colorScheme.secondaryContainer,
                                      borderRadius: BorderRadius.circular(6),
                                    ),
                                    child: Text(
                                      'MF: ${NumberFormat('#,##0.##').format(mf)}',
                                      style: theme.textTheme.bodySmall?.copyWith(
                                        fontWeight: FontWeight.bold,
                                        color: theme.colorScheme.onSecondaryContainer,
                                      ),
                                    ),
                                  ),
                                ),
                              if (prevVal != null)
                                FilterChip(
                                  label: Text(
                                    'Maint.',
                                    style: TextStyle(
                                      fontSize: 11,
                                      fontWeight: FontWeight.bold,
                                      color: isMaint ? Colors.white : Colors.orange.shade900,
                                    ),
                                  ),
                                  avatar: Icon(
                                    Icons.build_circle_outlined,
                                    size: 14,
                                    color: isMaint ? Colors.white : Colors.orange.shade800,
                                  ),
                                  selected: isMaint,
                                  selectedColor: Colors.orange.shade700,
                                  backgroundColor: Colors.orange.shade50,
                                  side: BorderSide(color: Colors.orange.shade300),
                                  visualDensity: VisualDensity.compact,
                                  materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                                  onSelected: (selected) {
                                    setState(() {
                                      if (selected) {
                                        _maintenanceDeviceIds.add(d.id);
                                        final pv = prevVal!;
                                        controller.text = pv == pv.truncateToDouble()
                                            ? pv.toInt().toString()
                                            : pv.toString();
                                      } else {
                                        _maintenanceDeviceIds.remove(d.id);
                                        controller.clear();
                                      }
                                    });
                                  },
                                ),
                            ],
                          ),
                          const SizedBox(height: 12),
                          TextField(
                            controller: controller,
                            decoration: InputDecoration(
                              labelText: 'Current Reading ($unitKey)',
                              prefixIcon: const Icon(Icons.speed_rounded),
                              suffixText: unitKey,
                              helperText: isMaint ? 'Marked as Unit Maintenance / Shutdown (0 consumption)' : null,
                              helperStyle: TextStyle(color: Colors.orange.shade800, fontWeight: FontWeight.w600),
                            ),
                            keyboardType: const TextInputType.numberWithOptions(decimal: true),
                            textInputAction: TextInputAction.next,
                            onChanged: (val) {
                              if (_maintenanceDeviceIds.contains(d.id)) {
                                final parsed = double.tryParse(val.trim());
                                if (parsed == null || (prevVal != null && (parsed - prevVal).abs() > 0.0001)) {
                                  setState(() => _maintenanceDeviceIds.remove(d.id));
                                }
                              }
                            },
                          ),
                          const SizedBox(height: 8),
                          Row(
                            children: [
                              Expanded(
                                child: Text(
                                  prevReading != null
                                      ? 'Last (${DateFormat('dd MMM, HH:mm').format(DateTime.fromMillisecondsSinceEpoch(prevReading.readingDate, isUtc: true).toLocal())}): '
                                        '${prevVal != null ? NumberFormat('#,##0.##').format(prevVal) : '—'}'
                                      : 'Previous: —',
                                  style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.onSurfaceVariant),
                                ),
                              ),
                              if (prevReading != null)
                                TextButton.icon(
                                  icon: const Icon(Icons.edit_outlined, size: 15),
                                  label: const Text('Edit Last', style: TextStyle(fontSize: 12, fontWeight: FontWeight.bold)),
                                  style: TextButton.styleFrom(
                                    padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                                    visualDensity: VisualDensity.compact,
                                    tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                                  ),
                                  onPressed: () async {
                                    final updated = await Navigator.of(context).push<bool>(
                                      MaterialPageRoute(
                                        builder: (_) => OperatorReadingEditScreen(
                                          readingId: prevReading.id,
                                          reading: prevReading,
                                        ),
                                      ),
                                    );
                                    if (updated == true) {
                                      ref.invalidate(previousReadingsMapProvider(category));
                                      ref.invalidate(operatorReadingsForDeviceProvider(d.id));
                                      if (_maintenanceDeviceIds.contains(d.id)) {
                                        controller.clear();
                                        setState(() => _maintenanceDeviceIds.remove(d.id));
                                      }
                                    }
                                  },
                                ),
                            ],
                          ),
                          ValueListenableBuilder<TextEditingValue>(
                            valueListenable: controller,
                            builder: (context, value, child) {
                              final currentVal = double.tryParse(value.text.trim());
                              if (currentVal == null || prevVal == null) {
                                return const SizedBox.shrink();
                              }
                              final diff = currentVal - prevVal;
                              final consump = diff * mf;
                              final displayUnit = category == DeviceCategory.water ? 'Litres' : 'KWH';

                              return Padding(
                                padding: const EdgeInsets.only(top: 4),
                                child: Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    Text(
                                      'Diff: ${diff.toStringAsFixed(2)}',
                                      style: TextStyle(
                                        fontSize: 12,
                                        fontWeight: FontWeight.bold,
                                        color: diff < 0 ? theme.colorScheme.error : theme.colorScheme.primary,
                                      ),
                                    ),
                                    const SizedBox(width: 8),
                                    Text(
                                      '| Cons: ${NumberFormat('#,##0.##').format(consump)} $displayUnit',
                                      style: TextStyle(
                                        fontSize: 12,
                                        fontWeight: FontWeight.bold,
                                        color: theme.colorScheme.primary,
                                      ),
                                    ),
                                  ],
                                ),
                              );
                            },
                          ),
                        ],
                      ),
                    ),
                  );
                },
              ),
            ),
            SafeArea(
              top: false,
              child: Padding(
                padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
                child: AppButton(
                  label: 'Submit All Readings',
                  isLoading: _isSubmittingBatch,
                  onPressed: () => _onSubmitBatch(devices, category, prevMap),
                ),
              ),
            ),
          ],
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final formState = ref.watch(readingFormNotifierProvider);
    final devicesAsync = ref.watch(assignedActiveDevicesProvider);

    return DefaultTabController(
      length: 3,
      child: Scaffold(
        appBar: AppBar(
          title: const Text('Add Reading'),
          bottom: const TabBar(
            tabs: [
              Tab(icon: Icon(Icons.bolt_rounded), text: 'Energy'),
              Tab(icon: Icon(Icons.air_rounded), text: 'Pollution'),
              Tab(icon: Icon(Icons.water_drop_rounded), text: 'Water'),
            ],
          ),
        ),
        body: devicesAsync.when(
          loading: () => const Center(child: CircularProgressIndicator()),
          error: (e, _) => Center(child: Text('Error loading devices: $e')),
          data: (devices) {
            return TabBarView(
              children: [
                _buildEnergyTab(devices, Theme.of(context), formState),
                _buildBatchEntryTab(devices, DeviceCategory.dedusting, Theme.of(context)),
                _buildBatchEntryTab(devices, DeviceCategory.water, Theme.of(context)),
              ],
            );
          },
        ),
      ),
    );
  }

  void _onUnitValuesChanged() {
    final kwhKey = _unitControllers.keys.firstWhere((k) => k.toUpperCase() == 'KWH', orElse: () => '');
    final kvahKey = _unitControllers.keys.firstWhere((k) => k.toUpperCase() == 'KVAH', orElse: () => '');
    final pfKey = _unitControllers.keys.firstWhere((k) => k.toUpperCase() == 'PF', orElse: () => '');

    if (kwhKey.isNotEmpty && kvahKey.isNotEmpty && pfKey.isNotEmpty) {
      final kwhCtrl = _unitControllers[kwhKey]!;
      final kvahCtrl = _unitControllers[kvahKey]!;
      final pfCtrl = _unitControllers[pfKey]!;

      final currentKwh = double.tryParse(kwhCtrl.text.trim());
      final currentKvah = double.tryParse(kvahCtrl.text.trim());

      final selectedDateTime = DateTime(
        _selectedDate.year,
        _selectedDate.month,
        _selectedDate.day,
        _selectedTime.hour,
        _selectedTime.minute,
      );
      final readingDateMs = selectedDateTime.toUtc().millisecondsSinceEpoch;

      final prevReading = ref.read(previousReadingProvider((
        deviceId: _selectedDeviceId ?? '',
        readingType: _readingType,
        readingDateMs: readingDateMs,
        heatNumber: _heatNumberController.text,
        excludeReadingId: null,
      ))).value;

      if (prevReading != null && currentKwh != null && currentKvah != null) {
        try {
          final prevMap = jsonDecode(prevReading.readingValues) as Map<String, dynamic>;
          final prevKwh = (prevMap[kwhKey] ?? prevMap['KWH'] ?? prevMap['kwh']) as num?;
          final prevKvah = (prevMap[kvahKey] ?? prevMap['KVAH'] ?? prevMap['kvah']) as num?;

          if (prevKwh != null && prevKvah != null) {
            final device = _currentDevice;
            if (device != null) {
              final heatFactors = parseFactorMap(device.heatUnitFactors);
              final dayFactors = parseFactorMap(device.dayUnitFactors);
              final currentFactors = _readingType == 'heat' && device.requiresHeatDay ? heatFactors : dayFactors;

              final kwhFactor = currentFactors[kwhKey] ?? 1.0;
              final kvahFactor = currentFactors[kvahKey] ?? 1.0;
              final kwhDiff = currentKwh - prevKwh.toDouble();
              final kvahDiff = currentKvah - prevKvah.toDouble();
              final kwhCons = kwhDiff * kwhFactor;
              final kvahCons = kvahDiff * kvahFactor;

              if (kvahCons > 0) {
                final calculatedPf = kwhCons / kvahCons;
                final formatted = calculatedPf.toStringAsFixed(3);
                if (pfCtrl.text != formatted) {
                  pfCtrl.value = TextEditingValue(
                    text: formatted,
                    selection: TextSelection.collapsed(offset: formatted.length),
                  );
                }
              }
            }
          }
        } catch (_) {}
      }
    }
  }

  static bool _isCumulativeUnit(String unit) {
    final u = unit.trim().toUpperCase();
    return u == 'KWH' || u == 'KWHLT' || u == 'KVAH' || u == 'KVARH';
  }
}

/// Standalone widget for live Power Factor (PF) appearance box & validation alert.
class _LivePowerFactorWidget extends StatelessWidget {
  const _LivePowerFactorWidget({
    required this.unitControllers,
    required this.prevValues,
    required this.currentFactors,
  });

  final Map<String, TextEditingController> unitControllers;
  final Map<String, double> prevValues;
  final Map<String, double> currentFactors;

  @override
  Widget build(BuildContext context) {
    final kwhKey = unitControllers.keys.firstWhere(
      (k) => k.toUpperCase() == 'KWH',
      orElse: () => '',
    );
    final kvahKey = unitControllers.keys.firstWhere(
      (k) => k.toUpperCase() == 'KVAH',
      orElse: () => '',
    );
    final pfKey = unitControllers.keys.firstWhere(
      (k) => k.toUpperCase() == 'PF',
      orElse: () => '',
    );

    final kwhCtrl = kwhKey.isNotEmpty ? unitControllers[kwhKey] : null;
    final kvahCtrl = kvahKey.isNotEmpty ? unitControllers[kvahKey] : null;
    final pfCtrl = pfKey.isNotEmpty ? unitControllers[pfKey] : null;

    final Listenable listenable = Listenable.merge([
      if (kwhCtrl != null) kwhCtrl,
      if (kvahCtrl != null) kvahCtrl,
      if (pfCtrl != null) pfCtrl,
    ]);

    return AnimatedBuilder(
      animation: listenable,
      builder: (context, _) {
        double? calculatedPf;
        double? kwhCons;
        double? kvahCons;

        if (kwhCtrl != null && kvahCtrl != null) {
          final currentKwh = double.tryParse(kwhCtrl.text.trim());
          final currentKvah = double.tryParse(kvahCtrl.text.trim());
          final prevKwh = prevValues[kwhKey];
          final prevKvah = prevValues[kvahKey];

          if (currentKwh != null && currentKvah != null && prevKwh != null && prevKvah != null) {
            final kwhFactor = currentFactors[kwhKey] ?? 1.0;
            final kvahFactor = currentFactors[kvahKey] ?? 1.0;
            final kwhDiff = currentKwh - prevKwh;
            final kvahDiff = currentKvah - prevKvah;
            kwhCons = kwhDiff * kwhFactor;
            kvahCons = kvahDiff * kvahFactor;

            if (kvahCons > 0) {
              calculatedPf = kwhCons / kvahCons;
            }
          }
        }

        double? directPf;
        if (pfCtrl != null) {
          directPf = double.tryParse(pfCtrl.text.trim());
        }

        final activePf = calculatedPf ?? directPf;
        if (activePf == null) return const SizedBox.shrink();

        final isInvalid = activePf > 1.0;

        final bgColor = isInvalid ? Colors.red.shade50 : const Color(0xFFE8F5E9);
        final borderColor = isInvalid ? Colors.red.shade400 : Colors.teal.shade400;
        final textColor = isInvalid ? Colors.red.shade900 : Colors.teal.shade900;
        final icon = isInvalid ? Icons.warning_amber_rounded : Icons.check_circle_rounded;

        return Container(
          margin: const EdgeInsets.only(bottom: 20),
          padding: const EdgeInsets.all(14),
          decoration: BoxDecoration(
            color: bgColor,
            borderRadius: BorderRadius.circular(12),
            border: Border.all(color: borderColor, width: 1.5),
            boxShadow: [
              BoxShadow(
                color: isInvalid ? Colors.red.withOpacity(0.1) : Colors.teal.withOpacity(0.1),
                blurRadius: 6,
                offset: const Offset(0, 2),
              ),
            ],
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Icon(icon, color: textColor, size: 22),
                  const SizedBox(width: 8),
                  Text(
                    'Power Factor (PF): ${activePf.toStringAsFixed(3)}',
                    style: TextStyle(
                      fontSize: 15,
                      fontWeight: FontWeight.bold,
                      color: textColor,
                    ),
                  ),
                  const Spacer(),
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                    decoration: BoxDecoration(
                      color: isInvalid ? Colors.red.shade200 : Colors.teal.shade200,
                      borderRadius: BorderRadius.circular(6),
                    ),
                    child: Text(
                      isInvalid ? 'INVALID (PF > 1.0)' : 'VALID',
                      style: TextStyle(
                        fontSize: 11,
                        fontWeight: FontWeight.w800,
                        color: textColor,
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 6),
              Text(
                isInvalid
                    ? '⚠️ Warning: Auto-calculated Power Factor from consumption (${kwhCons?.toStringAsFixed(2)} KWH / ${kvahCons?.toStringAsFixed(2)} KVAH) is greater than 1.0! Power Factor must be ≤ 1.0. Please verify your readings.'
                    : '✓ Calculated from consumption (${kwhCons?.toStringAsFixed(2)} KWH / ${kvahCons?.toStringAsFixed(2)} KVAH). Readings are within normal limits.',
                style: TextStyle(
                  fontSize: 12,
                  color: textColor.withOpacity(0.9),
                  height: 1.3,
                ),
              ),
            ],
          ),
        );
      },
    );
  }
}
