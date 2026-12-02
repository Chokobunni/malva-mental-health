import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../models.dart';
import '../platform/platform_providers.dart';
import '../providers/providers.dart';
import '../services/malva_api_client.dart';
import '../services/server_clock.dart';
import '../time/wib.dart';
import '../theme.dart';
import '../screens/professional_session_notes_screen.dart';
import '../screens/professional_reschedule_screen.dart';
import '../screens/patient_reschedule_screen.dart';
import '../screens/booking/booking_owner.dart';
import '../screens/chat_screen.dart';
import '../screens/chat/session_follow_up_card.dart';
import 'account_avatar.dart';
import 'meet_join_button.dart';
import 'patient_session_actions.dart';
import 'session_attendance_actions.dart';
import 'professional_avatar.dart';
import 'friendly_error.dart';

String careSessionNoShowLabel(BackendCareSession session) =>
    switch ((session.patientAttendance, session.professionalAttendance)) {
      ('absent', 'absent') => 'Keduanya Tidak Hadir',
      ('attended', 'absent' || '') => 'Profesional Tidak Hadir',
      ('absent' || '', 'attended') => 'Pasien Tidak Hadir',
      _ => 'Tidak hadir',
    };

bool isCareSessionCancelled(BackendCareSession session) => const {
      'cancelled_by_patient',
      'cancelled_by_professional',
      'expired_unpaid',
    }.contains(session.status);

Future<void> showProfessionalRescheduleOffer(
  BuildContext context,
  WidgetRef ref,
  BackendCareSession session, {
  MalvaApiClient? apiClient,
  String? accessToken,
  Future<void> Function()? onChanged,
}) async {
  final viewer = ref.read(currentSessionProvider);
  final offer = session.rescheduleOffer;
  final api = apiClient ?? ref.read(apiClientProvider);
  if (offer == null ||
      api == null ||
      !session.hasPendingRescheduleOffer ||
      (viewer != null && viewer.role != UserRole.professional)) return;
  String token() {
    if (!context.mounted) return '';
    final current = ref.read(currentSessionProvider);
    if (viewer == null) return current == null ? accessToken ?? '' : '';
    if (current?.identifier != viewer.identifier ||
        current?.role != viewer.role ||
        current?.backendUserId != viewer.backendUserId) return '';
    return current?.accessToken ?? '';
  }

  final action =
      await showProfessionalRescheduleStatus(context, session, offer);
  if (!context.mounted ||
      action == null ||
      token().isEmpty ||
      session.scheduledDateTime?.isAfter(ServerClock.now()) != true) return;
  try {
    if (action == 'cancel') {
      if (!await cancelProfessionalRescheduleSession(context, session,
          api: api, token: token, expectedOfferId: offer.id)) return;
    } else {
      final result = await api.respondCareRescheduleOffer(
        accessToken: token(),
        sessionId: session.id,
        offerId: offer.id,
        action: action,
      );
      if (context.mounted && token().isNotEmpty) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
            content: Text(professionalOfferActionMessage(result, action))));
      }
    }
    if (context.mounted && token().isNotEmpty) await onChanged?.call();
  } on Object catch (error) {
    if (context.mounted && token().isNotEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text(friendlyErrorMessage(error)),
          backgroundColor: MalvaColors.danger));
      await onChanged?.call();
    }
  }
}

bool _pendingReschedule(BackendCareSession session) =>
    session.isScheduled && session.hasPendingRescheduleOffer;

String? _failedOfferLabel(String status) => switch (status) {
      'rejected' => 'Ditolak',
      'expired' => 'Kedaluwarsa',
      'slot_taken' => 'Slot Tidak Tersedia',
      _ => null,
    };

/// Shared session presentation for Home and Jadwal. Actions retain their owning flows.
class CareSessionCard extends ConsumerWidget {
  const CareSessionCard(
      {super.key,
      required this.session,
      required this.role,
      required this.onOpenChat,
      required this.onChanged,
      this.accessToken,
      this.apiClient,
      this.onCancel,
      this.onReschedule,
      this.onProfile,
      this.onNotes,
      this.otherActions,
      this.onConfirmAttendance,
      this.subtitle,
      this.detailLabel = 'Lihat Detail Sesi',
      this.homePresentation = false,
      this.allowPreSessionChat = false,
      this.showUpcomingActions = false,
      this.liveActionsOnly = false});
  final BackendCareSession session;
  final UserRole role;
  final VoidCallback onOpenChat;
  final Future<void> Function() onChanged;
  final String? accessToken;
  final MalvaApiClient? apiClient;
  final VoidCallback? onCancel, onReschedule, onProfile, onNotes;
  final Widget? otherActions;
  final String? subtitle;
  final String detailLabel;
  final bool allowPreSessionChat, liveActionsOnly;
  final bool homePresentation, showUpcomingActions;
  final Future<BackendCareSession?> Function()? onConfirmAttendance;

  @override
  Widget build(BuildContext context, WidgetRef ref) => _SessionPresentation(
      card: this,
      token:
          accessToken ?? ref.watch(currentSessionProvider)?.accessToken ?? '');
}

class _SessionPresentation extends StatefulWidget {
  const _SessionPresentation({required this.card, required this.token});
  final CareSessionCard card;
  final String token;

  @override
  State<_SessionPresentation> createState() => _SessionPresentationState();
}

class _SessionPresentationState extends State<_SessionPresentation> {
  Timer? _ticker;
  @override
  void initState() {
    super.initState();
    _ticker = Timer.periodic(const Duration(seconds: 1), (_) {
      if (mounted) setState(() {});
    });
  }

