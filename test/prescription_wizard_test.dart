import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:malva_mental_health/src/models.dart';
import 'package:malva_mental_health/src/screens/portal/e_prescription_screen.dart';
import 'package:malva_mental_health/src/services/malva_api_client.dart';
import 'package:malva_mental_health/src/theme.dart';
import 'package:malva_mental_health/src/time/wib.dart';

void main() {
  setUpAll(() async {
    await (FontLoader('Roboto')
          ..addFont(rootBundle.load('assets/fonts/roboto-regular.ttf'))
          ..addFont(rootBundle.load('assets/fonts/roboto-bold.ttf')))
        .load();
    await (FontLoader('MaterialIcons')
          ..addFont(rootBundle.load('fonts/MaterialIcons-Regular.otf')))
        .load();
    await (FontLoader('packages/cupertino_icons/CupertinoIcons')
          ..addFont(rootBundle
              .load('packages/cupertino_icons/assets/CupertinoIcons.ttf')))
        .load();
  });
  for (final status in ['issued', 'draft']) {
    testWidgets(
        'professional edit updates only the selected $status prescription item',
        (tester) async {
      final item = BackendEPrescriptionItem(
        id: 'item-1',
        medicationId: 'med-1',
        name: 'Injeksi terjadwal',
        dosage: '10 mg',
        frequency: 'Setiap 2 bulan',
        form: 'Injeksi',
        currentStock: 14,
        remainingStock: 9,
        alertBelow: 1,
        unitsPerDay: 2,
        schedule: MedicationSchedule(
          times: const ['14:30'],
          weekdays: const [1, 2, 3, 4, 5, 6, 7],
          startAt: wibFromParts(2025, 12, 31, 14, 30),
          intervalMonths: 2,
          unitsPerDose: 2,
          refillEnabled: false,
        ),
      );
      const peer = BackendEPrescriptionItem(
        id: 'item-2',
        name: 'Obat kedua',
        dosage: '5 mg',
        frequency: '1x sehari',
      );
      final prescription = BackendEPrescription(
        id: 'rx1',
        professionalId: 'pro',
        patientId: 'p1',
        instructions: 'Instruksi umum',
        notes: 'Catatan klinis',
        diagnosis: 'Diagnosis',
        signatureData: const {},
        qrToken: 'sealed',
        status: status,
        items: [item, peer],
      );
      http.Request? request;
      final api = MalvaApiClient(
        baseUrl: 'https://backend.test',
        httpClient: MockClient((r) async {
          request = r;
          return http.Response('{"prescription":{"id":"rx1"}}', 200);
        }),
      );
      await tester.pumpWidget(ProviderScope(
        child: MaterialApp(
          home: EPrescriptionFormScreen(
            apiClient: api,
            session: const AuthSession(
              role: UserRole.professional,
              identifier: 'pro',
              displayName: 'Dokter',
              accessToken: 'token',
            ),
            prescription: prescription,
          ),
        ),
      ));
      expect(find.text('Detail Obat'), findsOneWidget);
      expect(find.text('Pilih pasien'), findsNothing);
      await tester.enterText(find.byKey(const Key('rx-name')), 'Nama baru');
      await tester.tap(find.byKey(const Key('rx-next')));
      await tester.pumpAndSettle();
      expect(find.text('Atur Rutinitas'), findsOneWidget);
      expect(find.text('9 dosis'), findsOneWidget);
      await tester.tap(find.text('Simpan Obat ke Resep'));
      await tester.pumpAndSettle();
      expect(request?.method, 'PUT');
      expect(request?.url.path, '/v1/e-prescriptions/rx1');
      final data = jsonDecode(request!.body) as Map<String, dynamic>;
      expect(data['patient_id'], 'p1');
      expect(data['status'], status);
      expect(data['diagnosis'], prescription.diagnosis);
      expect(data['notes'], prescription.notes);
      expect(data['instructions'], prescription.instructions);
      expect(data['items'], [
        {...item.toJson(), 'name': 'Nama baru'},
        peer.toJson(),
      ]);
    });
  }

  for (final variant in [
    for (final mode in [
      '1x',
      '2x',
      '3x',
      'flexible',
      'hours',
      'days',
      'weeks',
      'months',
      'precision',
      'weekdays'
    ])
      (mode: mode, narrow: false),
    (mode: 'flexible', narrow: true),
    (mode: 'precision', narrow: true),
  ]) {
    final mode = variant.mode;
    testWidgets(
        'prescription reference flow persists $mode routine and refill stock ${variant.narrow ? 'at320px and large text' : ''}',
        (tester) async {
      tester.view.physicalSize =
          variant.narrow ? const Size(320, 800) : const Size(393, 925);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final capture = GlobalKey();
      Map<String, dynamic>? sent;
      final api = MalvaApiClient(
          baseUrl: 'https://backend.test',
          httpClient: MockClient((r) async {
            sent = jsonDecode(r.body) as Map<String, dynamic>;
            return http.Response(
                jsonEncode({
                  'prescription': {'id': 'rx1'}
                }),
                201);
          }));
      await tester.pumpWidget(ProviderScope(
          child: MaterialApp(
              theme: buildMalvaTheme(),
              builder: (context, child) => MediaQuery(
                  data: MediaQuery.of(context).copyWith(
                      textScaler: TextScaler.linear(variant.narrow ? 1.5 : 1)),
                  child: RepaintBoundary(key: capture, child: child)),
              home: EPrescriptionFormScreen(
                apiClient: api,
                session: const AuthSession(
                    role: UserRole.professional,
                    identifier: 'pro',
                    displayName: 'Dokter',
                    accessToken: 'token'),
                preselectedPatientId: 'p1',
                links: const [
                  BackendPatientProfessionalLink(
                      patientId: 'p1',
                      professionalUserId: 'pro',
                      professionalId: 'pro',
                      patientDisplayName: 'Ami',
                      professionalDisplayName: 'Dokter',
                      status: 'active')
                ],
              ))));
      Future<void> screenshot(String name) async {
        expect(tester.takeException(), isNull);
        final output = Platform.environment['MALVA_RX_QA'];
        if (output == null) return;
        debugDisableShadows = false;
        await tester.pump();
        try {
          await tester.runAsync(() async {
            final boundary = capture.currentContext!.findRenderObject()
                as RenderRepaintBoundary;
            final image = await boundary.toImage(pixelRatio: 2);
            final bytes =
                await image.toByteData(format: ui.ImageByteFormat.png);
            await File(
                    '$output/${variant.narrow ? 'narrow-' : ''}$mode-$name.png')
                .writeAsBytes(bytes!.buffer.asUint8List());
            image.dispose();
          });
        } finally {
          debugDisableShadows = true;
        }
      }

      Future<void> next() async {
        final button = find.byKey(const Key('rx-next'));
        await tester.ensureVisible(button);
        await tester.tap(button);
        await tester.pumpAndSettle();
      }

      await tester.runAsync(() async {
        for (final asset in [
          'pill',
          'tablet',
          'capsule',
          'syrup',
          'injection'
        ]) {
          await precacheImage(AssetImage('assets/prescription/$asset.png'),
              tester.element(find.byType(EPrescriptionFormScreen)));
        }
      });
      await tester.pumpAndSettle();
      expect(find.text('Stok obat yang diberikan'), findsNothing);
      expect(find.byKey(const Key('rx-stock')), findsNothing);
      await next();
      expect(find.text('Nama obat tidak boleh kosong.'), findsOneWidget);
      await tester.enterText(find.byKey(const Key('rx-name')), 'Aripiprazole');
      await next();
      expect(find.textContaining('Dosis harus lebih dari 0'), findsOneWidget);
      await tester.enterText(find.byKey(const Key('rx-dose')), '10');
      await tester.enterText(
          find.byKey(const Key('rx-notes')), 'Sesudah makan.');
      FocusManager.instance.primaryFocus?.unfocus();
      await tester.pumpAndSettle();
      await screenshot('detail');
      await next();
      expect(find.text('Atur Rutinitas'), findsOneWidget);
      if (!variant.narrow) {
        tester.view.physicalSize = Size(
            393,
            switch (mode) {
              '1x' => 839,
              '2x' => 827,
              '3x' => 824,
              'flexible' => 823,
              'hours' || 'days' => 997,
              'precision' => 924,
              _ => 920
            });
        await tester.pumpAndSettle();
      }

      Future<void> tapText(String text) async {
        final target = find.text(text).hitTestable().last;
        final visible = find.text(text).evaluate().length > 1
            ? target
            : find.text(text).first;
        await tester.ensureVisible(visible);
        await tester.pumpAndSettle();
        await tester.tap(visible);
        await tester.pumpAndSettle();
      }

      if (mode == '1x' || mode == '2x' || mode == '3x') {
        await tapText('$mode sehari');
      } else if (mode == 'flexible') {
        await tapText('Fleksibel (Bila perlu)');
      } else if (['hours', 'days', 'weeks', 'months'].contains(mode)) {
        await tapText('Pola Berkala');
        if (mode == 'days') await tapText('Tiap X hari');
        if (mode == 'weeks') {
          await tapText('Tiap X minggu');
          await tapText('Ingatkan setiap');
          expect(find.text('4 minggu'), findsOneWidget);
          await screenshot('interval');
          await tapText('2 minggu');
        }
        if (mode == 'months') await tapText('Tiap X bulan');
      } else if (mode == 'precision') {
        await tapText('Frekuensi Tinggi');
      } else {
        for (final d in ['Rab', 'Kam']) {
          await tapText(d);
        }
      }
      expect(
          find.text('Hari Konsumsi'),
          ['flexible', 'hours', 'days', 'weeks', 'months'].contains(mode)
              ? findsNothing
              : findsOneWidget);
      if (!variant.narrow) {
        tester.view.physicalSize = const Size(393, 1240);
        await tester.pumpAndSettle();
      }
      await screenshot('routine');
      await tapText('Ubah');
      expect(find.text('Sesuaikan Jam & Stok'), findsOneWidget);
      expect(find.text('Tambah Jam'),
          mode == 'flexible' ? findsNothing : findsOneWidget);
      await screenshot('sheet');
      if (mode == 'precision' && !variant.narrow) {
        await tapText('30 pil');
        expect(find.text('Stok saat ini (pil)'), findsOneWidget);
        await screenshot('stock');
        await tapText('Batal');
        await tapText('3 pil');
        expect(find.text('Batas minimum (pil)'), findsOneWidget);
        await screenshot('threshold');
        await tapText('Batal');
        await tapText('1 pil');
        expect(find.text('Takaran minum (pil)'), findsOneWidget);
        await screenshot('dose');
        await tester.tap(find.byTooltip('Kurangi jumlah'));
        await tapText('Simpan');
      }
      await tapText('Terapkan Perubahan');
      await next();
      expect(sent, isNotNull);
      final item = (sent!['items'] as List).single as Map;
      expect(item['form'], 'Tablet');
      expect(item['current_stock'], 30);
      expect(item['alert_below'], 3);
      final schedule = item['schedule'] as Map;
      expect(schedule['units_per_dose'], 1);
      if (mode == 'precision' && !variant.narrow) {
        expect(schedule['dose_amounts'], {'22:00': 0.5});
      }
      expect(schedule['start_at'], endsWith('+07:00'));
      expect(
          schedule['times'],
          switch (mode) {
            '2x' => ['08:00', '20:00'],
            '3x' => ['08:00', '14:00', '20:00'],
            'precision' => ['06:00', '12:00', '18:00', '22:00'],
            'weekdays' => ['08:00'],
            'flexible' => <String>[],
            _ => ['08:00']
          });
      expect(schedule['interval_hours'], mode == 'hours' ? 8 : 0);
      expect(
          schedule['interval_days'],
          mode == 'days'
              ? 8
              : mode == 'weeks'
                  ? 14
                  : 0);
      expect(schedule['interval_months'], mode == 'months' ? 8 : 0);
      expect(schedule['refill_enabled'], true);
      expect(
          schedule['weekdays'],
          mode == 'weekdays'
              ? [1, 2, 5, 6, 7]
              : mode == 'weeks'
                  ? [parseWibStored(schedule['start_at'] as String)!.weekday]
                  : [1, 2, 3, 4, 5, 6, 7]);
      if (mode == 'flexible') {
        expect(schedule['start_at'], contains('T00:00:00'));
        final med = BackendMedication.fromJson({
          'id': 'm1',
          'name': 'Aripiprazole',
          'current_stock': 30,
          'alert_below': 3,
          'schedule': schedule,
          'reminder_time': ''
        }).toMedication();
        expect(med.reminders, isEmpty);
        expect(med.schedule!.label, 'Fleksibel • tanpa jam minum');
      }
    });
  }
}
