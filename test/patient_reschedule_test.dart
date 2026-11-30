import 'package:flutter_test/flutter_test.dart';
import 'package:malva_mental_health/src/screens/patient_reschedule_screen.dart';
import 'package:malva_mental_health/src/services/malva_api_client.dart';
import 'package:malva_mental_health/src/time/wib.dart';

void main() {
  final now = wibFromParts(2026, 12, 1, 10);
  const session = BackendCareSession(
    id: 'session',
    patientId: 'patient',
    professionalId: 'professional',
    scheduledAt: '2026-12-02T10:00+07:00',
  );

  test('exactly 24 hours is eligible for the patient reschedule cutoff', () {
    expect(patientRescheduleMeetsCutoff(session, now), isTrue);
    expect(
      patientRescheduleMeetsCutoff(
        session,
        now.add(const Duration(seconds: 1)),
      ),
      isFalse,
    );
  });

  test('target permits two hours and the full fourteenth WIB calendar day', () {
    bool allows(DateTime at) =>
        patientRescheduleTargetAllowed(session, now, at);
    expect(allows(wibFromParts(2026, 12, 1, 11, 59)), isFalse);
    expect(allows(wibFromParts(2026, 12, 1, 12)), isTrue);
    expect(allows(wibFromParts(2026, 12, 2, 10)), isFalse);
    expect(allows(wibFromParts(2026, 12, 16, 23, 59)), isTrue);
    expect(allows(wibFromParts(2026, 12, 17)), isFalse);
  });

  test('package only allows a full session between activation and expiry', () {
    final package = BackendCareSession(
      id: 'package-session',
      patientId: 'patient',
      professionalId: 'professional',
      packageId: 'package',
      scheduledAt: '2026-12-10T10:00+07:00',
      durationMinutes: 60,
      packageStartsAt: wibFromParts(2026, 12, 8, 10),
      packageExpiresAt: wibFromParts(2027, 1, 19, 10),
    );
    bool allows(DateTime at) =>
        patientRescheduleTargetAllowed(package, now, at);
    expect(allows(wibFromParts(2026, 12, 8, 9, 59)), isFalse);
    expect(allows(wibFromParts(2026, 12, 8, 10)), isTrue);
    expect(allows(wibFromParts(2027, 1, 19, 9)), isTrue);
    expect(allows(wibFromParts(2027, 1, 19, 9, 1)), isFalse);
  });
}