  @override
  void dispose() {
    _ticker?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final c = widget.card, s = c.session;
    final professional = c.role == UserRole.professional;
    final name = professional
        ? (s.patientName.isEmpty ? 'Pasien' : s.patientName)
        : (s.professionalName.isEmpty ? 'Profesional' : s.professionalName);
    final at = s.scheduledDateTime;
    final now = ServerClock.now();
    final live = s.isScheduled &&
        at != null &&
        !now.isBefore(at) &&
        !s.isAfterJoinWindow;
    final upcoming = s.isScheduled && !s.isAfterJoinWindow;
    final duration = at == null
        ? Duration.zero
        : (live
            ? at.add(Duration(minutes: s.durationMinutes)).difference(now)
            : at.difference(now));
    final minutes = duration.inMinutes.clamp(0, 999999);
    final countdown =
        '${minutes ~/ 60 > 0 ? '${minutes ~/ 60} jam ' : ''}${minutes % 60} mnt';
    final status = live
        ? 'Aktif'
        : switch (s.status) {
            'scheduled' => s.isAfterJoinWindow ? 'Waktu berakhir' : 'Terjadwal',
            'completed' => 'Selesai',
            'no_show' => careSessionNoShowLabel(s),
            'pending_payment' => 'Menunggu pembayaran',
            'cancelled_by_patient' ||
            'cancelled_by_professional' ||
            'expired_unpaid' =>
              'Dibatalkan',
            _ => s.status
          };
    final (color, badgeColor) = switch (status) {
      'Aktif' || 'Selesai' => (
          const Color(0xff08765a),
          const Color(0xffe5f8ef)
        ),
      'Dibatalkan' => (const Color(0xffb52028), const Color(0xfffce9e8)),
      'Profesional Tidak Hadir' => (
          const Color(0xffa5480b),
          const Color(0xffffeed6)
        ),
      'Pasien Tidak Hadir' => (
          const Color(0xff9c5505),
          const Color(0xfffcf3d2)
        ),
      'Keduanya Tidak Hadir' => (
          const Color(0xff9d1758),
          const Color(0xfffbe7f3)
        ),
      'Tidak hadir' => (const Color(0xff754722), const Color(0xffffeed6)),
      _ => (MalvaColors.seed, const Color(0xfff4eaf9)),
    };
    final date = at == null
        ? 'Jadwal belum tersedia'
        : '${wibWeekdayDate(at)} • ${formatWibBubbleTime(at)}${live ? ' – ${formatWibBubbleTime(at.add(Duration(minutes: s.durationMinutes)))}' : ''} WIB';
    Widget strip(String text, IconData icon, {Color? tint}) => Container(
        width: double.infinity,
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 14),
        decoration: BoxDecoration(
            color: tint ?? const Color(0xfff5f3f8),
            borderRadius: BorderRadius.circular(13),
            border: Border.all(color: const Color(0xffede9f2))),
        child: Row(mainAxisAlignment: MainAxisAlignment.center, children: [
          Icon(icon, size: 19, color: MalvaColors.seed),
          const SizedBox(width: 8),
          Flexible(
              child: Text(text,
                  textAlign: TextAlign.center,
                  style: const TextStyle(
                      fontWeight: FontWeight.w700, fontSize: 13)))
        ]));
    Widget chip(String text, IconData icon,
            {bool active = false, bool accent = false}) =>
        Container(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
            decoration: BoxDecoration(
                color: active
                    ? const Color(0xffe5f8ef)
                    : accent
                        ? const Color(0xfffaf5fd)
                        : const Color(0xfff7f8fa),
                borderRadius: BorderRadius.circular(20),
                border: Border.all(color: const Color(0xffeee8f1))),
            child: Row(mainAxisSize: MainAxisSize.min, children: [
              Icon(icon,
                  size: 15,
                  color: active ? const Color(0xff08765a) : MalvaColors.seed),
              const SizedBox(width: 5),
              Flexible(
                  child: Text(text,
                      style: TextStyle(
                          fontSize: 12,
                          color: active
                              ? const Color(0xff08765a)
                              : accent
                                  ? MalvaColors.seed
                                  : null,
                          fontWeight:
                              active || accent ? FontWeight.w700 : null)))
            ]));
    final content =
        Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      LayoutBuilder(builder: (context, constraints) {
        final narrow =
            constraints.maxWidth < (status.length > 19 ? 334 : 300) ||
                MediaQuery.textScalerOf(context).scale(11) > 15;
        final badge = Container(
            padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 6),
            decoration: BoxDecoration(
                color: badgeColor, borderRadius: BorderRadius.circular(20)),
            child: Row(mainAxisSize: MainAxisSize.min, children: [
              Icon(Icons.circle, size: 6, color: color),
              const SizedBox(width: 6),
              Flexible(
                  child: Text(status,
                      style: TextStyle(
                          color: color,
                          fontWeight: FontWeight.w700,
                          fontSize: 11)))
            ]));
        return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
            if (professional)
              LinkedPatientAvatar(
                  patientId: s.patientId,
                  displayName: name,
                  radius: 24,
                  borderRadius: 24)
            else
              ProfessionalAvatar(
                  displayName: name,
                  photoUrl: s.photoIntroUrl,
                  profileId: s.professionalId,
                  radius: 24),
            const SizedBox(width: 12),
            Expanded(
                child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                  Text(name,
                      style: const TextStyle(
                          fontSize: 16, fontWeight: FontWeight.w800)),
                  const SizedBox(height: 3),
                  Text(c.subtitle ?? (professional ? 'Pasien' : 'Profesional'),
                      style:
                          const TextStyle(color: Colors.black54, fontSize: 13))
                ])),
            if (!narrow) ...[const SizedBox(width: 5), badge],
          ]),
          if (narrow) ...[
            const SizedBox(height: 8),
            Align(alignment: Alignment.centerRight, child: badge)
          ]
        ]);
      }),
      const SizedBox(height: 14),
      Wrap(spacing: 7, runSpacing: 7, children: [
        chip(s.isVideo ? 'Video' : 'Chat',
            s.isVideo ? Icons.videocam_outlined : Icons.chat_bubble_outline),
        chip('${s.durationMinutes} mnt', Icons.hourglass_empty),
        chip(
            live
                ? 'Sisa $countdown'
                : s.packageId == null
                    ? 'Sekali Sesi'
                    : s.hasPackageOrdinal
                        ? 'Paket (Sesi ${s.packageSessionNumber}/${s.packageTotalSessions})'
                        : 'Paket',
            live
                ? Icons.timer_outlined
                : s.packageId == null
                    ? Icons.person_outline
                    : Icons.auto_awesome_outlined,
            active: live,
            accent: !live)
      ]),
      if (_pendingReschedule(s)) ...[
        const SizedBox(height: 14),
        _RescheduleNotice(
          heading: professional
              ? 'Menunggu Persetujuan Pasien'
              : 'Tawaran Perubahan Jadwal',
          detail: professional
              ? 'Usulan: ${rescheduleDate(s.rescheduleOffer!.proposedScheduledAt)}'
              : 'Profesional mengusulkan waktu khusus. Respons sebelum kedaluwarsa.',
          badge: rescheduleTimeLeft(s.rescheduleOffer!.expiresAt),
          actions: [
            Consumer(
                builder: (context, ref, _) => _RescheduleButton(
                      label: professional
                          ? 'Kelola Status Tawaran'
                          : 'Tinjau Tawaran Sekarang',
                      onPressed: professional
                          ? () => showProfessionalRescheduleOffer(
                              context, ref, s,
                              apiClient: c.apiClient,
                              accessToken: widget.token,
                              onChanged: c.onChanged)
                          : () async {
                              if (await showPatientRescheduleOffer(
                                  context, ref, s)) await c.onChanged();
                            },
                    )),
          ],
        ),
      ],
      const SizedBox(height: 14),
      strip(date, Icons.calendar_today_outlined),
      if (upcoming && !live) ...[
        const SizedBox(height: 9),
        strip('Mulai dalam $countdown', Icons.schedule,
            tint: const Color(0xfff8eefb))
      ],
      if (s.canJoinNow) ...[
        const SizedBox(height: 14),
        Row(children: [
          Expanded(
            child: s.isVideo
                ? MeetJoinButton(
                    session: s,
                    joinLabel: (c.homePresentation && live) ||
                            c.liveActionsOnly ||
                            (!professional && c.onConfirmAttendance == null)
                        ? 'Gabung Sesi'
                        : null,
                    joinStyle: c.homePresentation || c.liveActionsOnly
                        ? FilledButton.styleFrom(
                            backgroundColor: const Color(0xff219e73),
                            foregroundColor: Colors.white,
                            minimumSize: const Size(0, 48),
                            shape: const StadiumBorder())
                        : null,
                    accessToken: widget.token,
                    canCreateLink: professional,
                    expanded: true,
                    onConfirmAttendance: c.onConfirmAttendance,
                    onSessionChanged: (_) => c.onChanged())
                : FilledButton.icon(
                    onPressed: c.onOpenChat,
                    style: FilledButton.styleFrom(
                      backgroundColor: const Color(0xff078b69),
                      padding: const EdgeInsets.symmetric(horizontal: 7),
                      minimumSize: const Size(0, 48),
                      shape: const StadiumBorder(),
                    ),
                    icon: const Icon(Icons.chat_bubble_outline, size: 18),
                    label: Text(
                        (c.homePresentation || c.liveActionsOnly) && live
                            ? 'Chat'
                            : 'Gabung Sesi'),
                  ),
          ),
          if (s.isVideo) const SizedBox(width: 8),
          if (s.isVideo)
            Expanded(
                child: OutlinedButton.icon(
                    onPressed: c.onOpenChat,
                    style: OutlinedButton.styleFrom(
                      backgroundColor: const Color(0xffeafaf4),
                      foregroundColor: const Color(0xff08765a),
                      side: const BorderSide(color: Color(0xffc4eddf)),
                      minimumSize: const Size(0, 48),
                    ),
                    icon: const Icon(Icons.chat_bubble_outline, size: 17),
                    label: const Text('Chat'))),
        ]),
      ],
      if (!professional &&
          c.allowPreSessionChat &&
          upcoming &&
          !s.canJoinNow) ...[
        const SizedBox(height: 10),
        SizedBox(
            width: double.infinity,
            child: OutlinedButton.icon(
                onPressed: c.onOpenChat,
                icon: const Icon(Icons.chat_bubble_outline, size: 17),
                label: const Text('Buka Riwayat Chat'))),
      ],
      ...[
        const SizedBox(height: 14),
        _DetailButton(
            onPressed: () => Navigator.of(context).push(MaterialPageRoute<void>(
                builder: (_) => CareSessionDetailScreen(card: c))),
            label: c.detailLabel)
      ],
      if (upcoming && s.isBeforeJoinWindow) ...[
        const SizedBox(height: 12),
        const Row(children: [
          Icon(Icons.info_outline_rounded, size: 15, color: MalvaColors.seed),
          SizedBox(width: 6),
          Expanded(
              child: Text('Check-in dibuka 10 menit sebelum sesi.',
                  style: TextStyle(color: Colors.black54, fontSize: 12))),
        ]),
      ],
      if (upcoming &&
          (c.homePresentation ||
              (c.showUpcomingActions && !live) ||
              (c.liveActionsOnly ? live : (!live || c.otherActions != null))) &&
          (c.otherActions != null ||
              c.onCancel != null ||
              c.onReschedule != null ||
              c.onProfile != null ||
              (s.isVideo && s.meetingUrl.trim().isNotEmpty))) ...[
        const SizedBox(height: 14),
        if (c.otherActions != null)
          c.otherActions!
        else
          PatientSessionActions(
              session: s,
              onProfile: c.onProfile,
              onCancel: c.onCancel,
              onReschedule:
                  (c.liveActionsOnly && !c.showUpcomingActions) || live
                      ? null
                      : c.onReschedule,
              initiallyExpanded: c.liveActionsOnly && live)
      ],
    ]);
    return Container(
        padding: const EdgeInsets.all(18),
        decoration: BoxDecoration(
            color: Colors.white,
            borderRadius: BorderRadius.circular(23),
            border: Border.all(color: const Color(0xfff1eaf5))),
        child: content);
  }
}

class _RescheduleNotice extends StatelessWidget {
  const _RescheduleNotice({
    required this.heading,
    required this.detail,
    required this.badge,
    this.failed = false,
    this.quiet = false,
    this.actions = const [],
  });

  final String heading, detail, badge;
  final bool failed, quiet;
  final List<Widget> actions;

  @override
  Widget build(BuildContext context) {
    final ink = failed ? const Color(0xff8f2343) : const Color(0xff783c0a);
    final badgeColor =
        failed ? const Color(0xffffd8df) : const Color(0xfffbe797);
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: quiet
            ? const Color(0xfff7f7fa)
            : failed
                ? const Color(0xffffeff2)
                : const Color(0xfffdf9e8),
        border: Border.all(
            color: quiet
                ? const Color(0xffece6f1)
                : failed
                    ? const Color(0xfff8ced7)
                    : const Color(0xfff4e28d)),
        borderRadius: BorderRadius.circular(18),
      ),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Container(
            padding: const EdgeInsets.all(8),
            decoration: BoxDecoration(
                color: badgeColor.withValues(alpha: .45),
                borderRadius: BorderRadius.circular(12)),
            child: Icon(
                failed ? Icons.event_busy_outlined : Icons.more_time_outlined,
                size: 20,
                color: ink),
          ),
          const SizedBox(width: 10),
          Expanded(
            child:
                Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Wrap(
                  spacing: 8,
                  runSpacing: 3,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    Text(heading,
                        style:
                            TextStyle(color: ink, fontWeight: FontWeight.w800)),
                    Container(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 8, vertical: 3),
                      decoration: BoxDecoration(
                          color: badgeColor,
                          borderRadius: BorderRadius.circular(18)),
                      child: Text(badge,
                          style: TextStyle(
                              color: ink,
                              fontSize: 11,
                              fontWeight: FontWeight.w800)),
                    ),
                  ]),
              const SizedBox(height: 4),
              Text(detail,
                  style: TextStyle(color: ink, fontSize: 12, height: 1.4)),
            ]),
          ),
        ]),
        if (actions.isNotEmpty) const SizedBox(height: 10),
        ...actions,
      ]),
    );
  }
}

