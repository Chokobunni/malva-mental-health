import 'dart:async';

import 'package:flutter/material.dart';

import '../../models.dart';
import '../../services/server_clock.dart';
import '../../time/wib.dart';

class SessionRescheduleOfferCard extends StatefulWidget {
  const SessionRescheduleOfferCard({
    super.key,
    required this.message,
    this.actionLabel,
    this.onAction,
    this.originalConfirmed = false,
  });

  final ChatMessage message;
  final String? actionLabel;
  final VoidCallback? onAction;
  final bool originalConfirmed;

  @override
  State<SessionRescheduleOfferCard> createState() =>
      _SessionRescheduleOfferCardState();
}

class _SessionRescheduleOfferCardState
    extends State<SessionRescheduleOfferCard> {
  Timer? _timer;
  Map<String, dynamic> get _data => widget.message.metadata ?? const {};

  DateTime? _date(String key) => parseWibStored(_data[key]?.toString());
  bool _flag(String key) => _data[key]?.toString() == 'true';

  @override
  void initState() {
    super.initState();
    final expires = _date('expires_at');
    if (widget.onAction != null &&
        _data['offer_status'] == 'pending' &&
        expires != null &&
        ServerClock.now().isBefore(expires)) {
      _timer = Timer.periodic(const Duration(seconds: 1), (timer) {
        if (!ServerClock.now().isBefore(expires)) timer.cancel();
        setState(() {});
      });
    }
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  static const _ink = Color(0xff192232);
  static const _body = Color(0xff455263);
  static const _bold = TextStyle(fontWeight: FontWeight.w800, color: _ink);

  String _compact(DateTime? date, {bool original = false}) {
    if (date == null) return 'Jadwal tidak tersedia';
    const months = [
      'Jan',
      'Feb',
      'Mar',
      'Apr',
      'Mei',
      'Jun',
      'Jul',
      'Agu',
      'Sep',
      'Okt',
      'Nov',
      'Des',
    ];
    final day = wibWeekdayName(date).substring(0, 3);
    final label = '$day, ${date.day} ${months[date.month - 1]} ${date.year}';
    final time = formatWibBubbleTime(date);
    return original ? '$label • $time WIB' : '$label ($time WIB)';
  }

  TextSpan _strong(String text) => TextSpan(text: text, style: _bold);

  Widget _paragraph(List<InlineSpan> spans, {Color color = _body}) => Text.rich(
        TextSpan(children: spans),
        style: TextStyle(color: color, fontSize: 13, height: 1.5),
      );

  @override
  Widget build(BuildContext context) {
    final status = _data['offer_status']?.toString();
    final original = _date('original_scheduled_at');
    final proposed = _date('proposed_scheduled_at');
    final expires = _date('expires_at');
    final remaining = expires?.difference(ServerClock.now()) ?? Duration.zero;
    final pending = status == 'pending';
    final accepted = status == 'accepted';
    final rejected = status == 'rejected';
    final originalConfirmed = status == 'original_confirmed';
    final cancelled = _flag('session_cancelled');
    final followUp = _flag('follow_up_required') && !widget.originalConfirmed;
    final isPackage = _flag('is_package');
    final sessionType = _data['session_type'] == 'video' ? 'Video' : 'Chat';
    final sessionLabel =
        isPackage ? 'Paket ($sessionType)' : 'Quick $sessionType';
    final quota =
        int.tryParse(_data['patient_reschedule_remaining'].toString());
    final quotaLabel = quota == null ? '' : ' (tetap $quota/1)';
    final (title, icon, color, tint, border) = switch (status) {
      'pending' => (
          'oleh Profesional',
          Icons.event_repeat,
          const Color(0xff501878),
          const Color(0xfff8f2fb),
          const Color(0xffe7d2eb)
        ),
      'accepted' || 'original_confirmed' => (
          'Disetujui',
          Icons.event_available_outlined,
          const Color(0xff105a48),
          const Color(0xffeafbf4),
          const Color(0xffb8ead9)
        ),
      'rejected' => (
          'Ditolak',
          Icons.event_busy_outlined,
          const Color(0xff8c193b),
          const Color(0xfffdf2f4),
          const Color(0xfff2d6dd)
        ),
      _ => (
          switch (status) {
            'withdrawn' => 'Ditarik',
            'slot_taken' => 'Tidak Tersedia',
            _ => 'Kedaluwarsa',
          },
          Icons.timer_off_outlined,
          const Color(0xff7b431c),
          const Color(0xfffcf9eb),
          const Color(0xffefe4a3)
        ),
    };
    final reason = _data['expiry_reason']?.toString();
    final note = _data['note']?.toString().trim() ?? '';
    final showAction = widget.onAction != null &&
        widget.actionLabel != null &&
        (!pending || remaining > Duration.zero);
    final protection = isPackage
        ? 'kredit sesi dikembalikan 100%.'
        : 'dana sesi dikembalikan 100%.';
    final activeSchedule = [
      const TextSpan(text: 'Sesi tetap mengacu pada '),
      _strong('jadwal semula (${_compact(original, original: true)})'),
      TextSpan(
          text: followUp
              ? ' sambil menunggu konfirmasi kehadiran profesional.'
              : '.'),
    ];

    Widget panel(IconData icon, List<InlineSpan> text) => Container(
          padding: const EdgeInsets.all(12),
          decoration: BoxDecoration(
            color: tint,
            border: Border.all(color: border),
            borderRadius: BorderRadius.circular(17),
          ),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Container(
                padding: const EdgeInsets.all(6),
                decoration: BoxDecoration(
                  color: border.withValues(alpha: .72),
                  shape: BoxShape.circle,
                ),
                child: Icon(icon, size: 16, color: color),
              ),
              const SizedBox(width: 10),
              Expanded(child: _paragraph(text, color: color)),
            ],
          ),
        );

    final proposedLabel = proposed == null
        ? 'Jadwal tidak tersedia'
        : '${wibWeekdayDate(proposed)} • ${formatWibBubbleTime(proposed)}'
            '–${formatWibBubbleTime(proposed.add(Duration(minutes: int.tryParse(_data['duration_minutes'].toString()) ?? 60)))} WIB';
    final originalLabel = original == null
        ? 'Jadwal tidak tersedia'
        : '${wibWeekdayDate(original)} • ${formatWibBubbleTime(original)} WIB';
    final minutes = (remaining.inSeconds + 59) ~/ 60;

    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(15),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(23),
        border: Border.all(color: border),
        boxShadow: [
          BoxShadow(
              color: color.withValues(alpha: .06),
              blurRadius: 3,
              offset: const Offset(0, 2)),
        ],
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Container(
                padding: const EdgeInsets.all(10),
                decoration: BoxDecoration(
                  color: tint,
                  borderRadius: BorderRadius.circular(15),
                ),
                child: Icon(icon, color: color, size: 22),
              ),
              const SizedBox(width: 11),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Expanded(
                          child: Text(
                              originalConfirmed
                                  ? 'Profesional Mengonfirmasi Jadwal Semula'
                                  : 'Tawaran Waktu Khusus $title',
                              style:
                                  _bold.copyWith(color: color, fontSize: 15)),
                        ),
                        const SizedBox(width: 7),
                        Text(formatWibBubbleTime(widget.message.timestamp),
                            style: const TextStyle(
                                color: Color(0xff687686), fontSize: 11)),
                      ],
                    ),
                    const SizedBox(height: 6),
                    _paragraph(switch (status) {
                      'pending' => [
                          const TextSpan(text: 'Usulan penyesuaian jadwal '),
                          _strong(sessionLabel),
                        ],
                      'original_confirmed' => [
                          const TextSpan(
                              text:
                                  'Profesional mengonfirmasi kehadiran pada '),
                          _strong(
                              'jadwal semula (${_compact(original, original: true)}).'),
                        ],
                      'accepted' => [
                          const TextSpan(
                              text: 'Pasien menyetujui penyesuaian jadwal '),
                          _strong(sessionLabel),
                          const TextSpan(text: ' menjadi '),
                          _strong('${_compact(proposed)}.'),
                        ],
                      'rejected' => [
                          const TextSpan(
                              text: 'Pasien menolak usulan waktu khusus '),
                          _strong(_compact(proposed)),
                          const TextSpan(text: ' untuk jadwal '),
                          _strong('$sessionLabel.'),
                        ],
                      'withdrawn' => [
                          const TextSpan(text: 'Profesional menarik usulan '),
                          _strong('${_compact(proposed)}.'),
                        ],
                      'slot_taken' => [
                          const TextSpan(text: 'Waktu yang ditawarkan '),
                          _strong(_compact(proposed)),
                          const TextSpan(text: ' sudah terisi.'),
                        ],
                      _ => [
                          TextSpan(
                              text: switch (reason) {
                            'response_window' =>
                              'Batas waktu respons 24 jam untuk usulan ',
                            'original_started' ||
                            'proposed_started' =>
                              'Tawaran untuk ',
                            _ => 'Batas waktu respons untuk usulan ',
                          }),
                          _strong(_compact(proposed)),
                          TextSpan(
                              text: switch (reason) {
                            'original_started' =>
                              ' berakhir karena jadwal semula sudah dimulai.',
                            'proposed_started' =>
                              ' berakhir karena waktu khusus yang diusulkan sudah dimulai.',
                            _ => ' telah berakhir.',
                          }),
                        ],
                    }),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: 13),
          if (pending) ...[
            Container(
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: const Color(0xfff7f4f9),
                border: Border.all(color: const Color(0xffebe1ef)),
                borderRadius: BorderRadius.circular(16),
              ),
              child: Table(
                columnWidths: const {0: FractionColumnWidth(.27)},
                children: [
                  TableRow(children: [
                    const Padding(
                      padding: EdgeInsets.only(right: 8),
                      child: Text('Jadwal semula:',
                          style: TextStyle(
                              color: Color(0xff667385), fontSize: 12)),
                    ),
                    Text(originalLabel,
                        textAlign: TextAlign.end,
                        style: const TextStyle(
                            color: Color(0xff667385),
                            fontSize: 12,
                            decoration: TextDecoration.lineThrough)),
                  ]),
                  TableRow(children: [
                    Padding(
                      padding: const EdgeInsets.only(top: 7, right: 8),
                      child: Text('Waktu khusus:',
                          style: _bold.copyWith(color: color, fontSize: 13)),
                    ),
                    Padding(
                      padding: const EdgeInsets.only(top: 7),
                      child: Text(proposedLabel,
                          style: _bold.copyWith(fontSize: 13)),
                    ),
                  ]),
                ],
              ),
            ),
            if (note.isNotEmpty) ...[
              const Divider(height: 23, color: Color(0xffedf0f1)),
              const Text('Catatan profesional:', style: _bold),
              const SizedBox(height: 5),
              Text(note,
                  style: const TextStyle(
                      color: _body, fontStyle: FontStyle.italic, height: 1.45)),
            ],
            const SizedBox(height: 13),
            panel(Icons.schedule_outlined, [
              TextSpan(
                  text: 'Berlaku maks. 24 jam',
                  style: _bold.copyWith(color: color)),
              TextSpan(
                  text: widget.onAction == null
                      ? ' (tawaran telah ditutup)'
                      : remaining > Duration.zero
                          ? ' (sisa ${minutes ~/ 60}j ${minutes % 60}m)'
                          : ' (batas respons telah berakhir)'),
              const TextSpan(
                  text: ' dan tidak memotong kuota reschedule pribadi pasien'),
              TextSpan(text: '$quotaLabel.'),
            ]),
          ] else if (accepted)
            panel(Icons.verified_user_outlined, [
              const TextSpan(text: 'Jadwal baru resmi dikunci dan '),
              TextSpan(
                  text:
                      'kuota reschedule pribadi pasien tidak terpotong$quotaLabel.',
                  style: _bold.copyWith(color: color)),
            ])
          else if (!originalConfirmed) ...[
            if (rejected && !cancelled) ...[
              const Divider(height: 13, color: Color(0xffedf0f1)),
              const Text('Status jadwal saat ini:', style: _bold),
              const SizedBox(height: 5),
              _paragraph(activeSchedule),
              const SizedBox(height: 13),
            ],
            panel(
                rejected ? Icons.verified_user_outlined : Icons.info_outline, [
              if (cancelled) ...[
                _strong('Sesi dibatalkan. '),
                TextSpan(
                    text: isPackage
                        ? 'Pembatalan ini dilindungi dengan pengembalian kredit sesi.'
                        : 'Pembatalan ini dilindungi dengan pengembalian dana sesi.'),
              ] else if (rejected) ...[
                _strong('Sesi belum dibatalkan: '),
                TextSpan(
                    text: 'Kuota reschedule pasien tidak terpotong$quotaLabel. '
                        'Jika profesional berhalangan hadir di jadwal semula, $protection'),
              ] else ...[
                if (status == 'expired')
                  const TextSpan(text: 'Tawaran ditutup otomatis. '),
                ...activeSchedule,
              ],
            ]),
          ],
          if (showAction) ...[
            const SizedBox(height: 13),
            FilledButton(
              onPressed: widget.onAction,
              style: FilledButton.styleFrom(
                backgroundColor: const Color(0xff812496),
                padding:
                    const EdgeInsets.symmetric(vertical: 11, horizontal: 12),
                shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(15)),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Flexible(
                      child: Text(widget.actionLabel!,
                          textAlign: TextAlign.center)),
                  const SizedBox(width: 8),
                  const Icon(Icons.arrow_forward, size: 17),
                ],
              ),
            ),
          ],
        ],
      ),
    );
  }
}
