import 'dart:async';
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
import 'package:malva_mental_health/src/providers/providers.dart';
import 'package:malva_mental_health/src/screens/portal/e_prescription_screen.dart';
import 'package:malva_mental_health/src/screens/portal/prescription_widgets.dart';
import 'package:malva_mental_health/src/screens/portal/prescription_editor_screen.dart';
import 'package:malva_mental_health/src/services/malva_api_client.dart';
import 'package:malva_mental_health/src/theme.dart';

const pro = AuthSession(
    role: UserRole.professional,
    identifier: 'pro',
    backendUserId: 'pro',
    displayName: 'Dokter',
    accessToken: 'token');
Map<String, dynamic> item() => {
      'id': 'i1',
      'medication_id': 'm1',
      'name': 'Sertraline',
      'dosage': '50 mg',
      'form': 'Tablet',
      'unit': 'mg',
      'frequency': '1x pagi',
      'days': 30,
      'units_per_day': 1,
      'current_stock': 30,
      'remaining_stock': 27,
      'alert_below': 3,
      'schedule': {
        'times': ['08:00'],
        'weekdays': [1, 2, 3, 4, 5, 6, 7],
        'start_at': '2026-11-10T08:00:00+07:00',
        'units_per_dose': 1,
        'interval_hours': 0,
        'interval_days': 0,
        'refill_enabled': true,
        'relation_to_meal': 'Sesudah makan',
        'instructions': 'Diminum rutin',
        'custom_preserved': 'original'
      }
    };
Map<String, dynamic> rx(String id, String status) => {
      'id': id,
      'professional_id': 'pro',
      'patient_id': 'p1',
      'diagnosis': 'F41.1',
      'notes': 'Evaluasi tidur',
      'instructions': 'Instruksi umum',
      'signature_data': {'str_number': 'STR123'},
      'qr_token': status == 'issued' ? 'RX-REAL-TOKEN-$id' : '',
      'status': status,
      'created_at': '2026-11-10T14:20:00+07:00',
      'items': [item()]
    };
