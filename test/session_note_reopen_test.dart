import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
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
import 'package:malva_mental_health/src/screens/professional_session_notes_screen.dart';
import 'package:malva_mental_health/src/widgets/care_session_card.dart';

void main() {
  for (final leaveDuringRefresh in [false, true]) {
    testWidgets(
        leaveDuringRefresh
            ? 'failed note refresh after leaving does not open the editor'
            : 'reopening notes loads the latest saved summary for the session',
        (tester) async {
      FlutterSecureStorage.setMockInitialValues({});
      var sessionReads = 0;
      final professional = leaveDuringRefresh ? 'leaving-pro' : 'professional';
      final pendingRefresh = Completer<http.Response>();
      final base = <String, dynamic>{
        'id': 'session-1',
        'patient_id': 'patient',
        'professional_id': professional,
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
              sessionReads++;
              if (sessionReads > 1 && leaveDuringRefresh) {
                return pendingRefresh.future;
              }
              final session = sessionReads > 1
                  ? {
                      ...base,
                      'summary_for_patient': 'Keluhan Utama\nCatatan tersimpan',
                    }
                  : base;
              return http.Response(
                  jsonEncode({
                    'sessions': [session]
                  }),
                  200);
            }
            if (request.url.path == '/v1/chat-permission') {
              return http.Response(
                  jsonEncode({
                    'access': {'can_send_text': false}
                  }),
                  200);
            }
            return http.Response('{}', 200);
          }));
      final owner = AuthSession(
        role: UserRole.professional,
        identifier: professional,
        backendUserId: professional,
        displayName: 'Profesional',
        accessToken: 'token',
      );
      await tester.pumpWidget(ProviderScope(
        overrides: [
          currentSessionProvider.overrideWith((ref) => owner),
          apiClientProvider.overrideWithValue(api),
        ],
        child: MaterialApp(
          home: CareSessionDetailScreen(
            card: CareSessionCard(
              session: BackendCareSession.fromJson(base),
              role: UserRole.professional,
              apiClient: api,
              onOpenChat: () {},
              onChanged: () async {},
            ),
          ),
        ),
      ));
      await tester.pumpAndSettle();
      expect(find.text('Sesi Selesai'), findsWidgets);
      final notesButtonFinder = find.descendant(
        of: find.byType(AlertDialog),
        matching: find.widgetWithText(FilledButton, 'Isi Catatan Sesi'),
      );
      final notesButton = tester.widget<FilledButton>(notesButtonFinder);
      notesButton.onPressed!();
      await tester.pumpAndSettle();
      if (leaveDuringRefresh) {
        expect(sessionReads, 2);
        await tester.pumpWidget(const SizedBox.shrink());
        pendingRefresh.complete(http.Response('{}', 500));
        await tester.pumpAndSettle();
        expect(find.byType(ProfessionalSessionNotesScreen), findsNothing);
        expect(tester.takeException(), isNull);
        return;
      }
      expect(find.byType(ProfessionalSessionNotesScreen), findsOneWidget);
      await tester.pumpAndSettle();
      expect(find.text('Catatan tersimpan'), findsOneWidget);
      expect(sessionReads, greaterThanOrEqualTo(2));
      expect(tester.takeException(), isNull);
    });
  }
}
