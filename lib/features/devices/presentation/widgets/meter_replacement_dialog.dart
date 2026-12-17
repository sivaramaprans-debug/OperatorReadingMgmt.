import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';
import '../../../../core/theme/app_colors.dart';
import '../../../../core/utils/reading_calculation_utils.dart';
import '../../../../database/repositories/supabase_devices_repository.dart';
import '../../../../database/repositories/supabase_meter_replacement_repository.dart';
import '../../../../database/supabase_client.dart';
import '../../../../database/supabase_providers.dart';

class MeterReplacementDialog extends ConsumerStatefulWidget {
  const MeterReplacementDialog({
    super.key,
    required this.device,
    this.latestReadingValues,
  });

  final SupabaseDevice device;
  final Map<String, double>? latestReadingValues;

  @override
  ConsumerState<MeterReplacementDialog> createState() => _MeterReplacementDialogState();
}

class _MeterReplacementDialogState extends ConsumerState<MeterReplacementDialog> {
  late DateTime _selectedDate;
  late TimeOfDay _selectedTime;
  final _notesController = TextEditingController();

  final Map<String, TextEditingController> _oldFinalControllers = {};
  final Map<String, TextEditingController> _oldFactorControllers = {};
  final Map<String, TextEditingController> _newInitialControllers = {};
  final Map<String, TextEditingController> _newFactorControllers = {};

  bool _isSaving = false;
  late List<String> _units;
  String? _lastReadingTimestamp;
  bool _isLoadingLastReading = false;

  @override
  void initState() {
    super.initState();
    final now = DateTime.now();
    _selectedDate = now;
    _selectedTime = TimeOfDay.fromDateTime(now);

    final d = widget.device;
    final heatUnits = d.matrix.split(',').map((e) => e.trim()).where((e) => e.isNotEmpty);
    final dayUnits = d.dayMatrix.split(',').map((e) => e.trim()).where((e) => e.isNotEmpty);
    _units = {...heatUnits, ...dayUnits}.toList();
    if (_units.isEmpty) {
      _units = d.deviceCategory == 'water' ? ['LTRS'] : ['KWH', 'KWHLT'];
    }

    final activeHeatFactors = ReadingCalculationUtils.parseFactors(d.heatUnitFactors);
    final activeDayFactors = ReadingCalculationUtils.parseFactors(d.dayUnitFactors);

    for (final u in _units) {
      final latestVal = widget.latestReadingValues?[u] ?? 0.0;
      _oldFinalControllers[u] = TextEditingController(text: latestVal > 0 ? latestVal.toStringAsFixed(2) : '');
      
      final activeMf = activeHeatFactors[u] ?? activeDayFactors[u] ?? d.multiplicationFactor;
      _oldFactorControllers[u] = TextEditingController(text: activeMf.toString());
      _newInitialControllers[u] = TextEditingController(text: '0.00');
      _newFactorControllers[u] = TextEditingController(text: activeMf.toString());
    }

    if (widget.latestReadingValues == null) {
      _fetchLastRecordedReading();
    }
  }

  Future<void> _fetchLastRecordedReading() async {
    setState(() => _isLoadingLastReading = true);
    try {
      final res = await supabase
          .from('readings')
          .select('reading_date, reading_values')
          .eq('device_id', widget.device.id)
          .order('reading_date', ascending: false)
          .order('created_at', ascending: false)
          .limit(1)
          .maybeSingle();

      if (res != null && mounted) {
        final dateMs = res['reading_date'] as int? ?? 0;
        final valsStr = res['reading_values'] as String? ?? '{}';
        try {
          final decoded = jsonDecode(valsStr) as Map<String, dynamic>;
          setState(() {
            if (dateMs > 0) {
              _lastReadingTimestamp = DateFormat('dd MMM yyyy, HH:mm')
                  .format(DateTime.fromMillisecondsSinceEpoch(dateMs, isUtc: true).toLocal());
            }
            for (final u in _units) {
              final val = (decoded[u] as num?)?.toDouble();
              if (val != null && val > 0) {
                if (_oldFinalControllers[u]?.text.isEmpty ?? true) {
                  _oldFinalControllers[u]?.text = val.toStringAsFixed(2);
                }
              }
            }
          });
        } catch (_) {}
      }
    } catch (_) {
      // Non-critical auto-fill
    } finally {
      if (mounted) setState(() => _isLoadingLastReading = false);
    }
  }

