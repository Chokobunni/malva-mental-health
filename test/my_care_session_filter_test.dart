import 'package:malva_mental_health/src/services/server_clock.dart';
import 'package:malva_mental_health/src/time/wib.dart';
import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:malva_mental_health/src/models.dart';
import 'package:malva_mental_health/src/providers/auth_providers.dart';
import 'package:malva_mental_health/src/screens/my_care_screen.dart';
import 'package:malva_mental_health/src/services/malva_api_client.dart';
import 'package:malva_mental_health/src/theme.dart';

const _patientSession = AuthSession(
  role: UserRole.patient,
  identifier: 'pasien@malva.app',
  displayName: 'Pasien',
  backendUserId: 'user_pasien_1',
  accessToken: 'token_test',
);

Map<String, dynamic> _sessionJson({
  required String id,
  required String status,
  required String professionalName,
  required String scheduledAt,
}) =>
    <String, dynamic>{
      'id': id,
      'patient_id': 'user_pasien_1',
      'professional_id': 'user_pro_1',
      'professional_name': professionalName,
      'session_type': 'chat',
      'scheduled_at': scheduledAt,
      'duration_minutes': 30,
      'status': status,
    };

Map<String, dynamic> _aktif() => _sessionJson(
      id: 'sess_aktif',
      status: 'scheduled',
      professionalName: 'dr. Aktif',
      scheduledAt: '2099-01-02T10:00:00+07:00',
    );

Map<String, dynamic> _selesai() => _sessionJson(
      id: 'sess_selesai',
      status: 'completed',
      professionalName: 'dr. Selesai',
      scheduledAt: '2026-01-05T10:00:00+07:00',
    );

Map<String, dynamic> _batal() => _sessionJson(
      id: 'sess_batal',
      status: 'cancelled_by_patient',
      professionalName: 'dr. Batal',
      scheduledAt: '2026-01-06T10:00:00+07:00',
    );

Map<String, dynamic> _tidakHadir() => _sessionJson(
      id: 'sess_hadir',
      status: 'no_show',
      professionalName: 'dr. Tidak Hadir',
      scheduledAt: '2026-01-07T10:00:00+07:00',
    );

Map<String, dynamic> _menungguBayar() => _sessionJson(
      id: 'sess_bayar',
      status: 'pending_payment',
      professionalName: 'dr. Menunggu Bayar',
      scheduledAt: '2026-01-08T10:00:00+07:00',
    );

http.Response _json(Object body, {int status = 200}) => http.Response(
      jsonEncode(body),
      status,
      headers: {'content-type': 'application/json'},
    );

http.Client _careClient(List<Map<String, dynamic>> sessions) {
  return _FakeClient((request) async {
    switch ('${request.method} ${request.url.path}') {
      case 'GET /v1/care-packages':
        return _json({'packages': const []});
      case 'GET /v1/care-sessions':
        return _json({'sessions': sessions});
      case 'GET /v1/patient-professional-links':
        return _json({'links': const []});
    }
    return _json({'error': 'unexpected'}, status: 404);
  });
}

Widget _wrap(MalvaApiClient api) {
  final container = ProviderContainer(
    overrides: [apiClientProvider.overrideWithValue(api)],
  );
  addTearDown(container.dispose);
  return UncontrolledProviderScope(
    container: container,
    child: MaterialApp(
      theme: buildMalvaTheme().copyWith(splashFactory: InkRipple.splashFactory),
      home: MyCareScreen(session: _patientSession, apiClient: api),
    ),
  );
}

Future<void> _openTab(WidgetTester tester, String tab) async {
  // These filter assertions compare every card at once in the new roomy layout.
  tester.view.physicalSize = const Size(800, 1400);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  await tester.pumpAndSettle();
  await tester.tap(find.widgetWithText(ChoiceChip, tab));
  await tester.pumpAndSettle();
}