class _RescheduleButton extends StatelessWidget {
  const _RescheduleButton({required this.label, required this.onPressed});
  final String label;
  final VoidCallback? onPressed;

  @override
  Widget build(BuildContext context) => FilledButton(
        onPressed: onPressed,
        style: FilledButton.styleFrom(
          minimumSize: const Size(0, 40),
          backgroundColor: const Color(0xff791a98),
          foregroundColor: Colors.white,
          shape:
              RoundedRectangleBorder(borderRadius: BorderRadius.circular(13)),
          textStyle: const TextStyle(fontSize: 13, fontWeight: FontWeight.w800),
        ),
        child: Row(mainAxisAlignment: MainAxisAlignment.center, children: [
          Flexible(child: Text(label, textAlign: TextAlign.center)),
          const SizedBox(width: 6),
          const Icon(Icons.arrow_forward, size: 15),
        ]),
      );
}

class _DetailButton extends StatelessWidget {
  const _DetailButton({required this.onPressed, required this.label});
  final VoidCallback onPressed;
  final String label;
  @override
  Widget build(BuildContext context) => Container(
      decoration: BoxDecoration(
          gradient: const LinearGradient(
              colors: [Color(0xff893492), Color(0xffa744b3)]),
          borderRadius: BorderRadius.circular(13)),
      child: Material(
          color: Colors.transparent,
          child: InkWell(
              borderRadius: BorderRadius.circular(13),
              onTap: onPressed,
              child: Padding(
                  padding: const EdgeInsets.all(15),
                  child: Row(children: [
                    const Icon(Icons.description_outlined,
                        color: Colors.white, size: 19),
                    const SizedBox(width: 10),
                    Expanded(
                        child: Text(label,
                            style: const TextStyle(
                                color: Colors.white,
                                fontWeight: FontWeight.w700))),
                    Container(
                        padding: const EdgeInsets.all(3),
                        decoration: BoxDecoration(
                            color: Colors.white.withValues(alpha: .16),
                            borderRadius: BorderRadius.circular(8)),
                        child: const Icon(Icons.chevron_right,
                            color: Colors.white, size: 19))
                  ])))));
}

class CareSessionDetailScreen extends ConsumerStatefulWidget {
  const CareSessionDetailScreen(
      {super.key, required this.card, this.patientNotesOnly = false});
  final CareSessionCard card;
  final bool patientNotesOnly;
  @override
  ConsumerState<CareSessionDetailScreen> createState() =>
      _CareSessionDetailScreenState();
}

