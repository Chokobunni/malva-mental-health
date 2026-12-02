import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../models.dart';
import '../providers/providers.dart';
import '../services/malva_api_client.dart';
import '../services/server_clock.dart';
import '../theme.dart';
import '../time/wib.dart';
import '../widgets/account_avatar.dart';
import '../widgets/friendly_error.dart';
import '../widgets/session_cancellation_sheet.dart';
import 'booking/booking_owner.dart';

const _surface = Color(0xfff7f4fa);
const _warning = Color(0xfffffae8);
const _warningInk = Color(0xff793e0b);

String rescheduleDate(DateTime value) =>
    '${wibWeekdayDate(value)} • ${formatWibBubbleTime(value)} WIB';

String rescheduleTimeLeft(DateTime expiry) {
  final minutes = expiry.difference(ServerClock.now()).inMinutes.clamp(0, 1440);
  return '${minutes ~/ 60}j ${minutes % 60}m';
}

bool canOfferProfessionalReschedule(BackendCareSession session) =>
    session.isScheduled &&
    session.scheduledDateTime
            ?.subtract(const Duration(hours: 1))
            .isBefore(ServerClock.now()) ==
        false &&
    !session.hasPendingRescheduleOffer;

Future<bool> showProfessionalRescheduleForm(
  BuildContext context,
  BackendCareSession session, {
  MalvaApiClient? apiClient,
  String? accessToken,
}) async {
  if (!canOfferProfessionalReschedule(session)) return false;
  return await Navigator.of(context).push<bool>(MaterialPageRoute(
        builder: (_) => _ProfessionalRescheduleForm(
            session: session, apiClient: apiClient, accessToken: accessToken),
      )) ??
      false;
}

class _OfferRule extends StatelessWidget {
  const _OfferRule(this.label, this.copy);
  final String label, copy;

  @override
  Widget build(BuildContext context) => Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Padding(
            padding: EdgeInsets.only(left: 3, right: 7),
            child: Text('•',
                style: TextStyle(color: MalvaColors.plum, height: 1.5)),
          ),
          Expanded(
            child: Text.rich(TextSpan(
              style: const TextStyle(color: MalvaColors.plum, height: 1.5),
              children: [
                TextSpan(
                    text: label,
                    style: const TextStyle(fontWeight: FontWeight.w800)),
                for (final (index, text) in copy.split('|').indexed)
                  TextSpan(
                      text: text,
                      style: index.isOdd
                          ? const TextStyle(fontWeight: FontWeight.w800)
                          : null),
              ],
            )),
          ),
        ],
      );
}

class _ProfessionalRescheduleForm extends ConsumerStatefulWidget {
  const _ProfessionalRescheduleForm(
      {required this.session, this.apiClient, this.accessToken});

  final BackendCareSession session;
  final MalvaApiClient? apiClient;
  final String? accessToken;

  @override
  ConsumerState<_ProfessionalRescheduleForm> createState() =>
      _ProfessionalRescheduleFormState();
}

