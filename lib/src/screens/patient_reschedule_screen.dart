import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../models.dart';
import '../providers/providers.dart';
import '../services/malva_api_client.dart';
import '../services/server_clock.dart';
import '../time/wib.dart';
import '../widgets/friendly_error.dart';
import '../widgets/professional_avatar.dart';

const _purple = Color(0xff78209a);
const _deepPurple = Color(0xff461681);
const _paper = Color(0xfff6f2f9);
const _lilac = Color(0xffefe1f5);
const _ink = Color(0xff121929);
const _muted = Color(0xff647286);
const _green = Color(0xff107963);
const _mint = Color(0xffe8fbf4);
const _red = Color(0xffc72049);
const _pink = Color(0xffffeff2);
const _gray = Color(0xffedf1f7);
const _space = SizedBox(height: 16);

bool patientRescheduleMeetsCutoff(BackendCareSession session, DateTime now) =>
    (session.scheduledDateTime?.difference(now) ?? Duration.zero) >=
    const Duration(hours: 24);

DateTime _wibDay(DateTime date) {
  final wib = toWib(date);
  return wibFromParts(wib.year, wib.month, wib.day);
}

DateTime? _lastDay(BackendCareSession session, DateTime? packageExpiresAt) {
  if (session.packageId != null) {
    final expires = session.packageExpiresAt ?? packageExpiresAt;
    return expires == null ? null : _wibDay(expires);
  }
  final original = session.originalScheduledAt ?? session.scheduledDateTime;
  return original == null
      ? null
      : _wibDay(original).add(const Duration(days: 14));
}

bool patientRescheduleTargetAllowed(
  BackendCareSession session,
  DateTime now,
  DateTime at, {
  DateTime? packageExpiresAt,
}) {
  if (at.isBefore(now.add(const Duration(hours: 2))) ||
      (session.scheduledDateTime?.isAtSameMomentAs(at) ?? false)) {
    return false;
  }
  final lastDay = _lastDay(session, packageExpiresAt);
  if (lastDay == null || _wibDay(at).isAfter(lastDay)) return false;
  if (session.packageId == null) return true;
  final starts = session.packageStartsAt;
  final expires = session.packageExpiresAt ?? packageExpiresAt;
  return (starts == null || !at.isBefore(starts)) &&
      expires != null &&
      !at.add(Duration(minutes: session.durationMinutes)).isAfter(expires);
}

Future<bool> showPatientReschedule(
    BuildContext context, WidgetRef ref, BackendCareSession session) {
  final token = ref.read(currentSessionProvider)?.accessToken;
  return token == null || token.isEmpty
      ? Future.value(false)
      : showPatientRescheduleWithApi(context,
          api: ref.read(apiClientProvider), token: token, session: session);
}

Future<bool> showPatientRescheduleWithApi(
  BuildContext context, {
  required MalvaApiClient api,
  required String token,
  required BackendCareSession session,
  DateTime? packageExpiresAt,
}) async {
  final scheduled = session.scheduledDateTime;
  if (!session.isScheduled || scheduled == null) return false;
  final owner = _RescheduleOwner(context, token);
  try {
    final proceed = await _sheet<bool>(
      context,
      (_) => _EligibilitySheet(session: session, scheduled: scheduled),
    );
    if (!context.mounted || owner.token == null || proceed != true)
      return false;
    return await Navigator.of(context).push<bool>(
          MaterialPageRoute(
            builder: (_) => _SlotScreen(
              session: session,
              scheduled: scheduled,
              api: api,
              owner: owner,
              packageExpiresAt: packageExpiresAt,
            ),
          ),
        ) ??
        false;
  } finally {
    owner.close();
  }
}

Future<bool> showPatientRescheduleOffer(
    BuildContext context, WidgetRef ref, BackendCareSession session) async {
  final offer = session.rescheduleOffer;
  final token = ref.read(currentSessionProvider)?.accessToken;
  if (offer == null || token == null || token.isEmpty) return false;
  final api = ref.read(apiClientProvider);
  final owner = _RescheduleOwner(context, token);
  try {
    return await Navigator.of(context).push<bool>(
          MaterialPageRoute(
            builder: (_) => _OfferScreen(
              session: session,
              offer: offer,
              api: api,
              owner: owner,
            ),
          ),
        ) ??
        false;
  } finally {
    owner.close();
  }
}