class _CareSessionDetailScreenState
    extends ConsumerState<CareSessionDetailScreen> {
  late BackendCareSession _session;
  late final BookingOwner _owner;
  late final bool _providerOwned;
  Timer? _poll;
  bool _refreshing = false, _finishing = false, _changingOffer = false;
  int _revision = 0;
  BackendChatAccess? _chatAccess;
  List<BackendCareSession> _feed = const [];
  BackendCarePackage? _package;
  static const _purple = Color(0xff792b91);
  static const _ink = Color(0xff18212e);
  static const _gradient =
      LinearGradient(colors: [Color(0xff75248e), Color(0xff9d38b5)]);
  static final _primaryStyle = FilledButton.styleFrom(
          minimumSize: const Size(0, 48),
          backgroundColor: _purple,
          foregroundColor: Colors.white,
          disabledBackgroundColor: const Color(0xffe3e5e9),
          disabledForegroundColor: const Color(0xff626a77),
          textStyle: const TextStyle(
              fontFamily: 'Roboto', fontSize: 14, fontWeight: FontWeight.w700),
          shape:
              RoundedRectangleBorder(borderRadius: BorderRadius.circular(15)))
      .copyWith(backgroundBuilder: (context, states, child) {
    if (states.contains(WidgetState.disabled)) return child!;
    return Ink(
        decoration: BoxDecoration(
            gradient: _gradient, borderRadius: BorderRadius.circular(15)),
        child: child);
  });

  bool get _owns => !_providerOwned || _owner.session?.role == widget.card.role;
  String get _token => _providerOwned
      ? _owner.session?.accessToken ?? ''
      : widget.card.accessToken ?? '';
  MalvaApiClient? get _api =>
      widget.card.apiClient ?? ref.read(apiClientProvider);
  bool get _professional => widget.card.role == UserRole.professional;
  bool _canShowSummary = false;
  bool get _completed => _session.status == 'completed' && _canShowSummary;
  bool get _live => _session.canJoinNow;
  bool get _inProgress =>
      _live &&
      !(_session.scheduledDateTime?.isAfter(ServerClock.now()) ?? true);
  bool get _packageChat =>
      _session.isScheduled &&
      !_session.isVideo &&
      _session.packageId != null &&
      _chatAccess?.canSendText == true &&
      _chatAccess?.hasActivePackage == true;
  bool get _canChat => _session.isScheduled && (_live || _packageChat);
  bool get _canFinish =>
      _professional &&
      _session.isScheduled &&
      !_session.isBeforeJoinWindow &&
      _session.patientAttendance == 'attended';

  @override
  void initState() {
    super.initState();
    _session = widget.card.session;
    _canShowSummary = _session.status == 'completed';
    final viewer = ref.read(currentSessionProvider);
    _owner = BookingOwner(ref, viewer);
    _providerOwned = viewer != null;
    _poll = Timer.periodic(const Duration(seconds: 1), (timer) {
      if (mounted) setState(() {});
      if (timer.tick % 30 == 0 ||
          (_professional &&
              _session.isScheduled &&
              _session.isAfterJoinWindow)) {
        unawaited(_refresh().then((_) => _offerCompletion()));
      }
    });
    Future.microtask(() async {
      await _refresh();
      await _offerCompletion();
    });
  }

  @override
  void dispose() {
    _poll?.cancel();
    super.dispose();
  }

  Future<void> _reloadOffer() async {
    if (!_owns || !mounted) return;
    await _refresh();
    await widget.card.onChanged();
  }

  Future<void> _professionalAction(
    BackendCareRescheduleOffer offer,
    Future<String?> Function() choose,
  ) async {
    if (_changingOffer || _api == null || !_owns) return;
    setState(() => _changingOffer = true);
    try {
      final action = await choose();
      if (action == null || !mounted || !_owns || _token.isEmpty) return;
      if (!_session.isScheduled ||
          _session.scheduledDateTime?.isAfter(ServerClock.now()) != true) {
        await _reloadOffer();
        return;
      }
      if (action == 'cancel') {
        if (await cancelProfessionalRescheduleSession(context, _session,
            api: _api!,
            token: () => mounted && _owns ? _token : '',
            expectedOfferId: offer.id)) {
          await _reloadOffer();
        }
      } else {
        final result = await _api!.respondCareRescheduleOffer(
          accessToken: _token,
          sessionId: _session.id,
          offerId: offer.id,
          action: action,
        );
        if (!mounted || !_owns) return;
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
            content: Text(professionalOfferActionMessage(result, action))));
        _revision++;
        setState(() => _session = result.session);
        await _reloadOffer();
      }
    } on Object catch (error) {
      if (mounted && _owns) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
            content: Text(friendlyErrorMessage(error)),
            backgroundColor: MalvaColors.danger));
        await _reloadOffer();
      }
    } finally {
      if (mounted) setState(() => _changingOffer = false);
    }
  }

  Future<void> _offerReplacement() async {
    if (await showProfessionalRescheduleForm(context, _session,
        accessToken: _token, apiClient: _api)) await _reloadOffer();
  }

  Future<void> _cancelProfessionalSession() async {
    final api = _api;
    if (api == null) return;
    if (await cancelProfessionalRescheduleSession(context, _session,
        api: api, token: () => mounted && _owns ? _token : '')) {
      await _reloadOffer();
    }
  }

  Widget? _rescheduleNotice(bool professional) {
    final offer = _session.rescheduleOffer;
    if (offer == null) return null;
    if (_pendingReschedule(_session)) {
      return _RescheduleNotice(
        heading: professional
            ? 'Menunggu Persetujuan Pasien'
            : 'Tawaran Perubahan Jadwal',
        detail: professional
            ? 'Usulan: ${rescheduleDate(offer.proposedScheduledAt)}'
            : 'Profesional mengusulkan waktu khusus. Respons sebelum kedaluwarsa.',
        badge: 'Sisa ${rescheduleTimeLeft(offer.expiresAt)}',
        actions: [
          _RescheduleButton(
            label: professional
                ? 'Kelola Status Tawaran'
                : 'Tinjau Tawaran Sekarang',
            onPressed: _changingOffer
                ? null
                : professional
                    ? () => _professionalAction(
                        offer,
                        () => showProfessionalRescheduleStatus(
                            context, _session, offer))
                    : () async {
                        if (await showPatientRescheduleOffer(
                            context, ref, _session)) {
                          await _reloadOffer();
                        }
                      },
          ),
        ],
      );
    }
    final label =
        _failedOfferLabel(offer.status == 'pending' ? 'expired' : offer.status);
    if (label == null) return null;
    final actionable = professional &&
        !_changingOffer &&
        (offer.followUpRequired || offer.status == 'pending') &&
        _session.isScheduled &&
        _session.scheduledDateTime?.isAfter(ServerClock.now()) == true;
    final detail = switch (offer.status) {
      'rejected' => professional
          ? 'Pasien menolak usulan waktu khusus yang Anda kirimkan.'
          : 'Anda menolak usulan waktu baru dari profesional.',
      'slot_taken' => 'Waktu yang diusulkan sudah tidak tersedia.',
      _ => rescheduleExpiryExplanation(offer),
    };
    return _RescheduleNotice(
      heading: 'Tawaran Waktu Khusus $label',
      detail: professional
          ? '$detail ${actionable ? 'Konfirmasi kehadiran pada jadwal semula atau ajukan waktu lain.' : ''}'
          : '$detail Sesi tetap mengacu pada jadwal semula dan kuota reschedule Anda tetap.',
      badge:
          professional && offer.status == 'rejected' ? 'Ditolak Pasien' : label,
      failed: true,
      quiet: !professional,
      actions: [
        _block(
          Row(children: [
            const Icon(Icons.schedule, size: 16, color: Colors.black38),
            const SizedBox(width: 6),
            Expanded(
                child: Text(rescheduleDate(offer.proposedScheduledAt),
                    style: const TextStyle(
                        decoration: TextDecoration.lineThrough,
                        color: Colors.black45))),
          ]),
        ),
        if (!professional && _session.isScheduled)
          const Text(
              'Apabila profesional berhalangan pada jadwal semula, kredit atau dana sesi Anda terlindungi 100%.',
              style: TextStyle(color: _purple, fontSize: 12)),
        if (actionable) ...[
          _RescheduleButton(
            label: 'Konfirmasi Hadir di Jadwal Lama',
            onPressed: () => _professionalAction(offer,
                () => showProfessionalRescheduleConfirmation(context, offer)),
          ),
          LayoutBuilder(builder: (context, constraints) {
            final canReoffer = canOfferProfessionalReschedule(_session);
            final width = constraints.maxWidth;
            final buttonWidth = width >= 264 &&
                    MediaQuery.textScalerOf(context).scale(12) <= 15 &&
                    canReoffer
                ? (width - 8) / 2
                : width;
            return Wrap(spacing: 8, runSpacing: 8, children: [
              if (canReoffer)
                _offerFollowUpButton(buttonWidth, 'Tawarkan Ulang',
                    Icons.event_available_outlined, _purple, _offerReplacement),
              _offerFollowUpButton(
                  buttonWidth,
                  'Berhalangan',
                  Icons.cancel_outlined,
                  MalvaColors.danger,
                  () => _professionalAction(offer, () async => 'cancel')),
            ]);
          }),
        ],
      ],
    );
  }

  Widget _offerFollowUpButton(double width, String label, IconData icon,
          Color ink, VoidCallback onPressed) =>
      SizedBox(
        width: width,
        child: OutlinedButton.icon(
          onPressed: onPressed,
          style: OutlinedButton.styleFrom(
            backgroundColor: Colors.white,
            foregroundColor: ink,
            side: BorderSide(color: ink.withValues(alpha: .18)),
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 8),
            minimumSize: const Size(0, 46),
            shape:
                RoundedRectangleBorder(borderRadius: BorderRadius.circular(15)),
          ),
          icon: CircleAvatar(
              radius: 13,
              backgroundColor: ink.withValues(alpha: .09),
              child: Icon(icon, size: 14, color: ink)),
          label: Text(label,
              textAlign: TextAlign.center,
              style: const TextStyle(fontWeight: FontWeight.w800)),
        ),
      );

  Widget _reschedulePackageInfo(BackendCarePackage package) {
    final expires = package.expiresDateTime;
    return _block(Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(children: [
          const Icon(Icons.auto_awesome_outlined, color: _purple),
          const SizedBox(width: 10),
          Expanded(
              child: Text('Paket Konsultasi (${package.totalSessions} Sesi)',
                  style: const TextStyle(fontWeight: FontWeight.w800))),
          _chip('Sisa ${package.remainingSessions} Sesi'),
        ]),
        if (expires != null)
          Padding(
            padding: const EdgeInsets.only(top: 6),
            child: Text('Masa aktif hingga ${wibWeekdayDate(expires)} WIB'),
          ),
        const Divider(height: 22),
        const Text(
            'Seluruh durasi sesi pengganti harus berada dalam masa aktif paket. Sisa kredit hangus saat paket berakhir.'),
      ],
    ));
  }

  Future<void> _refresh() async {
    if (!mounted || _refreshing || !_owns || _token.isEmpty || _api == null)
      return;
    _refreshing = true;
    final token = _token;
    final revision = _revision;
    final api = _api!;
    try {
      try {
        final sessions = await api.listCareSessions(accessToken: token);
        if (!mounted || !_owns || revision != _revision) return;
        setState(() {
          _feed = sessions;
          for (final s in sessions) {
            if (s.id == _session.id) {
              _session = s;
              if (s.status == 'completed') _canShowSummary = true;
              break;
            }
          }
        });
      } catch (_) {
        /* Keep the authorized snapshot readable if refresh fails. */
      }
      if (!mounted || !_owns) return;
      if (_session.isScheduled &&
          !_session.isVideo &&
          _session.packageId != null) {
        try {
          final access = await api.chatPermission(
              accessToken: _token,
              patientId: _professional ? _session.patientId : null,
              professionalId: _professional ? null : _session.professionalId);
          if (!mounted || !_owns || revision != _revision) return;
          setState(() => _chatAccess = access);
        } catch (_) {
          if (mounted && _owns) setState(() => _chatAccess = null);
        }
      }
      if (_session.packageId != null) {
        try {
          final packages = await api.listCarePackages(
              accessToken: _token,
              patientId: _professional ? _session.patientId : null);
          if (!mounted || !_owns || revision != _revision) return;
          setState(() {
            _package = null;
            for (final p in packages) {
              if (p.id == _session.packageId) {
                _package = p;
                break;
              }
            }
          });
        } catch (_) {
          /* Package numbering stays unavailable without saved data. */
        }
      }
    } finally {
      _refreshing = false;
    }
  }

  String get _packageLabel {
    if (_session.packageId == null) return 'Sekali Sesi';
    if (_session.hasPackageOrdinal)
      return 'Sesi ${_session.packageSessionNumber} dari ${_session.packageTotalSessions}';
    final total = _package?.totalSessions;
    final sessions = _feed
        .where((s) =>
            s.packageId == _session.packageId &&
            (s.isScheduled ||
                s.status == 'completed' ||
                (s.status == 'no_show' &&
                    !(s.patientAttendance == 'attended' &&
                        s.professionalAttendance == 'absent'))))
        .toList();
    if (total == null ||
        total <= 0 ||
        sessions.length != total ||
        sessions.any((s) => s.scheduledDateTime == null) ||
        sessions.map((s) => s.scheduledAt).toSet().length != total ||
        sessions.map((s) => s.id).toSet().length != total) return 'Paket';
    sessions
        .sort((a, b) => a.scheduledDateTime!.compareTo(b.scheduledDateTime!));
    final ordinal = sessions.indexWhere((s) => s.id == _session.id);
    return ordinal < 0 ? 'Paket' : 'Sesi ${ordinal + 1} dari $total';
  }

  void _openChat() {
    if (!_owns || !_canChat) return;
    Navigator.push<void>(
        context,
        MaterialPageRoute(
            builder: (_) => ChatScreen(
                otherUserId: _professional
                    ? _session.patientId
                    : _session.professionalId,
                otherUserName: _professional
                    ? _session.patientName
                    : _session.professionalName)));
  }

  Future<void> _notes([BackendCareSession? refreshedSession]) async {
    if (!_owns || !_professional || !_session.canManageNoteResources) return;
    if (widget.card.onNotes != null) {
      widget.card.onNotes!();
      return;
    }
    final session = refreshedSession ?? _session;
    if (session.id != _session.id) return;
    final updated = await Navigator.push<BackendCareSession>(
        context,
        MaterialPageRoute(
            builder: (_) => ProfessionalSessionNotesScreen(
                session: session,
                accessToken: _token,
                apiClient: _api,
                packageLabel: _packageLabel)));
    if (!mounted || !_owns) return;
    if (updated != null && updated.id == _session.id) {
      setState(() {
        _session = updated;
        _revision++;
      });
    }
    await widget.card.onChanged();
    await _refresh();
  }

  Future<void> _readPatientNotes() async {
    if (!_owns || _professional) return;
    await Navigator.push<void>(
        context,
        MaterialPageRoute(
          builder: (_) => CareSessionDetailScreen(
            patientNotesOnly: true,
            card: CareSessionCard(
              session: _session,
              role: UserRole.patient,
              accessToken: _token,
              apiClient: _api,
              onOpenChat: widget.card.onOpenChat,
              onChanged: widget.card.onChanged,
            ),
          ),
        ));
    if (mounted) await _refresh();
  }

  Widget _attendanceCard(String label, String attendance) {
    final attended = attendance == 'attended';
    final color = attended ? const Color(0xff0d765b) : const Color(0xffb32546);
    final tint = attended ? const Color(0xffe9fbf4) : const Color(0xfffdf0f2);
    return _block(Row(children: [
      Container(
        width: 40,
        height: 40,
        decoration: BoxDecoration(
          color: attended ? const Color(0xfff2e8f8) : tint,
          borderRadius: BorderRadius.circular(13),
        ),
        child: Icon(
            attended ? Icons.check_circle_outline : Icons.cancel_outlined,
            color: attended ? _purple : color),
      ),
      const SizedBox(width: 12),
      Expanded(
          child:
              Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        const Text('Status Kehadiran',
            style: TextStyle(color: Color(0xff6b7280))),
        _text(label, size: 15),
      ])),
      const SizedBox(width: 5),
      Container(
        padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 6),
        decoration: ShapeDecoration(
            color: tint,
            shape: StadiumBorder(
                side: BorderSide(color: color.withValues(alpha: .2)))),
        child: Row(mainAxisSize: MainAxisSize.min, children: [
          Icon(Icons.circle, color: color, size: 7),
          const SizedBox(width: 5),
          Text(attended ? 'Hadir' : 'Tidak Hadir',
              style: TextStyle(
                  color: color, fontWeight: FontWeight.w800, fontSize: 12)),
        ]),
      ),
    ]));
  }

  Future<void> _finish() async {
    if (!_owns || !_canFinish || _finishing || _token.isEmpty || _api == null)
      return;
    setState(() => _finishing = true);
    try {
      final updated = await _api!.updateCareSession(
          accessToken: _token, sessionId: _session.id, status: 'completed');
      if (!mounted || !_owns) return;
      if (updated.id != _session.id || updated.status != 'completed') {
        ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
            content: Text(
                'Status sesi belum berubah. Muat ulang dan coba kembali.')));
        return;
      }
      setState(() {
        _session = updated;
        _canShowSummary = true;
        _revision++;
      });
      await widget.card.onChanged();
      await _offerCompletion();
    } catch (error) {
      if (mounted && _owns)
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text(friendlyErrorMessage(error))));
    } finally {
      if (mounted) setState(() => _finishing = false);
    }
  }

  Future<void> _offerCompletion() async {
    if (!mounted ||
        !_owns ||
        !_professional ||
        _api == null ||
        ModalRoute.of(context)?.isCurrent != true) return;
    await showCompletedSessionPrompt(
      context: context,
      ref: ref,
      session: _session,
      token: _token,
      api: _api!,
      isCurrent: () =>
          mounted && _owns && ModalRoute.of(context)?.isCurrent == true,
      isOwner: () => mounted && _owns,
      onNotes: _notes,
    );
  }

  Widget _chip(String text, {bool light = false, Color? color}) => Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
      decoration: BoxDecoration(
          color: light ? const Color(0xfff5eafa) : const Color(0xfff4eafa),
          borderRadius: BorderRadius.circular(30),
          border: Border.all(color: const Color(0xffe5d3ee))),
      child: Text(text,
          textAlign: TextAlign.center,
          style: TextStyle(
              color: color ?? _purple,
              fontWeight: FontWeight.w800,
              fontSize: 12)));
  Widget _block(Widget child, {Color color = Colors.white}) => Container(
      width: double.infinity,
      padding: const EdgeInsets.all(18),
      margin: const EdgeInsets.only(bottom: 16),
      decoration:
          BoxDecoration(color: color, borderRadius: BorderRadius.circular(24)),
      child: child);
  Widget _icon(IconData icon) => Container(
      width: 42,
      height: 42,
      alignment: Alignment.center,
      decoration: BoxDecoration(
          color: const Color(0xfff7edfc),
          borderRadius: BorderRadius.circular(13)),
      child: Icon(icon, color: _purple, size: 22));
  Widget _row(IconData icon, Widget child) => Padding(
      padding: const EdgeInsets.symmetric(vertical: 12),
      child: Row(children: [
        _icon(icon),
        const SizedBox(width: 12),
        Expanded(child: child)
      ]));
  Widget _text(String value, {double size = 15}) => Text(value,
      style:
          TextStyle(color: _ink, fontSize: size, fontWeight: FontWeight.w700));

  Widget _identity(String name, String initials, {bool white = false}) =>
      Container(
          padding: white ? EdgeInsets.zero : const EdgeInsets.all(18),
          margin: EdgeInsets.only(bottom: white ? 6 : 16),
          decoration: BoxDecoration(
              color: white ? Colors.white : null,
              gradient: white ? null : _gradient,
              borderRadius: BorderRadius.circular(24)),
          child: Row(children: [
            if (_professional)
              LinkedPatientAvatar(
                  patientId: _session.patientId,
                  displayName: name,
                  radius: 24,
                  borderRadius: 15)
            else
              ProfessionalAvatar(
                  displayName: name,
                  photoUrl: _session.photoIntroUrl,
                  profileId: _session.professionalId,
                  borderRadius: BorderRadius.circular(15),
                  radius: 24),
            const SizedBox(width: 12),
            Expanded(
                child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                  Text(name,
                      style: TextStyle(
                          color: white ? _ink : Colors.white,
                          fontSize: 17,
                          fontWeight: FontWeight.w800)),
                  const SizedBox(height: 4),
                  Text(
                      _completed
                          ? _method
                          : widget.card.subtitle ??
                              (_professional
                                  ? 'Konsultasi • Kesehatan Mental'
                                  : 'Profesional'),
                      style: TextStyle(
                          color: white ? const Color(0xff626a77) : Colors.white,
                          fontSize: 13)),
                  if (_completed && !_professional) ...[
                    const SizedBox(height: 6),
                    Text('$_scheduledDate\n$_scheduledRange',
                        style: const TextStyle(
                            color: Colors.white, fontSize: 12, height: 1.4)),
                  ]
                ])),
            const SizedBox(width: 8),
            ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 108),
                child: _chip(_packageLabel, light: true)),
          ]));

  String get _method => _session.isVideo ? 'Video Call' : 'Chat Konsultasi';
  IconData get _methodIcon =>
      _session.isVideo ? Icons.videocam_outlined : Icons.chat_bubble_outline;
  String get _scheduledDate {
    final at = _session.scheduledDateTime;
    return at == null ? 'Tanggal belum tersedia' : wibWeekdayDate(at);
  }

  String get _scheduledRange {
    final at = _session.scheduledDateTime;
    return at == null
        ? 'Jadwal belum tersedia'
        : '${formatWibBubbleTime(at)}–${formatWibBubbleTime(at.add(Duration(minutes: _session.durationMinutes)))} WIB';
  }

  Widget _information(String status, {Widget? completedIdentity}) {
    if (_completed && !_professional) return _block(_sessionIdRow());
    return _block(Column(children: [
      if (completedIdentity != null) completedIdentity,
      if (completedIdentity == null) ...[
        _row(
            _methodIcon,
            Wrap(
                spacing: 10,
                runSpacing: 8,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  _text(_method),
                  _chip(status,
                      color: _live
                          ? _purple
                          : _session.isScheduled
                              ? const Color(0xff8b5800)
                              : _purple)
                ])),
        const Divider(height: 1, color: Color(0xfff0eef3)),
      ],
      _row(Icons.calendar_today_outlined, _text(_scheduledDate)),
      const Divider(height: 1, color: Color(0xfff0eef3)),
      _row(Icons.schedule, _text(_scheduledRange)),
      const Divider(height: 1, color: Color(0xfff0eef3)),
      _sessionIdRow(),
    ]));
  }

  Widget _sessionIdRow() => _row(
      Icons.tag,
      Row(children: [
        Expanded(
            child:
                Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          const Text('ID Sesi Konsultasi',
              style: TextStyle(color: Color(0xff626a77), fontSize: 12)),
          const SizedBox(height: 5),
          _text(_session.id, size: 13)
        ])),
        TextButton.icon(
            onPressed: () async {
              await Clipboard.setData(ClipboardData(text: _session.id));
              if (mounted)
                ScaffoldMessenger.of(context).showSnackBar(
                    const SnackBar(content: Text('ID sesi disalin.')));
            },
            icon: const Icon(Icons.copy_outlined, size: 17),
            label: const Text('Salin'))
      ]));

  Widget _timer() {
    final at = _session.scheduledDateTime;
    final end = at?.add(Duration(minutes: _session.durationMinutes));
    final now = ServerClock.now();
    final started = at != null && !now.isBefore(at);
    final difference =
        at == null ? Duration.zero : (started ? end! : at).difference(now);
    final seconds =
        ((difference.inMilliseconds + 999) ~/ 1000).clamp(0, 99999999);
    final remainingMinutes = (seconds + 59) ~/ 60;
    final time = started
        ? '${(seconds ~/ 60).toString().padLeft(2, '0')}:${(seconds % 60).toString().padLeft(2, '0')}'
        : '${remainingMinutes ~/ 60} jam ${remainingMinutes % 60} mnt';
    return _block(
        Column(children: [
          Text(started ? 'Sisa Waktu Sesi' : 'Sesi Dimulai Dalam',
              style: const TextStyle(
                  color: _ink, fontWeight: FontWeight.w700, fontSize: 16)),
          const SizedBox(height: 10),
          Text(time,
              textAlign: TextAlign.center,
              style: const TextStyle(
                  color: _purple, fontSize: 34, fontWeight: FontWeight.w800)),
          const SizedBox(height: 10),
          Text(
              started
                  ? (_professional
                      ? 'Waktu berjalan otomatis'
                      : 'Waktu berjalan otomatis • Status selesai dikendalikan oleh profesional')
                  : 'Check-in dibuka 10 menit sebelum sesi',
              textAlign: TextAlign.center,
              style: const TextStyle(color: _purple, fontSize: 13))
        ]),
        color: const Color(0xfff2e5fa));
  }

  Widget _notesCountdown(DateTime deadline) {
    final seconds =
        deadline.difference(ServerClock.now()).inSeconds.clamp(0, 86400);
    final time = [seconds ~/ 3600, seconds ~/ 60 % 60, seconds % 60]
        .map((part) => part.toString().padLeft(2, '0'))
        .join(':');
    return _block(
      Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          _icon(Icons.schedule_rounded),
          const SizedBox(width: 12),
          Expanded(
              child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                _text('Batas Waktu Pengisian Catatan', size: 15),
                const SizedBox(height: 5),
                const Text(
                    'Catatan Sesi dapat diisi selama 24 jam setelah sesi berakhir. Catatan dikunci otomatis setelah batas waktu.'),
              ])),
        ]),
        const Divider(height: 24),
        Row(children: [
          const Expanded(child: Text('Sisa waktu')),
          _chip(time, light: true),
        ]),
      ]),
      color: const Color(0xfff8f1fb),
    );
  }

  List<Widget> _publishedSummary() {
    final text = _session.summaryForPatient.trim();
    if (text.isEmpty)
      return [
        _block(Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          _text('Ringkasan Sesi', size: 17),
          const SizedBox(height: 10),
          const Text('Ringkasan sesi belum tersedia.')
        ]))
      ];
    final structured = sessionNoteSections.any((heading) =>
        text.startsWith('$heading\n') || text.contains('\n\n$heading\n'));
    if (!structured)
      return [
        _block(Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          _text('Ringkasan Sesi', size: 17),
          const SizedBox(height: 12),
          Text(text)
        ]))
      ];
    return sessionPublishedNoteCards(parseSessionNotes(text));
  }

  Widget _cta(String label, IconData icon, VoidCallback? action,
          {bool outline = false}) =>
      SizedBox(
          width: double.infinity,
          child: outline
              ? OutlinedButton.icon(
                  onPressed: action,
                  icon: Icon(icon, size: 19),
                  label: Text(label, textAlign: TextAlign.center),
                  style: OutlinedButton.styleFrom(
                      minimumSize: const Size(0, 48),
                      foregroundColor: _purple,
                      side: const BorderSide(color: _purple),
                      shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(15))))
              : FilledButton.icon(
                  onPressed: action,
                  icon: Icon(icon, size: 19),
                  label: Text(label, textAlign: TextAlign.center),
                  style: _primaryStyle));

  @override
  Widget build(BuildContext context) {
    ref.watch(currentSessionProvider);
    if (!_owns)
      return Scaffold(
          appBar: AppBar(title: const Text('Detail Sesi')),
          body: const Center(
              child: Text('Buka kembali detail sesi dari akun aktif.')));
    final professional = _professional;
    final name = professional
        ? (_session.patientName.isEmpty ? 'Pasien' : _session.patientName)
        : (_session.professionalName.isEmpty
            ? 'Profesional'
            : _session.professionalName);
    final initials = name
        .replaceFirst(
            RegExp(r'^(dr\.?|prof\.?|ns\.?)\s+', caseSensitive: false), '')
        .split(RegExp(r'\s+'))
        .where((part) => part.isNotEmpty)
        .take(2)
        .map((part) => part.characters.first)
        .join()
        .toUpperCase();
    final status = _completed
        ? 'Selesai'
        : _live
            ? 'Live'
            : _session.isScheduled
                ? 'Terjadwal'
                : switch (_session.status) {
                    'completed' => 'Selesai',
                    'no_show' => careSessionNoShowLabel(_session),
                    'pending_payment' => 'Menunggu pembayaran',
                    'expired_unpaid' => 'Pembayaran kedaluwarsa',
                    _ => 'Dibatalkan'
                  };
    final showPatientNotes =
        !professional && (_completed || widget.patientNotesOnly);
    final title = showPatientNotes ? 'Catatan Sesi Konsultasi' : 'Detail Sesi';
    final rescheduleNotice =
        showPatientNotes ? null : _rescheduleNotice(professional);
    final failedOffer =
        _failedOfferLabel(_session.rescheduleOffer?.status ?? '');
    final subtitle = showPatientNotes
        ? 'Dokumentasi Sesi & Rencana Tindak Lanjut'
        : _completed
            ? professional
                ? 'Ringkasan Sesi Selesai'
                : 'Dokumentasi Sesi & Rencana Tindak Lanjut'
            : _live
                ? 'Sesi Konsultasi Aktif'
                : _session.isScheduled
                    ? failedOffer == null
                        ? 'Sesi Terjadwal'
                        : 'Tawaran $failedOffer • ${professional && _session.rescheduleOffer?.followUpRequired == true ? 'Perlu Konfirmasi Kehadiran' : 'Kembali ke Jadwal Semula'}'
                    : 'Riwayat Konsultasi';
    final notesSaved = _session.summaryForPatient.trim().isNotEmpty;
    final notesDeadline = _session.notesDeadline;
    final notesExpired = _completed &&
        notesDeadline != null &&
        !ServerClock.now().isBefore(notesDeadline);
    final content = <Widget>[
      if (_completed && professional) ...[
        const SizedBox(height: 12),
        Center(
            child: Container(
                width: 95,
                height: 95,
                decoration: BoxDecoration(
                    color: const Color(0xffddf5e9),
                    shape: BoxShape.circle,
                    border:
                        Border.all(color: const Color(0xffeef9f3), width: 9)),
                child: const Icon(Icons.check_circle,
                    color: Color(0xff168147), size: 64))),
        const SizedBox(height: 12),
        Center(child: _text('Sesi Selesai', size: 25)),
        const SizedBox(height: 20),
      ],
      if (showPatientNotes) ...[
        sessionNoteIdentity(_session, name, packageLabel: _packageLabel),
        sessionNoteId(context, _session.id),
      ] else if (!_completed)
        _identity(name, initials),
      if (rescheduleNotice != null) rescheduleNotice,
      if (!professional &&
          rescheduleNotice != null &&
          _package != null &&
          const {'rejected', 'expired', 'slot_taken'}
              .contains(_session.rescheduleOffer?.status))
        _reschedulePackageInfo(_package!),
      if (!showPatientNotes && (!_completed || professional))
        _information(
            _completed
                ? 'Selesai'
                : _live
                    ? 'Sedang Berlangsung'
                    : _session.isScheduled
                        ? 'Menunggu Jadwal'
                        : status,
            completedIdentity: _completed && professional
                ? _identity(name, initials, white: true)
                : null),
      if (!showPatientNotes &&
          _session.isScheduled &&
          !_session.isAfterJoinWindow)
        _timer(),
      if (showPatientNotes) ...[
        ..._publishedSummary(),
        const Center(
            child: Chip(
          avatar: Icon(Icons.lock_outline, size: 16),
          label: Text('Catatan medis ini bersifat hanya baca'),
        )),
      ],
      if (_session.status == 'completed' && !_canShowSummary)
        _block(const Text(
            'Sesi telah selesai. Buka Riwayat untuk melihat ringkasannya.')),
      if (professional &&
          _completed &&
          _session.canWriteNotes &&
          notesDeadline != null)
        _notesCountdown(notesDeadline),
      if (professional && notesExpired && !notesSaved)
        _block(
          Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
            const Icon(Icons.warning_amber_rounded, color: Color(0xff99500a)),
            const SizedBox(width: 12),
            Expanded(
                child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text('Batas Waktu Pengisian Berakhir',
                    style: TextStyle(
                        fontWeight: FontWeight.w800, color: Color(0xff714109))),
                const SizedBox(height: 6),
                Text(
                    'Batas waktu 24 jam untuk menambah atau mengubah Isi Catatan Sesi telah berakhir pada ${wibWeekdayDate(notesDeadline)} pukul ${formatWibBubbleTime(notesDeadline)} WIB.',
                    style:
                        const TextStyle(color: Color(0xff714109), height: 1.5)),
              ],
            )),
          ]),
          color: const Color(0xfffcf7e4),
        ),
      if (_completed && professional && notesExpired && notesSaved)
        ..._publishedSummary(),
      if (_completed &&
          professional &&
          (notesSaved || _session.privateNote.trim().isNotEmpty))
        _block(
            Row(children: [
              Icon(notesSaved ? Icons.task_alt : Icons.edit_note,
                  color: notesSaved ? const Color(0xff08765a) : _purple),
              const SizedBox(width: 12),
              Expanded(
                  child: Text(
                      notesSaved
                          ? 'Catatan sesi sudah tersimpan'
                          : _session.privateNote.trim().isNotEmpty
                              ? 'Draf/catatan pribadi tersimpan'
                              : 'Catatan sesi belum tersedia',
                      style: const TextStyle(
                          fontWeight: FontWeight.w700, color: _ink)))
            ]),
            color: notesSaved ? const Color(0xffeafaf2) : Colors.white),
      if (_session.isScheduled && !_live) ...[
        if (!professional && !_session.isVideo)
          _block(
              Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Row(children: [
              _icon(Icons.assignment_outlined),
              const SizedBox(width: 10),
              Expanded(child: _text('Instruksi Persiapan Sesi Chat', size: 16))
            ]),
            const SizedBox(height: 14),
            const Text(
                '• Pastikan koneksi internet stabil dan notifikasi aplikasi aktif agar pesan terkirim secara real-time.',
                style: TextStyle(height: 1.5)),
            const SizedBox(height: 10),
            Text(
                '• Catat poin keluhan utama atau pertanyaan penting agar sesi chat ${_session.durationMinutes} menit lebih efektif.',
                style: const TextStyle(height: 1.5))
          ]))
        else
          _block(Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
            _icon(Icons.info_outline),
            const SizedBox(width: 12),
            Expanded(
                child: Text(
                    _session.isVideo
                        ? 'Siapkan koneksi internet yang stabil dan tempat yang nyaman.'
                        : _packageChat
                            ? 'Ruang chat sudah tersedia. Check-in sesi dibuka 10 menit sebelum jadwal.'
                            : 'Ruang konsultasi dibuka 10 menit sebelum jadwal dimulai.',
                    style: const TextStyle(height: 1.5)))
          ])),
        if (_packageChat)
          _block(
              const Text(
                  'Paket aktif • Ruang chat tersedia selama masa layanan paket.',
                  style: TextStyle(
                      color: Color(0xff08765a), fontWeight: FontWeight.w700)),
              color: const Color(0xffeafaf2)),
      ],
      if (!showPatientNotes &&
          !professional &&
          _inProgress &&
          _session.patientAttendance.isNotEmpty)
        _attendanceCard('Kehadiran Saya', _session.patientAttendance),
      if (!showPatientNotes &&
          !professional &&
          _inProgress &&
          _session.professionalAttendance == 'absent')
        _attendanceCard('Kehadiran Profesional', 'absent'),
      if (!showPatientNotes &&
          _session.isScheduled &&
          !_session.isBeforeJoinWindow &&
          (professional ||
              !_inProgress ||
              _session.patientAttendance.isEmpty) &&
          (!professional || !_session.isAfterJoinWindow))
        _block(SessionAttendanceActions(
            session: _session,
            role: widget.card.role,
            accessToken: _token,
            apiClient: _api,
            onChanged: () async {
              await widget.card.onChanged();
              await _refresh();
            })),
      if (_session.cancelReason.isNotEmpty)
        _block(Text('Alasan: ${_session.cancelReason}')),
    ];
    final actions = <Widget>[];
    if (widget.patientNotesOnly) {
      actions.add(_cta('Kembali ke Detail Sesi', Icons.arrow_back,
          () => Navigator.maybePop(context)));
    } else if (_completed) {
      if (professional) {
        if (!notesExpired || !notesSaved)
          actions.add(_cta(
              'Isi Catatan Sesi',
              notesExpired ? Icons.lock_outline : Icons.edit_note,
              _session.canWriteNotes ? _notes : null));
        actions.add(const SizedBox(height: 8));
        actions.add(_cta(notesExpired ? 'Kembali' : 'Nanti', Icons.arrow_back,
            () => Navigator.pop(context),
            outline: true));
      } else
        actions.add(_cta('Kembali ke Riwayat', Icons.arrow_back,
            () => Navigator.pop(context)));
    } else if (_session.isScheduled) {
      if (_session.isVideo && _live) {
        actions.add(MeetJoinButton(
            session: _session,
            accessToken: _token,
            expanded: true,
            canCreateLink: professional,
            joinLabel: 'Masuk Video Call',
            joinStyle: _primaryStyle,
            onConfirmAttendance: widget.card.onConfirmAttendance,
            onSessionChanged: (s) async {
              if (mounted && _owns) setState(() => _session = s);
              await widget.card.onChanged();
            }));
      } else
        actions.add(_cta(
            _session.isVideo
                ? 'Masuk Video Call (Belum Dibuka)'
                : _canChat
                    ? 'Masuk Ruang Chat'
                    : 'Masuk Ruang Chat (Belum Dibuka)',
            _session.isVideo
                ? Icons.videocam_outlined
                : Icons.chat_bubble_outline,
            !_session.isVideo && _canChat ? _openChat : null));
      if (!professional && _inProgress) {
        actions.add(const SizedBox(height: 8));
        actions.add(_cta(
            'Lihat Catatan Sesi', Icons.description_outlined, _readPatientNotes,
            outline: true));
      }
      if (professional) {
        actions.add(const SizedBox(height: 8));
        if (_session.canManageNoteResources) {
          actions.add(
              _cta('Isi Catatan Sesi', Icons.edit_note, _notes, outline: true));
          actions.add(const SizedBox(height: 8));
        }
        actions.add(_cta(_finishing ? 'Menyelesaikan…' : 'Tandai Sesi Selesai',
            Icons.task_alt, _canFinish && !_finishing ? _finish : null,
            outline: true));
      }
      if (_session.scheduledDateTime?.isAfter(ServerClock.now()) == true) {
        if (professional &&
            canOfferProfessionalReschedule(_session) &&
            _session.rescheduleOffer?.followUpRequired != true) {
          actions.add(const SizedBox(height: 8));
          actions.add(_cta('Reschedule', Icons.event_repeat, _offerReplacement,
              outline: true));
        }
        if (!professional &&
            widget.card.liveActionsOnly &&
            widget.card.onReschedule != null &&
            !_pendingReschedule(_session)) {
          actions.add(const SizedBox(height: 8));
          actions.add(_cta(
              'Reschedule', Icons.event_repeat, widget.card.onReschedule,
              outline: true));
        }
        if ((professional &&
                !_pendingReschedule(_session) &&
                _session.rescheduleOffer?.followUpRequired != true) ||
            (!professional && widget.card.onCancel != null)) {
          actions.add(const SizedBox(height: 8));
          actions.add(_cta('Batalkan Sesi', Icons.cancel_outlined,
              professional ? _cancelProfessionalSession : widget.card.onCancel,
              outline: true));
        }
      }
    } else
      actions.add(_cta('Kembali ke Riwayat', Icons.arrow_back,
          () => Navigator.pop(context)));
    return Scaffold(
        backgroundColor: const Color(0xfff8f5fb),
        appBar: AppBar(
            centerTitle: false,
            toolbarHeight: 83,
            foregroundColor: Colors.white,
            backgroundColor: Colors.transparent,
            surfaceTintColor: Colors.transparent,
            leading: Navigator.canPop(context)
                ? Padding(
                    padding: const EdgeInsets.only(left: 10),
                    child: Center(
                        child: IconButton(
                            tooltip: MaterialLocalizations.of(context)
                                .backButtonTooltip,
                            style: IconButton.styleFrom(
                                backgroundColor: Colors.white24,
                                foregroundColor: Colors.white),
                            onPressed: () => Navigator.maybePop(context),
                            icon: const Icon(Icons.arrow_back))))
                : null,
            shape: const RoundedRectangleBorder(
                borderRadius:
                    BorderRadius.vertical(bottom: Radius.circular(27))),
            flexibleSpace: const DecoratedBox(
                decoration: BoxDecoration(
                    gradient: LinearGradient(
                        begin: Alignment.topCenter,
                        end: Alignment.bottomCenter,
                        colors: [Color(0xff75248e), Color(0xffb572cb)]),
                    borderRadius:
                        BorderRadius.vertical(bottom: Radius.circular(27))),
                child: SizedBox.expand()),
            title:
                Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(title,
                  maxLines: 2,
                  style: const TextStyle(
                      fontSize: 18,
                      fontWeight: FontWeight.w800,
                      color: Colors.white)),
              const SizedBox(height: 3),
              Text(subtitle,
                  maxLines: 2,
                  style: const TextStyle(fontSize: 11, color: Colors.white))
            ]),
            actions: [
              Padding(
                  padding: const EdgeInsets.only(right: 12),
                  child: Center(child: _chip(status, light: true)))
            ]),
        body: RefreshIndicator(
            onRefresh: _refresh,
            child: ListView(
                physics: const AlwaysScrollableScrollPhysics(),
                padding: const EdgeInsets.all(16),
                children: content)),
        bottomNavigationBar: SafeArea(
            top: false,
            child: Container(
                padding: const EdgeInsets.all(14),
                decoration: const BoxDecoration(
                    color: Colors.white,
                    border: Border(top: BorderSide(color: Color(0xfff0eaf4)))),
                child: Column(mainAxisSize: MainAxisSize.min, children: actions))));
  }
}

