import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../models.dart';
import '../providers/providers.dart';
import '../services/malva_api_client.dart';
import '../services/realtime_service.dart';
import '../theme.dart';
import '../time/wib.dart';
import '../widgets/friendly_error.dart';
import '../widgets/malva_components.dart';
import '../widgets/care_reference_widgets.dart';

// ============================================================
// NOTIFICATIONS — daftar notifikasi + tandai baca
// ============================================================

final notificationsRealtimeFactoryProvider = Provider<
    RealtimeService Function({
      required String accessToken,
      required String baseUrl,
    })>((_) => RealtimeService.new);

class NotificationsScreen extends ConsumerStatefulWidget {
  const NotificationsScreen({super.key, this.session, this.apiClient});

  final AuthSession? session;
  final MalvaApiClient? apiClient;

  @override
  ConsumerState<NotificationsScreen> createState() =>
      _NotificationsScreenState();
}

class _NotificationsScreenState extends ConsumerState<NotificationsScreen> {
  List<BackendNotification> _items = const [];
  bool _isLoading = true;
  String? _error;

  RealtimeService? _realtime;
  StreamSubscription<RealtimeEvent>? _subscription;
  Map<String, BackendNotification>? _duringLoad;
  int _loadRequest = 0;

  @override
  void initState() {
    super.initState();
    _load();
    _connectRealtime();
  }

