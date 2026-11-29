import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:malva_mental_health/src/models.dart';
import 'package:malva_mental_health/src/providers/providers.dart';
import 'package:malva_mental_health/src/screens/chat_screen.dart';
import 'package:malva_mental_health/src/services/malva_api_client.dart';

void main() {
  for (final patient in [true, false]) {
    for (final matchingPeer in [true, false]) {
      for (final legacy in [true, false]) {
        testWidgets(
            'note notification authenticates exact session: patient=$patient peer=$matchingPeer legacy=$legacy',
            (tester) async {
          var requested = false;
          final api = MalvaApiClient(
              baseUrl: 'http://backend.test',
              httpClient: MockClient((r) async {
                Object body = {};
                if (r.url.path == '/v1/chat-permission') {
                  body = {
                    'access': {'in_session': false, 'has_active_package': false}
                  };
                } else if (r.url.path == '/v1/messages') {
                  body = {
                    'messages': [
                      {
                        'id': 'note-message',
                        'sender_id': 'pro1',
                        'kind': 'session_summary',
                        'text': 'Catatan Sesi Konseling',
                        'metadata': {
                          'session_id': 'old-session',
                          if (legacy)
                            'summary_for_patient': 'Outdated snapshot'
                          else
                            'published_note': true
                        },
                      }
                    ]
                  };
                } else if (r.url.path == '/v1/care-sessions') {
                  requested = true;
                  expect(r.headers['Authorization'], 'Bearer token');
                  expect(r.url.queryParameters['scope'], 'all');
                  expect(r.url.queryParameters['session_id'], 'old-session');
                  body = {
                    'sessions': [
                      {
                        'id': 'old-session',
                        'patient_id': 'p1',
                        'professional_id':
                            matchingPeer ? 'pro1' : 'different-pro',
                        'status': 'completed',
                        'summary_for_patient': 'Current public note',
                        'private_note': 'Never show private note',
                      }
                    ]
                  };
                }
                return http.Response(jsonEncode(body), 200);
              }));
          final container = ProviderContainer(
              overrides: [apiClientProvider.overrideWithValue(api)]);
          addTearDown(container.dispose);
          container.read(authStateProvider.notifier).setSession(AuthSession(
              role: patient ? UserRole.patient : UserRole.professional,
              identifier: patient ? 'p1' : 'pro1',
              backendUserId: patient ? 'p1' : 'pro1',
              displayName: 'Owner',
              accessToken: 'token'));
          await tester.pumpWidget(UncontrolledProviderScope(
              container: container,
              child: MaterialApp(
                  home: ChatScreen(
                      otherUserId: patient ? 'pro1' : 'p1',
                      otherUserName: 'Peer',
                      otherUserPhotoUrl: 'provided'))));
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 100));
          await tester.tap(find.text('Lihat Isi Catatan Sesi'));
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 400));
          expect(requested, isTrue);
          expect(find.text('Never show private note'), findsNothing);
          expect(find.text('Outdated snapshot'), findsNothing);
          expect(find.text('Current public note'),
              matchingPeer ? findsOneWidget : findsNothing);
          if (matchingPeer) {
            container.read(authStateProvider.notifier).setSession(
                const AuthSession(
                    role: UserRole.patient,
                    identifier: 'other',
                    backendUserId: 'other',
                    displayName: 'Other',
                    accessToken: 'other-token'));
            await tester.pump();
            expect(find.text('Current public note'), findsNothing);
          }
          await tester.pumpWidget(const SizedBox());
        });
      }
    }
  }
}