final _claimingCompletionPrompts = <String>{};

Future<bool> showCompletedSessionPrompt({
  required BuildContext context,
  required WidgetRef ref,
  required BackendCareSession session,
  required String token,
  required MalvaApiClient api,
  required bool Function() isCurrent,
  required bool Function() isOwner,
  required Future<void> Function(BackendCareSession) onNotes,
}) async {
  if (session.status != 'completed' ||
      !session.canWriteNotes ||
      session.id.isEmpty ||
      token.isEmpty ||
      !isCurrent()) return false;
  final key =
      'session_completion_shown_${session.professionalId}_${session.id}';
  if (!_claimingCompletionPrompts.add(session.professionalId)) return false;
  try {
    final store = ref.read(secureStoreProvider);
    try {
      if (await store.read(key) == '1' || !isCurrent()) return false;
      await store.write(key, '1');
    } on Object {
      return false;
    }
    if (!context.mounted || !isCurrent()) {
      try {
        await store.delete(key);
      } on Object {
        // The persisted marker still prevents duplicate notifications.
      }
      return false;
    }
    await showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (_) => Consumer(builder: (dialogContext, dialogRef, _) {
        dialogRef.watch(currentSessionProvider);
        if (!isOwner()) {
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (dialogContext.mounted) Navigator.pop(dialogContext);
          });
          return const SizedBox.shrink();
        }
        return _CompletedSessionPrompt(
            session: session,
            token: token,
            api: api,
            isOwner: isOwner,
            onNotes: () async {
              final accessToken =
                  ref.read(currentSessionProvider)?.accessToken ?? token;
              var latest = session;
              try {
                final sessions = await api.listCareSessions(
                    accessToken: accessToken, sessionId: session.id);
                latest = sessions
                        .where((item) =>
                            item.id == session.id &&
                            item.professionalId == session.professionalId)
                        .firstOrNull ??
                    session;
              } on MalvaApiException {
                // The existing editor can still open its authorized snapshot.
              }
              if (!context.mounted ||
                  !dialogContext.mounted ||
                  !isOwner() ||
                  ModalRoute.isCurrentOf(dialogContext) != true) return;
              await onNotes(latest);
            });
      }),
    );
    return true;
  } finally {
    _claimingCompletionPrompts.remove(session.professionalId);
  }
}