  @override
  void didUpdateWidget(NotificationsScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.session == oldWidget.session &&
        widget.apiClient == oldWidget.apiClient) return;
    _items = const [];
    _duringLoad = null;
    _loadRequest++;
    _load();
    _connectRealtime();
  }

  void _connectRealtime() {
    _subscription?.cancel();
    _realtime?.dispose();
    _subscription = null;
    _realtime = null;
    final session = widget.session;
    final token = session?.accessToken;
    if (token == null || token.isEmpty) return;
    final MalvaApiClient api = widget.apiClient ?? ref.read(apiClientProvider);
    final realtime = ref.read(notificationsRealtimeFactoryProvider)(
      accessToken: token,
      baseUrl: api.baseUri.toString(),
    );
    _realtime = realtime;
    _subscription = realtime.events.listen((event) {
      if (!mounted || _realtime != realtime || widget.session != session)
        return;
      if (event.type == 'realtime.connected') {
        unawaited(_load(showProgress: false));
        return;
      }
      if (event.type != 'notification.created' ||
          event.stringValue('user_id') != session?.backendUserId) return;
      final item = BackendNotification.fromJson(event.data);
      if (item.id.isEmpty || !_visible(item)) return;
      final items = {for (final existing in _items) existing.id: existing};
      final prior = items[item.id];
      if (prior != null &&
          (item.createdAt == null ||
              prior.createdAt?.isBefore(item.createdAt!) == false)) return;
      _duringLoad?[item.id] = item;
      items[item.id] = item;
      setState(() {
        _items = _ordered(items.values);
        _error = null;
        _isLoading = false;
      });
    });
    realtime.connect();
  }

  @override
  void dispose() {
    _subscription?.cancel();
    _realtime?.dispose();
    super.dispose();
  }

  bool _visible(BackendNotification item) => !const {
        'therapy_shared',
        'chat_message',
        'patient_consultation_message',
      }.contains(item.type);

  List<BackendNotification> _ordered(Iterable<BackendNotification> items) =>
      items.toList()
        ..sort((left, right) => (right.createdAt?.millisecondsSinceEpoch ?? 0)
            .compareTo(left.createdAt?.millisecondsSinceEpoch ?? 0));

  Future<void> _load({bool showProgress = true}) async {
    final MalvaApiClient apiClient =
        widget.apiClient ?? ref.read(apiClientProvider);
    final rawToken = widget.session?.accessToken;
    final accessToken =
        (rawToken == null || rawToken.isEmpty) ? null : rawToken;
    if (accessToken == null) {
      if (mounted) {
        setState(() {
          _isLoading = false;
          _error = 'Mode offline aktif. '
              'Hubungkan ke server untuk melihat notifikasi.';
        });
      }
      return;
    }
    final request = ++_loadRequest;
    final live = <String, BackendNotification>{};
    _duringLoad = live;
    if (showProgress) {
      setState(() {
        _isLoading = true;
        _error = null;
      });
    }
    try {
      final fetched =
          await apiClient.listNotifications(accessToken: accessToken);
      if (!mounted || request != _loadRequest) return;
      final items = {
        for (final item in fetched)
          if (_visible(item)) item.id: item,
      };
      for (final item in live.values) {
        final current = items[item.id];
        final incomingAt = item.createdAt;
        if (current == null ||
            (incomingAt != null &&
                current.createdAt?.isBefore(incomingAt) == true)) {
          items[item.id] = item;
        }
      }
      setState(() {
        _items = _ordered(items.values);
        _isLoading = false;
        _error = null;
      });
    } on Object catch (e) {
      if (!mounted || request != _loadRequest) return;
      setState(() {
        if (_items.isEmpty) _error = friendlyErrorMessage(e);
        _isLoading = false;
      });
    } finally {
      if (identical(_duringLoad, live)) _duringLoad = null;
    }
  }

  int get _unreadCount => _items.where((n) => !n.isRead).length;

  Future<void> _markOneRead(BackendNotification notification) async {
    if (notification.isRead) return;
    final MalvaApiClient apiClient =
        widget.apiClient ?? ref.read(apiClientProvider);
    final accessToken = widget.session?.accessToken;
    if (accessToken == null || accessToken.isEmpty) {
      return;
    }
    try {
      final updated = await apiClient.markNotificationRead(
        accessToken: accessToken,
        notificationId: notification.id,
      );
      if (!mounted) return;
      setState(() {
        _items = [
          for (final n in _items)
            if (n.id == updated.id) updated else n,
        ];
      });
    } on Object catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(friendlyErrorMessage(e))),
      );
    }
  }

  Future<void> _markAllRead() async {
    final MalvaApiClient apiClient =
        widget.apiClient ?? ref.read(apiClientProvider);
    final accessToken = widget.session?.accessToken;
    if (accessToken == null || accessToken.isEmpty) {
      return;
    }
    try {
      await apiClient.markAllNotificationsRead(accessToken: accessToken);
      _load();
    } on MalvaApiException catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(e.message), backgroundColor: MalvaColors.danger),
      );
    } on Object catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(friendlyErrorMessage(e))),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final isPatient =
        (widget.session ?? ref.watch(currentSessionProvider))?.role ==
            UserRole.patient;
    return Scaffold(
      backgroundColor: isPatient ? carePageColor : null,
      appBar: AppBar(
        centerTitle: isPatient ? true : null,
        title: Text(
            _unreadCount > 0 ? 'Notifikasi ($_unreadCount)' : 'Notifikasi'),
        backgroundColor: MalvaColors.seed,
        foregroundColor: Colors.white,
        actions: [
          if (_unreadCount > 0)
            TextButton(
              onPressed: _markAllRead,
              style: TextButton.styleFrom(foregroundColor: Colors.white),
              child: const Text('Tandai semua',
                  style: TextStyle(fontWeight: FontWeight.w800)),
            ),
        ],
      ),
      body: RefreshIndicator(
        onRefresh: _load,
        child: ListView(
          padding: const EdgeInsets.all(18),
          physics: const AlwaysScrollableScrollPhysics(),
          children: [
            if (_isLoading)
              const Center(child: CircularProgressIndicator())
            else if (_error != null)
              SoftCard(
                child: Column(
                  children: [
                    Text(_error!,
                        style: const TextStyle(
                            color: MalvaColors.danger,
                            fontWeight: FontWeight.w700)),
                    const SizedBox(height: 10),
                    OutlinedButton.icon(
                      onPressed: _load,
                      icon: const Icon(Icons.refresh_rounded),
                      label: const Text('Coba Lagi'),
                    ),
                  ],
                ),
              )
            else if (_items.isEmpty && isPatient)
              const Padding(
                padding: EdgeInsets.only(top: 76),
                child: CareIllustratedCard(
                  asset: 'assets/reference/notifications-empty.png',
                  imageHeight: 135,
                  title: 'Belum ada notifikasi',
                  subtitle:
                      'Pembaruan layanan dan pengingat akan muncul di sini.',
                ),
              )
            else if (_items.isEmpty)
              const EmptyState(
                icon: Icons.notifications_none_rounded,
                title: 'Belum ada notifikasi',
                subtitle:
                    'Pembaruan layanan dan pengingat akan muncul di sini.',
              )
            else
              for (final item in _items) ...[
                _NotificationCard(
                  item: item,
                  onTap: () => _markOneRead(item),
                ),
                const SizedBox(height: 10),
              ],
          ],
        ),
      ),
    );
  }
}

class _NotificationCard extends StatelessWidget {
  const _NotificationCard({required this.item, required this.onTap});

  final BackendNotification item;
  final VoidCallback onTap;

  // Jumlah pembaruan yang digabung menjadi digest harian (W1). Notifikasi
  // biasa tidak punya digest_count → dianggap 1 (tanpa badge).
  int get _digestCount => int.tryParse(item.data['digest_count'] ?? '') ?? 1;

