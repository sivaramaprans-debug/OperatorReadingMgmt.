import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:url_launcher/url_launcher.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import '../../../../core/theme/app_colors.dart';
import '../../../../routing/route_paths.dart';
import '../../../../shared/widgets/loading_widget.dart';
import '../../../../shared/widgets/app_update_banner.dart';
import '../../../../database/supabase_providers.dart';
import '../../../alarms/data/alarm_settings_repository.dart';
import '../../../alarms/services/reading_alarm_service.dart';
import '../../../auth/presentation/notifiers/auth_notifier.dart';
import '../notifiers/operator_dashboard_notifier.dart';

class OperatorDashboardScreen extends ConsumerStatefulWidget {
  const OperatorDashboardScreen({super.key});

  @override
  ConsumerState<OperatorDashboardScreen> createState() => _OperatorDashboardScreenState();
}

class _OperatorDashboardScreenState extends ConsumerState<OperatorDashboardScreen> {
  DateTime? _lastBackPressTime;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _syncAlarms();
    });
  }

  Future<void> _syncAlarms() async {
    final user = ref.read(authNotifierProvider.notifier).currentUser;
    if (user != null) {
      await ref.read(readingAlarmServiceProvider).syncAndSchedule(
        settingsRepo: ref.read(alarmSettingsRepositoryProvider),
        readingsRepo: ref.read(supabaseReadingsRepoProvider),
        currentUser: user,
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final statsAsync = ref.watch(operatorDashboardStatsProvider);
    final theme = Theme.of(context);
    final operatorUser = ref.watch(authNotifierProvider.notifier).currentUser;

    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, result) {
        if (didPop) return;
        final now = DateTime.now();
        if (_lastBackPressTime == null || now.difference(_lastBackPressTime!) > const Duration(seconds: 2)) {
          _lastBackPressTime = now;
          ScaffoldMessenger.of(context).hideCurrentSnackBar();
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(
              content: Text('Press back again to exit app'),
              duration: Duration(seconds: 2),
              behavior: SnackBarBehavior.floating,
            ),
          );
        } else {
          SystemNavigator.pop();
        }
      },
      child: Scaffold(
        appBar: AppBar(
          title: const Text('Operator Dashboard'),
          actions: [
            IconButton(
              icon: const Icon(Icons.settings_rounded),
              tooltip: 'Settings',
              onPressed: () => context.push(RoutePaths.settings),
            ),
          ],
        ),
        body: RefreshIndicator(
          onRefresh: () async {
            ref.invalidate(operatorDashboardStatsProvider);
            await _syncAlarms();
          },
          child: SingleChildScrollView(
            physics: const AlwaysScrollableScrollPhysics(),
            padding: const EdgeInsets.all(24),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                const AppUpdateBanner(),
              Card(
                color: AppColors.primaryContainer.withOpacity(0.4),
                margin: const EdgeInsets.only(bottom: 16),
                child: ListTile(
                  leading: const Icon(Icons.system_update_rounded, color: AppColors.primary, size: 32),
                  title: const Text('Check for App Updates', style: TextStyle(fontWeight: FontWeight.bold)),
                  subtitle: const Text('Tap to open GitHub Releases and download latest APK'),
                  trailing: const Icon(Icons.open_in_new_rounded),
                  onTap: () async {
                    final url = Uri.parse('https://github.com/sivaramaprans-debug/OperatorReadingMgmt./releases/latest');
                    try {
                      await launchUrl(url, mode: LaunchMode.externalApplication);
                    } catch (_) {}
                  },
                ),
              ),
              Text(
                'Welcome, ${operatorUser?.username ?? 'Operator'}',
                style: theme.textTheme.headlineMedium,
              ),
              const SizedBox(height: 32),
              AnimatedSwitcher(
                duration: const Duration(milliseconds: 300),
                child: statsAsync.when(
                  loading: () => const LoadingWidget(),
                  error: (e, _) => Center(child: Text('Error: $e')),
                  data: (stats) => Row(
                    children: [
                      Expanded(
                        child: _StatCard(
                          title: 'Assigned Devices',
                          value: stats.assignedDevices.toString(),
                          icon: Icons.precision_manufacturing_rounded,
                          color: AppColors.primary,
                        ),
                      ),
                      const SizedBox(width: 16),
                      Expanded(
                        child: _StatCard(
                          title: 'Readings Today',
                          value: stats.todayReadings.toString(),
                          icon: Icons.assignment_turned_in_rounded,
                          color: AppColors.secondary,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
              const SizedBox(height: 48),
              ElevatedButton.icon(
                icon: const Icon(Icons.add_rounded),
                label: const Text('Add New Reading'),
                style: ElevatedButton.styleFrom(
                  padding: const EdgeInsets.all(24),
                  textStyle: theme.textTheme.titleMedium,
                ),
                onPressed: () => context.push(RoutePaths.operatorReadingAdd),
              ),
              const SizedBox(height: 16),
              OutlinedButton.icon(
                icon: const Icon(Icons.history_rounded),
                label: const Text('View My Past Readings'),
                style: OutlinedButton.styleFrom(
                  padding: const EdgeInsets.all(24),
                  textStyle: theme.textTheme.titleMedium,
                ),
                onPressed: () => context.push(RoutePaths.operatorReadings),
              ),
              const SizedBox(height: 16),
              FilledButton.tonalIcon(
                icon: const Icon(Icons.assignment_outlined),
                label: const Text('Log Sheet (Work & Maintenance)'),
                style: FilledButton.styleFrom(
                  padding: const EdgeInsets.all(22),
                  textStyle: theme.textTheme.titleMedium,
                ),
                onPressed: () => context.push(RoutePaths.logSheets),
              ),
              const SizedBox(height: 16),
              OutlinedButton.icon(
                icon: const Icon(Icons.precision_manufacturing_outlined),
                label: const Text('Division Equipments & Nameplates'),
                style: OutlinedButton.styleFrom(
                  padding: const EdgeInsets.all(20),
                  textStyle: theme.textTheme.titleMedium,
                ),
                onPressed: () => context.push(RoutePaths.plantEquipments),
              ),
            ],
          ),
        ),
      ),
    ),
  );
}
}

class _StatCard extends StatelessWidget {
  const _StatCard({required this.title, required this.value, required this.icon, required this.color});
  final String title;
  final String value;
  final IconData icon;
  final Color color;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: color.withOpacity(0.1),
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: color.withOpacity(0.2)),
      ),
      child: Column(
        children: [
          Icon(icon, color: color, size: 32),
          const SizedBox(height: 12),
          Text(value, style: Theme.of(context).textTheme.headlineMedium?.copyWith(color: color, fontWeight: FontWeight.bold)),
          const SizedBox(height: 4),
          Text(title, style: Theme.of(context).textTheme.bodyMedium?.copyWith(fontWeight: FontWeight.w600), textAlign: TextAlign.center),
        ],
      ),
    );
  }
}
