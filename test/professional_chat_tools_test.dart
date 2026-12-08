import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:malva_mental_health/features/diagnosis/dsm5tr_service.dart';
import 'package:malva_mental_health/src/models.dart';
import 'package:malva_mental_health/src/platform/contracts/ports.dart';
import 'package:malva_mental_health/src/platform/platform_providers.dart';
import 'package:malva_mental_health/src/providers/auth_providers.dart';
import 'package:malva_mental_health/src/screens/chat/professional_chat_tools.dart';
import 'package:malva_mental_health/src/services/malva_api_client.dart';
import 'package:malva_mental_health/src/services/server_clock.dart';
import 'package:malva_mental_health/src/theme.dart';
import 'package:malva_mental_health/src/time/wib.dart';

const _session = AuthSession(
  role: UserRole.professional,
  identifier: 'professional-test',
  displayName: 'Profesional',
  backendUserId: 'professional-1',
  accessToken: 'synthetic-token',
);

http.Response _json(Object body, [int status = 200]) => http.Response(
      jsonEncode(body),
      status,
      headers: {'content-type': 'application/json'},
    );

class _Backend {
  final requests = <http.Request>[];
  final cards = <Map<String, dynamic>>[];
  bool failFirstCard = false;
  bool psychiatrist = false;
  bool failFirstUpload = false;
  bool denyHealth = false;
  Completer<http.Response>? cardResponse;
  final uploads = <String>[];
  final medications = <Map<String, dynamic>>[
    {
      'id': 'med-1',
      'name': 'Obat awal',
      'dosage': '10 mg',
      'form': 'Tablet',
      'reminder_time': '08:00',
      'relation_to_meal': 'Setelah makan',
      'current_stock': 12,
      'alert_below': 3,
      'source': 'Resep dokter'
    },
  ];
  final prescriptions = <Map<String, dynamic>>[];

  http.Client client() => MockClient((request) async {
        requests.add(request);
        switch ('${request.method} ${request.url.path}') {
          case 'POST /v1/messages':
            final body = jsonDecode(request.body) as Map<String, dynamic>;
            cards.add(body);
            if (cardResponse != null) return cardResponse!.future;
            if (failFirstCard && cards.length == 1)
              return _json({'error': 'Koneksi terputus'}, 503);
            return _json({
              'message': {
                'id': 'message-1',
                'sender_id': 'professional-1',
                'sender_name': 'Profesional',
                ...body
              }
            });
          case 'GET /v1/credentials/me':
            return _json({
              'credential': {
                'specialization': psychiatrist ? 'Sp.KJ' : 'M.Psi',
                'verification_status': 'VERIFIED'
              }
            });
          case 'GET /v1/health-record':
            expect(request.url.queryParameters['patient_id'], 'patient-1');
            if (denyHealth)
              return _json(
                  {'error': 'Pasien belum membagikan Health Record'}, 403);
            return _json({
              'health_record': {
                'patient_id': 'patient-1',
                'diagnosis_summary': 'Diagnosis tersimpan',
                'has_diagnosis': true
              }
            });
          case 'GET /v1/medications':
            return _json({'medications': medications});
          case 'GET /v1/e-prescriptions':
            return _json({'prescriptions': prescriptions});
          case 'PUT /v1/medications/med-1':
            final body = jsonDecode(request.body) as Map<String, dynamic>;
            medications[0] = {...body, 'id': 'med-1'};
            return _json({'medication': medications[0]});
          case 'DELETE /v1/medications/med-1':
            expect(request.url.queryParameters['patient_id'], 'patient-1');
            medications
                .removeWhere((medication) => medication['id'] == 'med-1');
            return _json({'status': 'deleted'});
          case 'POST /v1/chat-attachments':
            uploads.add(request.body);
            if (failFirstUpload && uploads.length == 1)
              return _json({'error': 'Koneksi terputus'}, 503);
            return _json({
              'message': {
                'id': 'attachment-1',
                'sender_id': 'professional-1',
                'sender_name': 'Profesional',
                'kind': 'attachment',
                'text': 'panduan.pdf',
                'metadata': {
                  'session_id': 'session-1',
                  'attachment_id': 'attachment-1',
                  'filename': 'panduan.pdf',
                  'mime': 'application/pdf',
                  'size': 20,
                  'content_sha256': 'synthetic'
                }
              }
            });
          case 'PUT /v1/health-record':
            final body = jsonDecode(request.body) as Map<String, dynamic>;
            expect(body['patient_id'], 'patient-1');
            return _json({
              'health_record': {...body, 'has_diagnosis': true}
            });
          default:
            return _json({'error': 'Tidak ditemukan'}, 404);
        }
      });
}