class _RescheduleOwner {
  _RescheduleOwner(BuildContext context, this._initialToken)
      : _container = ProviderScope.containerOf(context, listen: false) {
    _managed =
        _container.read(currentSessionProvider)?.accessToken == _initialToken;
    _subscription = _container.listen<AuthSession?>(
      currentSessionProvider,
      (before, after) {
        if (before?.identifier != after?.identifier ||
            before?.backendUserId != after?.backendUserId ||
            before?.role != after?.role) {
          _current = false;
        }
      },
    );
  }

  final String _initialToken;
  final ProviderContainer _container;
  late final ProviderSubscription<AuthSession?> _subscription;
  late final bool _managed;
  bool _current = true;

  String? get token => !_current
      ? null
      : _managed
          ? _container.read(currentSessionProvider)?.accessToken
          : _initialToken;

  void close() => _subscription.close();
}

Future<T?> _sheet<T>(BuildContext context, WidgetBuilder builder) =>
    showModalBottomSheet<T>(
      context: context,
      builder: builder,
      isScrollControlled: true,
      useSafeArea: true,
      showDragHandle: true,
      backgroundColor: Colors.white,
      constraints: const BoxConstraints(maxWidth: 560),
    );

String _schedule(DateTime at, {int? duration}) {
  final end = duration == null ? null : at.add(Duration(minutes: duration));
  return '${wibWeekdayDate(at)} • ${formatWibBubbleTime(at)}'
      '${end == null ? '' : '–${formatWibBubbleTime(end)}'} WIB';
}

Widget _heading(String text, {double size = 17, Color color = _ink}) => Text(
      text,
      style:
          TextStyle(color: color, fontSize: size, fontWeight: FontWeight.w800),
    );

Widget _pill(String text, {Color background = _lilac, Color color = _purple}) =>
    Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
      decoration: BoxDecoration(
        color: background,
        borderRadius: BorderRadius.circular(24),
      ),
      child: _heading(text, size: 12, color: color),
    );

Widget _panel(
  Widget child, {
  Color background = Colors.white,
  Color border = const Color(0xffece5ef),
}) =>
    Container(
      width: double.infinity,
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: background,
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: border),
      ),
      child: child,
    );

Widget _notice(
  String text, {
  IconData icon = Icons.info_outline_rounded,
  Color color = _deepPurple,
  Color background = _paper,
  Color border = const Color(0xffdec5e7),
}) =>
    _panel(
      Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Icon(icon, color: color, size: 19),
        const SizedBox(width: 12),
        Expanded(
            child: Text(text, style: TextStyle(color: color, height: 1.45))),
      ]),
      background: background,
      border: border,
    );

Widget _cta(
  String label,
  VoidCallback? onPressed, {
  IconData? icon,
  Color background = _purple,
  Color foreground = Colors.white,
  bool outlined = false,
}) {
  final shape = RoundedRectangleBorder(borderRadius: BorderRadius.circular(17));
  final content = Row(mainAxisSize: MainAxisSize.min, children: [
    if (icon != null) ...[Icon(icon, size: 19), const SizedBox(width: 8)],
    Flexible(
        child: Text(label,
            textAlign: TextAlign.center,
            style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w800))),
  ]);
  return SizedBox(
    width: double.infinity,
    child: outlined
        ? OutlinedButton(
            onPressed: onPressed,
            style: OutlinedButton.styleFrom(
              minimumSize: const Size(0, 48),
              foregroundColor: foreground,
              backgroundColor: background,
              side: const BorderSide(color: Color(0xffefcad4)),
              shape: shape,
            ),
            child: content,
          )
        : FilledButton(
            onPressed: onPressed,
            style: FilledButton.styleFrom(
              minimumSize: const Size(0, 48),
              backgroundColor: background,
              foregroundColor: foreground,
              disabledBackgroundColor: const Color(0xffe0e7ef),
              disabledForegroundColor: const Color(0xff6f7d90),
              shape: shape,
            ),
            child: content,
          ),
  );
}

