import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:intl/intl.dart';
import 'package:url_launcher/url_launcher.dart';
import '../../database/repositories/supabase_devices_repository.dart';
import '../../database/repositories/supabase_meter_replacement_repository.dart';
import '../../database/repositories/supabase_readings_repository.dart';
import 'reading_calculation_utils.dart';

/// Builds pre-formatted WhatsApp summaries for selected readings (currently
/// SMS 2 / SMS 3 / SMS 4 Heat readings) and opens WhatsApp for 1-tap group send.
abstract final class WhatsAppShareHelper {
  /// True only for SMS furnace Heat readings (`requiresHeatDay` + name contains `SMS`).
  static bool isSmsHeatReading({
    required String deviceName,
    required bool requiresHeatDay,
    required String readingType,
  }) {
    if (readingType.trim().toLowerCase() != 'heat') return false;
    if (!requiresHeatDay) return false;
    return deviceName.toUpperCase().contains('SMS');
  }

  /// Normalizes furnace display names like `SMS2` / `SMS 3` / `SMS4` -> `SMS 2` / `SMS 3` / `SMS 4`.
  static String formatSmsDeviceTitle(String deviceName) {
    final trimmed = deviceName.trim();
    final match = RegExp(r'^SMS\s*(\d+)(.*)$', caseSensitive: false).firstMatch(trimmed);
    if (match != null) {
      final numPart = match.group(1) ?? '';
      final rest = (match.group(2) ?? '').trim();
      return rest.isEmpty ? 'SMS $numPart' : 'SMS $numPart $rest';
    }
    return trimmed;
  }

  static double? _lookupValue(Map<String, double> map, List<String> candidates) {
    for (final c in candidates) {
      if (map.containsKey(c)) return map[c];
    }
    final upperMap = <String, double>{};
    for (final e in map.entries) {
      upperMap[e.key.trim().toUpperCase()] = e.value;
    }
    for (final c in candidates) {
      final key = c.trim().toUpperCase();
      if (upperMap.containsKey(key)) return upperMap[key];
    }
    return null;
  }

  static String _formatNumber(double? value, {int maxDecimals = 2, String unitSuffix = ''}) {
    if (value == null) return '-';
    final clean = value.abs() < 0.0005 ? 0.0 : value;
    final pattern = maxDecimals <= 0 ? '#,##0' : '#,##0.${'#' * maxDecimals}';
    final formatted = NumberFormat(pattern).format(clean);
    return unitSuffix.isEmpty ? formatted : '$formatted $unitSuffix';
  }

  static String _formatPf(double? value) {
    if (value == null) return '-';
    final clean = value.abs() < 0.0005 ? 0.0 : value;
    return clean.toStringAsFixed(3);
  }

  /// Builds the formatted WhatsApp Heat Report card for SMS 2 / 3 / 4.
  static String buildSmsHeatMessage({
    required SupabaseDevice device,
    required String heatNumber,
    required DateTime readingDateTime,
    required Map<String, double> currentValues,
    SupabaseReading? prevReading,
    List<SupabaseMeterReplacement> replacements = const [],
  }) {
    final currentDateMs = readingDateTime.toUtc().millisecondsSinceEpoch;
    final prevValues = prevReading != null
        ? ReadingCalculationUtils.parseValues(prevReading.readingValues)
        : <String, double>{};
    final prevDateMs = prevReading?.readingDate;
    final deviceReplacements =
        replacements.where((r) => r.deviceId == device.id).toList();

    double? calcCons(List<String> unitCandidates, String canonicalUnit) {
      final cur = _lookupValue(currentValues, unitCandidates);
      final prev = _lookupValue(prevValues, unitCandidates);
      if (cur == null || prev == null || prevDateMs == null) return null;
      return ReadingCalculationUtils.calculateReadingConsumption(
        currentReading: cur,
        currentDateMs: currentDateMs,
        prevReading: prev,
        prevDateMs: prevDateMs,
        unit: canonicalUnit,
        readingType: 'heat',
        currentDeviceMf: device.multiplicationFactor,
        dayUnitFactorsJson: device.dayUnitFactors,
        heatUnitFactorsJson: device.heatUnitFactors,
        replacements: deviceReplacements,
      ).consumption;
    }

    final fcCons = calcCons(['KWH'], 'KWH');
    final kvahCons = calcCons(['KVAH'], 'KVAH');
    final kwhLtCons = calcCons(['KWHLT', 'KWH LT'], 'KWHLT');

    final kw = _lookupValue(currentValues, ['KW']);
    final frequency = _lookupValue(currentValues, ['FREQUENCY', 'FREQ']);
    final mfVoltage = _lookupValue(currentValues, ['MF VOLTAGE', 'MF_VOLTAGE', 'VOLTAGE']);
    final directPf = _lookupValue(currentValues, ['PF']);
    final pf = (fcCons != null && kvahCons != null && kvahCons > 0)
        ? (fcCons / kvahCons)
        : directPf;

    final title = formatSmsDeviceTitle(device.name);
    final timeStr = '${DateFormat('dd MMM yyyy, HH:mm').format(readingDateTime)} hrs';
    final heatStr = heatNumber.trim().isEmpty ? '-' : heatNumber.trim();

    return [
      '⚡ *$title — HEAT REPORT*',
      '━━━━━━━━━━━━━━━━━━━━',
      '*Heat No :* $heatStr',
      '*Time :* $timeStr',
      '',
      '• *F/C Unit :* ${_formatNumber(fcCons, unitSuffix: 'kWh')}',
      '• *KWH LT Unit :* ${_formatNumber(kwhLtCons, unitSuffix: 'Units')}',
      '• *Power (KW) :* ${_formatNumber(kw, unitSuffix: 'kW')}',
      '• *Frequency :* ${_formatNumber(frequency, unitSuffix: 'Hz')}',
      '• *MF Voltage :* ${_formatNumber(mfVoltage, unitSuffix: 'V')}',
      '• *PF :* ${_formatPf(pf)}',
      '━━━━━━━━━━━━━━━━━━━━',
    ].join('\n');
  }

