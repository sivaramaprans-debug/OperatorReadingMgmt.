import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:intl/intl.dart';
import '../../../../core/theme/app_colors.dart';
import '../../../../database/supabase_providers.dart';
import '../../../../database/repositories/supabase_devices_repository.dart';
import '../../../../routing/route_paths.dart';
import '../widgets/meter_replacement_dialog.dart';

class AdminDeviceDetailScreen extends ConsumerStatefulWidget {
  const AdminDeviceDetailScreen({super.key, required this.deviceId, this.device});
  final String deviceId;
  final SupabaseDevice? device;

  @override
  ConsumerState<AdminDeviceDetailScreen> createState() => _AdminDeviceDetailScreenState();
}

class _AdminDeviceDetailScreenState extends ConsumerState<AdminDeviceDetailScreen> {
  @override
  Widget build(BuildContext context) {
    final device = widget.device;
    if (device == null) {
      return Scaffold(
        appBar: AppBar(title: const Text('Device Details')),
        body: const Center(child: Text('Device data missing')),
      );
    }

    final theme = Theme.of(context);
    final isActive = device.isActive;

    return Scaffold(
      appBar: AppBar(
        title: const Text('Device Details'),
        actions: [
          IconButton(
            icon: const Icon(Icons.swap_horiz_rounded),
            tooltip: 'Replace Meter / New MF',
            onPressed: () => showDialog(
              context: context,
              builder: (ctx) => MeterReplacementDialog(device: device),
            ),
          ),
          IconButton(
            icon: const Icon(Icons.edit_rounded),
            tooltip: 'Edit Device Settings',
            onPressed: () => context.push(
              RoutePaths.adminDeviceEdit.replaceFirst(':id', device.id),
              extra: device,
            ),
          ),
        ],
      ),
      body: SingleChildScrollView(
        padding: const EdgeInsets.all(24),
        child: Column(
          children: [
            Container(
              width: 96,
              height: 96,
              decoration: BoxDecoration(
                color: isActive ? AppColors.primaryContainer : Colors.grey.shade300,
                borderRadius: BorderRadius.circular(24),
              ),
              child: Icon(
                Icons.settings_input_component_rounded,
                size: 48,
                color: isActive ? AppColors.primary : Colors.grey.shade600,
              ),
            ),
            const SizedBox(height: 16),
            Text(
              device.name,
              style: theme.textTheme.headlineSmall?.copyWith(fontWeight: FontWeight.w700),
            ),
            const SizedBox(height: 4),
            Text(
              'Factor: ${device.multiplicationFactor.toStringAsFixed(3)}',
              style: theme.textTheme.titleMedium?.copyWith(color: theme.colorScheme.onSurfaceVariant),
            ),
            const SizedBox(height: 8),
            Chip(
              label: Text(isActive ? 'Active' : 'Inactive'),
              backgroundColor: isActive ? Colors.green.withOpacity(0.1) : Colors.red.withOpacity(0.1),
              labelStyle: TextStyle(
                color: isActive ? Colors.green.shade700 : Colors.red.shade700,
                fontWeight: FontWeight.w600,
              ),
              side: BorderSide.none,
            ),
            
            const SizedBox(height: 14),
            OutlinedButton.icon(
              icon: const Icon(Icons.swap_horiz_rounded, color: AppColors.primary),
              label: const Text(
                '🔄 Replace Meter / Change MF',
                style: TextStyle(fontWeight: FontWeight.bold),
              ),
              style: OutlinedButton.styleFrom(
                side: const BorderSide(color: AppColors.primary, width: 1.5),
                padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 12),
                shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
              ),
              onPressed: () => showDialog(
                context: context,
                builder: (ctx) => MeterReplacementDialog(device: device),
              ),
            ),
            
            const SizedBox(height: 24),
            const Divider(),
            const SizedBox(height: 16),

            _buildDetailRow(context, Icons.calendar_today_rounded, 'Created', 
                DateTime.fromMillisecondsSinceEpoch(device.createdAt, isUtc: true).toLocal().toString().split('.')[0]),

            const SizedBox(height: 16),
            
            // Matrix Units
            _buildDetailRow(context, Icons.grid_view_rounded, 'Heat/Day Entry',
                device.requiresHeatDay ? 'Enabled' : 'Disabled'),
            const SizedBox(height: 16),

            if (device.requiresHeatDay) ...[
              Align(
                alignment: Alignment.centerLeft,
                child: Text('Heat Units', style: theme.textTheme.titleMedium),
              ),
              const SizedBox(height: 8),
              Align(
                alignment: Alignment.centerLeft,
                child: Builder(builder: (context) {
                  Map<String, dynamic> heatFactors = {};
                  try { heatFactors = jsonDecode(device.heatUnitFactors) as Map<String, dynamic>; } catch (_) {}
                  return device.matrix.isEmpty
                      ? Text('No units assigned', style: theme.textTheme.bodySmall?.copyWith(
                          color: theme.colorScheme.onSurfaceVariant))
                      : Wrap(
                          spacing: 8,
                          runSpacing: 8,
                          children: device.matrix
                              .split(',')
                              .map((u) => u.trim())
                              .where((u) => u.isNotEmpty)
                              .map((u) {
                                final f = heatFactors[u];
                                final label = f != null ? '$u  ×${(f as num).toStringAsFixed(1)}' : u;
                                return Chip(
                                  label: Text(label),
                                  backgroundColor: AppColors.primaryContainer,
                                  labelStyle: const TextStyle(color: Color(0xFF001E3F), fontWeight: FontWeight.w600),
                                  side: BorderSide.none,
                                );
                              })
                              .toList(),
                        );
                }),
              ),
              const SizedBox(height: 16),
              Align(
                alignment: Alignment.centerLeft,
                child: Text('Day Units', style: theme.textTheme.titleMedium),
              ),
              const SizedBox(height: 8),
              Align(
                alignment: Alignment.centerLeft,
                child: Builder(builder: (context) {
                  Map<String, dynamic> dayFactors = {};
                  try { dayFactors = jsonDecode(device.dayUnitFactors) as Map<String, dynamic>; } catch (_) {}
                  return device.dayMatrix.isEmpty
                      ? Text('No units assigned', style: theme.textTheme.bodySmall?.copyWith(
                          color: theme.colorScheme.onSurfaceVariant))
                      : Wrap(
                          spacing: 8,
                          runSpacing: 8,
                          children: device.dayMatrix
                              .split(',')
                              .map((u) => u.trim())
                              .where((u) => u.isNotEmpty)
                              .map((u) {
                                final f = dayFactors[u];
                                final label = f != null ? '$u  ×${(f as num).toStringAsFixed(1)}' : u;
                                return Chip(
                                  label: Text(label),
                                  backgroundColor: AppColors.secondaryContainer,
                                  labelStyle: const TextStyle(color: Color(0xFF00201D), fontWeight: FontWeight.w600),
                                  side: BorderSide.none,
                                );
                              })
                              .toList(),
                        );
                }),
              ),
            ] else ...[
              Align(
                alignment: Alignment.centerLeft,
                child: Text('Matrix Units', style: theme.textTheme.titleMedium),
              ),
              const SizedBox(height: 8),
              Align(
                alignment: Alignment.centerLeft,
                child: Builder(builder: (context) {
                  Map<String, dynamic> dayFactors = {};
                  try { dayFactors = jsonDecode(device.dayUnitFactors) as Map<String, dynamic>; } catch (_) {}
                  
                  final rawUnits = device.dayMatrix.isNotEmpty
                      ? device.dayMatrix
                      : (device.matrix.isNotEmpty ? device.matrix : (device.deviceCategory == 'water' ? 'LTRS' : 'KWH'));
                  
                  final unitsList = rawUnits
                      .split(',')
                      .map((u) => u.trim())
                      .where((u) => u.isNotEmpty)
                      .toList();

                  return unitsList.isEmpty
                      ? Text('No units assigned', style: theme.textTheme.bodySmall?.copyWith(
                          color: theme.colorScheme.onSurfaceVariant))
                      : Wrap(
                          spacing: 8,
                          runSpacing: 8,
                          children: unitsList.map((u) {
                            final f = (dayFactors[u] as num?)?.toDouble() ?? device.multiplicationFactor;
                            final label = f > 1.0 ? '$u  ×${f.toStringAsFixed(1)}' : u;
                            return Chip(
                              label: Text(label),
                              backgroundColor: AppColors.secondaryContainer,
                              labelStyle: const TextStyle(color: Color(0xFF00201D), fontWeight: FontWeight.w600),
                              side: BorderSide.none,
                            );
                          }).toList(),
                        );
                }),
              ),
            ],
            const SizedBox(height: 24),
            Align(
              alignment: Alignment.centerLeft,
              child: Text('Meter Replacement History', style: theme.textTheme.titleMedium),
            ),
            const SizedBox(height: 8),
            Consumer(
              builder: (context, ref, _) {
                final repsAsync = ref.watch(allMeterReplacementsProvider);
                return repsAsync.when(
                  loading: () => const Center(child: Padding(padding: EdgeInsets.all(12), child: CircularProgressIndicator())),
                  error: (e, _) => Text('Failed to load replacements: $e'),
                  data: (allReps) {
                    final devReps = allReps
                        .where((r) => r.deviceId == device.id)
                        .toList()
                      ..sort((a, b) => b.replacementDate.compareTo(a.replacementDate));
                    if (devReps.isEmpty) {
                      return const Card(
                        child: Padding(
                          padding: EdgeInsets.all(14),
                          child: Text('No meter replacements recorded for this device.'),
                        ),
                      );
                    }
                    final fmt = DateFormat('dd MMM yyyy, HH:mm');
                    return Column(
                      children: devReps.map((rep) {
                        final repDt = DateTime.fromMillisecondsSinceEpoch(rep.replacementDate, isUtc: true).toLocal();
                        final oldStr = rep.parsedOldFinalValues.entries
                            .map((e) => '${e.key}: ${e.value}')
                            .join(', ');
                        final newStr = rep.parsedNewInitialValues.entries
                            .map((e) => '${e.key}: ${e.value}')
                            .join(', ');
                        return Card(
                          margin: const EdgeInsets.only(bottom: 8),
                          child: ListTile(
                            leading: const Icon(Icons.swap_horiz_rounded, color: Colors.orange),
                            title: Text(fmt.format(repDt), style: const TextStyle(fontWeight: FontWeight.w600)),
                            subtitle: Text(
                              'Old Final: $oldStr\nNew Initial: $newStr'
                              '${rep.notes.isNotEmpty ? '\nNote: ${rep.notes}' : ''}',
                            ),
                            isThreeLine: true,
                            trailing: IconButton(
                              icon: const Icon(Icons.delete_outline_rounded, color: Colors.red),
                              tooltip: 'Delete Replacement Record',
                              onPressed: () async {
                                final ok = await showDialog<bool>(
                                  context: context,
                                  builder: (ctx) => AlertDialog(
                                    title: const Text('Delete Meter Replacement?'),
                                    content: Text(
                                      'Remove the meter replacement dated ${fmt.format(repDt)}?\n\n'
                                      'Only delete this if it was entered by mistake or duplicated.',
                                    ),
                                    actions: [
                                      TextButton(
                                        onPressed: () => Navigator.pop(ctx, false),
                                        child: const Text('Cancel'),
                                      ),
                                      ElevatedButton(
                                        style: ElevatedButton.styleFrom(backgroundColor: Colors.red, foregroundColor: Colors.white),
                                        onPressed: () => Navigator.pop(ctx, true),
                                        child: const Text('Delete'),
                                      ),
                                    ],
                                  ),
                                );
                                if (ok == true) {
                                  await ref.read(supabaseMeterReplacementRepoProvider).delete(rep.id);
                                  ref.invalidate(allMeterReplacementsProvider);
                                }
                              },
                            ),
                          ),
                        );
                      }).toList(),
                    );
                  },
                );
              },
            ),
            const SizedBox(height: 16),
            Align(
              alignment: Alignment.centerLeft,
              child: Text('Assigned Operators', style: theme.textTheme.titleMedium),
            ),
            const SizedBox(height: 12),
            
            // To properly manage assignments from the device page, we would need 
            // a provider that gets assignments FOR a device.
            // For now, in a robust system, we manage assignments mainly from the operator profile,
            // or we add a specific query. Let's show a placeholder or a simple list if we had the query.
            const Card(
              child: Padding(
                padding: EdgeInsets.all(16),
                child: Text('Device assignment management is typically handled from the Operator profile. We can add specific device-centric assignment queries here later.'),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildDetailRow(BuildContext context, IconData icon, String label, String value) {
    return Row(
      children: [
        Icon(icon, color: AppColors.primary, size: 24),
        const SizedBox(width: 16),
        Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              label,
              style: Theme.of(context).textTheme.bodySmall?.copyWith(
                color: Theme.of(context).colorScheme.onSurfaceVariant,
              ),
            ),
            const SizedBox(height: 2),
            Text(
              value,
              style: Theme.of(context).textTheme.bodyLarge?.copyWith(
                fontWeight: FontWeight.w500,
              ),
            ),
          ],
        ),
      ],
    );
  }
}