class _EligibilitySheet extends StatelessWidget {
  const _EligibilitySheet({required this.session, required this.scheduled});

  final BackendCareSession session;
  final DateTime scheduled;

  Widget _check(String title, Widget value) => Padding(
        padding: const EdgeInsets.only(top: 11),
        child: Row(children: [
          Expanded(child: Text(title, style: const TextStyle(color: _muted))),
          const SizedBox(width: 8),
          Flexible(
              child: Align(alignment: Alignment.centerRight, child: value)),
        ]),
      );

  @override
  Widget build(BuildContext context) {
    final timely = patientRescheduleMeetsCutoff(session, ServerClock.now());
    final hasQuota = session.patientRescheduleRemaining > 0;
    final package = session.packageId != null;
    final offer = session.rescheduleOffer;
    final pending = offer?.status == 'pending' &&
        offer!.expiresAt.isAfter(ServerClock.now());
    final allowed = timely && hasQuota && !pending;
    final info = !timely
        ? 'Perubahan jadwal dikunci karena sesi dimulai kurang dari 24 jam lagi. Anda tetap dapat hadir sesuai jadwal atau membatalkan sesi.'
        : !hasQuota
            ? 'Kuota reschedule maksimal 1 kali per sesi sudah terpakai (0/1). Anda tidak dapat mengubah jadwal kembali.'
            : pending
                ? 'Tinjau tawaran waktu khusus dari profesional sebelum mengubah jadwal Anda.'
                : 'Perubahan ke slot reguler kosong langsung disetujui otomatis. '
                    '${package ? 'Data yang dibagikan tetap terhubung selama paket aktif sesuai izin Anda.' : 'Data yang dibagikan tetap terhubung ke jadwal baru.'}';
    final quota = '${session.patientRescheduleRemaining}/1';
    return SafeArea(
      top: false,
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(16, 0, 16, 14),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Row(children: [
            Expanded(child: _heading('Kelola Jadwal Sesi', size: 20)),
            IconButton.filledTonal(
              onPressed: () => Navigator.pop(context),
              tooltip: 'Tutup',
              icon: const Icon(Icons.close),
            ),
          ]),
          const Text('Ketentuan & kuota perubahan jadwal sesi Anda',
              style: TextStyle(color: _muted)),
          _space,
          _panel(
            Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Row(children: [
                const Expanded(
                    child: Text('Jadwal Saat Ini',
                        style: TextStyle(color: _muted))),
                Flexible(
                    child: _pill('Kuota Reschedule: $quota',
                        background: hasQuota ? _lilac : _gray,
                        color: hasQuota ? _purple : _muted)),
              ]),
              const SizedBox(height: 8),
              Row(children: [
                const Icon(Icons.calendar_today_outlined,
                    color: _purple, size: 19),
                const SizedBox(width: 10),
                Expanded(child: _heading(_schedule(scheduled), size: 15)),
              ]),
            ]),
            background: _paper,
          ),
          _space,
          _panel(
              Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            _heading('PEMERIKSAAN KELAYAKAN', size: 12, color: _muted),
            _check(
                'Batas Waktu 24 Jam',
                _pill(
                  timely ? 'Memenuhi Syarat' : 'Terkunci < 24 Jam',
                  background: timely ? _mint : _pink,
                  color: timely ? _green : _red,
                )),
            _check(
                'Kuota Perubahan Sesi',
                _pill(
                  hasQuota ? 'Tersedia ($quota)' : 'Habis ($quota)',
                  background: hasQuota ? _mint : _pink,
                  color: hasQuota ? _green : _red,
                )),
            _check(
                'Rentang Jadwal Tujuan',
                _heading(
                  package ? 'Maks. 6 Minggu Paket' : 'Maks. 14 Hari Kalender',
                  size: 13,
                  color: _purple,
                )),
          ])),
          _space,
          _notice(info,
              color: allowed ? _deepPurple : _red,
              background: allowed ? _paper : _pink,
              border:
                  allowed ? const Color(0xffdec5e7) : const Color(0xffefcad4)),
          _space,
          _cta(
              allowed
                  ? 'Pilih Tanggal & Jam Pengganti'
                  : 'Ubah Jadwal Terkunci',
              allowed ? () => Navigator.pop(context, true) : null,
              icon:
                  allowed ? Icons.edit_calendar_outlined : Icons.lock_outline),
          const SizedBox(height: 8),
          _cta('Tutup', () => Navigator.pop(context),
              background: _gray, foreground: _ink),
        ]),
      ),
    );
  }
}

