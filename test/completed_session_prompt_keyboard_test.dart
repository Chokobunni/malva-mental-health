import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:malva_mental_health/src/models.dart';
import 'package:malva_mental_health/src/providers/providers.dart';
import 'package:malva_mental_health/src/services/malva_api_client.dart';
import 'package:malva_mental_health/src/services/server_clock.dart';
import 'package:malva_mental_health/src/theme.dart';
import 'package:malva_mental_health/src/time/wib.dart';
import 'package:malva_mental_health/src/widgets/care_session_card.dart';

void main() {
  setUpAll(() async {
    await (FontLoader('Roboto')
          ..addFont(rootBundle.load('assets/fonts/roboto-regular.ttf'))
          ..addFont(rootBundle.load('assets/fonts/roboto-bold.ttf')))
        .load();
    await (FontLoader('MaterialIcons')
          ..addFont(rootBundle.load('fonts/MaterialIcons-Regular.otf')))
        .load();
  });
  for (final size in [const Size(390, 844), const Size(320, 640)]) {
    testWidgets('completed prompt keeps actions usable at ${size.width} dp',
        (tester) async {
      FlutterSecureStorage.setMockInitialValues({});
      final session = <String, dynamic>{
        'id': 'session-${size.width}',
        'patient_id': 'patient',
        'professional_id': 'professional-${size.width}',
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
      final owner = AuthSession(
        role: UserRole.professional,
        identifier: 'professional',
        backendUserId: 'professional-${size.width}',
        displayName: 'Profesional',
        accessToken: 'token',
      );
      tester.view.physicalSize = size;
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
            debugShowCheckedModeBanner: false,
            theme: buildMalvaTheme(),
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
      final dialog = find.byType(AlertDialog);
      expect(find.descendant(of: dialog, matching: find.text('Kirim')),
          findsNothing);
      await tester.ensureVisible(find.byType(Switch));
      await tester.tap(find.byType(Switch));
      await tester.pumpAndSettle();

      final send = find.descendant(
          of: dialog, matching: find.widgetWithText(FilledButton, 'Kirim'));
      final notes = find.descendant(
          of: dialog,
          matching: find.widgetWithText(FilledButton, 'Isi Catatan Sesi'));
      double gap() =>
          tester.getTopLeft(notes).dy - tester.getBottomLeft(send).dy;
      expect(gap(), 12);
      final schedule = find.widgetWithText(OutlinedButton, '2 Minggu Lagi');
      await tester.ensureVisible(schedule);
      await tester.tap(schedule);
      await tester.pumpAndSettle();
      final scheduleState =
          find.ancestor(of: schedule, matching: find.byType(Semantics)).first;
      expect(
          tester.widget<Semantics>(scheduleState).properties.selected, isTrue);
      final heightWithoutKeyboard = tester.getSize(schedule).height;
      expect(heightWithoutKeyboard, greaterThanOrEqualTo(44));

      final field = find.byType(TextField).last;
      await tester.ensureVisible(field);
      await tester.tap(field);
      await tester.enterText(field, 'Pantau perkembangan pasien');
      tester.view.viewInsets = const FakeViewPadding(bottom: 300);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 160));
      await tester.pumpAndSettle();
      expect(
          tester.getRect(field).bottom, lessThanOrEqualTo(size.height - 300));
      expect(gap(), 12);
      expect(tester.getSize(schedule).height, heightWithoutKeyboard);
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
          final width = size.width.toInt();
          await File('$output/completed-session-keyboard-$width.png')
              .writeAsBytes(data!.buffer.asUint8List());
          image.dispose();
        });
      }
      tester.view.resetViewInsets();
      await tester.pumpAndSettle();
      expect(gap(), 12);
      expect(tester.widget<TextField>(field).controller!.text,
          'Pantau perkembangan pasien');
      expect(
          tester.widget<Semantics>(scheduleState).properties.selected, isTrue);
      expect(tester.takeException(), isNull);
    });
  }
}