class _CompletedSessionPrompt extends StatefulWidget {
  const _CompletedSessionPrompt(
      {required this.session,
      required this.token,
      required this.api,
      required this.isOwner,
      required this.onNotes});
  final BackendCareSession session;
  final String token;
  final MalvaApiClient api;
  final bool Function() isOwner;
  final Future<void> Function() onNotes;

  @override
  State<_CompletedSessionPrompt> createState() =>
      _CompletedSessionPromptState();
}

class _CompletedSessionPromptState extends State<_CompletedSessionPrompt> {
  final _focus = TextEditingController();
  final _focusNode = FocusNode();
  final _focusFieldKey = GlobalKey();
  double _keyboardInset = 0;
  Timer? _focusScroll;
  int _days = 7;
  bool _recommend = false,
      _sending = false,
      _openingNotes = false,
      _sent = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _focusNode.addListener(_ensureFocusVisible);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final inset = MediaQuery.viewInsetsOf(context).bottom;
    if (inset > _keyboardInset) _ensureFocusVisible();
    _keyboardInset = inset;
  }

  void _ensureFocusVisible() {
    _focusScroll?.cancel();
    if (!_focusNode.hasFocus) return;
    // Wait for the dialog's inset animation before locating the field.
    _focusScroll = Timer(const Duration(milliseconds: 120), () {
      final target = _focusFieldKey.currentContext;
      if (!mounted || target == null || !_focusNode.hasFocus) return;
      Scrollable.ensureVisible(
        target,
        alignment: .25,
        duration: const Duration(milliseconds: 180),
        curve: Curves.easeOut,
      );
    });
  }

  @override
  void dispose() {
    _focusScroll?.cancel();
    _focus.dispose();
    _focusNode
      ..removeListener(_ensureFocusVisible)
      ..dispose();
    super.dispose();
  }

  Future<void> _openNotes() async {
    if (_sending ||
        _openingNotes ||
        !widget.isOwner() ||
        !widget.session.canWriteNotes) return;
    if (ProfessionalSessionNotesScreen.isOpenFor(widget.session)) {
      Navigator.pop(context);
      return;
    }
    setState(() => _openingNotes = true);
    try {
      await widget.onNotes();
    } finally {
      if (mounted) setState(() => _openingNotes = false);
    }
  }

  Future<void> _sendRecommendation() async {
    if (_sending ||
        _sent ||
        !_recommend ||
        !widget.isOwner() ||
        widget.session.packageId != null ||
        !widget.session.canWriteNotes) return;
    setState(() {
      _sending = true;
      _error = null;
    });
    try {
      await widget.api.sendChatMessage(
        accessToken: widget.token,
        recipientId: widget.session.patientId,
        text: 'Rekomendasi Sesi Lanjutan',
        kind: 'session_follow_up',
        metadata: {
          'session_id': widget.session.id,
          'interval_days': _days,
          'insight': _focus.text.trim()
        },
      );
    } on Object catch (error) {
      if (mounted)
        setState(() {
          _error = friendlyErrorMessage(error);
        });
      return;
    } finally {
      if (mounted) setState(() => _sending = false);
    }
    if (mounted && widget.isOwner()) setState(() => _sent = true);
  }

  @override
  Widget build(BuildContext context) {
    final session = widget.session;
    final end = session.notesDeadline?.subtract(const Duration(hours: 24));
    final view = MediaQuery.sizeOf(context);
    final available = view.height - MediaQuery.viewInsetsOf(context).bottom;
    final contentMaxHeight = (available - 174).clamp(0.0, 620.0);
    return PopScope(
      canPop: !_sending,
      child: AlertDialog(
        backgroundColor: Colors.white,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(26)),
        insetPadding: const EdgeInsets.symmetric(horizontal: 22, vertical: 12),
        titlePadding: const EdgeInsets.fromLTRB(20, 15, 15, 7),
        contentPadding: const EdgeInsets.fromLTRB(20, 0, 20, 10),
        actionsPadding: const EdgeInsets.fromLTRB(20, 7, 20, 19),
        title: Row(children: [
          const Expanded(
              child: Text('Sesi Selesai',
                  style: TextStyle(fontWeight: FontWeight.w900))),
          IconButton(
              tooltip: 'Tutup',
              style: IconButton.styleFrom(
                  backgroundColor: const Color(0xfff3edf7)),
              onPressed: _sending ? null : () => Navigator.pop(context),
              icon: const Icon(Icons.close_rounded)),
        ]),
        content: ConstrainedBox(
            constraints: BoxConstraints(maxHeight: contentMaxHeight),
            child: SingleChildScrollView(
                child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                  Align(
                    alignment: Alignment.centerLeft,
                    child: DecoratedBox(
                      decoration: BoxDecoration(
                        color: const Color(0xfff5eafa),
                        borderRadius: BorderRadius.circular(20),
                      ),
                      child: const Padding(
                        padding:
                            EdgeInsets.symmetric(horizontal: 9, vertical: 5),
                        child: Row(mainAxisSize: MainAxisSize.min, children: [
                          Icon(Icons.assignment_outlined,
                              size: 13, color: MalvaColors.seed),
                          SizedBox(width: 5),
                          Flexible(
                              child: Text('LAPORAN & CATATAN MEDIS',
                                  softWrap: true,
                                  style: TextStyle(
                                      color: MalvaColors.seed,
                                      fontSize: 10,
                                      fontWeight: FontWeight.w800))),
                        ]),
                      ),
                    ),
                  ),
                  const SizedBox(height: 10),
                  const Text('Lengkapi ringkasan klinis untuk pasien Anda',
                      style: TextStyle(color: Color(0xff6b7280))),
                  const SizedBox(height: 12),
                  ListTile(
                    shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(14)),
                    tileColor: const Color(0xfff7f0fa),
                    leading: CircleAvatar(
                      backgroundColor: const Color(0xff722592),
                      foregroundColor: Colors.white,
                      child: Text(session.patientName
                          .trim()
                          .split(RegExp(r'\s+'))
                          .where((part) => part.isNotEmpty)
                          .take(2)
                          .map((part) => part.characters.first.toUpperCase())
                          .join()),
                    ),
                    title: Wrap(
                        spacing: 6,
                        runSpacing: 3,
                        crossAxisAlignment: WrapCrossAlignment.center,
                        children: [
                          Text(
                              session.patientName.isEmpty
                                  ? 'Pasien'
                                  : session.patientName,
                              style:
                                  const TextStyle(fontWeight: FontWeight.w800)),
                          DecoratedBox(
                              decoration: BoxDecoration(
                                  color: Colors.white,
                                  borderRadius: BorderRadius.circular(7)),
                              child: Padding(
                                  padding: const EdgeInsets.symmetric(
                                      horizontal: 6, vertical: 3),
                                  child: Text(
                                      session.packageId == null
                                          ? 'Sesi Sekali'
                                          : 'Paket',
                                      style: const TextStyle(
                                          color: MalvaColors.seed,
                                          fontSize: 11,
                                          fontWeight: FontWeight.w700)))),
                        ]),
                    subtitle: Text(end == null
                        ? ''
                        : 'Selesai ${formatWibDateTime(end)} WIB'),
                  ),
                  if (session.packageId == null) ...[
                    const SizedBox(height: 12),
                    Container(
                      decoration: BoxDecoration(
                          color: Colors.white,
                          border: Border.all(color: const Color(0xffe7e5eb)),
                          borderRadius: BorderRadius.circular(16)),
                      child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            Material(
                              type: MaterialType.transparency,
                              child: SwitchListTile(
                                contentPadding:
                                    const EdgeInsets.symmetric(horizontal: 10),
                                secondary: const Icon(
                                    Icons.event_available_outlined,
                                    color: MalvaColors.seed),
                                title: const Text(
                                    'Rekomendasikan sesi lanjutan',
                                    style:
                                        TextStyle(fontWeight: FontWeight.w700)),
                                subtitle: const Text(
                                    'Kirim pengingat jadwal ke pasien'),
                                value: _recommend,
                                onChanged: _sending || _sent
                                    ? null
                                    : (value) =>
                                        setState(() => _recommend = value),
                              ),
                            ),
                            if (_recommend)
                              Container(
                                padding: const EdgeInsets.all(12),
                                decoration: const BoxDecoration(
                                    color: Color(0xfff9f5fa),
                                    borderRadius: BorderRadius.vertical(
                                        bottom: Radius.circular(16))),
                                child: Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.stretch,
                                    children: [
                                      const Text('Pilih jadwal yang tersedia',
                                          style: TextStyle(
                                              fontWeight: FontWeight.w700)),
                                      const SizedBox(height: 4),
                                      IntrinsicHeight(
                                        child: Row(
                                          spacing: 6,
                                          crossAxisAlignment:
                                              CrossAxisAlignment.stretch,
                                          children: [
                                            for (final entry
                                                in sessionFollowUpIntervals
                                                    .entries)
                                              Expanded(
                                                child: Semantics(
                                                  selected: _days == entry.key,
                                                  child: OutlinedButton(
                                                    onPressed: _sending || _sent
                                                        ? null
                                                        : () => setState(() =>
                                                            _days = entry.key),
                                                    style: OutlinedButton
                                                        .styleFrom(
                                                      padding: const EdgeInsets
                                                          .symmetric(
                                                          horizontal: 4,
                                                          vertical: 8),
                                                      minimumSize:
                                                          const Size(0, 44),
                                                      backgroundColor:
                                                          _days == entry.key
                                                              ? const Color(
                                                                  0xff722592)
                                                              : Colors.white,
                                                      foregroundColor:
                                                          _days == entry.key
                                                              ? Colors.white
                                                              : const Color(
                                                                  0xff374151),
                                                      side: const BorderSide(
                                                          color: Color(
                                                              0xffe1d2ea)),
                                                      shape:
                                                          RoundedRectangleBorder(
                                                              borderRadius:
                                                                  BorderRadius
                                                                      .circular(
                                                                          12)),
                                                      textStyle:
                                                          const TextStyle(
                                                              fontSize: 12,
                                                              fontWeight:
                                                                  FontWeight
                                                                      .w700),
                                                    ),
                                                    child: Text(entry.value,
                                                        textAlign:
                                                            TextAlign.center),
                                                  ),
                                                ),
                                              ),
                                          ],
                                        ),
                                      ),
                                      const SizedBox(height: 8),
                                      TextField(
                                          key: _focusFieldKey,
                                          controller: _focus,
                                          focusNode: _focusNode,
                                          enabled: !_sending && !_sent,
                                          maxLines: 3,
                                          maxLength: 2000,
                                          decoration: const InputDecoration(
                                              labelText:
                                                  'Fokus & Tujuan Pendampingan')),
                                    ]),
                              ),
                          ]),
                    ),
                  ],
                  if (_error != null)
                    Text(_error!,
                        style: const TextStyle(color: MalvaColors.danger)),
                ]))),
        actions: [
          if (_recommend) ...[
            SizedBox(
                width: double.infinity,
                child: FilledButton.icon(
                  onPressed: _sending || _sent ? null : _sendRecommendation,
                  icon: Icon(_sent ? Icons.check : Icons.send_outlined),
                  label: Text(_sent
                      ? 'Terkirim'
                      : _sending
                          ? 'Mengirim…'
                          : 'Kirim'),
                  style: FilledButton.styleFrom(
                      backgroundColor: const Color(0xff722592),
                      minimumSize: const Size(0, 48)),
                )),
            const SizedBox(height: 12),
          ],
          SizedBox(
              width: double.infinity,
              child: FilledButton.icon(
                  onPressed: _sending || _openingNotes ? null : _openNotes,
                  icon: const Icon(Icons.edit_note),
                  style: FilledButton.styleFrom(
                      minimumSize: const Size(0, 48),
                      backgroundColor: _recommend
                          ? const Color(0xfff3ebf8)
                          : const Color(0xff722592),
                      foregroundColor:
                          _recommend ? MalvaColors.seed : Colors.white),
                  label: const Text('Isi Catatan Sesi'))),
        ],
      ),
    );
  }
}