class _ReschedulePage extends StatelessWidget {
  const _ReschedulePage({
    required this.title,
    required this.children,
    this.quota,
    this.busy = false,
  });

  final String title;
  final List<Widget> children;
  final String? quota;
  final bool busy;

  @override
  Widget build(BuildContext context) => PopScope(
        canPop: !busy,
        child: Scaffold(
          backgroundColor: _paper,
          appBar: AppBar(
            automaticallyImplyLeading: !busy,
            backgroundColor: _purple,
            foregroundColor: Colors.white,
            centerTitle: true,
            titleSpacing: 4,
            title: Text(title,
                style:
                    const TextStyle(fontSize: 17, fontWeight: FontWeight.w800)),
            actions: [
              if (quota != null)
                Padding(
                  padding: const EdgeInsets.only(right: 12),
                  child: _pill(quota!,
                      background: Colors.white24, color: Colors.white),
                ),
            ],
          ),
          body: SafeArea(
            child: Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 576),
                child: ListView(
                  padding: const EdgeInsets.all(16),
                  children: children,
                ),
              ),
            ),
          ),
        ),
      );
}

class _SlotScreen extends StatefulWidget {
  const _SlotScreen({
    required this.session,
    required this.scheduled,
    required this.api,
    required this.owner,
    this.packageExpiresAt,
  });

  final BackendCareSession session;
  final DateTime scheduled;
  final MalvaApiClient api;
  final _RescheduleOwner owner;
  final DateTime? packageExpiresAt;

  @override
  State<_SlotScreen> createState() => _SlotScreenState();
}

class _SlotScreenState extends State<_SlotScreen> {
  final _slots = <DateTime, List<DateTime>>{};
  late DateTime _nextDay;
  DateTime? _day;
  DateTime? _selected;
  bool _loading = false;
  bool _saving = false;
  String? _error;
  String? _saveError;

  DateTime? get _end => _lastDay(widget.session, widget.packageExpiresAt);

  @override
  void initState() {
    super.initState();
    final minimum = ServerClock.now().add(const Duration(hours: 2));
    final activation = widget.session.packageStartsAt;
    _nextDay = _wibDay(activation != null && activation.isAfter(minimum)
        ? activation
        : minimum);
    unawaited(_load());
  }