  @override
  void dispose() {
    _notesController.dispose();
    for (final c in _oldFinalControllers.values) c.dispose();
    for (final c in _oldFactorControllers.values) c.dispose();
    for (final c in _newInitialControllers.values) c.dispose();
    for (final c in _newFactorControllers.values) c.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    if (_isSaving) return;
    setState(() => _isSaving = true);
    try {
      final repDateTime = DateTime(
        _selectedDate.year,
        _selectedDate.month,
        _selectedDate.day,
        _selectedTime.hour,
        _selectedTime.minute,
      );
      final repMs = repDateTime.millisecondsSinceEpoch;

      final oldFinalMap = <String, double>{};
      final oldFactorMap = <String, double>{};
      final newInitialMap = <String, double>{};
      final newFactorMap = <String, double>{};

      for (final u in _units) {
        oldFinalMap[u] = double.tryParse(_oldFinalControllers[u]?.text.trim() ?? '0') ?? 0.0;
        oldFactorMap[u] = double.tryParse(_oldFactorControllers[u]?.text.trim() ?? '1') ?? 1.0;
        newInitialMap[u] = double.tryParse(_newInitialControllers[u]?.text.trim() ?? '0') ?? 0.0;
        newFactorMap[u] = double.tryParse(_newFactorControllers[u]?.text.trim() ?? '1') ?? 1.0;
      }

      // 1. Record Meter Replacement Event
      final repo = SupabaseMeterReplacementRepository();
      await repo.recordReplacement(
        deviceId: widget.device.id,
        replacementDate: repMs,
        oldFinalValues: oldFinalMap,
        oldFactors: oldFactorMap,
        newInitialValues: newInitialMap,
        newFactors: newFactorMap,
        notes: _notesController.text.trim(),
      );

      // 2. Update active factors in device
      final devRepo = ref.read(supabaseDevicesRepoProvider);
      await devRepo.update(
        widget.device.id,
        name: widget.device.name,
        multiplicationFactor: newFactorMap['KWH'] ?? widget.device.multiplicationFactor,
        matrix: widget.device.matrix,
        dayMatrix: widget.device.dayMatrix,
        requiresHeatDay: widget.device.requiresHeatDay,
        heatUnitFactors: jsonEncode(newFactorMap),
        dayUnitFactors: jsonEncode(newFactorMap),
      );

      ref.invalidate(allDevicesSupabaseProvider);
      ref.invalidate(activeDevicesSupabaseProvider);
      ref.invalidate(allMeterReplacementsProvider);

      if (mounted) {
        Navigator.pop(context, true);
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('✅ Meter replacement & new factors recorded successfully!'),
            backgroundColor: Colors.green,
            duration: Duration(seconds: 4),
          ),
        );
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('❌ Error saving replacement: $e'), backgroundColor: Colors.red),
        );
      }
    } finally {
      if (mounted) setState(() => _isSaving = false);
    }
  }

  Widget _buildSectionCard({
    required ThemeData theme,
    required String title,
    required String subtitle,
    required IconData icon,
    required Color iconColor,
    required Widget child,
    Widget? badge,
  }) {
    return Card(
      elevation: 0,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(12),
        side: BorderSide(color: theme.dividerColor.withOpacity(0.4)),
      ),
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(icon, color: iconColor, size: 20),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    title,
                    style: theme.textTheme.titleSmall?.copyWith(fontWeight: FontWeight.bold),
                  ),
                ),
                if (badge != null) badge,
              ],
            ),
            const SizedBox(height: 4),
            Text(subtitle, style: theme.textTheme.bodySmall?.copyWith(color: Colors.grey.shade600)),
            const SizedBox(height: 12),
            child,
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final isMobile = MediaQuery.sizeOf(context).width < 600;

    final contentScaffold = Scaffold(
      backgroundColor: theme.scaffoldBackgroundColor,
      appBar: AppBar(
        title: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text(
              'Replace Meter / New MF',
              style: TextStyle(fontWeight: FontWeight.bold, fontSize: 17),
            ),
            Text(
              'Device: ${widget.device.name}',
              style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.onSurfaceVariant),
            ),
          ],
        ),
        leading: IconButton(
          icon: const Icon(Icons.close_rounded),
          onPressed: _isSaving ? null : () => Navigator.pop(context),
        ),
        actions: [
          // PROMINENT TOP-RIGHT SAVE BUTTON — always visible on top!
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
            child: FilledButton.icon(
              icon: _isSaving
                  ? const SizedBox(
                      width: 14,
                      height: 14,
                      child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white),
                    )
                  : const Icon(Icons.check_circle_rounded, size: 18),
              label: const Text('SAVE', style: TextStyle(fontWeight: FontWeight.bold, letterSpacing: 0.5)),
              style: FilledButton.styleFrom(
                backgroundColor: AppColors.primary,
                foregroundColor: Colors.white,
                padding: const EdgeInsets.symmetric(horizontal: 16),
              ),
              onPressed: _isSaving ? null : _submit,
            ),
          ),
        ],
      ),
      bottomNavigationBar: SafeArea(
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
          decoration: BoxDecoration(
            color: theme.colorScheme.surface,
            border: Border(top: BorderSide(color: theme.dividerColor.withOpacity(0.4))),
            boxShadow: [
              BoxShadow(
                color: Colors.black.withOpacity(0.06),
                blurRadius: 8,
                offset: const Offset(0, -3),
              ),
            ],
          ),
          child: Row(
            children: [
              Expanded(
                child: OutlinedButton(
                  onPressed: _isSaving ? null : () => Navigator.pop(context),
                  style: OutlinedButton.styleFrom(
                    padding: const EdgeInsets.symmetric(vertical: 14),
                  ),
                  child: const Text('Cancel'),
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                flex: 2,
                child: ElevatedButton.icon(
                  icon: _isSaving
                      ? const SizedBox(
                          width: 18,
                          height: 18,
                          child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white),
                        )
                      : const Icon(Icons.check_circle_rounded),
                  label: const Text(
                    'Save Replacement',
                    style: TextStyle(fontWeight: FontWeight.bold, fontSize: 15),
                  ),
                  style: ElevatedButton.styleFrom(
                    backgroundColor: AppColors.primary,
                    foregroundColor: Colors.white,
                    padding: const EdgeInsets.symmetric(vertical: 14),
                    elevation: 2,
                  ),
                  onPressed: _isSaving ? null : _submit,
                ),
              ),
            ],
          ),
        ),
      ),
      body: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(16, 16, 16, 32),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            // ── 1. Changeover Date & Time ──
            _buildSectionCard(
              theme: theme,
              title: '1. Date & Time of Replacement',
              subtitle: 'When was the meter physically removed and new one installed?',
              icon: Icons.calendar_today_rounded,
              iconColor: AppColors.primary,
              child: Row(
                children: [
                  Expanded(
                    child: OutlinedButton.icon(
                      icon: const Icon(Icons.calendar_today_rounded, size: 16),
                      label: Text(DateFormat('dd MMM yyyy').format(_selectedDate)),
                      style: OutlinedButton.styleFrom(
                        padding: const EdgeInsets.symmetric(vertical: 12, horizontal: 12),
                      ),
                      onPressed: () async {
                        final picked = await showDatePicker(
                          context: context,
                          initialDate: _selectedDate,
                          firstDate: DateTime(2020),
                          lastDate: DateTime(2100),
                        );
                        if (picked != null) setState(() => _selectedDate = picked);
                      },
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: OutlinedButton.icon(
                      icon: const Icon(Icons.access_time_rounded, size: 16),
                      label: Text(_selectedTime.format(context)),
                      style: OutlinedButton.styleFrom(
                        padding: const EdgeInsets.symmetric(vertical: 12, horizontal: 12),
                      ),
                      onPressed: () async {
                        final picked = await showTimePicker(
                          context: context,
                          initialTime: _selectedTime,
                          builder: (context, child) => MediaQuery(
                            data: MediaQuery.of(context).copyWith(alwaysUse24HourFormat: true),
                            child: child!,
                          ),
                        );
                        if (picked != null) setState(() => _selectedTime = picked);
                      },
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 16),

            // ── 2. Old Meter Final Readings & MF ──
            _buildSectionCard(
              theme: theme,
              title: '2. Old Meter Final Readings & MF',
              subtitle: _lastReadingTimestamp != null
                  ? 'Last recorded reading: $_lastReadingTimestamp'
                  : 'Final reading values when the old meter was uninstalled:',
              icon: Icons.history_rounded,
              iconColor: Colors.orange.shade800,
              badge: _isLoadingLastReading
                  ? const SizedBox(
                      width: 14,
                      height: 14,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : null,
              child: Column(
                children: _units.map((u) {
                  return Container(
                    margin: const EdgeInsets.only(bottom: 12),
                    padding: const EdgeInsets.all(12),
                    decoration: BoxDecoration(
                      color: Colors.orange.withOpacity(0.06),
                      borderRadius: BorderRadius.circular(10),
                      border: Border.all(color: Colors.orange.withOpacity(0.2)),
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            Container(
                              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                              decoration: BoxDecoration(
                                color: Colors.orange.shade800,
                                borderRadius: BorderRadius.circular(6),
                              ),
                              child: Text(
                                u,
                                style: const TextStyle(
                                  color: Colors.white,
                                  fontWeight: FontWeight.bold,
                                  fontSize: 12,
                                ),
                              ),
                            ),
                            const SizedBox(width: 8),
                            Text(
                              'Old Meter Baseline (Last Reading)',
                              style: theme.textTheme.bodySmall?.copyWith(fontWeight: FontWeight.w600),
                            ),
                          ],
                        ),
                        const SizedBox(height: 10),
                        Row(
                          children: [
                            Expanded(
                              flex: 3,
                              child: TextField(
                                controller: _oldFinalControllers[u],
                                decoration: InputDecoration(
                                  labelText: 'Final Reading ($u)',
                                  hintText: 'e.g. 12345.67',
                                  isDense: true,
                                  filled: true,
                                  fillColor: theme.colorScheme.surface,
                                  border: const OutlineInputBorder(),
                                ),
                                keyboardType: const TextInputType.numberWithOptions(decimal: true),
                              ),
                            ),
                            const SizedBox(width: 10),
                            Expanded(
                              flex: 2,
                              child: TextField(
                                controller: _oldFactorControllers[u],
                                decoration: InputDecoration(
                                  labelText: 'Old MF',
                                  prefixText: '× ',
                                  isDense: true,
                                  filled: true,
                                  fillColor: theme.colorScheme.surface,
                                  border: const OutlineInputBorder(),
                                ),
                                keyboardType: const TextInputType.numberWithOptions(decimal: true),
                              ),
                            ),
                          ],
                        ),
                      ],
                    ),
                  );
                }).toList(),
              ),
            ),
            const SizedBox(height: 16),

            // ── 3. New Meter Initial Readings & New MF ──
            _buildSectionCard(
              theme: theme,
              title: '3. New Meter Initial Readings & New MF',
              subtitle: 'Starting baseline of new meter (e.g. 0.00) & new multiplication factor:',
              icon: Icons.fiber_new_rounded,
              iconColor: Colors.green.shade800,
              child: Column(
                children: _units.map((u) {
                  return Container(
                    margin: const EdgeInsets.only(bottom: 12),
                    padding: const EdgeInsets.all(12),
                    decoration: BoxDecoration(
                      color: Colors.green.withOpacity(0.06),
                      borderRadius: BorderRadius.circular(10),
                      border: Border.all(color: Colors.green.withOpacity(0.2)),
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            Container(
                              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                              decoration: BoxDecoration(
                                color: Colors.green.shade800,
                                borderRadius: BorderRadius.circular(6),
                              ),
                              child: Text(
                                u,
                                style: const TextStyle(
                                  color: Colors.white,
                                  fontWeight: FontWeight.bold,
                                  fontSize: 12,
                                ),
                              ),
                            ),
                            const SizedBox(width: 8),
                            Text(
                              'New Replacement Meter (Starting Baseline)',
                              style: theme.textTheme.bodySmall?.copyWith(fontWeight: FontWeight.w600),
                            ),
                          ],
                        ),
                        const SizedBox(height: 10),
                        Row(
                          children: [
                            Expanded(
                              flex: 3,
                              child: TextField(
                                controller: _newInitialControllers[u],
                                decoration: InputDecoration(
                                  labelText: 'Initial Reading ($u)',
                                  hintText: '0.00',
                                  isDense: true,
                                  filled: true,
                                  fillColor: theme.colorScheme.surface,
                                  border: const OutlineInputBorder(),
                                ),
                                keyboardType: const TextInputType.numberWithOptions(decimal: true),
                              ),
                            ),
                            const SizedBox(width: 10),
                            Expanded(
                              flex: 2,
                              child: TextField(
                                controller: _newFactorControllers[u],
                                decoration: InputDecoration(
                                  labelText: 'New MF',
                                  prefixText: '× ',
                                  isDense: true,
                                  filled: true,
                                  fillColor: theme.colorScheme.surface,
                                  border: const OutlineInputBorder(),
                                ),
                                keyboardType: const TextInputType.numberWithOptions(decimal: true),
                              ),
                            ),
                          ],
                        ),
                      ],
                    ),
                  );
                }).toList(),
              ),
            ),
            const SizedBox(height: 16),

            // ── 4. Reason / Notes ──
            _buildSectionCard(
              theme: theme,
              title: '4. Reason / Replacement Notes',
              subtitle: 'Optional details for plant audit and historical records',
              icon: Icons.notes_rounded,
              iconColor: Colors.blueGrey,
              child: TextField(
                controller: _notesController,
                decoration: const InputDecoration(
                  hintText: 'e.g. Meter replaced due to CT upgrade from 400/5 to 800/5',
                  border: OutlineInputBorder(),
                  filled: true,
                ),
                maxLines: 2,
              ),
            ),
            const SizedBox(height: 24),

            // ── 5. In-line Save Button right below Notes! ──
            ElevatedButton.icon(
              icon: _isSaving
                  ? const SizedBox(
                      width: 20,
                      height: 20,
                      child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white),
                    )
                  : const Icon(Icons.check_circle_rounded, size: 22),
              label: const Text(
                'Save Meter Replacement & New MF',
                style: TextStyle(fontWeight: FontWeight.bold, fontSize: 16),
              ),
              style: ElevatedButton.styleFrom(
                backgroundColor: AppColors.primary,
                foregroundColor: Colors.white,
                padding: const EdgeInsets.symmetric(vertical: 16),
                shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                elevation: 3,
              ),
              onPressed: _isSaving ? null : _submit,
            ),
            const SizedBox(height: 32),
          ],
        ),
      ),
    );

    if (isMobile) {
      return Dialog.fullscreen(child: contentScaffold);
    } else {
      return Dialog(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
        clipBehavior: Clip.antiAlias,
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 620, maxHeight: 780),
          child: contentScaffold,
        ),
      );
    }
  }
}
