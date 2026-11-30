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
  setUpAll(() async {
    HttpOverrides.runWithHttpOverrides(
        () => WebSocket.userAgent, _NetworkOverrides());
    await (FontLoader('Roboto')
          ..addFont(rootBundle.load('assets/fonts/roboto-regular.ttf'))
          ..addFont(rootBundle.load('assets/fonts/roboto-bold.ttf')))
        .load();
    await (FontLoader('MaterialIcons')
          ..addFont(rootBundle.load('fonts/MaterialIcons-Regular.otf')))
        .load();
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
        'Pesan panjang yang turun ke beberapa baris saat lebar ruang terbatas.';
    final api = MalvaApiClient(
        baseUrl: 'http://127.0.0.1:${server.port}',
        httpClient: MockClient((request) async {
          final body = switch (request.url.path) {
            '/v1/doctors/professional' => {
                'credential': {'specialization': 'Sp.KJ'}
              },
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
                  {
                    'id': 'patient-helo',
                    'sender_id': 'patient',
                    'sender_name': 'Pasien',
                    'text': 'Helo',
                    'kind': 'text',
                    'created_at': wibIso(at.add(const Duration(minutes: 4))),
                  },
                  {
                    'id': 'who5-request',
                    'sender_id': 'professional',
                    'sender_name': 'dr. Hafid',
                    'text': 'Permintaan asesmen',
                    'kind': 'assessment_request',
                    'metadata': {'module_id': 'who5'},
                    'created_at':
                        wibIso(at.subtract(const Duration(minutes: 1))),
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
    addTearDown(() async {
      await tester.pumpWidget(const SizedBox.shrink());
      container.dispose();
    });
    container.read(authStateProvider.notifier).setSession(const AuthSession(
        role: UserRole.patient,
        identifier: 'patient',
        backendUserId: 'patient',
        displayName: 'Pasien',
        accessToken: 'token'));
    final captureKey = GlobalKey();
    await tester.runAsync(() => tester.pumpWidget(UncontrolledProviderScope(
        container: container,
        child: RepaintBoundary(
          key: captureKey,
          child: MaterialApp(
              debugShowCheckedModeBanner: false,
              theme: buildMalvaTheme(),
              home: const ChatScreen(
                  otherUserId: 'professional',
                  otherUserName: 'dr. Hafid Algistian, Sp.KJ')),
        ))));
    for (var attempt = 0;
        attempt < 100 &&
            (sockets.isEmpty || find.text('Helo').evaluate().isEmpty);
        attempt++) {
      await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 20)));
      await tester.pump();
    }
    expect(sockets, hasLength(1));
    await tester.pump(const Duration(milliseconds: 300));

    Rect bubble(String text) {
      final label = find.text(text);
      return tester.getRect(
          find.ancestor(of: label, matching: find.byType(Container)).first);
    }

    final output = Platform.environment['MALVA_CHAT_CHECKIN_CAPTURE_DIR'];
    Future<void> capture(String size) async {
      if (output == null) return;
      await tester.runAsync(() async {
        Directory(output).createSync(recursive: true);
        final boundary = captureKey.currentContext!.findRenderObject()
            as RenderRepaintBoundary;
        final image = await boundary.toImage(pixelRatio: 2);
        final data = await image.toByteData(format: ui.ImageByteFormat.png);
        await File('$output/chat-bubbles-$size.png')
            .writeAsBytes(data!.buffer.asUint8List());
        image.dispose();
      });
    }

    final patientBubble = bubble('Helo');
    final professionalBubble = bubble('Halo Emi');
    final longBubble = bubble(longText);
    expect(patientBubble.width, 124);
    expect(patientBubble.right, 390 - 16);
    expect(professionalBubble.left, 16);
    expect(professionalBubble.width, inInclusiveRange(240, 290));
    expect(longBubble.width, closeTo((390 - 32) * .85, .01));
    expect(longBubble.height, greaterThan(professionalBubble.height));
    expect(tester.takeException(), isNull);
    await capture('standard');

    tester.view.physicalSize = const Size(260, 844);
    // Chat's live connection can keep scheduling frames during a resize.
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(bubble('Helo').width, 124);
    expect(bubble('Halo Emi').width, closeTo((260 - 32) * .85, .01));
    expect(tester.takeException(), isNull);
    await capture('narrow');
  });
}