  Future<void> _load() async {
    final end = _end;
    final token = widget.owner.token;
    if (_loading || token == null || end == null || _nextDay.isAfter(end))
      return;
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      // Load a week at a time so late dates stay reachable without a burst
      // of requests for the entire package period.
      final days = <DateTime>[];
      for (var day = _nextDay;
          days.length < 7 && !day.isAfter(end);
          day = day.add(const Duration(days: 1))) {
        days.add(day);
      }
      final dates = await Future.wait(days.map((day) async {
        final key = wibDateKey(day);
        final slots = await widget.api.getCareRescheduleSlots(
          accessToken: token,
          sessionId: widget.session.id,
          date: key,
        );
        return slots
            .where((slot) => slot.available)
            .map((slot) {
              final time = slot.time;
              return parseWibStored('${key}T$time');
            })
            .whereType<DateTime>()
            .where((at) => patientRescheduleTargetAllowed(
                  widget.session,
                  ServerClock.now(),
                  at,
                  packageExpiresAt: widget.packageExpiresAt,
                ))
            .toList();
      }));
      if (!mounted || widget.owner.token == null) return;
      setState(() {
        for (var i = 0; i < days.length; i++) {
          if (dates[i].isNotEmpty) _slots[days[i]] = dates[i];
        }
        _nextDay = days.last.add(const Duration(days: 1));
        _day ??= _slots.keys.firstOrNull;
      });
    } catch (error) {
      if (mounted && widget.owner.token != null) {
        setState(() => _error = friendlyErrorMessage(error));
      }
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _confirm() async {
    final picked = _selected;
    if (_saving || picked == null || widget.owner.token == null) return;
    final confirmed = await _sheet<bool>(
        context,
        (sheetContext) => SafeArea(
              top: false,
              child: SingleChildScrollView(
                padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
                child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      _heading('Konfirmasi Perubahan Jadwal', size: 20),
                      _space,
                      Text('Jadwal lama: ${_schedule(widget.scheduled)}'),
                      const SizedBox(height: 8),
                      _heading('Jadwal pengganti: ${_schedule(picked)}',
                          size: 15),
                      _space,
                      const Text(
                          'Satu kuota perubahan jadwal sesi akan terpakai.'),
                      _space,
                      _cta('Konfirmasi Jadwal Baru',
                          () => Navigator.pop(sheetContext, true)),
                      const SizedBox(height: 8),
                      _cta('Kembali', () => Navigator.pop(sheetContext),
                          background: _gray, foreground: _ink),
                    ]),
              ),
            ));
    if (!mounted || confirmed != true) return;
    final token = widget.owner.token;
    if (token == null) return;
    setState(() {
      _saving = true;
      _saveError = null;
    });
    try {
      final result = await widget.api.rescheduleCareSession(
        accessToken: token,
        sessionId: widget.session.id,
        scheduledAt: wibApiDateTime(picked),
        expectedScheduledAt: widget.scheduled,
      );
      if (!mounted || widget.owner.token == null) return;
      _finish(context, result, 'Sesi berhasil dijadwalkan ulang.');
    } catch (error) {
      if (mounted && widget.owner.token != null) {
        setState(() => _saveError = friendlyErrorMessage(error));
      }
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  void _pickDay(DateTime day) => setState(() {
        _day = day;
        _selected = null;
        _saveError = null;
      });

  Widget _dateTile(DateTime day, List<DateTime> times) {
    final selected = _day == day;
    final foreground = selected ? Colors.white : _ink;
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
      'Des'
    ];
    return Padding(
      padding: const EdgeInsets.only(right: 8),
      child: Material(
        color: selected ? _purple : Colors.white,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(18),
          side: BorderSide(color: selected ? _purple : const Color(0xffece5ef)),
        ),
        child: InkWell(
          borderRadius: BorderRadius.circular(18),
          onTap: _saving ? null : () => _pickDay(day),
          child: Semantics(
            selected: selected,
            child: SizedBox(
              width: 78,
              child: Column(
                  mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                  children: [
                    Text(wibWeekdayName(day).substring(0, 3),
                        style: TextStyle(color: foreground)),
                    _heading(day.day.toString().padLeft(2, '0'),
                        size: 22, color: foreground),
                    Text(months[day.month - 1],
                        style: TextStyle(color: foreground)),
                    Text('${times.length} slot',
                        style: TextStyle(color: foreground, fontSize: 12)),
                  ]),
            ),
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final session = widget.session;
    final package = session.packageId != null;
    final name = session.professionalName.trim();
    final duration = session.durationMinutes;
    final times = _slots[_day] ?? const <DateTime>[];
    final end = _end;
    final more = end != null && !_nextDay.isAfter(end);
    return _ReschedulePage(
      title: 'Pilih Jadwal Reschedule',
      quota: 'Kuota ${session.patientRescheduleRemaining}/1',
      busy: _saving,
      children: [
        _panel(Row(children: [
          ProfessionalAvatar(
            displayName: name.isEmpty ? 'Profesional' : name,
            photoUrl: session.photoIntroUrl,
            profileId: session.professionalId,
            radius: 20,
          ),
          const SizedBox(width: 10),
          Expanded(
              child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                _heading(name.isEmpty ? 'Profesional' : name, size: 15),
                const SizedBox(height: 4),
                _pill(session.hasPackageOrdinal
                    ? 'Paket • Sesi ${session.packageSessionNumber} dari ${session.packageTotalSessions}'
                    : package
                        ? 'Paket'
                        : 'Sekali sesi • 1 Sesi'),
              ])),
          _pill('${session.isVideo ? 'Video' : 'Chat'} • ${duration}m',
              background: _gray, color: _ink),
        ])),
        _space,
        _notice(
          'Langsung Disetujui Otomatis. Hanya slot reguler kosong yang ditampilkan. '
          '${package ? 'Jadwal pengganti harus berada dalam masa aktif paket${end == null ? '' : ' (hingga ${formatWibDate(end)})'}.' : 'Batas jadwal pengganti adalah 14 hari kalender dari tanggal awal.'}',
          icon: Icons.bolt_outlined,
        ),
        _space,
        Row(children: [
          Expanded(child: _heading('Pilih tanggal')),
          const Text('Jadwal reguler • WIB', style: TextStyle(color: _muted)),
        ]),
        const SizedBox(height: 10),
        if (_slots.isNotEmpty)
          SizedBox(
            height: 115,
            child: ListView(
              scrollDirection: Axis.horizontal,
              children: [
                for (final entry in _slots.entries)
                  _dateTile(entry.key, entry.value)
              ],
            ),
          ),
        if (_loading)
          const Padding(
            padding: EdgeInsets.symmetric(vertical: 12),
            child: LinearProgressIndicator(),
          )
        else if (_error != null) ...[
          Text(_error!, style: const TextStyle(color: _red)),
          TextButton(onPressed: _load, child: const Text('Coba lagi')),
        ] else if (more)
          Align(
            alignment: Alignment.centerLeft,
            child: TextButton(
              onPressed: _saving ? null : _load,
              child: const Text('Lihat tanggal berikutnya'),
            ),
          ),
        if (!_loading && _error == null && _slots.isEmpty)
          const Text('Belum ada slot kosong pada tanggal yang diperiksa.'),
        if (_day != null) ...[
          _space,
          Row(children: [Expanded(child: _heading('Pilih jam')), _pill('WIB')]),
          const SizedBox(height: 8),
          Text(wibWeekdayDate(_day!), style: const TextStyle(color: _muted)),
          const SizedBox(height: 8),
          LayoutBuilder(builder: (context, constraints) {
            final columns = constraints.maxWidth < 270 ? 2 : 3;
            return Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                for (final time in times)
                  SizedBox(
                    width: (constraints.maxWidth - (columns - 1) * 8) / columns,
                    child: ChoiceChip(
                      shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(16)),
                      showCheckmark: false,
                      backgroundColor: Colors.white,
                      selectedColor: _purple,
                      side: const BorderSide(color: Color(0xffe4cfea)),
                      selected: _selected == time,
                      label: Center(
                          child: Text(formatWibBubbleTime(time),
                              style: TextStyle(
                                color: _selected == time ? Colors.white : _ink,
                                fontWeight: FontWeight.w700,
                              ))),
                      onSelected: _saving
                          ? null
                          : (_) => setState(() {
                                _selected = time;
                                _saveError = null;
                              }),
                    ),
                  ),
              ],
            );
          }),
        ],
        _space,
        _panel(
            Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              const Text('Jadwal Lama',
                  style: TextStyle(color: Colors.white70)),
              Text(_schedule(widget.scheduled),
                  style: const TextStyle(
                      color: Colors.white70,
                      decoration: TextDecoration.lineThrough,
                      decorationColor: Colors.white70)),
              const Divider(color: Colors.white24),
              _heading('Jadwal Pengganti', color: Colors.white, size: 14),
              _heading(
                  _selected == null
                      ? 'Pilih jam terlebih dahulu'
                      : _schedule(_selected!),
                  color: Colors.white,
                  size: 15),
            ]),
            background: _deepPurple,
            border: _deepPurple),
        _space,
        if (_saveError != null) ...[
          _notice(_saveError!, color: _red, background: _pink),
          const SizedBox(height: 8),
        ],
        _cta(_saving ? 'Menyimpan…' : 'Lanjutkan Konfirmasi',
            _selected == null || _saving ? null : _confirm,
            icon: Icons.arrow_forward_rounded),
        const SizedBox(height: 8),
        Text(
            'Durasi sesi $duration menit • '
            '${package ? 'Data tetap terhubung selama paket aktif' : 'Kuota reschedule terpakai 1 kali'}',
            textAlign: TextAlign.center,
            style: const TextStyle(color: _muted)),
      ],
    );
  }
}

