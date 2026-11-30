import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:malva_mental_health/src/screens/patient_reschedule_screen.dart';
import 'package:malva_mental_health/src/screens/professional_reschedule_screen.dart';
import 'package:malva_mental_health/src/services/malva_api_client.dart';

final sessionJson = {
  'id': 'session',
  'package_id': 'pkg',
  'patient_id': 'patient',
  'professional_id': 'pro',
  'scheduled_at': '2099-01-01T10:00:00+07:00',
  'package_starts_at': '2099-01-01T00:00:00+07:00',
  'package_expires_at': '2099-02-01T10:00:00+07:00',
  'status': 'scheduled',
};
final session = BackendCareSession.fromJson(sessionJson);

http.Response jsonResponse(Object body) => http.Response(jsonEncode(body), 200,
    headers: {'content-type': 'application/json'});

void main() {
  testWidgets('patient picker submits the selected and current WIB wall times',
      (tester) async {
    final posted = <Object?>[];
    final api = MalvaApiClient(
      baseUrl: 'http://backend.test',
      httpClient: MockClient((request) async {
        if (request.method == 'GET') {
          expect(
              request.url.path, '/v1/care-sessions/session/reschedule-slots');
          final date = request.url.queryParameters['date'];
          return jsonResponse({
            'slots': date == '2099-01-01'
                ? [
                    {'time': '10:30', 'available': true}
                  ]
                : [],
          });
        }
        expect(request.method, 'POST');
        expect(request.url.path, '/v1/care-sessions/session/reschedule');
        posted.add(jsonDecode(request.body));
        return jsonResponse({'session': sessionJson});
      }),
    );
    await openFlow(
        tester,
        (context) => showPatientRescheduleWithApi(context,
            api: api, token: 'patient-token', session: session));

    await tester.tap(find.text('Pilih Tanggal & Jam Pengganti'));
    await tester.pumpAndSettle();
    final slot = find.widgetWithText(ChoiceChip, '10:30');
    await tester.ensureVisible(slot);
    await tester.tap(slot);
    await tester.pumpAndSettle();
    final review = find.text('Lanjutkan Konfirmasi');
    await tester.ensureVisible(review);
    await tester.tap(review);
    await tester.pumpAndSettle();
    expect(posted, isEmpty);
    await tester.tap(find.text('Konfirmasi Jadwal Baru'));
    await tester.pumpAndSettle();

    expect(posted, [
      {
        'scheduled_at': '2099-01-01T10:30',
        'expected_scheduled_at': '2099-01-01T10:00'
      }
    ]);
  });

  testWidgets(
      'professional sends the special WIB wall time and note as an offer',
      (tester) async {
    final posted = <Object?>[];
    final api = MalvaApiClient(
      baseUrl: 'http://backend.test',
      httpClient: MockClient((request) async {
        expect(request.method, 'POST');
        expect(request.url.path, '/v1/care-sessions/session/reschedule-offers');
        posted.add(jsonDecode(request.body));
        return jsonResponse({'session': sessionJson});
      }),
    );
    await openFlow(
        tester,
        (context) => showProfessionalRescheduleForm(context, session,
            apiClient: api, accessToken: 'pro-token'));

    await tester.tap(find.text('Pilih tanggal'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Pilih'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Pilih jam'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Switch to text input mode'));
    await tester.pumpAndSettle();
    final dialog = find.byType(TimePickerDialog);
    final inputs =
        find.descendant(of: dialog, matching: find.byType(TextField));
    await tester.enterText(inputs.at(0), '19');
    await tester.enterText(inputs.at(1), '30');
    await tester.tap(find.text('Pilih'));
    await tester.pumpAndSettle();
    await tester.enterText(
        find.byType(TextField), '  Jadwal praktik berubah.  ');
    await tester.pumpAndSettle();
    final send = find.text('Kirim Tawaran ke Pasien');
    await tester.ensureVisible(send);
    await tester.tap(send);
    await tester.pumpAndSettle();

    expect(posted, [
      {
        'scheduled_at': '2099-01-01T19:30',
        'note': 'Jadwal praktik berubah.',
        'unavailable_at_original': false
      }
    ]);
  });
}

Future<void> openFlow(
  WidgetTester tester,
  Future<bool> Function(BuildContext) open,
) async {
  await tester.binding.setSurfaceSize(const Size(1000, 1600));
  addTearDown(() => tester.binding.setSurfaceSize(null));
  await tester.pumpWidget(ProviderScope(
    child: MaterialApp(
      theme: ThemeData(splashFactory: NoSplash.splashFactory),
      home: Builder(
          builder: (context) => Scaffold(
              body: TextButton(
                  onPressed: () => open(context), child: const Text('Buka')))),
    ),
  ));
  await tester.tap(find.text('Buka'));
  await tester.pumpAndSettle();
}