  @override
  Widget build(BuildContext context) {
    final (icon, color) = switch (item.type) {
      'crisis_alert' => (Icons.warning_amber_rounded, MalvaColors.danger),
      'screening_crisis' => (Icons.warning_amber_rounded, MalvaColors.danger),
      'chat_message' => (Icons.chat_bubble_rounded, MalvaColors.orchid),
      'session_reminder' || 'session_reminder_day_before' => (
          Icons.schedule_rounded,
          MalvaColors.orchid
        ),
      'session_reschedule_offer' || 'session_reschedule_offer_updated' => (
          Icons.event_repeat_rounded,
          MalvaColors.orchid
        ),
      'prescription_created' => (Icons.receipt_long_rounded, MalvaColors.mint),
      'payment_confirmed' || 'session_earning_credited' => (
          Icons.payments_outlined,
          MalvaColors.mint
        ),
      'payment_deadline' => (Icons.hourglass_bottom_rounded, MalvaColors.amber),
      'session_review_available' || 'package_review_available' => (
          Icons.rate_review_rounded,
          MalvaColors.orchid
        ),
      'package_expiring' => (Icons.event_busy_rounded, MalvaColors.amber),
      'session_rescheduled_by_patient' => (
          Icons.edit_calendar_rounded,
          MalvaColors.orchid
        ),
      'session_scheduled' => (Icons.event_available_rounded, MalvaColors.seed),
      'session_rescheduled' => (
          Icons.edit_calendar_rounded,
          MalvaColors.orchid
        ),
      // Reschedule tersimpan tetapi event Google Calendar gagal diperbarui:
      // kalender profesional perlu diperiksa, bukan sesi yang gagal.
      'session_meet_update_failed' => (
          Icons.event_busy_rounded,
          MalvaColors.amber
        ),
      'session_cancelled_professional' ||
      'session_reschedule_offer_cancelled' =>
        (Icons.event_busy_rounded, MalvaColors.amber),
      'session_cancelled_patient' => (
          Icons.event_busy_rounded,
          MalvaColors.amber
        ),
      'session_no_show' => (Icons.person_off_rounded, MalvaColors.danger),
      'session_summary' => (Icons.summarize_rounded, MalvaColors.mint),
      'package_activated' => (Icons.card_membership_rounded, MalvaColors.mint),
      'patient_linked' => (Icons.link_rounded, MalvaColors.seed),
      'diary_feedback_updated' => (
          Icons.rate_review_rounded,
          MalvaColors.orchid
        ),
      'health_record_updated' => (
          Icons.folder_shared_rounded,
          MalvaColors.seed
        ),
      'professional_note_shared' => (Icons.edit_note_rounded, MalvaColors.seed),
      'medication' || 'medication_added' => (
          Icons.medication_rounded,
          MalvaColors.mint
        ),
      'screening' => (Icons.fact_check_rounded, MalvaColors.amber),
      _ => (Icons.notifications_rounded, MalvaColors.seed),
    };
    return SoftCard(
      onTap: item.isRead ? null : onTap,
      color: Colors.white,
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          CircleAvatar(
            backgroundColor: color.withValues(alpha: 0.12),
            child: Icon(icon, color: color),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        item.title.isEmpty ? item.type : item.title,
                        style: TextStyle(
                          fontWeight:
                              item.isRead ? FontWeight.w700 : FontWeight.w900,
                        ),
                      ),
                    ),
                    if (_digestCount > 1) ...[
                      const SizedBox(width: 8),
                      // Badge jumlah pembaruan yang digabung (digest harian).
                      Container(
                        padding: const EdgeInsets.symmetric(
                            horizontal: 8, vertical: 2),
                        decoration: BoxDecoration(
                          color: color.withValues(alpha: 0.16),
                          borderRadius: BorderRadius.circular(999),
                        ),
                        child: Text(
                          '$_digestCount pembaruan',
                          style: TextStyle(
                            color: color,
                            fontWeight: FontWeight.w800,
                            fontSize: 11,
                          ),
                        ),
                      ),
                    ],
                    if (!item.isRead) ...[
                      const SizedBox(width: 8),
                      Container(
                        width: 10,
                        height: 10,
                        decoration: const BoxDecoration(
                          shape: BoxShape.circle,
                          color: MalvaColors.danger,
                        ),
                      ),
                    ],
                  ],
                ),
                if (item.body.isNotEmpty) ...[
                  const SizedBox(height: 4),
                  Text(item.body),
                ],
                const SizedBox(height: 4),
                Text(
                  _dateLabel(item.createdAt),
                  style: Theme.of(context)
                      .textTheme
                      .bodySmall
                      ?.copyWith(color: Colors.black54),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  static String _dateLabel(DateTime? date) {
    if (date == null) return '';
    const months = [
      'Januari',
      'Februari',
      'Maret',
      'April',
      'Mei',
      'Juni',
      'Juli',
      'Agustus',
      'September',
      'Oktober',
      'November',
      'Desember',
    ];
    final at = toWib(date);
    return '${wibWeekdayName(at)}, ${at.day} ${months[at.month - 1]} '
        '${at.year} ${formatWibBubbleTime(at)}';
  }
}