void _finish(
    BuildContext context, BackendRescheduleResult result, String success) {
  final messenger = ScaffoldMessenger.maybeOf(context);
  Navigator.of(context).pop(true);
  messenger?.showSnackBar(SnackBar(
    content:
        Text(result.warnings.isEmpty ? success : result.warnings.join(' ')),
  ));
}

class _OfferScreen extends StatefulWidget {
  const _OfferScreen({
    required this.session,
    required this.offer,
    required this.api,
    required this.owner,
  });

  final BackendCareSession session;
  final BackendCareRescheduleOffer offer;
  final MalvaApiClient api;
  final _RescheduleOwner owner;

  @override
  State<_OfferScreen> createState() => _OfferScreenState();
}

class _OfferScreenState extends State<_OfferScreen> {
  Timer? _timer;
  BackendCareRescheduleOffer get _offer => widget.offer;
  bool _saving = false;
  String? _error;

  Duration get _remaining => _offer.expiresAt.difference(ServerClock.now());
  bool get _pending => _offer.status == 'pending' && _remaining > Duration.zero;

  @override
  void initState() {
    super.initState();
    if (_pending) {
      _timer = Timer.periodic(const Duration(seconds: 1), (timer) {
        setState(() {});
        if (!_pending) timer.cancel();
      });
    }
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  Future<void> _respond(String action) async {
    if (_saving || !_pending || widget.owner.token == null) return;
    if (action == 'reject') {
      final confirmed =
          await _sheet<bool>(context, (_) => const _RejectOfferSheet());
      if (!mounted || confirmed != true) return;
    }
    final token = widget.owner.token;
    if (token == null || !_pending) return;
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      final result = await widget.api.respondCareRescheduleOffer(
        accessToken: token,
        sessionId: widget.session.id,
        offerId: _offer.id,
        action: action,
      );
      if (!mounted || widget.owner.token == null) return;
      final updatedOffer = result.session.rescheduleOffer;
      final message = switch (updatedOffer?.status) {
        'accepted' => 'Jadwal baru disetujui.',
        'rejected' => 'Tawaran waktu khusus ditolak.',
        'slot_taken' => 'Waktu usulan sudah terisi.',
        'expired' => 'Batas waktu untuk menanggapi tawaran telah berakhir.',
        'withdrawn' => 'Tawaran waktu khusus telah ditarik.',
        _ => action == 'accept'
            ? 'Jadwal baru disetujui.'
            : 'Tawaran waktu khusus ditolak.',
      };
      _finish(context, result, message);
    } catch (error) {
      if (mounted && widget.owner.token != null) {
        setState(() => _error = friendlyErrorMessage(error));
      }
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final duration = widget.session.durationMinutes;
    final remaining = _remaining;
    final status = switch (_offer.status) {
      'accepted' => 'Tawaran disetujui',
      'rejected' => 'Tawaran ditolak',
      'slot_taken' => 'Waktu usulan sudah terisi',
      'withdrawn' => 'Tawaran ditarik',
      _ => 'Batas waktu respons berakhir',
    };
    return _ReschedulePage(
      title: 'Tinjau Waktu Khusus',
      busy: _saving,
      children: [
        if (_pending)
          _panel(
            Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Row(children: [
                const Icon(Icons.timer_outlined, color: Color(0xffa05b19)),
                const SizedBox(width: 8),
                Expanded(
                    child: _heading('Batas Waktu Respons',
                        size: 15, color: const Color(0xff4a250d))),
                _pill('${remaining.inHours}j ${remaining.inMinutes % 60}m',
                    background: const Color(0xffffe78c),
                    color: const Color(0xff4a250d)),
              ]),
              const SizedBox(height: 10),
              const Text(
                'Tawaran ditutup setelah 24 jam atau saat jadwal lama atau usulan mulai, mana yang lebih dulu.',
                style: TextStyle(color: Color(0xff85502a), height: 1.45),
              ),
            ]),
            background: const Color(0xfffffaed),
            border: const Color(0xfff4e3a8),
          )
        else
          _notice(status),
        _space,
        _panel(Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          _heading('JADWAL SEMULA', color: _muted, size: 12),
          const SizedBox(height: 6),
          Text(_schedule(_offer.originalScheduledAt, duration: duration),
              style: TextStyle(
                  color: _muted,
                  fontWeight: FontWeight.w700,
                  decoration: _offer.status == 'accepted' || _pending
                      ? TextDecoration.lineThrough
                      : null)),
          const Divider(height: 26),
          Row(children: [
            Expanded(
                child:
                    _heading('WAKTU KHUSUS USULAN', color: _purple, size: 12)),
            _pill('Custom Slot'),
          ]),
          const SizedBox(height: 8),
          _heading(_schedule(_offer.proposedScheduledAt, duration: duration)),
          if (_offer.note.trim().isNotEmpty) ...[
            _space,
            _panel(
                Text(_offer.note,
                    style: const TextStyle(
                        color: _muted,
                        fontStyle: FontStyle.italic,
                        height: 1.45)),
                background: _gray),
          ],
        ])),
        _space,
        _notice(
          'Kuota Anda Aman. Menyetujui usulan dari profesional tidak memakai kuota '
          'reschedule pribadi Anda (tetap ${widget.session.patientRescheduleRemaining}/1).',
          icon: Icons.verified_user_outlined,
          color: _green,
          background: _mint,
          border: const Color(0xffafe7d6),
        ),
        if (_offer.followUpRequired && !_pending) ...[
          _space,
          _notice('Perubahan membutuhkan tindak lanjut profesional.'),
        ],
        if (_error != null) ...[
          _space,
          _notice(_error!, color: _red, background: _pink),
        ],
        if (_pending) ...[
          _space,
          _cta(_saving ? 'Menyimpan…' : 'Setujui Jadwal Baru',
              _saving ? null : () => _respond('accept')),
          const SizedBox(height: 10),
          _cta('Tolak Tawaran', _saving ? null : () => _respond('reject'),
              outlined: true, background: Colors.white, foreground: _red),
        ],
      ],
    );
  }
}

class _RejectOfferSheet extends StatelessWidget {
  const _RejectOfferSheet();

  @override
  Widget build(BuildContext context) => SafeArea(
        top: false,
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
          child:
              Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            _heading('Tolak Tawaran Waktu Khusus?', size: 20),
            _space,
            const Text(
              '• Selama profesional masih bisa hadir, jadwal lama tetap berlaku.\n\n'
              '• Jika profesional berhalangan, sesi akan dibatalkan oleh profesional dengan '
              'perlindungan penuh. Anda tidak tercatat absen.',
              style: TextStyle(color: _muted, height: 1.45),
            ),
            _space,
            Row(children: [
              Expanded(
                  child: _cta('Kembali', () => Navigator.pop(context),
                      background: _gray, foreground: _ink)),
              const SizedBox(width: 10),
              Expanded(
                  child: _cta(
                      'Ya, Tolak Tawaran', () => Navigator.pop(context, true),
                      background: _red)),
            ]),
          ]),
        ),
      );
}