Future<void> _tapFilter(WidgetTester tester, String label) async {
  await tester.tap(find.widgetWithText(ChoiceChip, label));
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('history filters stay in one row on a narrow phone',
      (tester) async {
    tester.view.physicalSize = const Size(320, 860);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final api = MalvaApiClient(
        baseUrl: 'http://backend.test',
        httpClient: _careClient([_selesai(), _batal(), _tidakHadir()]));
    await tester.pumpWidget(_wrap(api));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(ChoiceChip, 'Riwayat'));
    await tester.pumpAndSettle();

    final labels = ['Selesai 1', 'Dibatalkan 1', 'Tidak Hadir 1', 'Semua 3'];
    final chips = labels.map((label) => find.widgetWithText(ChoiceChip, label));
    final first = tester.getCenter(chips.first).dy;
    for (final chip in chips.skip(1)) {
      expect(tester.getCenter(chip).dy, first);
    }
    await tester.ensureVisible(chips.last);
    await tester.pumpAndSettle();
    await tester.tap(chips.last);
    await tester.pumpAndSettle();
    expect(find.text('3 sesi'), findsOneWidget);
  });

  testWidgets(
      'future session card explains check-in and keeps other actions collapsed',
      (tester) async {
    final upcoming = _aktif()
      ..['scheduled_at'] =
          wibIso(ServerClock.now().add(const Duration(hours: 22)))
      ..['session_type'] = 'video'
      ..['package_id'] = 'package-synthetic';
    final api = MalvaApiClient(
        baseUrl: 'http://backend.test', httpClient: _careClient([upcoming]));
    await tester.pumpWidget(_wrap(api));
    await tester.pumpAndSettle();
    await _openTab(tester, 'Jadwal');
    expect(find.text('Video'), findsOneWidget);
    expect(find.text('Video call mendatang'), findsOneWidget);
    expect(find.textContaining('Paket'), findsWidgets);
    expect(find.text('Check-in dibuka 10 menit sebelum sesi.'), findsOneWidget);
    expect(find.text('Aksi lain'), findsOneWidget);
    expect(find.text('Profil'), findsNothing);
    expect(find.text('Reschedule'), findsNothing);
    expect(find.text('Batal'), findsNothing);
    expect(find.text('Kehadiran saya'), findsNothing);
    expect(find.text('Gabung'), findsNothing);
    await tester.ensureVisible(find.text('Aksi lain'));
    await tester.tap(find.text('Aksi lain'));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.text('Reschedule <24 Jam'));
    await tester.tap(find.text('Reschedule <24 Jam'));
    await tester.pumpAndSettle();
    expect(find.text('Kelola Jadwal Sesi'), findsOneWidget);
    expect(
      tester
          .widget<FilledButton>(
            find.widgetWithText(FilledButton, 'Ubah Jadwal Terkunci'),
          )
          .onPressed,
      isNull,
    );
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('history card keeps type summary and cancellation reason',
      (tester) async {
    final cancelled = _batal()
      ..['summary_for_patient'] = 'Lanjutkan latihan napas.'
      ..['cancel_reason'] = 'Jadwal berbenturan.';
    final api = MalvaApiClient(
        baseUrl: 'http://backend.test', httpClient: _careClient([cancelled]));
    await tester.pumpWidget(_wrap(api));
    await tester.pumpAndSettle();
    await _openTab(tester, 'Riwayat');
    await _tapFilter(tester, 'Dibatalkan 1');
    expect(find.textContaining('Chat'), findsOneWidget);
    final detail = find.text('Lihat Detail & Catatan Sesi');
    expect(detail, findsOneWidget);
    await tester.ensureVisible(detail);
    await tester.tap(detail);
    await tester.pumpAndSettle();
    expect(find.text('Alasan: Jadwal berbenturan.'), findsOneWidget);
    expect(find.text('Kehadiran saya'), findsNothing);
    expect(find.text('Join'), findsNothing);
    expect(find.widgetWithText(OutlinedButton, 'Tidak hadir'), findsNothing);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('filter "Dibatalkan" hanya menampilkan sesi yang dibatalkan',
      (tester) async {
    final api = MalvaApiClient(
        baseUrl: 'http://backend.test',
        httpClient:
            _careClient([_aktif(), _selesai(), _batal(), _tidakHadir()]));
    await tester.pumpWidget(_wrap(api));
    await tester.pumpAndSettle();
    await _openTab(tester, 'Riwayat');

    // Default Riwayat adalah Selesai.
    expect(find.text('dr. Selesai'), findsOneWidget);
    expect(find.text('dr. Batal'), findsNothing);
    expect(find.text('dr. Tidak Hadir'), findsNothing);

    await _tapFilter(tester, 'Dibatalkan 1');

    expect(find.text('dr. Batal'), findsOneWidget,
        reason: 'sesi yang dibatalkan tetap tampil');
    expect(find.text('dr. Selesai'), findsNothing,
        reason: 'sesi selesai tidak boleh ikut di filter Dibatalkan');
    expect(find.text('dr. Tidak Hadir'), findsNothing,
        reason: 'sesi tidak hadir tidak boleh ikut di filter Dibatalkan');
  });

  testWidgets('filter tanpa hasil menampilkan empty state spesifik',
      (tester) async {
    // Tanpa sesi no_show: chip "Tidak hadir" ada tapi kosong.
    final api = MalvaApiClient(
        baseUrl: 'http://backend.test',
        httpClient: _careClient([_aktif(), _selesai(), _batal()]));
    await tester.pumpWidget(_wrap(api));
    await tester.pumpAndSettle();
    await _openTab(tester, 'Riwayat');

    await _tapFilter(tester, 'Tidak Hadir 0');

    expect(find.text('Belum ada riwayat sesi'), findsOneWidget);
    expect(find.text('0 sesi'), findsOneWidget);
  });

  testWidgets('filter "Semua" mengembalikan seluruh sesi', (tester) async {
    final api = MalvaApiClient(
        baseUrl: 'http://backend.test',
        httpClient:
            _careClient([_aktif(), _selesai(), _batal(), _tidakHadir()]));
    await tester.pumpWidget(_wrap(api));
    await tester.pumpAndSettle();
    await _openTab(tester, 'Riwayat');

    await _tapFilter(tester, 'Dibatalkan 1');
    expect(find.text('dr. Selesai'), findsNothing);

    await _tapFilter(tester, 'Semua 3');

    expect(find.text('dr. Selesai'), findsOneWidget);
    expect(find.text('dr. Batal'), findsOneWidget);
    expect(find.text('dr. Tidak Hadir'), findsOneWidget);
  });

  testWidgets('filter tidak muncul di tab Paket (kartu paket tidak difilter)',
      (tester) async {
    final api = MalvaApiClient(
        baseUrl: 'http://backend.test',
        httpClient:
            _careClient([_aktif(), _selesai(), _batal(), _tidakHadir()]));
    await tester.pumpWidget(_wrap(api));
    await tester.pumpAndSettle();

    await _openTab(tester, 'Terhubung');
    expect(find.widgetWithText(ChoiceChip, 'Semua 4'), findsNothing);
    expect(find.widgetWithText(ChoiceChip, 'Dibatalkan 1'), findsNothing);
    expect(find.text('Belum ada paket'), findsOneWidget);
  });

  // ------------------------------------------------------------------
  // Chip PER TAB + state filter terpisah
  // ------------------------------------------------------------------

  testWidgets('Jadwal only shows upcoming consultations', (tester) async {
    final api = MalvaApiClient(
        baseUrl: 'http://backend.test',
        httpClient:
            _careClient([_aktif(), _selesai(), _batal(), _tidakHadir()]));
    await tester.pumpWidget(_wrap(api));
    await _openTab(tester, 'Jadwal');
    expect(find.text('dr. Aktif'), findsOneWidget);
    expect(find.text('Sesi chat mendatang'), findsOneWidget);
    expect(find.text('dr. Batal'), findsNothing);
    expect(find.widgetWithText(ChoiceChip, 'Dibatalkan 0'), findsNothing);
  });

  testWidgets('pilihan "Dibatalkan" di Riwayat tidak bocor ke tab Jadwal',
      (tester) async {
    final api = MalvaApiClient(
        baseUrl: 'http://backend.test',
        httpClient:
            _careClient([_aktif(), _selesai(), _batal(), _tidakHadir()]));
    await tester.pumpWidget(_wrap(api));
    await tester.pumpAndSettle();

    await _openTab(tester, 'Riwayat');
    await _tapFilter(tester, 'Dibatalkan 1');
    expect(find.text('dr. Batal'), findsOneWidget);

    await _openTab(tester, 'Jadwal');

    // Tab Jadwal memakai filternya sendiri ("Semua") -> daftar sesi aktif,
    // BUKAN empty state "Belum ada sesi yang dibatalkan".
    expect(find.text('dr. Aktif'), findsOneWidget);
    expect(find.text('Belum ada sesi yang dibatalkan'), findsNothing,
        reason: 'empty state milik tab Riwayat tidak boleh muncul di Jadwal');
    expect(find.widgetWithText(ChoiceChip, 'Semua 1'), findsNothing);
  });

  testWidgets('state filter tiap tab independen dan bertahan saat berpindah',
      (tester) async {
    final api = MalvaApiClient(
        baseUrl: 'http://backend.test',
        httpClient:
            _careClient([_aktif(), _selesai(), _batal(), _tidakHadir()]));
    await tester.pumpWidget(_wrap(api));
    await tester.pumpAndSettle();

    // Riwayat: pilih "Tidak hadir".
    await _openTab(tester, 'Riwayat');
    await _tapFilter(tester, 'Tidak Hadir 1');
    expect(find.text('dr. Tidak Hadir'), findsOneWidget);
    expect(find.text('dr. Batal'), findsNothing);

    // Jadwal: filter sendiri, semua sesi aktif tampil.
    await _openTab(tester, 'Jadwal');
    expect(find.text('dr. Aktif'), findsOneWidget);
    expect(find.text('dr. Tidak Hadir'), findsNothing);

    // Kembali ke Riwayat: pilihan "Tidak hadir" masih berlaku.
    await _openTab(tester, 'Riwayat');
    expect(find.text('dr. Tidak Hadir'), findsOneWidget);
    expect(find.text('dr. Selesai'), findsNothing,
        reason:
            'filter Riwayat tidak boleh ter-reset oleh kunjungan ke Jadwal');
  });

  testWidgets(
      'sesi pending_payment tampil di Jadwal, tanpa dihitung dalam riwayat',
      (tester) async {
    final api = MalvaApiClient(
        baseUrl: 'http://backend.test',
        httpClient: _careClient([_aktif(), _menungguBayar(), _selesai()]));
    await tester.pumpWidget(_wrap(api));
    await _openTab(tester, 'Jadwal');
    expect(find.text('dr. Menunggu Bayar'), findsOneWidget);
    await _openTab(tester, 'Riwayat');
    await _tapFilter(tester, 'Semua 1');
    expect(find.text('dr. Menunggu Bayar'), findsNothing);
    expect(find.text('dr. Selesai'), findsOneWidget);
  });
}

class _FakeClient extends http.BaseClient {
  _FakeClient(this.handler);

  final FutureOr<http.Response> Function(http.Request request) handler;

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    final body = request is http.Request ? request.body : '';
    final replay = http.Request(request.method, request.url)
      ..headers.addAll(request.headers)
      ..body = body;
    final response = await handler(replay);
    return http.StreamedResponse(
      Stream.value(response.bodyBytes),
      response.statusCode,
      headers: response.headers,
      request: request,
    );
  }
}
