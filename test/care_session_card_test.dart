import 'dart:convert';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:malva_mental_health/src/providers/providers.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:malva_mental_health/src/models.dart';
import 'package:malva_mental_health/src/screens/professional_session_notes_screen.dart';
import 'package:malva_mental_health/src/screens/professional_reschedule_screen.dart';
import 'package:malva_mental_health/src/services/malva_api_client.dart';
import 'package:malva_mental_health/src/services/server_clock.dart';
import 'package:malva_mental_health/src/time/wib.dart';
import 'package:malva_mental_health/src/widgets/care_session_card.dart';

void main() {
  setUp(initializeWib);
  test('sectioned clinical summary round trips and legacy notes survive', () {
    final values = [
      'Keluhan yang tersimpan',
      'Evaluasi',
      'Saran',
      'Rencana',
      'Target',
      'Obat 5 mg\nStok 30',
      'Jalan pagi'
    ];
    expect(parseSessionNotes(formatSessionNotes(values)), values);
    expect(parseSessionNotes('Catatan lama bebas'),
        ['Catatan lama bebas', '', '', '', '', '', '']);
    expect(parseSessionNotes(formatSessionNotes(['', '', 'Saran', '', ''])),
        ['', '', 'Saran', '', '', '', '']);
  });
  testWidgets(
      'patient detail keeps real ID, summary, and has no completion control',
      (tester) async {
    const session = BackendCareSession(
        id: 'real-session-42',
        patientId: 'patient',
        professionalId: 'pro',
        professionalName: 'Dokter',
        status: 'completed',
        summaryForPatient: 'Ringkasan tersimpan');
    await tester.pumpWidget(ProviderScope(
        child: MaterialApp(
            home: Scaffold(
                body: CareSessionCard(
                    session: session,
                    role: UserRole.patient,
                    onOpenChat: () {},
                    onChanged: () async {})))));
    await tester.tap(find.text('Lihat Detail Sesi'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 350));
    expect(find.text('Catatan Sesi Konsultasi'), findsOneWidget);
    expect(find.text('ID Sesi Konsultasi'), findsOneWidget);
    expect(find.text('real-session-42'), findsOneWidget);
    await tester.scrollUntilVisible(find.text('Ringkasan tersimpan'), 180,
        scrollable: find.byType(Scrollable).first);
    expect(find.text('Ringkasan tersimpan'), findsOneWidget);
    expect(find.text('Selesaikan sesi'), findsNothing);
    expect(find.text('Isi Catatan Sesi'), findsNothing);
    await tester.pumpWidget(const SizedBox.shrink());
  });
  testWidgets('upcoming chat uses countdown and collapsed secondary actions',
      (tester) async {
    final session = BackendCareSession(
        id: 'future',
        patientId: 'patient',
        professionalId: 'pro',
        professionalName: 'Profesional',
        status: 'scheduled',
        scheduledAt: wibIso(ServerClock.now().add(const Duration(hours: 2))));
    await tester.pumpWidget(ProviderScope(
        child: MaterialApp(
            home: Scaffold(
                body: SingleChildScrollView(
                    child: CareSessionCard(
                        session: session,
                        role: UserRole.patient,
                        onOpenChat: () {},
                        onChanged: () async {},
                        onCancel: () {},
                        onReschedule: () {}))))));
    expect(find.text('Aksi lain'), findsOneWidget);
    expect(find.textContaining('Mulai dalam'), findsOneWidget);
    expect(find.text('Reschedule'), findsNothing);
    await tester.tap(find.text('Aksi lain'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('Reschedule <24 Jam'), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
  });
  testWidgets(
      'pending offer keeps the original appointment visible on a narrow card',
      (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(360, 810);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);
    final now = ServerClock.now();
    final original = now.add(const Duration(days: 2));
    final proposed = now.add(const Duration(days: 3));
    final session = BackendCareSession(
      id: 'session',
      patientId: 'patient',
      professionalId: 'professional',
      professionalName: 'Profesional',
      status: 'scheduled',
      scheduledAt: wibIso(original),
      rescheduleOffer: BackendCareRescheduleOffer(
        id: 'offer',
        status: 'pending',
        originalScheduledAt: original,
        proposedScheduledAt: proposed,
        expiresAt: now.add(const Duration(hours: 20)),
      ),
    );
    await tester.pumpWidget(ProviderScope(
      child: MaterialApp(
        theme: ThemeData(splashFactory: InkRipple.splashFactory),
        home: Scaffold(
          body: SingleChildScrollView(
            child: CareSessionCard(
              session: session,
              role: UserRole.patient,
              onOpenChat: () {},
              onChanged: () async {},
              onReschedule: () {},
            ),
          ),
        ),
      ),
    ));
    expect(find.text('Tawaran Perubahan Jadwal'), findsOneWidget);
    expect(find.text('Tinjau Tawaran Sekarang'), findsOneWidget);
    expect(find.textContaining(wibWeekdayDate(original)), findsOneWidget);
    expect(find.textContaining(wibWeekdayDate(proposed)), findsNothing);
    await tester.tap(find.text('Aksi lain'));
    await tester.pumpAndSettle();
    expect(find.text('Reschedule'), findsNothing);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('professional status withdraws only after confirmation',
      (tester) async {
    final now = ServerClock.now();
    final original = now.add(const Duration(days: 2));
    final offer = BackendCareRescheduleOffer(
      id: 'offer',
      status: 'pending',
      originalScheduledAt: original,
      proposedScheduledAt: original.add(const Duration(hours: 3)),
      expiresAt: now.add(const Duration(hours: 18)),
    );
    final session = BackendCareSession(
      id: 'session',
      patientId: 'patient',
      professionalId: 'pro',
      patientName: 'Emi Emi',
      status: 'scheduled',
      scheduledAt: wibIso(original),
      rescheduleOffer: offer,
    );
    String? action;
    final container = ProviderContainer();
    addTearDown(container.dispose);
    container.read(authStateProvider.notifier).setSession(const AuthSession(
        role: UserRole.professional,
        identifier: 'pro',
        backendUserId: 'pro',
        displayName: 'Profesional'));
    await tester.pumpWidget(UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          home: Builder(
              builder: (context) => Scaffold(
                    body: TextButton(
                      onPressed: () async {
                        action = await showProfessionalRescheduleStatus(
                            context, session, offer);
                      },
                      child: const Text('Kelola Status Tawaran'),
                    ),
                  )),
        )));
    await tester.tap(find.text('Kelola Status Tawaran'));
    await tester.pumpAndSettle();
    expect(find.text('Status & Konfirmasi Jadwal'), findsOneWidget);
    expect(find.text('Menunggu Respons'), findsOneWidget);
    await tester.tap(find.text('Batalkan Tawaran'));
    await tester.pumpAndSettle();
    expect(find.text('Batalkan Tawaran Waktu Khusus?'), findsOneWidget);
    await tester.tap(find.text('Kembali'));
    await tester.pumpAndSettle();
    expect(action, isNull);
    expect(find.text('Status & Konfirmasi Jadwal'), findsOneWidget);
    await tester.tap(find.text('Batalkan Tawaran'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Ya, Batalkan Tawaran'));
    await tester.pumpAndSettle();
    expect(action, 'withdraw');
    await tester.tap(find.text('Kelola Status Tawaran'));
    await tester.pumpAndSettle();
    expect(find.text('Emi Emi'), findsOneWidget);
    container.read(authStateProvider.notifier).setSession(const AuthSession(
        role: UserRole.professional,
        identifier: 'other',
        backendUserId: 'other',
        displayName: 'Profesional Lain'));
    await tester.pump();
    expect(find.text('Emi Emi'), findsNothing);
    expect(find.text('Sesi akun telah berubah.'), findsOneWidget);
  });

  testWidgets('publish writes readable summary and preserves private note',
      (tester) async {
    Map<String, dynamic>? payload;
    final api = MalvaApiClient(
        baseUrl: 'https://synthetic.test',
        httpClient: MockClient((request) async {
          if (request.method == 'GET') {
            return http.Response('{"goals":[],"medications":[]}', 200);
          }
          payload = jsonDecode(request.body) as Map<String, dynamic>;
          return http.Response(
              jsonEncode({
                'session': {
                  'id': 'notes-session',
                  'patient_id': 'patient',
                  'professional_id': 'pro',
                  'status': 'completed'
                }
              }),
              200);
        }));
    const owner = AuthSession(
        role: UserRole.professional,
        identifier: 'pro',
        displayName: 'Pro',
        backendUserId: 'pro',
        accessToken: 'token');
    final session = BackendCareSession(
        scheduledAt:
            wibIso(ServerClock.now().subtract(const Duration(hours: 2))),
        id: 'notes-session',
        patientId: 'patient',
        professionalId: 'pro',
        status: 'completed',
        summaryForPatient: 'Legacy summary',
        privateNote: 'Private existing');
    await tester.pumpWidget(ProviderScope(
        overrides: [currentSessionProvider.overrideWith((ref) => owner)],
        child: MaterialApp(
            home: ProfessionalSessionNotesScreen(
                session: session, apiClient: api))));
    await tester.enterText(find.byType(TextField).first, 'Keluhan diperbarui');
    await tester.tap(find.text('Pratinjau Ringkasan'));
    await tester.pumpAndSettle();
    expect(payload, isNull);
    expect(find.text('Pratinjau Ringkasan Sesi'), findsOneWidget);
    expect(find.text('Private existing'), findsNothing);
    await tester.tap(find.text('Tutup Pratinjau'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Simpan Catatan'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 350));
    expect(
        payload?['summary_for_patient'], 'Keluhan Utama\nKeluhan diperbarui');
    expect(payload?['private_note'], 'Private existing');
    expect(payload?.containsKey('status'), false);
    await tester.pumpWidget(const SizedBox.shrink());
  });
}
