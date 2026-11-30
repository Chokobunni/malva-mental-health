import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:malva_mental_health/src/models.dart';
import 'package:malva_mental_health/src/providers/providers.dart';
import 'package:malva_mental_health/src/screens/history_log_screen.dart';
import 'package:malva_mental_health/src/screens/medication_history_screen.dart';
import 'package:malva_mental_health/src/screens/mood_medication_checkin_screen.dart';
import 'package:malva_mental_health/src/services/malva_api_client.dart';

void main() {
  testWidgets('header history follows the active check-in tab', (tester) async {
    final api = MalvaApiClient(
        baseUrl: 'https://checkin.test',
        httpClient: MockClient((request) async => http.Response(
            jsonEncode({
              'checkins': [],
              'medications': [],
              'medication_logs': [],
            }),
            200)));
    final container = ProviderContainer();
    addTearDown(container.dispose);
    const session = AuthSession(
      role: UserRole.patient,
      identifier: 'patient',
      backendUserId: 'patient',
      displayName: 'Pasien',
      accessToken: 'token',
    );
    container.read(authStateProvider.notifier).setSession(session);
    await tester.pumpWidget(UncontrolledProviderScope(
      container: container,
      child: MaterialApp(
        home: MoodMedicationCheckinScreen(
          session: session,
          apiClient: api,
        ),
      ),
    ));
    await tester.pumpAndSettle();

    expect(find.byTooltip('Riwayat Mood'), findsOneWidget);
    final historyButton = find.byKey(const ValueKey('checkin-history'));
    expect(tester.getSemantics(historyButton).tooltip, 'Riwayat Mood');
    expect(tester.getSemantics(historyButton).parent?.label,
        isNot('Riwayat Mood'));
    await tester.tap(find.byTooltip('Riwayat Mood'));
    await tester.pumpAndSettle();
    expect(find.byType(HistoryLogScreen), findsOneWidget);
    expect(find.text('Riwayat Mood'), findsOneWidget);
    await tester.pageBack();
    await tester.pumpAndSettle();

    await tester.tap(find.text('Obat'));
    await tester.pumpAndSettle();
    expect(find.byTooltip('Riwayat Obat'), findsOneWidget);
    expect(tester.getSemantics(historyButton).tooltip, 'Riwayat Obat');
    expect(tester.getSemantics(historyButton).parent?.label,
        isNot('Riwayat Obat'));
    expect(find.text('Lihat riwayat obat'), findsNothing);
    await tester.tap(find.byTooltip('Riwayat Obat'));
    await tester.pumpAndSettle();
    expect(find.byType(MedicationHistoryScreen), findsOneWidget);
    expect(find.text('Riwayat Minum Obat'), findsOneWidget);
    await tester.tap(find.byTooltip('Kembali'));
    await tester.pumpAndSettle();
    expect(find.byTooltip('Riwayat Obat'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
