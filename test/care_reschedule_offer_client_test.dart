import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:malva_mental_health/src/services/malva_api_client.dart';
import 'package:malva_mental_health/src/time/wib.dart';

void main() {
  test('reschedule request carries the original WIB time for conflict checks',
      () async {
    final api = MalvaApiClient(
      baseUrl: 'http://backend.test',
      httpClient: MockClient((request) async {
        expect(request.url.path, '/v1/care-sessions/session-1/reschedule');
        expect(jsonDecode(request.body), {
          'scheduled_at': '2026-12-07T15:00',
          'expected_scheduled_at': '2026-12-02T15:00',
        });
        return http.Response('{"session":{"id":"session-1"}}', 200);
      }),
    );
    final result = await api.rescheduleCareSession(
      accessToken: 'test',
      sessionId: 'session-1',
      scheduledAt: '2026-12-07T15:00',
      expectedScheduledAt: wibFromParts(2026, 12, 2, 15),
    );
    expect(result.session.id, 'session-1');
  });

  test('legacy reschedules keep their quota and explicit quota wins', () {
    final legacy = BackendCareSession.fromJson({'reschedule_count': 1});
    final current = BackendCareSession.fromJson({
      'reschedule_count': 1,
      'patient_reschedule_remaining': 1,
      'original_scheduled_at': '2026-12-02T15:00:00+07:00',
      'reschedule_offer': {
        'id': 'offer-1',
        'status': 'pending',
        'original_scheduled_at': '2026-12-02T15:00:00+07:00',
        'proposed_scheduled_at': '2026-12-03T19:30:00+07:00',
        'expires_at': '2026-12-01T17:00:00+07:00',
        'note': 'Tawaran waktu khusus',
        'follow_up_required': true,
      },
    });

    expect(legacy.patientRescheduleRemaining, 0);
    expect(current.patientRescheduleRemaining, 1);
    expect(current.originalScheduledAt?.hour, 15);
    expect(current.rescheduleOffer?.proposedScheduledAt.hour, 19);
    expect(current.rescheduleOffer?.followUpRequired, isTrue);
  });
}
