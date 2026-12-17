import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:intl/intl.dart';
import '../../../../core/utils/app_date_utils.dart';
import '../../../../database/supabase_providers.dart';
import '../../../../database/repositories/supabase_readings_repository.dart';
import '../../../../database/repositories/supabase_devices_repository.dart';
import '../../../../database/repositories/supabase_operators_repository.dart';
import '../../../../shared/widgets/app_button.dart';
import '../../../../shared/widgets/form_container.dart';
import '../../../../shared/widgets/snackbar_helper.dart';
import '../notifiers/admin_readings_notifier.dart';
import '../notifiers/admin_reading_form_notifier.dart';
import '../notifiers/previous_reading_provider.dart';
import '../notifiers/heat_validation_provider.dart';
import '../widgets/live_power_factor_widget.dart';
import '../widgets/heat_hint_widget.dart';

class AdminReadingEditScreen extends ConsumerStatefulWidget {
  const AdminReadingEditScreen({
    super.key, 
    this.readingId, 
    this.reading,
  });
  final String? readingId;
  final SupabaseReading? reading;

  @override
  ConsumerState<AdminReadingEditScreen> createState() => _AdminReadingEditScreenState();
}

class _AdminReadingEditScreenState extends ConsumerState<AdminReadingEditScreen> {
  late String _readingType;
  late final TextEditingController _heatNumberController;
  final Map<String, TextEditingController> _unitControllers = {};
  
  String? _selectedDeviceId;
  String? _selectedOperatorId;
  late DateTime _selectedDate;
  late TimeOfDay _selectedTime;
  
  SupabaseDevice? _device;
  List<String> _heatUnits = [];
  List<String> _dayUnits = [];
  bool _loading = true;
  bool _isSubmitting = false;
  bool _isCrucibleSwitchover = false;

  @override
  void initState() {
    super.initState();
    final r = widget.reading;
    _readingType = r?.readingType ?? 'day';
    _heatNumberController = TextEditingController(text: r?.heatNumber ?? '');
    _heatNumberController.addListener(() => setState(() {}));
    _selectedDeviceId = r?.deviceId;
    _selectedOperatorId = r?.operatorId;
    
    if (r != null) {
      final dt = DateTime.fromMillisecondsSinceEpoch(r.createdAt, isUtc: true).toLocal();
      _selectedDate = DateTime.fromMillisecondsSinceEpoch(r.readingDate, isUtc: true).toLocal();
      _selectedTime = TimeOfDay.fromDateTime(dt);
    } else {
      _selectedDate = DateTime.now();
      _selectedTime = TimeOfDay.now();
    }
    
    _loadData();
  }