class _ProfessionalRescheduleFormState
    extends ConsumerState<_ProfessionalRescheduleForm> {
  final _note = TextEditingController();
  late final BookingOwner _owner;
  late final bool _providerOwned;
  DateTime? _date;
  TimeOfDay? _time;
  bool _busy = false;
  String? _error;

  BackendCareSession get _session => widget.session;
  DateTime get _scheduled => _session.scheduledDateTime!;
  DateTime get _anchor => _session.originalScheduledAt ?? _scheduled;
  Duration get _duration => Duration(minutes: _session.durationMinutes);
  DateTime get _first {
    final now = ServerClock.now().add(const Duration(hours: 2));
    final start = _session.packageStartsAt;
    return start != null && start.isAfter(now) ? start : now;
  }

  DateTime get _last {
    final expiry = _session.packageExpiresAt;
    if (_session.packageId != null) {
      return expiry?.subtract(_duration) ?? _scheduled;
    }
    final date = toWib(_anchor);
    return wibFromParts(date.year, date.month, date.day + 14, 23, 59);
  }

  @override
  void initState() {
    super.initState();
    final viewer = ref.read(currentSessionProvider);
    _owner = BookingOwner(ref, viewer);
    _providerOwned = viewer != null;
  }

  @override
  void dispose() {
    _note.dispose();
    super.dispose();
  }

  DateTime _pickerDate(DateTime instant) {
    final d = toWib(instant);
    return DateTime(d.year, d.month, d.day);
  }

  Future<void> _pickDate() async {
    final first = _pickerDate(_first);
    final last = _pickerDate(_last);
    if (last.isBefore(first)) return;
    final before = _pickerDate(_scheduled);
    final selected = await showDatePicker(
      context: context,
      currentDate: _pickerDate(ServerClock.now()),
      firstDate: first,
      lastDate: last,
      initialDate: _date ??
          (before.isBefore(first) || before.isAfter(last) ? first : before),
      helpText: 'Pilih Tanggal Pengganti',
      cancelText: 'Batal',
      confirmText: 'Pilih',
    );
    if (selected != null && mounted) setState(() => _date = selected);
  }

  Future<void> _pickTime() async {
    final selected = await showTimePicker(
      context: context,
      initialTime: _time ?? TimeOfDay.fromDateTime(toWib(_scheduled)),
      helpText: 'Jam Mulai (WIB)',
      cancelText: 'Batal',
      confirmText: 'Pilih',
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(context).copyWith(alwaysUse24HourFormat: true),
        child: child!,
      ),
    );
    if (selected != null && mounted) setState(() => _time = selected);
  }

  Future<void> _send() async {
    final date = _date;
    final time = _time;
    if (_busy || date == null || time == null) return;
    final start =
        wibFromParts(date.year, date.month, date.day, time.hour, time.minute);
    if (!canOfferProfessionalReschedule(_session) ||
        start.isBefore(_first) ||
        start.isAfter(_last) ||
        start.isAtSameMomentAs(_scheduled)) {
      setState(() => _error =
          'Pilih waktu berbeda, minimal 2 jam dari pengajuan dan dalam rentang tanggal pengganti.');
      return;
    }
    final token =
        _providerOwned ? _owner.session?.accessToken : widget.accessToken;
    final api = widget.apiClient ?? ref.read(apiClientProvider);
    if (api == null || token == null || token.isEmpty) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final result = await api.offerCareReschedule(
        accessToken: token,
        sessionId: _session.id,
        scheduledAt: wibApiDateTime(start),
        note: _note.text.trim(),
      );
      if (!mounted || (_providerOwned && _owner.session == null)) return;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text(result.warnings.isEmpty
              ? 'Tawaran dikirim ke pasien.'
              : result.warnings.join(' '))));
      Navigator.pop(context, true);
    } on Object catch (error) {
      if (mounted) setState(() => _error = friendlyErrorMessage(error));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    ref.watch(currentSessionProvider);
    final lostOwner = _providerOwned && _owner.session == null;
    final date = _date;
    final time = _time;
    final hasPackage = _session.packageId != null;
    return Scaffold(
      backgroundColor: _surface,
      appBar: _rescheduleAppBar('Tawarkan Waktu Khusus'),
      body: lostOwner
          ? const Center(child: Text('Sesi akun telah berubah.'))
          : ListView(
              padding: const EdgeInsets.all(16),
              children: [
                _reschedulePanel(
                  color: const Color(0xfff8effa),
                  border: const Color(0xffe8cbed),
                  child: const Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(children: [
                        Image(
                            image: AssetImage(
                                'assets/reference/reschedule-special-time.png'),
                            width: 20,
                            height: 20,
                            excludeFromSemantics: true),
                        SizedBox(width: 8),
                        Expanded(
                            child: Text('Aturan Penawaran Waktu Khusus:',
                                style: TextStyle(
                                    fontWeight: FontWeight.w800,
                                    color: MalvaColors.plum))),
                      ]),
                      SizedBox(height: 8),
                      _OfferRule('Batas Waktu Pengajuan: ',
                          'Dapat diajukan kapan saja maksimal |1 jam sebelum jadwal sesi semula dimulai| (sebelum ruang check-in dibuka).'),
                      SizedBox(height: 8),
                      _OfferRule('Syarat Waktu Pengganti (Lead Time): ',
                          'Waktu khusus yang diusulkan minimal |+2 jam dari waktu pengajuan|, serta berada dalam batas masa aktif |paket (6 minggu)| atau maksimal |14 hari| dari jadwal awal untuk |sekali sesi|.'),
                      SizedBox(height: 8),
                      _OfferRule('Masa Berlaku Tawaran: ',
                          'Maksimal |24 jam|, atau berakhir otomatis saat |jadwal semula| maupun |jadwal usulan| dimulai (mana yang lebih dulu).'),
                    ],
                  ),
                ),
                const SizedBox(height: 16),
                _reschedulePanel(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Wrap(
                        alignment: WrapAlignment.spaceBetween,
                        crossAxisAlignment: WrapCrossAlignment.center,
                        spacing: 8,
                        runSpacing: 5,
                        children: [
                          const Text('Pilih Tanggal Pengganti',
                              style: TextStyle(fontWeight: FontWeight.w800)),
                          if (date != null)
                            _reschedulePill(wibWeekdayDate(
                                wibFromParts(date.year, date.month, date.day))),
                        ],
                      ),
                      const SizedBox(height: 6),
                      _pickerButton(
                        date == null
                            ? 'Pilih tanggal'
                            : formatWibDate(
                                wibFromParts(date.year, date.month, date.day)),
                        Icons.calendar_today_outlined,
                        _busy ? null : _pickDate,
                      ),
                      Text(
                        hasPackage
                            ? 'Seluruh sesi harus berada dalam masa aktif paket (maks. ${formatWibDate(_last)}).'
                            : 'Sampai 14 hari setelah tanggal jadwal awal (maks. ${formatWibDate(_last)}).',
                        style: Theme.of(context).textTheme.bodySmall,
                      ),
                      const SizedBox(height: 16),
                      const Text('Jam Mulai (Custom Slot • WIB)',
                          style: TextStyle(fontWeight: FontWeight.w800)),
                      const SizedBox(height: 6),
                      _pickerButton(
                        time == null
                            ? 'Pilih jam'
                            : '${time.hour.toString().padLeft(2, '0')}:${time.minute.toString().padLeft(2, '0')} WIB',
                        Icons.schedule,
                        _busy ? null : _pickTime,
                      ),
                      Text(
                          'Durasi sesi tetap ${_session.durationMinutes} menit.',
                          style: Theme.of(context).textTheme.bodySmall),
                      const SizedBox(height: 16),
                      const Text('Alasan / Catatan untuk Pasien (opsional)',
                          style: TextStyle(fontWeight: FontWeight.w800)),
                      const SizedBox(height: 6),
                      TextField(
                        controller: _note,
                        enabled: !_busy,
                        minLines: 3,
                        maxLines: 5,
                        maxLength: 1000,
                        decoration: const InputDecoration(
                          filled: false,
                          border: OutlineInputBorder(
                              borderRadius:
                                  BorderRadius.all(Radius.circular(16))),
                        ),
                      ),
                    ],
                  ),
                ),
                if (_error != null)
                  Padding(
                    padding: const EdgeInsets.only(top: 12),
                    child: Text(_error!,
                        style: const TextStyle(color: MalvaColors.danger)),
                  ),
                const SizedBox(height: 16),
                FilledButton(
                  onPressed:
                      _busy || date == null || time == null ? null : _send,
                  style: _actionStyle,
                  child: Text(_busy ? 'Mengirim…' : 'Kirim Tawaran ke Pasien'),
                ),
              ],
            ),
    );
  }

  Widget _pickerButton(String label, IconData icon, VoidCallback? onPressed) =>
      OutlinedButton(
        onPressed: onPressed,
        style: OutlinedButton.styleFrom(
          foregroundColor: const Color(0xff18212e),
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 11),
          backgroundColor: _surface,
          side: const BorderSide(color: Color(0xffe8cbed)),
          shape:
              RoundedRectangleBorder(borderRadius: BorderRadius.circular(18)),
        ),
        child: Row(children: [
          Icon(icon, size: 18, color: MalvaColors.seed),
          const SizedBox(width: 9),
          Expanded(child: Text(label)),
          const Icon(Icons.expand_more, size: 17),
        ]),
      );
}

