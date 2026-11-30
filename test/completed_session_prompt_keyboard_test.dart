import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:malva_mental_health/src/models.dart';
import 'package:malva_mental_health/src/providers/providers.dart';
import 'package:malva_mental_health/src/services/malva_api_client.dart';
import 'package:malva_mental_health/src/services/server_clock.dart';
import 'package:malva_mental_health/src/time/wib.dart';
import 'package:malva_mental_health/src/widgets/care_session_card.dart';

void main() {
  testWidgets('completed prompt keeps actions spaced and field above keyboard',
      (tester) async {
    FlutterSecureStorage.setMockInitialValues({});
    final session = <String, dynamic>{
      'id': 'session-1',
      'patient_id': 'patient',
      'professional_id': 'professional',
      'patient_name': 'Pasien Contoh',
      'professional_name': 'Profesional Contoh',
      'session_type': 'chat',
      'scheduled_at':
          wibIso(ServerClock.now().subtract(const Duration(minutes: 45))),
      'duration_minutes': 60,
      'status': 'completed',
      'patient_attendance': 'attended',
      'professional_attendance': 'attended',
      'summary_for_patient': '',
    };
    final api = MalvaApiClient(
        baseUrl: 'https://synthetic.test',
        httpClient: MockClient((request) async {
          if (request.url.path == '/v1/care-sessions') {
            return http.Response(
                jsonEncode({
                  'sessions': [session]
                }),
                200);
          }
          if (request.url.path == '/v1/chat-permission') {
            return http.Response(jsonEncode({'access': {}}), 200);
          }
          return http.Response('{}', 200);
        }));
    const owner = AuthSession(
      role: UserRole.professional,
      identifier: 'professional',
      backendUserId: 'professional',
      displayName: 'Profesional',
      accessToken: 'token',
    );
    tester.view.physicalSize = const Size(320, 640);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final captureKey = GlobalKey();
    await tester.pumpWidget(ProviderScope(
      overrides: [
        currentSessionProvider.overrideWith((ref) => owner),
        apiClientProvider.overrideWithValue(api),
      ],
      child: RepaintBoundary(
        key: captureKey,
        child: MaterialApp(
          home: CareSessionDetailScreen(
            card: CareSessionCard(
              session: BackendCareSession.fromJson(session),
              role: UserRole.professional,
              apiClient: api,
              onOpenChat: () {},
              onChanged: () async {},
            ),
          ),
        ),
      ),
    ));
    await tester.pumpAndSettle();
    tester.widget<Switch>(find.byType(Switch)).onChanged!(true);
    await tester.pumpAndSettle();

    final dialog = find.byType(AlertDialog);
    final send = find.descendant(
        of: dialog, matching: find.widgetWithText(FilledButton, 'Kirim'));
    final notes = find.descendant(
        of: dialog,
        matching: find.widgetWithText(FilledButton, 'Isi Catatan Sesi'));
    final gap = tester.getTopLeft(notes).dy - tester.getBottomLeft(send).dy;
    expect(gap, 12);

    final field = find.byType(TextField).last;
    await tester.ensureVisible(field);
    await tester.tap(field);
    await tester.enterText(field, 'Pantau perkembangan pasien');
    tester.view.viewInsets = const FakeViewPadding(bottom: 300);
    await tester.pumpAndSettle();
    expect(tester.getRect(field).bottom, lessThanOrEqualTo(640 - 300));
    expect(tester.widget<TextField>(field).controller!.text,
        'Pantau perkembangan pasien');
    final output = Platform.environment['MALVA_CHAT_CHECKIN_CAPTURE_DIR'];
    if (output != null) {
      await tester.runAsync(() async {
        Directory(output).createSync(recursive: true);
        final boundary = captureKey.currentContext!.findRenderObject()
            as RenderRepaintBoundary;
        final image = await boundary.toImage(pixelRatio: 2);
        final data = await image.toByteData(format: ui.ImageByteFormat.png);
        await File('$output/completed-session-keyboard.png')
            .writeAsBytes(data!.buffer.asUint8List());
        image.dispose();
      });
    }
  });
}
