import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:malva_mental_health/src/services/malva_api_client.dart';
import 'package:malva_mental_health/src/services/server_clock.dart';
import 'package:malva_mental_health/src/time/wib.dart';
import 'package:malva_mental_health/src/widgets/patient_session_actions.dart';

void main() {
  testWidgets('patient reschedule inside 24 hours displays a tappable lock',
      (tester) async {
    final session = BackendCareSession(
      id: 'session',
      patientId: 'patient',
      professionalId: 'professional',
      status: 'scheduled',
      scheduledAt: wibIso(ServerClock.now().add(const Duration(hours: 2))),
    );
    var rescheduled = false;
    await tester.pumpWidget(MaterialApp(
      theme: ThemeData(splashFactory: InkRipple.splashFactory),
      home: Scaffold(
        body: PatientSessionActions(
          session: session,
          initiallyExpanded: true,
          onReschedule: () => rescheduled = true,
        ),
      ),
    ));
    await tester.tap(find.text('Reschedule <24 Jam'));
    await tester.pumpAndSettle();
    expect(find.byIcon(Icons.lock_outline), findsOneWidget);
    expect(rescheduled, isTrue);
  });
}