AppBar _rescheduleAppBar(String title) => AppBar(
    backgroundColor: const Color(0xff791a98),
    foregroundColor: Colors.white,
    title: Text(title, style: const TextStyle(fontWeight: FontWeight.w800)));

ButtonStyle get _actionStyle => FilledButton.styleFrom(
    minimumSize: const Size(0, 46),
    backgroundColor: const Color(0xff8722a0),
    foregroundColor: Colors.white,
    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(15)));

ButtonStyle get _dangerStyle => OutlinedButton.styleFrom(
    minimumSize: const Size(0, 44),
    backgroundColor: const Color(0xffffeff0),
    foregroundColor: const Color(0xffba1541),
    side: const BorderSide(color: Color(0xffffcdd4)),
    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(15)));

Widget _reschedulePanel(
        {required Widget child,
        Color color = Colors.white,
        Color border = const Color(0xffeee5f3)}) =>
    Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: color,
        border: Border.all(color: border),
        borderRadius: BorderRadius.circular(21),
      ),
      child: child,
    );

Future<bool> cancelProfessionalRescheduleSession(
  BuildContext context,
  BackendCareSession session, {
  required MalvaApiClient api,
  required String Function() token,
  String? expectedOfferId,
}) async {
  final reason = await showSessionCancellationSheet(context,
      session: session, professional: true);
  if (reason == null ||
      !context.mounted ||
      session.scheduledDateTime?.isAfter(ServerClock.now()) != true)
    return false;
  final accessToken = token();
  if (accessToken.isEmpty) return false;
  try {
    await api.updateCareSession(
      accessToken: accessToken,
      sessionId: session.id,
      status: 'cancelled_by_professional',
      cancelReason: reason,
      expectedOfferId: expectedOfferId,
    );
    if (context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text(session.packageId != null
              ? 'Sesi dibatalkan. Kredit pasien dikembalikan.'
              : 'Sesi dibatalkan. Pengembalian dana pasien diproses.')));
    }
    return true;
  } on Object catch (error) {
    if (context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text(friendlyErrorMessage(error)),
          backgroundColor: MalvaColors.danger));
    }
    return false;
  }
}

