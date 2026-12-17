import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../../../core/theme/app_colors.dart';
import '../../../../shared/widgets/app_button.dart';
import '../../../../shared/widgets/loading_widget.dart';
import '../../../../shared/widgets/snackbar_helper.dart';
import '../notifiers/alarm_settings_notifier.dart';
import '../../domain/models/device_alarm_config.dart';

class AdminAlarmSettingsScreen extends ConsumerStatefulWidget {
  const AdminAlarmSettingsScreen({super.key});

  @override
  ConsumerState<AdminAlarmSettingsScreen> createState() => _AdminAlarmSettingsScreenState();
}

class _AdminAlarmSettingsScreenState extends ConsumerState<AdminAlarmSettingsScreen> {
  String _searchQuery = '';
  bool _isSaving = false;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final settingsAsync = ref.watch(alarmSettingsNotifierProvider);

    return Scaffold(
      appBar: AppBar(
        title: const Text('Reading Alarms & Reminders'),
        actions: [
          IconButton(
            icon: const Icon(Icons.refresh),
            tooltip: 'Reload Settings',
            onPressed: () => ref.read(alarmSettingsNotifierProvider.notifier).loadSettings(),
          ),
        ],
      ),
      body: settingsAsync.when(
        loading: () => const LoadingWidget(message: 'Loading alarm settings...'),
        error: (err, _) => Center(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Icon(Icons.error_outline, size: 48, color: AppColors.error),
              const SizedBox(height: 12),
              Text('Error loading alarm settings: $err'),
              const SizedBox(height: 16),
              ElevatedButton(
                onPressed: () => ref.read(alarmSettingsNotifierProvider.notifier).loadSettings(),
                child: const Text('Retry'),
              ),
            ],
          ),
        ),
        data: (settings) {
          final notifier = ref.read(alarmSettingsNotifierProvider.notifier);
          final filteredConfigs = settings.deviceConfigs.values.where((cfg) {
            if (_searchQuery.isEmpty) return true;
            return cfg.deviceName.toLowerCase().contains(_searchQuery.toLowerCase());
          }).toList();

          filteredConfigs.sort((a, b) {
            // Put enabled devices on top, then alphabetical
            if (a.isEnabled != b.isEnabled) return a.isEnabled ? -1 : 1;
            return a.deviceName.compareTo(b.deviceName);
          });

          return Column(
            children: [
              Expanded(
                child: ListView(
                  padding: const EdgeInsets.all(16),
                  children: [
                    // ── 1. Master Configuration Card ─────────────────────────
                    Card(
                      elevation: 2,
                      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
                      color: settings.masterEnabled
                          ? theme.colorScheme.primaryContainer.withAlpha(50)
                          : theme.colorScheme.surfaceContainerHighest,
                      child: Padding(
                        padding: const EdgeInsets.all(16),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Row(
                              mainAxisAlignment: MainAxisAlignment.spaceBetween,
                              children: [
                                Row(
                                  children: [
                                    Icon(
                                      settings.masterEnabled ? Icons.alarm_on : Icons.alarm_off,
                                      color: settings.masterEnabled ? AppColors.success : Colors.grey,
                                      size: 28,
                                    ),
                                    const SizedBox(width: 12),
                                    Text(
                                      'Master Alarm Switch',
                                      style: theme.textTheme.titleMedium?.copyWith(fontWeight: FontWeight.bold),
                                    ),
                                  ],
                                ),
                                Switch(
                                  value: settings.masterEnabled,
                                  activeColor: AppColors.success,
                                  onChanged: (val) => notifier.toggleMasterEnabled(val),
                                ),
                              ],
                            ),
                            const SizedBox(height: 8),
                            Text(
                              settings.masterEnabled
                                  ? 'Alarms are active for all enabled devices below.'
                                  : 'All reading alarms are currently paused plant-wide.',
                              style: theme.textTheme.bodyMedium?.copyWith(
                                color: settings.masterEnabled ? AppColors.success : Colors.grey,
                              ),
                            ),
                            const Divider(height: 24),

                            // Repeat Interval Selector
                            Row(
                              mainAxisAlignment: MainAxisAlignment.spaceBetween,
                              children: [
                                const Text(
                                  'Default Overdue Repeat Interval:',
                                  style: TextStyle(fontWeight: FontWeight.w600),
                                ),
                                DropdownButton<int>(
                                  value: settings.defaultRepeatIntervalMinutes,
                                  borderRadius: BorderRadius.circular(12),
                                  items: const [
                                    DropdownMenuItem(value: 10, child: Text('Every 10 Mins')),
                                    DropdownMenuItem(value: 15, child: Text('Every 15 Mins (Default)')),
                                    DropdownMenuItem(value: 20, child: Text('Every 20 Mins')),
                                    DropdownMenuItem(value: 30, child: Text('Every 30 Mins')),
                                    DropdownMenuItem(value: 60, child: Text('Every 1 Hour')),
                                  ],
                                  onChanged: settings.masterEnabled
                                      ? (val) {
                                          if (val != null) notifier.updateDefaultRepeatInterval(val);
                                        }
                                      : null,
                                ),
                              ],
                            ),

                            const SizedBox(height: 12),
                            // Information Notice
                            Container(
                              padding: const EdgeInsets.all(12),
                              decoration: BoxDecoration(
                                color: Colors.blue.withAlpha(20),
                                borderRadius: BorderRadius.circular(12),
                                border: Border.all(color: Colors.blue.withAlpha(60)),
                              ),
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: const [
                                  Text(
                                    'ℹ️ How Reading Alarms Work:',
                                    style: TextStyle(fontWeight: FontWeight.bold, fontSize: 13, color: Colors.blue),
                                  ),
                                  SizedBox(height: 4),
                                  Text('• 15 Mins Before: Gentle chime reminder to take the reading.', style: TextStyle(fontSize: 12)),
                                  Text('• 15 Mins After: Overdue alarm sounds if reading is missing.', style: TextStyle(fontSize: 12)),
                                  Text('• Repeats: Alarm re-rings every 15 mins until posted.', style: TextStyle(fontSize: 12)),
                                  Text('• Auto-Silenced: Alarm will NOT ring if reading is posted.', style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600)),
                                  Text('• Heat Readings: Strictly excluded (fixed clock meters only).', style: TextStyle(fontSize: 12)),
                                ],
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),

                    const SizedBox(height: 16),

                    // ── 2. Device Search & Count Header ─────────────────────
                    Row(
                      children: [
                        Expanded(
                          child: TextField(
                            decoration: InputDecoration(
                              hintText: 'Search devices...',
                              prefixIcon: const Icon(Icons.search),
                              contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
                              border: OutlineInputBorder(borderRadius: BorderRadius.circular(12)),
                              isDense: true,
                            ),
                            onChanged: (val) => setState(() => _searchQuery = val),
                          ),
                        ),
                        const SizedBox(width: 12),
                        Container(
                          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                          decoration: BoxDecoration(
                            color: theme.colorScheme.primaryContainer,
                            borderRadius: BorderRadius.circular(12),
                          ),
                          child: Text(
                            'Enabled: ${settings.deviceConfigs.values.where((c) => c.isEnabled).length}/${settings.deviceConfigs.length}',
                            style: TextStyle(
                              color: theme.colorScheme.onPrimaryContainer,
                              fontWeight: FontWeight.bold,
                              fontSize: 12,
                            ),
                          ),
                        ),
                      ],
                    ),

                    const SizedBox(height: 12),

                    // ── 3. Device Configuration Cards ───────────────────────
                    ...filteredConfigs.map((config) {
                      return _buildDeviceCard(context, config, notifier, settings.masterEnabled);
                    }),
                  ],
                ),
              ),

              // ── 4. Bottom Save Bar ─────────────────────────────────────────
              Container(
                padding: const EdgeInsets.all(16),
                decoration: BoxDecoration(
                  color: theme.scaffoldBackgroundColor,
                  boxShadow: [
                    BoxShadow(
                      color: Colors.black.withAlpha(20),
                      blurRadius: 8,
                      offset: const Offset(0, -2),
                    ),
                  ],
                ),
                child: AppButton(
                  label: _isSaving ? 'Saving Alarms...' : 'Save Alarm Configuration',
                  leadingIcon: Icons.save,
                  isLoading: _isSaving,
                  onPressed: () async {
                    setState(() => _isSaving = true);
                    await notifier.saveSettings();
                    setState(() => _isSaving = false);
                    if (context.mounted) {
                      SnackbarHelper.showSuccess(
                        context,
                        'Reading alarm configuration saved & broadcasted successfully!',
                      );
                    }
                  },
                ),
              ),
            ],
          );
        },
      ),
    );
  }

  Widget _buildDeviceCard(
    BuildContext context,
    DeviceAlarmConfig config,
    AlarmSettingsNotifier notifier,
    bool masterEnabled,
  ) {
    final theme = Theme.of(context);
    final is132kv = config.deviceName.toUpperCase().contains('132KV');

    return Card(
      margin: const EdgeInsets.only(bottom: 12),
      elevation: config.isEnabled ? 2 : 1,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(16),
        side: BorderSide(
          color: config.isEnabled ? theme.colorScheme.primary.withAlpha(120) : Colors.transparent,
          width: 1.5,
        ),
      ),
      child: ExpansionTile(
        initiallyExpanded: config.isEnabled,
        leading: Icon(
          config.isEnabled ? Icons.alarm : Icons.alarm_off,
          color: config.isEnabled ? theme.colorScheme.primary : Colors.grey,
        ),
        title: Row(
          children: [
            Expanded(
              child: Text(
                config.deviceName,
                style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 15),
              ),
            ),
            if (is132kv)
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                decoration: BoxDecoration(
                  color: Colors.purple.withAlpha(30),
                  borderRadius: BorderRadius.circular(8),
                  border: Border.all(color: Colors.purple.withAlpha(80)),
                ),
                child: const Text('TOD & Day', style: TextStyle(color: Colors.purple, fontSize: 11, fontWeight: FontWeight.bold)),
              ),
          ],
        ),
        subtitle: Text(
          config.isEnabled
              ? 'Alarm Active • Slots: ${config.scheduledTimes.join(", ")}'
              : 'Alarm Disabled',
          style: TextStyle(
            color: config.isEnabled ? AppColors.success : Colors.grey,
            fontSize: 12,
          ),
        ),
        trailing: Switch(
          value: config.isEnabled,
          onChanged: masterEnabled
              ? (val) => notifier.toggleDeviceAlarm(config.deviceId, val)
              : null,
        ),
        children: [
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Divider(),
                // Scheduled Times Chips
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    const Text('Scheduled Alarm Slots:', style: TextStyle(fontWeight: FontWeight.w600, fontSize: 13)),
                    if (!is132kv)
                      TextButton.icon(
                        icon: const Icon(Icons.add, size: 16),
                        label: const Text('Add Slot', style: TextStyle(fontSize: 12)),
                        onPressed: () => _showAddTimeDialog(context, config, notifier),
                      ),
                  ],
                ),
                const SizedBox(height: 6),
                Wrap(
                  spacing: 8,
                  runSpacing: 6,
                  children: config.scheduledTimes.map((timeStr) {
                    return Chip(
                      label: Text(timeStr, style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 12)),
                      backgroundColor: theme.colorScheme.primaryContainer,
                      deleteIcon: config.scheduledTimes.length > 1 && !is132kv ? const Icon(Icons.close, size: 16) : null,
                      onDeleted: config.scheduledTimes.length > 1 && !is132kv
                          ? () {
                              final updated = List<String>.from(config.scheduledTimes)..remove(timeStr);
                              notifier.updateDeviceTimes(config.deviceId, updated);
                            }
                          : null,
                    );
                  }).toList(),
                ),

                const SizedBox(height: 12),

                // Device Repeat Interval
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    const Text('Repeat Every:', style: TextStyle(fontSize: 13)),
                    DropdownButton<int>(
                      value: config.repeatIntervalMinutes,
                      isDense: true,
                      borderRadius: BorderRadius.circular(8),
                      items: const [
                        DropdownMenuItem(value: 10, child: Text('10 mins')),
                        DropdownMenuItem(value: 15, child: Text('15 mins')),
                        DropdownMenuItem(value: 20, child: Text('20 mins')),
                        DropdownMenuItem(value: 30, child: Text('30 mins')),
                      ],
                      onChanged: (val) {
                        if (val != null) {
                          notifier.updateDeviceRepeatInterval(config.deviceId, val);
                        }
                      },
                    ),
                  ],
                ),
                const SizedBox(height: 8),
              ],
            ),
          ),
        ],
      ),
    );
  }

  void _showAddTimeDialog(BuildContext context, DeviceAlarmConfig config, AlarmSettingsNotifier notifier) async {
    final pickedTime = await showTimePicker(
      context: context,
      initialTime: const TimeOfDay(hour: 8, minute: 0),
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(context).copyWith(alwaysUse24HourFormat: true),
        child: child!,
      ),
    );

    if (pickedTime != null) {
      final hStr = pickedTime.hour.toString().padLeft(2, '0');
      final mStr = pickedTime.minute.toString().padLeft(2, '0');
      final timeStr = '$hStr:$mStr';

      if (!config.scheduledTimes.contains(timeStr)) {
        final updated = List<String>.from(config.scheduledTimes)..add(timeStr);
        updated.sort();
        notifier.updateDeviceTimes(config.deviceId, updated);
      }
    }
  }
}