class _Picker implements FilePickerPort {
  _Picker(this.file);
  final PickedFile file;
  @override
  Future<PickedFile?> pick(String kind,
      {int? maxWidth, int? maxHeight, int? imageQuality}) async {
    expect(kind, 'file');
    return file;
  }
}

Future<ProviderContainer> _open(WidgetTester tester, _Backend backend,
    {ValueChanged<BackendChatMessage>? onMessage,
    VoidCallback? onOpenSessionNotes,
    FilePickerPort? picker,
    DateTime? sessionEndsAt}) async {
  final client = backend.client();
  final api =
      MalvaApiClient(baseUrl: 'http://backend.test', httpClient: client);
  addTearDown(client.close);
  final container = ProviderContainer(overrides: [
    if (picker != null) filePickerProvider.overrideWithValue(picker),
  ]);
  container.read(authStateProvider.notifier).setSession(_session);
  addTearDown(container.dispose);
  await tester.pumpWidget(UncontrolledProviderScope(
      container: container,
      child: MaterialApp(
        theme: buildMalvaTheme(),
        home: ProfessionalChatTools(
            apiClient: api,
            session: _session,
            patientId: 'patient-1',
            sessionId: 'session-1',
            sessionEndsAt: sessionEndsAt,
            onOpenSessionNotes: onOpenSessionNotes,
            onMessage: onMessage ?? (_) {}),
      )));
  await tester.pumpAndSettle();
  return container;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  // The production asset is decoded in an isolate outside the fake clock.
  setUpAll(() async => Dsm5trService().load());

  testWidgets(
      'professional tools expose the reference entries and existing actions',
      (tester) async {
    await _open(tester, _Backend());
    for (final key in ['assessment', 'therapy', 'health', 'files', 'summary']) {
      expect(find.byKey(Key('tool-$key')), findsOneWidget);
    }
    expect(find.byKey(const Key('tool-goals')), findsNothing);
  });

  testWidgets(
      'assessment retry preserves exact intent and only emits saved message',
      (tester) async {
    final backend = _Backend()..failFirstCard = true;
    final messages = <BackendChatMessage>[];
    await _open(tester, backend, onMessage: messages.add);
    await tester.tap(find.byKey(const Key('tool-assessment')));
    await tester.pumpAndSettle();
    final dass21 = find.byKey(const Key('send-assessment-dass21'));
    await tester.ensureVisible(dass21);
    await tester.tap(dass21);
    await tester.pumpAndSettle();
    expect(messages, isEmpty);
    await tester.tap(find.text('Coba Lagi'));
    await tester.pumpAndSettle();
    expect(backend.cards.length, 2);
    expect(backend.cards[0], backend.cards[1]);
    expect(backend.cards.first['metadata'],
        {'session_id': 'session-1', 'module_id': 'dass21'});
    expect(backend.cards.first['client_message_id'],
        matches(RegExp(r'^[0-9a-f-]{36}$')));
    expect(messages.single.id, 'message-1');
  });

  testWidgets('therapy chooser sends the selected module and active session',
      (tester) async {
    final backend = _Backend();
    final messages = <BackendChatMessage>[];
    await _open(tester, backend, onMessage: messages.add);
    await tester.tap(find.byKey(const Key('tool-therapy')));
    await tester.pumpAndSettle();
    expect(find.text('Kirim Terapi Psikologis'), findsOneWidget);
    final send = find.byKey(const Key('send-therapy-abcde'));
    await tester.tap(send);
    await tester.pumpAndSettle();
    expect(backend.cards.single['kind'], 'therapy_request');
    expect(backend.cards.single['metadata'],
        {'session_id': 'session-1', 'module_id': 'abcde'});
    expect(messages, hasLength(1));
  });

  testWidgets('summary opens session notes without sending a legacy goal card',
      (tester) async {
    final backend = _Backend();
    var opened = false;
    await _open(tester, backend, onOpenSessionNotes: () => opened = true);
    await tester.tap(find.byKey(const Key('tool-summary')));
    await tester.pumpAndSettle();
    expect(opened, true);
    expect(backend.requests, isEmpty);
  });

  testWidgets(
      'health record writes patient diagnosis while psychologist medication stays locked',
      (tester) async {
    final backend = _Backend();
    await _open(tester, backend);
    await tester.tap(find.byKey(const Key('tool-health')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('open-diagnosis-editor')));
    await tester.pumpAndSettle();
    await tester.enterText(
        find.descendant(
            of: find.byKey(const Key('diagnosis-summary')),
            matching: find.byType(TextField)),
        'F411');
    await tester.pumpAndSettle();
    await tester.tap(find.text('Generalized anxiety disorder'));
    await tester.pumpAndSettle();
    final save = find.byKey(const Key('save-diagnosis'));
    await Scrollable.ensureVisible(tester.element(save), alignment: 0.5);
    await tester.pumpAndSettle();
    await tester.tap(save);
    await tester.pumpAndSettle();
    expect(
        backend.requests.where(
            (r) => r.method == 'PUT' && r.url.path == '/v1/health-record'),
        hasLength(1));
    final write = backend.requests.singleWhere(
        (r) => r.method == 'PUT' && r.url.path == '/v1/health-record');
    expect(jsonDecode(write.body)['diagnosis_summary'],
        'Diagnosis tersimpan\nF41.1 - Generalized anxiety disorder');
    expect(find.byKey(const Key('add-medication')), findsNothing);
    expect(find.textContaining('psikiater'), findsWidgets);
  });

  testWidgets('late successful card cannot emit into another account',
      (tester) async {
    final response = Completer<http.Response>();
    final backend = _Backend()..cardResponse = response;
    final messages = <BackendChatMessage>[];
    final container = await _open(tester, backend, onMessage: messages.add);
    await tester.tap(find.byKey(const Key('tool-assessment')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('send-assessment-dass21')));
    await tester.pump();
    container.read(authStateProvider.notifier).setSession(const AuthSession(
        role: UserRole.professional,
        identifier: 'other',
        displayName: 'Other',
        backendUserId: 'other-pro',
        accessToken: 'other-token'));
    response.complete(_json({
      'message': {
        'id': 'late-message',
        'sender_id': 'professional-1',
        'sender_name': 'Profesional',
        'kind': 'assessment_request',
        'text': 'Permintaan asesmen'
      }
    }));
    await tester.pumpAndSettle();
    expect(messages, isEmpty);
    expect(find.byKey(const Key('send-assessment-dass21')), findsNothing);
  });

  testWidgets(
      'PDF upload retries same bytes and UUID before emitting attachment',
      (tester) async {
    final backend = _Backend()..failFirstUpload = true;
    final messages = <BackendChatMessage>[];
    final file = PickedFile(
        name: 'panduan.pdf',
        mimeType: 'application/pdf',
        bytes: Uint8List.fromList(utf8.encode('%PDF-1.4\npanduan\n%%EOF')));
    await _open(tester, backend,
        picker: _Picker(file), onMessage: messages.add);
    await tester.tap(find.byKey(const Key('tool-files')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('pick-chat-file')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('upload-chat-file')));
    await tester.pumpAndSettle();
    expect(messages, isEmpty);
    await tester.tap(find.text('Coba Lagi'));
    await tester.pumpAndSettle();
    expect(backend.uploads, hasLength(2));
    String? intent(String body) =>
        RegExp('name="client_message_id"\\r\\n\\r\\n([^\\r]+)')
            .firstMatch(body)
            ?.group(1);
    expect(intent(backend.uploads.first), matches(RegExp(r'^[0-9a-f-]{36}$')));
    expect(intent(backend.uploads.first), intent(backend.uploads.last));
    for (final body in backend.uploads) {
      expect(body, contains('%PDF-1.4\npanduan\n%%EOF'));
    }
    expect(messages.single.kind, 'attachment');
  });

  testWidgets('unsupported file never reaches private attachment upload',
      (tester) async {
    final backend = _Backend();
    await _open(tester, backend,
        picker: _Picker(PickedFile(
            name: 'program.exe',
            mimeType: 'application/octet-stream',
            bytes: Uint8List.fromList([1, 2]))));
    await tester.tap(find.byKey(const Key('tool-files')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('pick-chat-file')));
    await tester.pumpAndSettle();
    expect(backend.uploads, isEmpty);
    expect(find.byKey(const Key('upload-chat-file')), findsNothing);
    expect(find.textContaining('maksimal 10 MiB'), findsWidgets);
  });

  testWidgets(
      'psychiatrist can update complete medication then delete for scoped patient',
      (tester) async {
    final backend = _Backend()..psychiatrist = true;
    await _open(tester, backend);
    await tester.tap(find.byKey(const Key('tool-health')));
    await tester.pumpAndSettle();
    final edit = find.byKey(const Key('edit-medication-med-1'));
    for (var frame = 0;
        frame < 10 && tester.widget<IconButton>(edit).onPressed == null;
        frame++) {
      await tester.pump(const Duration(milliseconds: 20));
    }
    expect(tester.widget<IconButton>(edit).onPressed, isNotNull);
    await tester.ensureVisible(edit);
    await tester.pumpAndSettle();
    await tester.tap(edit);
    await tester.pumpAndSettle();
    expect(find.text('Detail Obat'), findsOneWidget);
    await tester.enterText(find.byKey(const Key('rx-name')), 'Obat diperbarui');
    await tester.tap(find.byKey(const Key('rx-next')));
    await tester.pumpAndSettle();
    expect(find.text('Atur Rutinitas'), findsOneWidget);
    await tester.tap(find.text('Simpan Obat'));
    await tester.pumpAndSettle();
    final request = backend.requests.singleWhere(
        (r) => r.method == 'PUT' && r.url.path == '/v1/medications/med-1');
    expect(request.url.queryParameters['session_id'], 'session-1');
    expect(jsonDecode(request.body), {
      'patient_id': 'patient-1',
      'name': 'Obat diperbarui',
      'dosage': '10 mg',
      'form': 'Tablet',
      'reminder_time': '08:00',
      'relation_to_meal': 'Setelah makan',
      'alert_below': 3,
      'source': 'Resep dokter'
    });
    await tester
        .ensureVisible(find.byKey(const Key('delete-medication-med-1')));
    await tester.tap(find.byKey(const Key('delete-medication-med-1')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Hapus').last);
    await tester.pumpAndSettle();
    expect(backend.medications, isEmpty);
  });

  testWidgets('clinical profile shows issued prescriptions for this pair',
      (tester) async {
    final backend = _Backend()..psychiatrist = true;
    backend.medications.clear();
    backend.prescriptions.addAll([
      for (final (id, patient, professional, status) in [
        ('shown', 'patient-1', 'professional-1', 'issued'),
        ('other-patient', 'patient-2', 'professional-1', 'issued'),
        ('other-professional', 'patient-1', 'professional-2', 'issued'),
        ('draft', 'patient-1', 'professional-1', 'draft'),
      ])
        {
          'id': id,
          'patient_id': patient,
          'professional_id': professional,
          'status': status,
          'qr_token': 'token-$id',
          'items': [
            {'name': 'Obat $id', 'dose': '5 mg'}
          ],
        }
    ]);
    await _open(tester, backend);
    await tester.tap(find.byKey(const Key('tool-health')));
    await tester.pumpAndSettle();
    expect(find.text('Obat shown'), findsOneWidget);
    expect(find.text('Obat other-patient'), findsNothing);
    expect(find.text('Obat other-professional'), findsNothing);
    expect(find.text('Obat draft'), findsNothing);
    await tester.tap(find.byKey(const Key('add-medication')));
    await tester.pumpAndSettle();
    expect(find.text('Buat Resep Baru'), findsOneWidget);
    expect(find.text('Tambah Obat Pertama'), findsOneWidget);
    expect(backend.requests.where((r) => r.method == 'POST'), isEmpty);
  });

  testWidgets(
      'medication consent remains usable when diagnosis consent is withheld',
      (tester) async {
    final backend = _Backend()
      ..psychiatrist = true
      ..denyHealth = true;
    await _open(tester, backend);
    await tester.tap(find.byKey(const Key('tool-health')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('add-medication')), findsOneWidget);
    expect(find.byKey(const Key('diagnosis-summary')), findsNothing);
    expect(
        backend.requests
            .where((request) => request.url.path == '/v1/medications'),
        hasLength(1));
    await tester.scrollUntilVisible(find.text('Obat awal 10 mg'), 140,
        scrollable: find.byType(Scrollable).first);
    expect(find.text('Obat awal 10 mg'), findsOneWidget);
  });

  testWidgets('open tools expire at session end and discard late card response',
      (tester) async {
    final response = Completer<http.Response>();
    final backend = _Backend()..cardResponse = response;
    final messages = <BackendChatMessage>[];
    await _open(tester, backend,
        onMessage: messages.add,
        sessionEndsAt: wibNow().add(const Duration(seconds: 2)));
    await tester.tap(find.byKey(const Key('tool-assessment')));
    await tester.pump();
    await tester.tap(find.byKey(const Key('send-assessment-dass21')));
    await tester.pump();
    await tester.pump(const Duration(seconds: 3));
    final endedLabels = find.text('Sesi berakhir').evaluate().length;
    final sendActions =
        find.byKey(const Key('send-assessment-dass21')).evaluate().length;
    response.complete(_json({
      'message': {
        'id': 'late-message',
        'sender_id': 'professional-1',
        'sender_name': 'Profesional',
        'kind': 'assessment_request',
        'text': 'Permintaan asesmen'
      }
    }));
    await tester.pumpAndSettle();
    expect(endedLabels, 1);
    expect(sendActions, 0);
    expect(messages, isEmpty);
  });

  testWidgets(
      'tools deadline follows server clock when device is two hours slow',
      (tester) async {
    ServerClock.reset();
    addTearDown(ServerClock.reset);
    final device = DateTime.now();
    final server = device.toUtc().add(const Duration(hours: 2));
    const weekdays = ['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'];
    const months = [
      'Jan',
      'Feb',
      'Mar',
      'Apr',
      'May',
      'Jun',
      'Jul',
      'Aug',
      'Sep',
      'Oct',
      'Nov',
      'Dec'
    ];
    String pad(int value) => '$value'.padLeft(2, '0');
    ServerClock.applyHttpDate(
        '${weekdays[server.weekday - 1]}, ${pad(server.day)} ${months[server.month - 1]} ${server.year} ${pad(server.hour)}:${pad(server.minute)}:${pad(server.second)} GMT',
        requestStarted: device,
        responseReceived: device);
    await _open(tester, _Backend(),
        sessionEndsAt: ServerClock.now().add(const Duration(seconds: 2)));
    await tester.pump(const Duration(seconds: 3));
    await tester.pumpAndSettle();
    expect(find.text('Sesi berakhir'), findsOneWidget);
  });
}