String professionalOfferActionMessage(
  BackendRescheduleResult result,
  String action,
) {
  if (result.warnings.isNotEmpty) return result.warnings.join(' ');
  final session = result.session;
  final offer = session.rescheduleOffer;
  if (offer?.status == 'accepted') return 'Pasien sudah menyetujui tawaran.';
  if (offer != null &&
      session.isScheduled &&
      session.scheduledDateTime?.isAtSameMomentAs(offer.originalScheduledAt) ==
          true) {
    if (action == 'withdraw' && offer.status == 'withdrawn') {
      return 'Tawaran ditarik.';
    }
    if (action == 'keep_original' &&
        offer.status != 'pending' &&
        !offer.followUpRequired) {
      return 'Jadwal semula dikonfirmasi.';
    }
  }
  return 'Status tawaran berubah. Lihat jadwal sesi yang berlaku.';
}

String rescheduleExpiryExplanation(BackendCareRescheduleOffer offer) =>
    switch (offer.expiryReason) {
      'response_window' =>
        'Batas waktu respons 24 jam berakhir sebelum pasien menyetujui tawaran.',
      'original_started' =>
        'Jadwal semula telah dimulai sehingga tawaran berakhir.',
      'proposed_started' =>
        'Waktu yang diusulkan telah dimulai sehingga tawaran berakhir.',
      _ => 'Batas waktu respons berakhir sebelum pasien menyetujui tawaran.',
    };