void main() {
  setUpAll(() async {
    if (Platform.environment['MALVA_RX_QA'] == null) return;
    await (FontLoader('Roboto')
          ..addFont(rootBundle.load('assets/fonts/roboto-regular.ttf'))
          ..addFont(rootBundle.load('assets/fonts/roboto-bold.ttf')))
        .load();
    await (FontLoader('MaterialIcons')
          ..addFont(rootBundle.load('fonts/MaterialIcons-Regular.otf')))
        .load();
  });
  testWidgets('new prescription publishes two draft medicines in one QR',
      (tester) async {
    tester.view.physicalSize = const Size(393, 840);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    List<dynamic>? published;
    final api = MalvaApiClient(
      baseUrl: 'https://backend.test',
      httpClient: MockClient((request) async {
        if (request.method == 'POST') {
          final body = jsonDecode(request.body) as Map<String, dynamic>;
          expect(body['patient_id'], 'p1');
          published = body['items'] as List;
          return http.Response(
              jsonEncode({
                'prescription': {
                  ...rx('published', 'issued'),
                  'items': published,
                }
              }),
              201);
        }
        return http.Response(
            jsonEncode(switch (request.url.path) {
              '/v1/patient-professional-links' => {
                  'links': [
                    {
                      'patient_id': 'p1',
                      'patient_display_name': 'Pasien Uji',
                      'professional_user_id': 'pro',
                      'status': 'active'
                    },
                  ]
                },
              '/v1/credentials/me' => {
                  'credential': {
                    'specialization': 'Sp.KJ',
                    'verification_status': 'VERIFIED',
                  }
                },
              _ => {
                  'prescriptions': [
                    rx('rx1', 'issued'),
                    rx('rx2', 'issued'),
                    rx('rx3', 'issued')
                  ]
                },
            }),
            200);
      }),
    );
    final capture = GlobalKey();
    await tester.pumpWidget(ProviderScope(
        child: MaterialApp(
      theme: buildMalvaTheme(),
      builder: (_, child) => RepaintBoundary(key: capture, child: child),
      home: EPrescriptionScreen(session: pro, apiClient: api),
    )));
    Future<void> snapshot(String name) async {
      expect(tester.takeException(), isNull);
      final folder = Platform.environment['MALVA_RX_QA'];
      if (folder == null) return;
      await tester.runAsync(() async {
        final boundary =
            capture.currentContext!.findRenderObject() as RenderRepaintBoundary;
        final bitmap = await boundary.toImage(pixelRatio: 2);
        final bytes = await bitmap.toByteData(format: ui.ImageByteFormat.png);
        await File('$folder/$name.png')
            .writeAsBytes(bytes!.buffer.asUint8List());
        bitmap.dispose();
      });
    }

    Future<void> tap(String label) async {
      final target = find.text(label).first;
      await tester.ensureVisible(target);
      await tester.pumpAndSettle();
      await tester.tap(target);
      await tester.pumpAndSettle();
    }

    Future<void> enter(String name, String dose,
        {bool periodic = false}) async {
      expect(find.text('Detail Obat'), findsOneWidget);
      expect(find.text('Pasien Uji'), findsNothing);
      await tester.enterText(find.byKey(const Key('rx-name')), name);
      await tester.enterText(find.byKey(const Key('rx-dose')), dose);
      if (periodic) await tap('Injeksi');
      await tap('Lanjut Atur Rutinitas');
      if (periodic) {
        await tap('Pola Berkala');
        await tap('Tiap X bulan');
      } else {
        await tap('Frekuensi Tinggi');
      }
      await tap('Simpan Obat ke Resep');
    }

    await tester.pumpAndSettle();
    await snapshot('02-prescription-list');
    await tap('Resep Baru');
    expect(find.text('Buat Resep Baru'), findsOneWidget);
    expect(
        tester
            .widget<FilledButton>(find.ancestor(
              of: find.text('Terbitkan Resep (0 Obat)'),
              matching: find.byType(FilledButton),
            ))
            .onPressed,
        isNull);
    await snapshot('03-empty-draft');
    await tap('Tambah Obat Pertama');
    await enter('Obat Uji A', '500');
    expect(published, isNull);
    await snapshot('14-one-item');
    await tap('Tambah Obat Lain');
    await enter('Obat Uji B', '100', periodic: true);
    await snapshot('15-two-items');
    await tap('Terbitkan Resep (2 Obat)');
    expect(published, hasLength(2));
    expect(find.text('DETAIL E-PRESCRIPTION'), findsOneWidget);
    expect(find.byType(PrescriptionQr), findsOneWidget);
    expect(find.text('Tambah Obat'), findsOneWidget);
    await snapshot('16-issued-detail');
  });

  testWidgets('editor shows and preserves calendar monthly injection interval',
      (tester) async {
    tester.view.physicalSize = const Size(430, 2600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final record = rx('monthly', 'issued');
    final drug = (record['items'] as List).single as Map;
    drug['form'] = 'Injeksi';
    (drug['schedule'] as Map)['interval_months'] = 1;
    Map<String, dynamic>? saved;
    final api = MalvaApiClient(
        baseUrl: 'https://test.invalid',
        httpClient: MockClient((r) async {
          if (r.method == 'PUT')
            saved = jsonDecode(r.body) as Map<String, dynamic>;
          return http.Response(jsonEncode({'prescription': record}), 200);
        }));
    await tester.pumpWidget(ProviderScope(
        child: MaterialApp(
            theme: buildMalvaTheme(),
            home: EPrescriptionEditorScreen(
                session: pro,
                apiClient: api,
                prescription: BackendEPrescription.fromJson(record)))));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Rutinitas & Pengingat Pasien'));
    await tester.pumpAndSettle();
    expect(find.text('Setiap beberapa bulan'), findsOneWidget);
    expect(find.text('Interval bulan'), findsOneWidget);
    await tester.tap(find.text('Simpan Perubahan'));
    await tester.pumpAndSettle();
    final schedule =
        ((saved!['items'] as List).single as Map)['schedule'] as Map;
    expect(schedule['interval_months'], 1);
    expect(schedule['interval_days'], 0);
  });
  for (final initiallyFlexible in [true, false]) {
    testWidgets(
        'editing a flexible prescription keeps empty times and refill stock, initiallyFlexible=$initiallyFlexible',
        (tester) async {
      tester.view.physicalSize = const Size(430, 1100);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final record = rx('flex', 'issued');
      final drug = (record['items'] as List).single as Map<String, dynamic>;
      if (initiallyFlexible) {
        drug['frequency'] = 'Fleksibel';
        (drug['schedule'] as Map)['times'] = <String>[];
      }
      Map<String, dynamic>? saved;
      final api = MalvaApiClient(
          baseUrl: 'https://test.invalid',
          httpClient: MockClient((r) async {
            if (r.method == 'PUT')
              saved = jsonDecode(r.body) as Map<String, dynamic>;
            return http.Response(jsonEncode({'prescription': record}), 200);
          }));
      await tester.pumpWidget(ProviderScope(
          child: MaterialApp(
              theme: buildMalvaTheme(),
              home: EPrescriptionEditorScreen(
                  session: pro,
                  apiClient: api,
                  prescription: BackendEPrescription.fromJson(record)))));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      final routine = find.text('Rutinitas & Pengingat Pasien');
      await tester.ensureVisible(routine);
      await tester.pumpAndSettle();
      await tester.tap(routine);
      await tester.pumpAndSettle();
      if (!initiallyFlexible) {
        for (final day in ['Sen', 'Sel', 'Rab', 'Kam', 'Jum', 'Sab', 'Min']) {
          await tester.ensureVisible(find.text(day));
          await tester.pumpAndSettle();
          await tester.tap(find.text(day));
          await tester.pumpAndSettle();
        }
        final count = find.byWidgetPredicate((w) =>
            w is DropdownButtonFormField<int> &&
            w.decoration.labelText == 'Jumlah waktu minum');
        await tester.ensureVisible(count);
        await tester.pumpAndSettle();
        await tester.tap(count);
        await tester.pumpAndSettle();
        await tester.tap(find.text('Fleksibel (tanpa jam)').last);
        await tester.pumpAndSettle();
      }
      expect(find.text('Fleksibel • tanpa jam minum'), findsOneWidget);
      expect(find.text('Pola pengulangan'), findsNothing);
      final save = find.text('Simpan Perubahan');
      await tester.ensureVisible(save);
      await tester.tap(save);
      await tester.pumpAndSettle();
      final item = (saved!['items'] as List).single as Map;
      expect((item['schedule'] as Map)['times'], isEmpty);
      expect((item['schedule'] as Map)['weekdays'], [1, 2, 3, 4, 5, 6, 7]);
      expect(item['current_stock'], 30);
      expect(tester.takeException(), isNull);
    });
  }
  test('provider-only account is valid, logout and another account are denied',
      () {
    final guard = PrescriptionAccountGuard(null, pro);
    expect(guard.session(pro), same(pro));
    expect(guard.session(null), isNull);
    expect(
        guard.session(const AuthSession(
            role: UserRole.professional,
            identifier: 'other',
            displayName: 'Other')),
        isNull);
    final deferred = PrescriptionAccountGuard(null, null);
    expect(deferred.session(pro), same(pro));
    expect(deferred.session(null), isNull);
    const other = AuthSession(
        role: UserRole.professional, identifier: 'other', displayName: 'Other');
    expect(PrescriptionAccountGuard(pro, other).session(other), isNull);
  });

  testWidgets(
      'Rx list searches real data without a status filter, editor preserves consumed stock and full routine and delete updates list',
      (tester) async {
    tester.view.physicalSize = const Size(430, 1100);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final records = [rx('rx1', 'issued'), rx('rx2', 'draft')];
    Map<String, dynamic>? saved;
    final api = MalvaApiClient(
        baseUrl: 'https://backend.test',
        httpClient: MockClient((r) async {
          if (r.url.path == '/v1/e-prescriptions' && r.method == 'GET')
            return http.Response(jsonEncode({'prescriptions': records}), 200,
                headers: {'content-type': 'application/json; charset=utf-8'});
          if (r.url.path == '/v1/patient-professional-links')
            return http.Response(
                jsonEncode({
                  'links': [
                    {
                      'patient_id': 'p1',
                      'professional_user_id': 'pro',
                      'professional_id': 'pro',
                      'patient_display_name': 'Ami',
                      'professional_display_name': 'Dokter',
                      'status': 'active'
                    }
                  ]
                }),
                200);
          if (r.url.path == '/v1/credentials/me')
            return http.Response(
                jsonEncode({
                  'credential': {
                    'specialization': 'Sp.KJ',
                    'verification_status': 'VERIFIED'
                  }
                }),
                200);
          final record = records
              .where((e) => r.url.path.endsWith('/${e['id']}'))
              .firstOrNull;
          if (record != null && r.method == 'GET')
            return http.Response(jsonEncode({'prescription': record}), 200,
                headers: {'content-type': 'application/json; charset=utf-8'});
          if (record != null && r.method == 'PUT') {
            saved = jsonDecode(r.body) as Map<String, dynamic>;
            record.addAll(saved!);
            return http.Response(jsonEncode({'prescription': record}), 200,
                headers: {'content-type': 'application/json; charset=utf-8'});
          }
          if (record != null && r.method == 'DELETE') {
            records.remove(record);
            return http.Response('{"status":"deleted"}', 200);
          }
          throw StateError('${r.method} ${r.url}');
        }));
    await tester.pumpWidget(ProviderScope(
        child: MaterialApp(
            theme: buildMalvaTheme(),
            home: EPrescriptionScreen(session: pro, apiClient: api))));
    await tester.pumpAndSettle();
    expect(find.text('Ami'), findsWidgets);
    expect(find.byType(ChoiceChip), findsNothing);
    await tester.enterText(
        find.widgetWithText(TextField, 'Cari nama pasien, obat, atau kode QR…'),
        'Sertraline');
    await tester.pumpAndSettle();
    expect(find.text('QR & Detail'), findsNWidgets(2));
    final detail = find.byKey(const Key('rx-detail-rx1'));
    await tester.ensureVisible(detail);
    await tester.tap(detail);
    await tester.pumpAndSettle();
    expect(find.text('F41.1'), findsOneWidget);
    await tester.tap(find.byTooltip('Edit Obat'));
    await tester.pumpAndSettle();
    expect(find.text('Detail Obat'), findsOneWidget);
    expect(find.text('Pilih pasien'), findsNothing);
    await tester.enterText(find.byKey(const Key('rx-name')), 'Sertraline baru');
    await tester.tap(find.byKey(const Key('rx-next')));
    await tester.pumpAndSettle();
    expect(find.text('Atur Rutinitas'), findsOneWidget);
    await tester.tap(find.text('Simpan Obat ke Resep'));
    await tester.pumpAndSettle();
    expect(saved!['diagnosis'], 'F41.1');
    expect(saved!['status'], 'issued');
    final changed = (saved!['items'] as List).single as Map;
    expect(changed['name'], 'Sertraline baru');
    expect(changed['id'], 'i1');
    expect(changed['current_stock'], 30);
    expect((changed['schedule'] as Map)['custom_preserved'], 'original');
    expect((changed['schedule'] as Map)['times'], ['08:00']);
    expect(find.text('Tambah Obat'), findsOneWidget);
    await tester.tap(find.byTooltip('Hapus obat'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Hapus Resep'));
    await tester.pumpAndSettle();
    expect(records.where((r) => r['id'] == 'rx1'), isEmpty);
    expect(find.byKey(const Key('rx-edit-rx1')), findsNothing);
  });
  testWidgets('account switch discards delayed prescription response',
      (tester) async {
    final pending = Completer<http.Response>();
    final container = ProviderContainer();
    addTearDown(container.dispose);
    container.read(authStateProvider.notifier).setSession(pro);
    final api = MalvaApiClient(
        baseUrl: 'https://backend.test',
        httpClient: MockClient((r) async {
          if (r.url.path == '/v1/e-prescriptions') return pending.future;
          if (r.url.path == '/v1/patient-professional-links')
            return http.Response('{"links":[]}', 200);
          return http.Response(
              '{"credential":{"specialization":"Sp.KJ"}}', 200);
        }));
    await tester.pumpWidget(UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
            home: EPrescriptionScreen(session: pro, apiClient: api))));
    await tester.pump();
    container.read(authStateProvider.notifier).setSession(const AuthSession(
        role: UserRole.professional,
        identifier: 'other',
        backendUserId: 'other',
        displayName: 'Other',
        accessToken: 'other'));
    pending.complete(http.Response(
        jsonEncode({
          'prescriptions': [rx('private', 'issued')]
        }),
        200));
    await tester.pumpAndSettle();
    expect(find.text('Sertraline'), findsNothing);
    expect(find.textContaining('akun berubah'), findsWidgets);
  });
  testWidgets('editing legacy prescription keeps missing routine absent',
      (tester) async {
    final legacy = rx('legacy', 'issued');
    (legacy['items'] as List).single.remove('schedule');
    Map<String, dynamic>? saved;
    final api = MalvaApiClient(
        baseUrl: 'https://backend.test',
        httpClient: MockClient((r) async {
          if (r.method == 'PUT')
            saved = jsonDecode(r.body) as Map<String, dynamic>;
          return http.Response(jsonEncode({'prescription': legacy}), 200);
        }));
    await tester.pumpWidget(ProviderScope(
        child: MaterialApp(
            theme: buildMalvaTheme(),
            home: EPrescriptionEditorScreen(
                session: pro,
                apiClient: api,
                prescription: BackendEPrescription.fromJson(legacy),
                patientName: 'Ami'))));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Simpan Perubahan'));
    await tester.pumpAndSettle();
    expect((saved!['items'] as List).single['schedule'], isNull,
        reason: 'notes edit must not invent a daily08:00 routine');
  });
  testWidgets('editor adds and removes drugs and generates ten valid times',
      (tester) async {
    tester.view.physicalSize = const Size(430, 6000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final original = rx('rx1', 'issued');
    Map<String, dynamic>? saved;
    final api = MalvaApiClient(
        baseUrl: 'https://backend.test',
        httpClient: MockClient((r) async {
          if (r.method == 'PUT')
            saved = jsonDecode(r.body) as Map<String, dynamic>;
          return http.Response(jsonEncode({'prescription': original}), 200);
        }));
    await tester.pumpWidget(ProviderScope(
        child: MaterialApp(
            theme: buildMalvaTheme(),
            home: EPrescriptionEditorScreen(
                session: pro,
                apiClient: api,
                prescription: BackendEPrescription.fromJson(original),
                patientName: 'Ami'))));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Tambah Obat'));
    await tester.pumpAndSettle();
    await tester.enterText(
        find.widgetWithText(TextFormField, 'Nama Obat *').last, 'Aripiprazole');
    await tester.enterText(
        find.widgetWithText(TextFormField, 'Dosis / Kekuatan').last, '10 mg');
    await tester.tap(find.byTooltip('Hapus obat 1'));
    await tester.pumpAndSettle();
    expect(find.text('Sertraline'), findsNothing);
    await tester.tap(find.text('Rutinitas & Pengingat Pasien'));
    await tester.pumpAndSettle();
    final count = find.byWidgetPredicate((w) =>
        w is DropdownButtonFormField<int> &&
        w.decoration.labelText == 'Jumlah waktu minum');
    await tester.tap(count);
    await tester.pumpAndSettle();
    await tester.tap(find.text('10 kali').last);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Simpan Perubahan'));
    await tester.pumpAndSettle();
    final drug = (saved!['items'] as List).single as Map;
    expect(drug['name'], 'Aripiprazole');
    expect(drug['id'], isNull);
    expect(drug['unit'], 'mg');
    expect(drug['form'], 'Tablet');
    expect(drug['units_per_day'], 10);
    final times = (drug['schedule'] as Map)['times'] as List;
    expect(times, hasLength(10));
    expect(times.toSet(), hasLength(10));
    expect(
        times.every(
            (t) => RegExp(r'^([01]\d|2[0-3]):[0-5]\d$').hasMatch(t as String)),
        isTrue);
  });
  testWidgets('detail hides patient identity after account changes',
      (tester) async {
    final container = ProviderContainer();
    addTearDown(container.dispose);
    container.read(authStateProvider.notifier).setSession(pro);
    final api = MalvaApiClient(
        baseUrl: 'https://backend.test',
        httpClient: MockClient((r) async => http.Response(
            jsonEncode({'prescription': rx('rx1', 'issued')}), 200)));
    await tester.pumpWidget(UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
            home: EPrescriptionDetailScreen(
                session: pro,
                apiClient: api,
                prescriptionId: 'rx1',
                patientName: 'Private Patient'))));
    await tester.pumpAndSettle();
    expect(find.text('Private Patient'), findsOneWidget);
    container.read(authStateProvider.notifier).setSession(const AuthSession(
        role: UserRole.professional,
        identifier: 'other',
        backendUserId: 'other',
        displayName: 'Other',
        accessToken: 'other'));
    await tester.pumpAndSettle();
    expect(find.text('Private Patient'), findsNothing);
    expect(find.text('Sertraline'), findsNothing);
    expect(find.text('Detail Resep'), findsOneWidget);
  });
}
