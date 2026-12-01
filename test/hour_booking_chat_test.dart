import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:malva_mental_health/src/models.dart';
import 'package:malva_mental_health/src/providers/providers.dart';
import 'package:malva_mental_health/src/platform/platform_providers.dart';
import 'package:malva_mental_health/src/screens/booking/consent_request_sheet.dart';
import 'package:malva_mental_health/src/screens/messages_list_screen.dart';
import 'package:malva_mental_health/src/screens/chat_screen.dart';
import 'package:malva_mental_health/src/services/malva_api_client.dart';
import 'package:malva_mental_health/src/time/wib.dart';

import 'web/web_test_helpers.dart' show InMemorySecureStore;

const _patient = AuthSession(
    role: UserRole.patient,
    identifier: 'p',
    backendUserId: 'p',
    displayName: 'Pasien',
    accessToken: 'patient-token');

class _NetworkOverrides extends HttpOverrides {
  @override
  HttpClient createHttpClient(SecurityContext? context) =>
      super.createHttpClient(context);
}

void main() {
  setUpAll(() => HttpOverrides.runWithHttpOverrides(
      () => WebSocket.userAgent, _NetworkOverrides()));
  for (final package in [false, true]) {
    testWidgets(
        '${package ? 'continuous' : 'one-time'} shows all sharing choices',
        (tester) async {
      initializeWib();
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
      final api = MalvaApiClient(
          baseUrl: 'http://127.0.0.1:${server.port}',
          httpClient: MockClient((request) async {
            Object body = {};
            if (request.url.path == '/v1/chat-permission') {
              body = {
                'access': {
                  'can_share': true,
                  'has_active_package': package,
                  'in_session': !package,
                  'can_send_text': !package,
                  'session_id': package ? '' : 'one-time',
                  if (!package)
                    'session_ends_at':
                        wibIso(wibNow().add(const Duration(minutes: 45))),
                }
              };
            } else if (request.url.path == '/v1/messages') {
              body = {'messages': []};
            }
            return http.Response(jsonEncode(body), 200);
          }));
      final container = ProviderContainer(
          overrides: [apiClientProvider.overrideWithValue(api)]);
      addTearDown(container.dispose);
      container.read(authStateProvider.notifier).setSession(_patient);
      await tester.runAsync(() => tester.pumpWidget(UncontrolledProviderScope(
          container: container,
          child: const MaterialApp(
              home: ChatScreen(otherUserId: 'pro', otherUserName: 'Dokter')))));
      // Let the real socket handshake resolve before settling the widget clock.
      for (var attempt = 0;
          attempt < 100 &&
              find.text('Status belum diketahui').evaluate().isEmpty;
          attempt++) {
        await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 20)));
        await tester.pump();
      }
      expect(sockets, hasLength(1));
      expect(find.text('Status belum diketahui'), findsOneWidget);
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('Bagikan data'));
      await tester.pumpAndSettle();
      expect(find.text('Ringkasan (Mini Summary)'), findsNothing);
      expect(find.byTooltip('Tutup'), findsOneWidget);
      for (final label in [
        'Riwayat Asesmen',
        'Obat & Resep',
        'Riwayat Terapi',
        'Target & Kebiasaan',
        'Jurnal'
      ]) {
        expect(find.text(label), findsOneWidget);
      }
      expect(tester.takeException(), isNull);
      await tester.runAsync(() => tester.pumpWidget(const SizedBox()));
    });
  }

  testWidgets('one-time sharing waits for a successful consent save',
      (tester) async {
    tester.view.physicalSize = const Size(500, 1400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    var attempts = 0;
    bool? accepted;
    final api = MalvaApiClient(
        baseUrl: 'https://backend.test',
        httpClient: MockClient((request) async {
          expect(request.url.path, '/v1/privacy/consents');
          expect(request.headers['authorization'], 'Bearer patient-token');
          if (request.method == 'GET') {
            return http.Response('{"consent":{"share_timeline":false}}', 200);
          }
          attempts++;
          if (attempts == 1) {
            return http.Response('{"error":"Consent belum tersimpan"}', 503);
          }
          return http.Response(
              jsonEncode({'consent': jsonDecode(request.body)}), 200);
        }));
    final container = ProviderContainer(overrides: [
      apiClientProvider.overrideWithValue(api),
      secureStoreProvider.overrideWithValue(InMemorySecureStore()),
    ]);
    addTearDown(container.dispose);
    container.read(authStateProvider.notifier).setSession(_patient);
    await tester.pumpWidget(UncontrolledProviderScope(
        container: container,
        child: MaterialApp(home: Scaffold(body: Builder(builder: (context) {
          return TextButton(
              onPressed: () async {
                accepted = await showConsentRequestSheet(
                    context: context,
                    professionalId: 'pro',
                    professionalName: 'Profesional Uji',
                    oneTime: true);
              },
              child: const Text('Consent'));
        })))));
    await tester.tap(find.text('Consent'));
    await tester.pumpAndSettle();
    expect(find.textContaining('selama sesi konsultasi berlangsung'),
        findsOneWidget);
    expect(find.byType(Switch), findsNWidgets(7));
    await tester.tap(find.text('Simpan'));
    await tester.pumpAndSettle();
    expect(attempts, 1);
    expect(accepted, isNull);
    expect(find.text('Simpan'), findsOneWidget);
    await tester.tap(find.text('Simpan'));
    await tester.pumpAndSettle();
    expect(attempts, 2);
    expect(accepted, isTrue);
    expect(
        find.textContaining('berlaku saat sesi berlangsung'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
  });

  test('new booking and package sessions default to one-hour video', () async {
    final bodies = <Map<String, dynamic>>[];
    final api = MalvaApiClient(
        baseUrl: 'https://backend.test',
        httpClient: MockClient((request) async {
          bodies.add(jsonDecode(request.body) as Map<String, dynamic>);
          return http.Response(
              jsonEncode({
                'session': {'id': 's'},
                'booking': {'id': 'b'}
              }),
              200);
        }));
    await api.createBooking(
        accessToken: 'token',
        professionalId: 'pro',
        bookingDate: '2026-12-01',
        price: 100);
    await api.createPackageSessionBooking(
        accessToken: 'token',
        packageId: 'pkg',
        bookingDate: '2026-12-01',
        slotTime: '09:00');
    await api.scheduleSession(
        accessToken: 'token',
        packageId: 'pkg',
        scheduledAt: '2026-12-01T09:00');
    for (final body in bodies) {
      expect(body['duration_minutes'], 60);
      expect(body['session_type'], 'video');
    }
    expect(bodies.first['service_type'], 'quick_consult_video');
  });

  testWidgets(
      'messages resolves provider auth and includes an empty scheduled conversation',
      (tester) async {
    initializeWib();
    final api = MalvaApiClient(
        baseUrl: 'https://backend.test',
        httpClient: MockClient((request) async {
          expect(request.headers['authorization'], 'Bearer patient-token');
          Object body = <String, Object?>{};
          if (request.url.path == '/v1/patient-professional-links') {
            body = {
              'links': [
                {
                  'professional_user_id': 'pro',
                  'patient_id': 'p',
                  'professional_display_name': 'dr. Baru',
                  'status': 'active'
                },
                {
                  'professional_user_id': 'old-pro',
                  'patient_id': 'p',
                  'professional_display_name': 'dr. Lama',
                  'status': 'expired'
                },
              ]
            };
          }
          return http.Response(jsonEncode(body), 200);
        }));
    final container = ProviderContainer(
        overrides: [apiClientProvider.overrideWithValue(api)]);
    addTearDown(container.dispose);
    container.read(authStateProvider.notifier).setSession(_patient);
    await tester.pumpWidget(UncontrolledProviderScope(
        container: container,
        child: const MaterialApp(home: MessagesListScreen())));
    await tester.pumpAndSettle();
    expect(find.text('dr. Baru'), findsOneWidget);
    expect(find.text('Riwayat'), findsOneWidget);
    expect(find.text('dr. Lama'), findsOneWidget);
    expect(find.text('Expired'), findsOneWidget);
    expect(find.textContaining('Mode offline'), findsNothing);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });
}