Future<String?> showProfessionalRescheduleConfirmation(
  BuildContext context,
  BackendCareRescheduleOffer offer, {
  bool followUp = false,
}) {
  final rejected = offer.status == 'rejected';
  final slotTaken = offer.status == 'slot_taken';
  final header = !followUp
      ? 'Konfirmasi Kehadiran Jadwal Lama'
      : rejected
          ? 'Tawaran Ditolak oleh Pasien'
          : slotTaken
              ? 'Waktu Usulan Sudah Terisi'
              : 'Tawaran Waktu Khusus Kedaluwarsa';
  final message = !followUp
      ? 'Apakah Anda dapat tetap hadir melaksanakan sesi konsultasi sesuai jadwal semula pada '
      : '${rejected ? 'Pasien menolak usulan waktu khusus yang Anda ajukan.' : slotTaken ? 'Waktu yang diusulkan sudah tidak tersedia.' : rescheduleExpiryExplanation(offer)} Mohon tentukan tindak lanjut Anda untuk jadwal semula pada ';
  return showDialog<String>(
    context: context,
    builder: (context) => Dialog(
      backgroundColor: Colors.white,
      insetPadding: const EdgeInsets.all(16),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(27),
        side: BorderSide(
            color:
                followUp ? const Color(0xfff3e197) : const Color(0xfff0e8f5)),
      ),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 430),
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(20),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                CircleAvatar(
                  backgroundColor: followUp
                      ? const Color(0xffffefb9)
                      : const Color(0xfff1e1f6),
                  foregroundColor: followUp ? _warningInk : MalvaColors.seed,
                  child: Icon(followUp
                      ? Icons.more_time_outlined
                      : Icons.event_available_outlined),
                ),
                const SizedBox(width: 11),
                Expanded(
                    child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                      Text(header,
                          style: const TextStyle(
                              fontSize: 17, fontWeight: FontWeight.w800)),
                      const SizedBox(height: 3),
                      Text(
                        followUp
                            ? 'Tindak lanjut jadwal semula diperlukan'
                            : 'Pastikan kesiapan Anda pada jadwal semula',
                        style: TextStyle(
                            fontSize: 13,
                            color: followUp
                                ? _warningInk
                                : const Color(0xff627083)),
                      ),
                    ])),
                const SizedBox(width: 7),
                IconButton(
                  tooltip: 'Tutup',
                  style: IconButton.styleFrom(
                      backgroundColor: const Color(0xffeef1f6)),
                  onPressed: () => Navigator.pop(context),
                  icon: const Icon(Icons.close, size: 18),
                ),
              ]),
              const SizedBox(height: 18),
              Text.rich(
                  TextSpan(children: [
                    TextSpan(text: message),
                    TextSpan(
                        text: rescheduleDate(offer.originalScheduledAt),
                        style: const TextStyle(fontWeight: FontWeight.w800)),
                    TextSpan(text: followUp ? '.' : '?'),
                  ]),
                  style:
                      const TextStyle(color: Color(0xff465365), height: 1.5)),
              const SizedBox(height: 16),
              _reschedulePanel(
                color: followUp ? _warning : _surface,
                border: followUp
                    ? const Color(0xfff3e197)
                    : const Color(0xffeee5f3),
                child: Text.rich(
                    TextSpan(children: [
                      TextSpan(
                        text: followUp
                            ? 'Perlindungan Pasien. '
                            : 'Info Sistem. ',
                        style: const TextStyle(fontWeight: FontWeight.w800),
                      ),
                      TextSpan(
                          text: followUp
                              ? 'Jika Anda berhalangan dan membatalkan sesi, kredit atau dana pasien dikembalikan 100% tanpa status no-show.'
                              : 'Jika Anda tetap hadir, tawaran aktif otomatis ditarik kembali dan sesi berjalan sesuai jadwal semula.'),
                    ]),
                    style: TextStyle(
                        color: followUp ? _warningInk : MalvaColors.plum,
                        height: 1.45)),
              ),
              const SizedBox(height: 16),
              FilledButton(
                onPressed: () => Navigator.pop(context, 'keep_original'),
                style: _actionStyle,
                child: Text(
                    followUp
                        ? 'Tetap Hadir di Jadwal Lama'
                        : 'Ya, Saya Hadir di Jadwal Lama',
                    textAlign: TextAlign.center),
              ),
              const SizedBox(height: 8),
              OutlinedButton(
                onPressed: () => Navigator.pop(context, 'cancel'),
                style: _dangerStyle,
                child: Text(
                  followUp
                      ? 'Tetap Berhalangan (Batalkan oleh Profesional)'
                      : 'Saya Berhalangan (Batalkan Sesi)',
                  textAlign: TextAlign.center,
                ),
              ),
            ],
          ),
        ),
      ),
    ),
  );
}

Widget _reschedulePill(String label,
        {bool amber = false, bool strong = false}) =>
    Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
      decoration: BoxDecoration(
        color: amber
            ? (strong ? const Color(0xfffbe797) : const Color(0xfffff0c1))
            : const Color(0xffefe1f4),
        borderRadius: BorderRadius.circular(20),
      ),
      child: Text(label,
          style: TextStyle(
              fontSize: 12,
              fontWeight: FontWeight.w800,
              color: amber ? _warningInk : MalvaColors.plum)),
    );

String _proposedRange(
    BackendCareSession session, BackendCareRescheduleOffer offer) {
  final start = offer.proposedScheduledAt;
  final end = start.add(Duration(minutes: session.durationMinutes));
  return '${wibWeekdayDate(start)} • ${formatWibBubbleTime(start)}–${formatWibBubbleTime(end)} WIB';
}

