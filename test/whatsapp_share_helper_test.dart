import 'dart:convert';
import 'package:flutter_test/flutter_test.dart';
import 'package:operator_reading_mgmt/core/utils/whatsapp_share_helper.dart';
import 'package:operator_reading_mgmt/database/repositories/supabase_devices_repository.dart';
import 'package:operator_reading_mgmt/database/repositories/supabase_meter_replacement_repository.dart';
import 'package:operator_reading_mgmt/database/repositories/supabase_readings_repository.dart';

void main() {
  group('WhatsAppShareHelper filter & title', () {
    test('triggers only for SMS Heat devices on heat readingType', () {
      expect(
        WhatsAppShareHelper.isSmsHeatReading(
          deviceName: 'SMS2',
          requiresHeatDay: true,
          readingType: 'heat',
        ),
        isTrue,
      );
      expect(
        WhatsAppShareHelper.isSmsHeatReading(
          deviceName: 'SMS 3',
          requiresHeatDay: true,
          readingType: 'heat',
        ),
        isTrue,
      );
      expect(
        WhatsAppShareHelper.isSmsHeatReading(
          deviceName: 'SMS4',
          requiresHeatDay: true,
          readingType: 'heat',
        ),
        isTrue,
      );
      // Excluded: day reading on SMS2
      expect(
        WhatsAppShareHelper.isSmsHeatReading(
          deviceName: 'SMS2',
          requiresHeatDay: true,
          readingType: 'day',
        ),
        isFalse,
      );
      // Excluded: non-heat SMS auxiliary devices like SMS 1 or ID FAN
      expect(
        WhatsAppShareHelper.isSmsHeatReading(
          deviceName: 'SMS 2 ID FAN1',
          requiresHeatDay: false,
          readingType: 'day',
        ),
        isFalse,
      );
      // Excluded: 132kv TOD
      expect(
        WhatsAppShareHelper.isSmsHeatReading(
          deviceName: '132kv',
          requiresHeatDay: false,
          readingType: 'tod',
        ),
        isFalse,
      );
    });

    test('normalizes SMS furnace display titles', () {
      expect(WhatsAppShareHelper.formatSmsDeviceTitle('SMS2'), 'SMS 2');
      expect(WhatsAppShareHelper.formatSmsDeviceTitle('SMS 3'), 'SMS 3');
      expect(WhatsAppShareHelper.formatSmsDeviceTitle('SMS4'), 'SMS 4');
    });
  });

  group('WhatsAppShareHelper message card formatting', () {
    test('formats SMS 2 heat card with factor 625 and 1000', () {
      final sms2 = SupabaseDevice(
        id: 'dev-sms2',
        name: 'SMS2',
        multiplicationFactor: 625.0,
        matrix: 'KWH,KVAH,KWHLT,KW,MF VOLTAGE,FREQUENCY,PF',
        dayMatrix: 'KWH,KVAH,KWHLT,PF',
        requiresHeatDay: true,
        heatUnitFactors: jsonEncode({
          'KWH': 625.0,
          'KVAH': 625.0,
          'KWHLT': 1000.0,
          'KW': 1.0,
          'MF VOLTAGE': 1.0,
          'FREQUENCY': 1.0,
          'PF': 1.0,
        }),
        dayUnitFactors: '{}',
        isActive: true,
        createdAt: 0,
      );

      final prevDt = DateTime(2026, 12, 26, 4, 35);
      final prev = SupabaseReading(
        id: 'r-prev',
        operatorId: 'op-sms2',
        deviceId: 'dev-sms2',
        readingDate: prevDt.toUtc().millisecondsSinceEpoch,
        readingType: 'heat',
        heatNumber: '9',
        readingValues: jsonEncode({
          'KWH': 602161.0,
          'KVAH': 644106.0,
          'KWHLT': 2387.3,
          'KW': 4000.0,
          'MF VOLTAGE': 3106.0,
          'FREQUENCY': 510.0,
          'PF': 0.9,
        }),
        createdAt: prevDt.toUtc().millisecondsSinceEpoch,
      );

      final curDt = DateTime(2026, 12, 26, 7, 55);
      final msg = WhatsAppShareHelper.buildSmsHeatMessage(
        device: sms2,
        heatNumber: '10',
        readingDateTime: curDt,
        currentValues: const {
          'KWH': 602180.0,
          'KVAH': 644126.0,
          'KWHLT': 2388.2,
          'KW': 3875.0,
          'MF VOLTAGE': 3011.0,
          'FREQUENCY': 525.0,
          'PF': 0.95,
        },
        prevReading: prev,
      );

      expect(msg, contains('⚡ *SMS 2 — HEAT REPORT*'));
      expect(msg, contains('*Heat No :* 10'));
      expect(msg, contains('*Time :* 26 Dec 2026, 07:55 hrs'));
      expect(msg, contains('*F/C Unit :* 11,875 kWh'));
      expect(msg, contains('*KWH LT Unit :* 900 Units'));
      expect(msg, contains('*Power (KW) :* 3,875 kW'));
      expect(msg, contains('*Frequency :* 525 Hz'));
      expect(msg, contains('*MF Voltage :* 3,011 V'));
      expect(msg, contains('*PF :* 0.950'));
    });

    test('rounds floating point subtraction cleanly for SMS 3 KWHLT', () {
      final sms3 = SupabaseDevice(
        id: 'dev-sms3',
        name: 'SMS 3',
        multiplicationFactor: 1.0,
        matrix: 'KWH,KVAH,KWHLT,KW,MF VOLTAGE,FREQUENCY,PF',
        dayMatrix: 'KWH,KVAH,KWHLT,PF',
        requiresHeatDay: true,
        heatUnitFactors: jsonEncode({
          'KWH': 1.0,
          'KVAH': 1.0,
          'KWHLT': 1000.0,
          'KW': 1.0,
          'MF VOLTAGE': 1.0,
          'FREQUENCY': 1.0,
          'PF': 1.0,
        }),
        dayUnitFactors: '{}',
        isActive: true,
        createdAt: 0,
      );

      final prevDt = DateTime(2026, 12, 26, 6, 10);
      final prev = SupabaseReading(
        id: 'r-prev',
        operatorId: 'op-sms3',
        deviceId: 'dev-sms3',
        readingDate: prevDt.toUtc().millisecondsSinceEpoch,
        readingType: 'heat',
        heatNumber: '1',
        readingValues: jsonEncode({
          'KWH': 258968768.0,
          'KVAH': 286815360.0,
          'KWHLT': 1152.8,
        }),
        createdAt: prevDt.toUtc().millisecondsSinceEpoch,
      );

      final curDt = DateTime(2026, 12, 26, 9, 0);
      final msg = WhatsAppShareHelper.buildSmsHeatMessage(
        device: sms3,
        heatNumber: '2',
        readingDateTime: curDt,
        currentValues: const {
          'KWH': 258979152.0,
          'KVAH': 286826176.0,
          'KWHLT': 1153.2,
          'KW': 4372.0,
          'MF VOLTAGE': 3552.0,
          'FREQUENCY': 560.0,
          'PF': 0.96,
        },
        prevReading: prev,
      );

      expect(msg, contains('⚡ *SMS 3 — HEAT REPORT*'));
      expect(msg, contains('*F/C Unit :* 10,384 kWh'));
      expect(msg, contains('*KWH LT Unit :* 400 Units'));
      expect(msg, contains('*PF :* 0.960'));
    });

    test('handles missing previous reading gracefully', () {
      const sms4 = SupabaseDevice(
        id: 'dev-sms4',
        name: 'SMS4',
        multiplicationFactor: 1.0,
        matrix: 'KWH,KVAH,KWHLT,MF VOLTAGE,FREQUENCY,KW,PF',
        dayMatrix: 'KWH,KVAH,KWHLT,PF',
        requiresHeatDay: true,
        heatUnitFactors: '{}',
        dayUnitFactors: '{}',
        isActive: true,
        createdAt: 0,
      );

      final msg = WhatsAppShareHelper.buildSmsHeatMessage(
        device: sms4,
        heatNumber: '1',
        readingDateTime: DateTime(2026, 12, 26, 8, 30),
        currentValues: const {
          'KWH': 100.0,
          'KVAH': 110.0,
          'KWHLT': 50.0,
          'KW': 4100.0,
          'FREQUENCY': 520.0,
          'MF VOLTAGE': 3200.0,
          'PF': 0.95,
        },
      );

      expect(msg, contains('⚡ *SMS 4 — HEAT REPORT*'));
      expect(msg, contains('*F/C Unit :* -'));
      expect(msg, contains('*KWH LT Unit :* -'));
      expect(msg, contains('*Power (KW) :* 4,100 kW'));
    });

    test('ignores meter replacements belonging to other devices for SMS2 MF and PF', () {
      final sms2 = SupabaseDevice(
        id: 'dev-sms2',
        name: 'SMS2',
        multiplicationFactor: 625.0,
        matrix: 'KWH,KVAH,KWHLT,KW,MF VOLTAGE,FREQUENCY,PF',
        dayMatrix: 'KWH,KVAH,KWHLT,PF',
        requiresHeatDay: true,
        heatUnitFactors: jsonEncode({
          'KWH': 625.0,
          'KVAH': 625.0,
          'KWHLT': 1000.0,
          'KW': 1.0,
          'MF VOLTAGE': 1.0,
          'FREQUENCY': 1.0,
          'PF': 1.0,
        }),
        dayUnitFactors: '{}',
        isActive: true,
        createdAt: 0,
      );

      final prevDt = DateTime(2027, 1, 1, 8, 35);
      final prev = SupabaseReading(
        id: 'r-h6',
        operatorId: 'op-sms2',
        deviceId: 'dev-sms2',
        readingDate: prevDt.toUtc().millisecondsSinceEpoch,
        readingType: 'heat',
        heatNumber: '6',
        readingValues: jsonEncode({
          'KWH': 602970.0,
          'KVAH': 644964.0,
          'KWHLT': 2424.3,
        }),
        createdAt: prevDt.toUtc().millisecondsSinceEpoch,
      );

      final otherDeviceReplacements = [
        SupabaseMeterReplacement(
          id: 'rep-cooler',
          deviceId: 'dev-cooler-dd-2',
          replacementDate: DateTime(2026, 12, 29, 22, 0).toUtc().millisecondsSinceEpoch,
          businessDayMs: DateTime(2026, 12, 29).toUtc().millisecondsSinceEpoch,
          oldMeterFinalValues: jsonEncode({'KWH': 65815.1}),
          oldMeterFactors: jsonEncode({'KWH': 1.0}),
          newMeterInitialValues: jsonEncode({'KWH': 0.01}),
          newMeterFactors: jsonEncode({'KWH': 1.0}),
          createdAt: 0,
        ),
        SupabaseMeterReplacement(
          id: 'rep-water',
          deviceId: 'dev-sid-domestic',
          replacementDate: DateTime(2026, 6, 22, 7, 55).toUtc().millisecondsSinceEpoch,
          businessDayMs: DateTime(2026, 6, 21).toUtc().millisecondsSinceEpoch,
          oldMeterFinalValues: jsonEncode({'LTRS': 16370.49}),
          oldMeterFactors: jsonEncode({'LTRS': 1000.0}),
          newMeterInitialValues: jsonEncode({'LTRS': 1.783}),
          newMeterFactors: jsonEncode({'LTRS': 1000.0}),
          createdAt: 0,
        ),
      ];

      final msg = WhatsAppShareHelper.buildSmsHeatMessage(
        device: sms2,
        heatNumber: '7',
        readingDateTime: DateTime(2027, 1, 1, 12, 15),
        currentValues: const {
          'KWH': 602988.0,
          'KVAH': 644983.0,
          'KWHLT': 2425.1,
          'KW': 3750.0,
          'MF VOLTAGE': 2988.0,
          'FREQUENCY': 420.0,
          'PF': 0.947,
        },
        prevReading: prev,
        replacements: otherDeviceReplacements,
      );

      expect(msg, contains('*F/C Unit :* 11,250 kWh'));
      expect(msg, contains('*KWH LT Unit :* 800 Units'));
      expect(msg, contains('*PF :* 0.947'));
    });
  });
}