  /// Launches WhatsApp with [message] pre-filled so the operator can pick a group and send in 1 tap.
  /// Returns `true` if WhatsApp (or `wa.me`) was opened externally.
  static Future<bool> launchWhatsAppText(String message) async {
    final encoded = Uri.encodeComponent(message);
    final nativeUri = Uri.parse('whatsapp://send?text=$encoded');
    try {
      final launched = await launchUrl(nativeUri, mode: LaunchMode.externalApplication);
      if (launched) return true;
    } catch (_) {}

    final webUri = Uri.https('wa.me', '/', {'text': message});
    try {
      return await launchUrl(webUri, mode: LaunchMode.externalApplication);
    } catch (_) {
      return false;
    }
  }

  /// Opens WhatsApp immediately; if launching WhatsApp fails on this device,
  /// shows a fallback dialog allowing the operator to copy the formatted report.
  static Future<void> openWhatsAppWithFallback(
    BuildContext context, {
    required String message,
    required String deviceTitle,
  }) async {
    final opened = await launchWhatsAppText(message);
    if (opened || !context.mounted) return;

    await showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        icon: const Icon(Icons.share_rounded, color: Colors.green, size: 34),
        title: Text('$deviceTitle Heat Report'),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              const Text(
                'Could not open WhatsApp automatically on this device. Copy the report below and paste it in your WhatsApp group:',
                style: TextStyle(fontSize: 13),
              ),
              const SizedBox(height: 12),
              Container(
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: Theme.of(ctx).colorScheme.surfaceContainerHighest.withValues(alpha: 0.5),
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(color: Colors.grey.shade300),
                ),
                child: SelectableText(
                  message,
                  style: const TextStyle(fontSize: 12.5, height: 1.4),
                ),
              ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('Close'),
          ),
          ElevatedButton.icon(
            icon: const Icon(Icons.copy_rounded, size: 18),
            label: const Text('Copy Report'),
            onPressed: () async {
              await Clipboard.setData(ClipboardData(text: message));
              if (ctx.mounted) {
                Navigator.pop(ctx);
                ScaffoldMessenger.of(ctx).showSnackBar(
                  const SnackBar(content: Text('Heat report copied to clipboard.')),
                );
              }
            },
          ),
        ],
      ),
    );
  }

  /// Shows a compact prompt (used after editing an SMS Heat reading) with a 1-tap Send to WhatsApp action.
  static Future<void> promptSendUpdatedReport(
    BuildContext context, {
    required String message,
    required String deviceTitle,
  }) async {
    if (!context.mounted) return;
    final sendNow = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        icon: const Icon(Icons.chat_rounded, color: Color(0xFF25D366), size: 34),
        title: Text('Send Updated $deviceTitle Report?'),
        content: SingleChildScrollView(
          child: Container(
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              color: const Color(0xFFDCF8C6).withValues(alpha: 0.45),
              borderRadius: BorderRadius.circular(10),
              border: Border.all(color: const Color(0xFF25D366).withValues(alpha: 0.45)),
            ),
            child: SelectableText(
              message,
              style: const TextStyle(fontSize: 12.5, height: 1.4),
            ),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Skip'),
          ),
          ElevatedButton.icon(
            style: ElevatedButton.styleFrom(
              backgroundColor: const Color(0xFF25D366),
              foregroundColor: Colors.white,
            ),
            icon: const Icon(Icons.send_rounded, size: 18),
            label: const Text('Open WhatsApp'),
            onPressed: () => Navigator.pop(ctx, true),
          ),
        ],
      ),
    );
    if (sendNow == true && context.mounted) {
      await openWhatsAppWithFallback(context, message: message, deviceTitle: deviceTitle);
    }
  }
}