Future<bool> _confirmWithdraw(BuildContext context, BackendCareSession session,
    BackendCareRescheduleOffer offer) async {
  final schedule = rescheduleDate(offer.originalScheduledAt);
  return await showDialog<bool>(
        context: context,
        builder: (context) => Dialog(
          backgroundColor: Colors.white,
          insetPadding: const EdgeInsets.all(16),
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 430),
            child: SingleChildScrollView(
              padding: const EdgeInsets.all(20),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    const CircleAvatar(
                        backgroundColor: Color(0xffffe3e5),
                        foregroundColor: Color(0xffc91143),
                        child: Icon(Icons.restart_alt)),
                    const SizedBox(width: 10),
                    const Expanded(
                        child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                          Text('Batalkan Tawaran Waktu Khusus?',
                              style: TextStyle(
                                  fontSize: 17, fontWeight: FontWeight.w800)),
                          Text('Tarik kembali usulan jadwal pengganti',
                              style: TextStyle(color: Color(0xff627083))),
                        ])),
                    IconButton(
                        tooltip: 'Tutup',
                        onPressed: () => Navigator.pop(context, false),
                        icon: const Icon(Icons.close)),
                  ]),
                  const SizedBox(height: 16),
                  Text(
                      'Usulan waktu khusus pada ${_proposedRange(session, offer)} akan dibatalkan dan pasien tidak lagi dapat menyetujuinya.'),
                  const SizedBox(height: 14),
                  _reschedulePanel(
                      color: _surface,
                      child: Text(offer.unavailableAtOriginal
                          ? 'Dampak Jadwal. Anda sebelumnya menyatakan berhalangan pada $schedule. Menarik tawaran akan membatalkan sesi dan mengembalikan dana atau kredit pasien.'
                          : 'Dampak Jadwal. Sesi kembali mengacu pada jadwal semula ($schedule) dengan status Terjadwal.')),
                  const SizedBox(height: 16),
                  Row(children: [
                    Expanded(
                        child: FilledButton(
                            onPressed: () => Navigator.pop(context, false),
                            style: FilledButton.styleFrom(
                                backgroundColor: const Color(0xffeef1f6),
                                foregroundColor: const Color(0xff344154)),
                            child: const Text('Kembali'))),
                    const SizedBox(width: 8),
                    Expanded(
                        child: FilledButton(
                            onPressed: () => Navigator.pop(context, true),
                            style: FilledButton.styleFrom(
                                backgroundColor: const Color(0xffe31646)),
                            child: const Text('Ya, Batalkan Tawaran',
                                textAlign: TextAlign.center))),
                  ]),
                ],
              ),
            ),
          ),
        ),
      ) ??
      false;
}

Future<String?> showProfessionalRescheduleStatus(
  BuildContext context,
  BackendCareSession session,
  BackendCareRescheduleOffer offer,
) =>
    Navigator.of(context).push<String>(MaterialPageRoute(
      builder: (_) =>
          _ProfessionalRescheduleStatus(session: session, offer: offer),
    ));

class _ProfessionalRescheduleStatus extends ConsumerStatefulWidget {
  const _ProfessionalRescheduleStatus(
      {required this.session, required this.offer});
  final BackendCareSession session;
  final BackendCareRescheduleOffer offer;

  @override
  ConsumerState<_ProfessionalRescheduleStatus> createState() =>
      _ProfessionalRescheduleStatusState();
}

