import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:malva_mental_health/src/models.dart';
import 'package:malva_mental_health/src/providers/providers.dart';
import 'package:malva_mental_health/src/screens/chat_screen.dart';
import 'package:malva_mental_health/src/services/malva_api_client.dart';
import 'package:malva_mental_health/src/theme.dart';
import 'package:malva_mental_health/src/time/wib.dart';

class _NetworkOverrides extends HttpOverrides {
  @override
  HttpClient createHttpClient(SecurityContext? context) =>
      super.createHttpClient(context);
}

void main() {
  setUpAll(() {
    HttpOverrides.runWithHttpOverrides(
        () => WebSocket.userAgent, _NetworkOverrides());
  });

  testWidgets('text bubbles use role minimums and the 85 percent maximum',
      (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final server = (await tester
        .runAsync(() => HttpServer.bind(InternetAddress.loopbackIPv4, 0)))!;
    final sockets = <WebSocket>[];
    await tester.runAsync(() async {
      server.listen((request) async {
        final socket = await WebSocketTransformer.upgrade(request);
        sockets.add(socket);
        socket.listen((_) {});
      });
    });
    addTearDown(() async {
      for (final socket in sockets) {
        await socket.close();
      }
      await server.close(force: true);
    });

    final at = wibNow();
    final longText =
        'Pesan panjang untuk menguji bahwa bubble turun ke baris berikutnya '
        'tanpa melewati batas area chat yang tersedia.';
    final api = MalvaApiClient(
        baseUrl: 'http://127.0.0.1:${server.port}',
        httpClient: MockClient((request) async {
          final body = switch (request.url.path) {
            '/v1/chat-permission' => {
                'access': {'has_active_package': true, 'in_session': true}
              },
            '/v1/messages' => {
                'messages': [
                  {
                    'id': 'patient-short',
                    'sender_id': 'patient',
                    'sender_name': 'Pasien',
                    'text': 'Test.',
                    'kind': 'text',
                    'created_at': wibIso(at),
                  },
                  {
                    'id': 'professional-short',
                    'sender_id': 'professional',
                    'sender_name': 'dr. Hafid Algistian, Sp.KJ',
                    'text': 'Test.',
                    'kind': 'text',
                    'created_at': wibIso(at.add(const Duration(minutes: 1))),
                  },
                  {
                    'id': 'professional-halo',
                    'sender_id': 'professional',
                    'sender_name': 'dr. Hafid Algistian, Sp.KJ',
                    'text': 'Halo Emi',
                    'kind': 'text',
                    'created_at': wibIso(at.add(const Duration(minutes: 2))),
                  },
                  {
                    'id': 'professional-long',
                    'sender_id': 'professional',
                    'sender_name': 'dr. Hafid Algistian, Sp.KJ',
                    'text': longText,
                    'kind': 'text',
                    'created_at': wibIso(at.add(const Duration(minutes: 3))),
                  },
                ]
              },
            _ => <String, dynamic>{},
          };
          return http.Response(jsonEncode(body), 200,
              headers: {'content-type': 'application/json'});
        }));
    final container = ProviderContainer(
        overrides: [apiClientProvider.overrideWithValue(api)]);
    addTearDown(container.dispose);
    container.read(authStateProvider.notifier).setSession(const AuthSession(
        role: UserRole.patient,
        identifier: 'patient',
        backendUserId: 'patient',
        displayName: 'Pasien',
        accessToken: 'token'));
    await tester.runAsync(() => tester.pumpWidget(UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
            theme: buildMalvaTheme(),
            home: const ChatScreen(
                otherUserId: 'professional',
                otherUserName: 'dr. Hafid Algistian, Sp.KJ')))));
    for (var attempt = 0; attempt < 100 && sockets.isEmpty; attempt++) {
      await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 20)));
      await tester.pump();
    }
    await tester.pumpAndSettle();

    final patientText = find.text('Test.').first;
    final professionalText = find.text('Test.').last;
    final patientBubble = tester.getRect(
        find.ancestor(of: patientText, matching: find.byType(Container)).first);
    final professionalBubble = tester.getRect(find
        .ancestor(of: professionalText, matching: find.byType(Container))
        .first);
    final available = 390 - 32;
    expect(patientBubble.width, greaterThanOrEqualTo(124));
    expect(professionalBubble.width, greaterThanOrEqualTo(240));
    expect(patientBubble.width, lessThanOrEqualTo(available * .85 + 1));
    expect(professionalBubble.width, lessThanOrEqualTo(available * .85 + 1));
    expect(find.text(longText), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
