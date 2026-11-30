import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:malva_mental_health/src/models.dart';
import 'package:malva_mental_health/src/screens/chat/session_reschedule_offer_card.dart';
import 'package:malva_mental_health/src/time/wib.dart';

void main() {
  testWidgets('current offer shows its action and WIB proposed range',
      (tester) async {
    var opened = false;
    await tester.pumpWidget(_card('pending', onAction: () => opened = true));
    expect(
        find.textContaining('Kamis, 03/12/2026 • 19:30–20:30 WIB',
            findRichText: true),
        findsOneWidget);
    await tester.tap(find.text('Tinjau & Respons Tawaran'));
    expect(opened, isTrue);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('past deadline disables the pending offer action',
      (tester) async {
    await tester.pumpWidget(
      _card('pending', expired: true, onAction: () {}),
    );
    expect(find.text('Tinjau & Respons Tawaran'), findsNothing);
    expect(
        find.textContaining('batas respons telah berakhir', findRichText: true),
        findsOneWidget);
  });
  testWidgets('original confirmation clears follow-up copy on the old card',
      (tester) async {
    final followUp = find.textContaining('menunggu konfirmasi kehadiran',
        findRichText: true);
    await tester.pumpWidget(_card('rejected'));
    expect(followUp, findsOneWidget);
    await tester.pumpWidget(_card('rejected', originalConfirmed: true));
    expect(followUp, findsNothing);
    await tester.pumpWidget(_card('original_confirmed'));
    expect(
        find.text('Profesional Mengonfirmasi Jadwal Semula'), findsOneWidget);
    expect(
        find.textContaining('jadwal semula (Rab, 2 Des 2026',
            findRichText: true),
        findsOneWidget);
  });
}

Widget _card(
  String status, {
  bool expired = false,
  bool originalConfirmed = false,
  VoidCallback? onAction,
}) {
  final now = wibNow();
  return MaterialApp(
    theme: ThemeData(splashFactory: NoSplash.splashFactory),
    home: Scaffold(
      body: SingleChildScrollView(
        child: SizedBox(
          width: 320,
          child: SessionRescheduleOfferCard(
            originalConfirmed: originalConfirmed,
            actionLabel: 'Tinjau & Respons Tawaran',
            onAction: onAction,
            message: ChatMessage(
              id: 'message-1',
              senderId: 'pro',
              senderName: 'Profesional',
              text: '',
              timestamp: now,
              isMine: false,
              kind: 'session_reschedule_offer',
              metadata: {
                'offer_status': status,
                'original_scheduled_at': '2026-12-02T15:00:00+07:00',
                'proposed_scheduled_at': '2026-12-03T19:30:00+07:00',
                'expires_at':
                    wibIso(now.add(Duration(hours: expired ? -1 : 1))),
                'duration_minutes': '60',
                'session_type': 'video',
                'is_package': 'true',
                'patient_reschedule_remaining': '1',
                'follow_up_required': 'true',
              },
            ),
          ),
        ),
      ),
    ),
  );
}