class _ProfessionalRescheduleStatusState
    extends ConsumerState<_ProfessionalRescheduleStatus> {
  late final BookingOwner _owner;
  late final Stream<DateTime> _clock = Stream<DateTime>.periodic(
      const Duration(seconds: 1), (_) => ServerClock.now());

  @override
  void initState() {
    super.initState();
    _owner = BookingOwner(ref, ref.read(currentSessionProvider));
  }

  @override
  Widget build(BuildContext context) {
    ref.watch(currentSessionProvider);
    final owner = _owner.session;
    if (owner?.role != UserRole.professional ||
        owner?.backendUserId != widget.session.professionalId) {
      return Scaffold(
        appBar: _rescheduleAppBar('Status & Konfirmasi Jadwal'),
        body: const Center(child: Text('Sesi akun telah berubah.')),
      );
    }
    final offer = widget.offer;
    return Scaffold(
      backgroundColor: _surface,
      appBar: _rescheduleAppBar('Status & Konfirmasi Jadwal'),
      body: StreamBuilder<DateTime>(
        stream: _clock,
        builder: (context, value) {
          final now = value.data ?? ServerClock.now();
          final active = now.isBefore(offer.expiresAt);
          final canConfirm = now.isBefore(offer.originalScheduledAt);
          return ListView(
            padding: const EdgeInsets.all(16),
            children: [
              _reschedulePanel(
                child: Row(children: [
                  LinkedPatientAvatar(
                      patientId: widget.session.patientId,
                      displayName: widget.session.patientName,
                      radius: 24,
                      borderRadius: 15),
                  const SizedBox(width: 12),
                  Expanded(
                      child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                        Text(
                            widget.session.patientName.trim().isEmpty
                                ? 'Pasien'
                                : widget.session.patientName,
                            style:
                                const TextStyle(fontWeight: FontWeight.w800)),
                        Text(rescheduleDate(offer.originalScheduledAt),
                            style: const TextStyle(
                                color: Colors.black54, fontSize: 12)),
                      ])),
                  if (active) _reschedulePill('Menunggu Respons', amber: true),
                ]),
              ),
              const SizedBox(height: 14),
              _reschedulePanel(
                color: _warning,
                border: const Color(0xfff3df8c),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Row(children: [
                      const CircleAvatar(
                          radius: 17,
                          backgroundColor: Color(0xfffff0c1),
                          foregroundColor: Color(0xffa94b00),
                          child: Image(
                              image: AssetImage(
                                  'assets/reference/reschedule-stopwatch.png'),
                              width: 20,
                              height: 20,
                              excludeFromSemantics: true)),
                      const SizedBox(width: 8),
                      Expanded(
                          child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                            Text(
                                active
                                    ? 'Menunggu Persetujuan Pasien'
                                    : 'Tawaran Kedaluwarsa',
                                style: const TextStyle(
                                    fontWeight: FontWeight.w800,
                                    color: _warningInk)),
                            Text(
                                active
                                    ? 'Tawaran waktu khusus telah dikirim'
                                    : rescheduleExpiryExplanation(offer),
                                style: const TextStyle(
                                    fontSize: 12, color: _warningInk)),
                          ])),
                      if (active) ...[
                        const SizedBox(width: 8),
                        _reschedulePill(rescheduleTimeLeft(offer.expiresAt),
                            amber: true, strong: true)
                      ],
                    ]),
                    const SizedBox(height: 12),
                    _reschedulePanel(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          const Text('WAKTU KHUSUS DIUSULKAN',
                              style: TextStyle(
                                  color: Color(0xff627083),
                                  fontSize: 11,
                                  fontWeight: FontWeight.w700)),
                          Text(_proposedRange(widget.session, offer),
                              style:
                                  const TextStyle(fontWeight: FontWeight.w800)),
                        ],
                      ),
                    ),
                    if (active) ...[
                      const SizedBox(height: 12),
                      OutlinedButton(
                        onPressed: () async {
                          if (await _confirmWithdraw(
                                  context, widget.session, offer) &&
                              context.mounted &&
                              ServerClock.now().isBefore(offer.expiresAt)) {
                            Navigator.pop(context, 'withdraw');
                          }
                        },
                        style: _dangerStyle,
                        child: const Text('Batalkan Tawaran'),
                      ),
                    ],
                  ],
                ),
              ),
              if (canConfirm) ...[
                const SizedBox(height: 14),
                _reschedulePanel(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      const Text('Tindak Lanjut Jadwal Semula',
                          style: TextStyle(fontWeight: FontWeight.w800)),
                      const SizedBox(height: 8),
                      const Text(
                          'Konfirmasi apakah Anda tetap dapat hadir pada jadwal semula atau berhalangan hadir.'),
                      const SizedBox(height: 12),
                      OutlinedButton.icon(
                        onPressed: () async {
                          final action =
                              await showProfessionalRescheduleConfirmation(
                                  context, offer);
                          if (context.mounted && action != null)
                            Navigator.pop(context, action);
                        },
                        icon: const Image(
                            image: AssetImage(
                                'assets/reference/reschedule-calendar-check.png'),
                            width: 20,
                            height: 20,
                            excludeFromSemantics: true),
                        label: const Text('Konfirmasi Kehadiran Jadwal Lama',
                            textAlign: TextAlign.center),
                      ),
                    ],
                  ),
                ),
              ],
            ],
          );
        },
      ),
    );
  }
}