  Future<void> _loadData() async {
    try {
      if (_selectedDeviceId != null) {
        await _fetchDeviceDetails(_selectedDeviceId!);
      } else {
        if (mounted) setState(() => _loading = false);
      }
    } catch (_) {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _fetchDeviceDetails(String deviceId) async {
    try {
      final device = await ref.read(supabaseDevicesRepoProvider).findById(deviceId);
      if (device != null && mounted) {
        setState(() {
          _device = device;
          _isCrucibleSwitchover = false;
          _heatUnits = device.matrix.isEmpty
              ? []
              : device.matrix.split(',').map((e) => e.trim()).where((e) => e.isNotEmpty).toList();
          _dayUnits = device.dayMatrix.isEmpty
              ? []
              : device.dayMatrix.split(',').map((e) => e.trim()).where((e) => e.isNotEmpty).toList();
          
          final allUnits = {..._heatUnits, ..._dayUnits};
          for (final u in allUnits) {
            final existingText = widget.reading != null
                ? (_parseValues(widget.reading!.readingValues)[u]?.toString() ?? '')
                : '';
            final controller = TextEditingController(text: existingText);
            controller.addListener(_onUnitValuesChanged);
            _unitControllers[u] = controller;
          }
          
          _loading = false;
        });
      }
    } catch (_) {
      if (mounted) setState(() => _loading = false);
    }
  }

  Map<String, double> _parseValues(String json) {
    try {
      final decoded = jsonDecode(json) as Map<String, dynamic>;
      return decoded.map((k, v) => MapEntry(k, (v as num).toDouble()));
    } catch (_) {
      return {};
    }
  }

  @override
  void dispose() {
    _heatNumberController.dispose();
    for (final c in _unitControllers.values) {
      c.dispose();
    }
    super.dispose();
  }

  Future<void> _selectDate(BuildContext context) async {
    final DateTime? picked = await showDatePicker(
      context: context,
      initialDate: _selectedDate,
      firstDate: DateTime(2020),
      lastDate: DateTime(2101),
    );
    if (picked != null && picked != _selectedDate) {
      setState(() {
        _selectedDate = picked;
      });
    }
  }

  Future<void> _onSubmit() async {
    if (_isSubmitting) return;
    setState(() => _isSubmitting = true);

    try {
      if (_selectedDeviceId == null || _selectedOperatorId == null) {
        SnackbarHelper.showError(context, 'Please select both a Device and an Operator.');
        return;
      }
      
      // Use heat units only when device requires heat/day AND current type is heat.
      // Otherwise always use day units.
      final currentUnits = _readingType == 'heat' && (_device?.requiresHeatDay ?? false)
          ? _heatUnits
          : _dayUnits;

      final Map<String, double> values = {};
      for (final unit in currentUnits) {
        final controller = _unitControllers[unit];
        if (controller == null) continue;
        if (controller.text.trim().isEmpty) continue; // Allow missing values for admin if needed, or enforce them? We'll enforce them.
        
        final parsed = double.tryParse(controller.text.trim());
        if (parsed == null) {
          SnackbarHelper.showError(context, 'Please enter a valid number for $unit.');
          return;
        }
        values[unit] = parsed;
      }
      
      if (values.isEmpty) {
        SnackbarHelper.showError(context, 'Please enter at least one reading value.');
        return;
      }

      final selectedDateTime = DateTime(
        _selectedDate.year,
        _selectedDate.month,
        _selectedDate.day,
        _selectedTime.hour,
        _selectedTime.minute,
      );
      final readingDateMs = selectedDateTime.toUtc().millisecondsSinceEpoch;
      final notifier = ref.read(adminReadingFormNotifierProvider.notifier);

      String finalHeat = '';
      if (_readingType == 'heat' && (_device?.requiresHeatDay ?? false)) {
        final heatText = _heatNumberController.text.trim();
        if (heatText.isEmpty) {
          SnackbarHelper.showError(context, 'Please enter a Heat Number or select R/F.');
          return;
        }
        final isRf = heatText.toUpperCase() == 'R/F' || heatText.toUpperCase() == 'RF';
        finalHeat = isRf ? 'R/F' : heatText;

        if (widget.readingId == null) {
          final useCase = ref.read(validateHeatNumberUseCaseProvider);
          var result = await useCase.call(
            deviceId: _selectedDeviceId!,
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
                deviceId: _selectedDeviceId!,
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
        } else {
          if (!isRf && int.tryParse(finalHeat) == null) {
            SnackbarHelper.showError(context, 'Heat number must be a positive integer or "R/F" for Re-Furnace.');
            return;
          }
        }
      } else if (_readingType == 'tod') {
        final slotText = _heatNumberController.text.trim();
        if (slotText.isEmpty) {
          SnackbarHelper.showError(context, 'Please select or enter a TOD time slot (e.g. 6:00 AM, 10:00 AM, 12:00 PM, 6:00 PM, 10:00 PM).');
          return;
        }
        finalHeat = slotText;
      }
      
      if (widget.readingId != null) {
        await notifier.editReading(
          readingId: widget.readingId!,
          readingDate: readingDateMs,
          readingType: _readingType,
          heatNumber: finalHeat,
          values: values,
        );
      } else {
        await notifier.submitReading(
          operatorId: _selectedOperatorId!,
          deviceId: _selectedDeviceId!,
          readingDate: readingDateMs,
          readingType: _readingType,
          heatNumber: finalHeat,
          values: values,
        );
      }

      if (!mounted) return;

      final state = ref.read(adminReadingFormNotifierProvider);
      if (state.success) {
        SnackbarHelper.showSuccess(context, 'Reading saved successfully');
        ref.invalidate(adminReadingsProvider);
        ref.invalidate(adminDaySummaryReadingsProvider);
        ref.invalidate(adminHeatSummaryReadingsProvider);
        context.pop();
      } else if (state.error != null) {
        SnackbarHelper.showError(context, state.error!);
      }
    } finally {
      if (mounted) setState(() => _isSubmitting = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final formState = ref.watch(adminReadingFormNotifierProvider);
    final isEdit = widget.readingId != null;
    
    final devicesAsync = ref.watch(allDevicesProvider);
    final operatorsAsync = ref.watch(allOperatorsProvider);

    final selectedDateTime = DateTime(
      _selectedDate.year,
      _selectedDate.month,
      _selectedDate.day,
      _selectedTime.hour,
      _selectedTime.minute,
    );
    final readingDateMs = selectedDateTime.toUtc().millisecondsSinceEpoch;

    final prevReadingAsync = ref.watch(previousReadingProvider((
      deviceId: _selectedDeviceId ?? '',
      readingType: _readingType,
      readingDateMs: readingDateMs,
      heatNumber: _heatNumberController.text,
      excludeReadingId: widget.readingId ?? widget.reading?.id,
    )));

    Map<String, double> prevValues = {};
    if (prevReadingAsync.value != null) {
      try {
        final decoded = jsonDecode(prevReadingAsync.value!.readingValues) as Map<String, dynamic>;
        prevValues = decoded.map((k, v) => MapEntry(k, (v as num).toDouble()));
      } catch (_) {}
    }

    final heatFactors = parseFactorMap(_device?.heatUnitFactors ?? '{}');
    final dayFactors = parseFactorMap(_device?.dayUnitFactors ?? '{}');
    final currentFactors = _readingType == 'heat' && (_device?.requiresHeatDay ?? false) ? heatFactors : dayFactors;

    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) {
        _onUnitValuesChanged();
      }
    });

    return Scaffold(
      appBar: AppBar(title: Text(isEdit ? 'Edit Reading (Admin)' : 'Add Reading')),
      body: FormContainer(
        child: _loading
            ? const Center(child: CircularProgressIndicator())
            : SingleChildScrollView(
                padding: const EdgeInsets.all(24),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    // Date & Time Picker
                    Row(
                      children: [
                        Expanded(
                          child: ListTile(
                            contentPadding: EdgeInsets.zero,
                            leading: const Icon(Icons.calendar_today_rounded),
                            title: const Text('Date'),
                            subtitle: Text(DateFormat('dd MMM yyyy').format(_selectedDate)),
                            onTap: () => _selectDate(context),
                          ),
                        ),
                        Expanded(
                          child: ListTile(
                            contentPadding: EdgeInsets.zero,
                            leading: const Icon(Icons.access_time_rounded),
                            title: const Text('Time'),
                            subtitle: Text(_selectedTime.format(context)),
                            onTap: () async {
                              final picked = await showTimePicker(
                                context: context,
                                initialTime: _selectedTime,
                                builder: (context, child) => MediaQuery(
                                  data: MediaQuery.of(context).copyWith(alwaysUse24HourFormat: true),
                                  child: child!,
                                ),
                              );
                              if (picked != null) {
                                setState(() => _selectedTime = picked);
                              }
                            },
                          ),
                        ),
                      ],
                    ),
                    const Divider(),
                    const SizedBox(height: 16),

                    // Operator Dropdown
                    DropdownButtonFormField<String>(
                      decoration: const InputDecoration(
                        labelText: 'Operator',
                        prefixIcon: Icon(Icons.person_outline),
                      ),
                      value: _selectedOperatorId,
                      items: operatorsAsync.value?.map((op) {
                        return DropdownMenuItem(
                          value: op.id,
                          child: Text(op.username),
                        );
                      }).toList() ?? [],
                      onChanged: (val) {
                        setState(() => _selectedOperatorId = val);
                      },
                    ),
                    const SizedBox(height: 16),

                    // Device Dropdown
                    DropdownButtonFormField<String>(
                      decoration: const InputDecoration(
                        labelText: 'Device',
                        prefixIcon: Icon(Icons.settings_input_component_outlined),
                      ),
                      value: _selectedDeviceId,
                      items: devicesAsync.value?.map((dev) {
                        return DropdownMenuItem(
                          value: dev.id,
                          child: Text(dev.name),
                        );
                      }).toList() ?? [],
                      onChanged: isEdit 
                        ? null // Don't allow changing device when editing
                        : (val) {
                          setState(() {
                            _selectedDeviceId = val;
                            _isCrucibleSwitchover = false;
                          });
                          if (val != null) {
                            _fetchDeviceDetails(val);
                          }
                      },
                    ),
                    const SizedBox(height: 24),

                    // Dynamic fields based on device
                    if (_device != null) ...[
                      if (_device!.name.toLowerCase().contains('132')) ...[
                        Text('Reading Type (132 KV)', style: Theme.of(context).textTheme.titleSmall),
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
                                      _heatNumberController.text = '6:00 AM';
                                      _selectedTime = const TimeOfDay(hour: 6, minute: 0);
                                    }
                                  });
                                },
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 8),
                        if (_readingType == 'tod') ...[
                          Text('Select TOD Time Slot', style: Theme.of(context).textTheme.bodyMedium?.copyWith(fontWeight: FontWeight.w600)),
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
                                  color: isSelected ? Colors.white : Theme.of(context).colorScheme.onSurface,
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
                      ] else if (_device!.requiresHeatDay) ...[
                        Text('Reading Type', style: Theme.of(context).textTheme.titleSmall),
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
                        if (_readingType == 'heat') ...[
                          const SizedBox(height: 8),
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
                                            color: isRf ? Colors.white : Theme.of(context).colorScheme.primary,
                                          ),
                                          selectedColor: Theme.of(context).colorScheme.primary,
                                          checkmarkColor: Colors.white,
                                          labelStyle: TextStyle(
                                            color: isRf ? Colors.white : Theme.of(context).colorScheme.onSurface,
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
                                        color: _isCrucibleSwitchover ? Colors.white : Theme.of(context).colorScheme.onSurface,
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
                          if (!isEdit && _selectedDeviceId != null) ...[
                            HeatHintWidget(
                              deviceId: _selectedDeviceId!,
                              heatNumberController: _heatNumberController,
                              isCrucibleSwitchover: _isCrucibleSwitchover,
                              onEnableSwitchover: () => setState(() => _isCrucibleSwitchover = true),
                            ),
                          ],
                        ],
                        const SizedBox(height: 16),
                      ],

                      // Dynamic per-unit fields
                      ...(_readingType == 'heat' && _device!.requiresHeatDay ? _heatUnits : _dayUnits).map((unit) {
                        final controller = _unitControllers[unit] ?? TextEditingController();
                        final prevVal = prevValues[unit];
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
                                        return Text('Prev: ${prevVal.toStringAsFixed(2)}',
                                            style: Theme.of(context).textTheme.bodySmall?.copyWith(color: Theme.of(context).colorScheme.onSurfaceVariant));
                                      }
                                      final diff = currentVal - prevVal;
                                      final consump = diff * mf;

                                      final Color diffColor = diff < 0 ? Theme.of(context).colorScheme.error : Theme.of(context).colorScheme.primary;
                                      return Row(
                                        children: [
                                          Text('Prev: ${prevVal.toStringAsFixed(2)}  |  ',
                                              style: Theme.of(context).textTheme.bodySmall?.copyWith(color: Theme.of(context).colorScheme.onSurfaceVariant)),
                                          Text('Diff: ${diff.toStringAsFixed(2)}',
                                              style: Theme.of(context).textTheme.bodySmall?.copyWith(color: diffColor, fontWeight: FontWeight.bold)),
                                          Text('  |  Consump: ${consump.toStringAsFixed(2)}',
                                              style: Theme.of(context).textTheme.bodySmall?.copyWith(color: Theme.of(context).colorScheme.primary)),
                                        ],
                                      );
                                    },
                                  ),
                                ),
                            ],
                          ),
                        );
                      }),
                    ] else if (!isEdit) ...[
                      const Center(child: Text('Please select a device.')),
                    ],

                    const SizedBox(height: 16),

                    if (_device != null)
                      LivePowerFactorWidget(
                        unitControllers: _unitControllers,
                        prevValues: prevValues,
                        currentFactors: currentFactors,
                      ),

                    AppButton(
                      label: 'Save Changes',
                      isLoading: formState.isLoading || _isSubmitting,
                      onPressed: _isSubmitting || formState.isLoading ? null : _onSubmit,
                    ),
                  ],
                ),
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
        excludeReadingId: widget.readingId ?? widget.reading?.id,
      ))).value;

      if (prevReading != null && currentKwh != null && currentKvah != null) {
        try {
          final prevMap = jsonDecode(prevReading.readingValues) as Map<String, dynamic>;
          final prevKwh = (prevMap[kwhKey] ?? prevMap['KWH'] ?? prevMap['kwh']) as num?;
          final prevKvah = (prevMap[kvahKey] ?? prevMap['KVAH'] ?? prevMap['kvah']) as num?;

          if (prevKwh != null && prevKvah != null) {
            final device = _device;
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

  Map<String, double> parseFactorMap(String json) {
    try {
      final decoded = jsonDecode(json) as Map<String, dynamic>;
      return decoded.map((k, v) => MapEntry(k, (v as num).toDouble()));
    } catch (_) {
      return {};
    }
  }
}
