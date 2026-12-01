import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../models.dart';
import '../providers/providers.dart';
import '../services/malva_api_client.dart';
import '../theme.dart';
import '../time/wib.dart';
import '../widgets/friendly_error.dart';
import '../widgets/malva_components.dart';
import '../widgets/care_reference_widgets.dart';

// ============================================================
// NOTIFICATIONS — daftar notifikasi + tandai baca
// ============================================================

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

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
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
    setState(() {
      _isLoading = true;
      _error = null;
    });
    try {
      final items = await apiClient.listNotifications(accessToken: accessToken);
      if (!mounted) return;
      setState(() {
        _items = items.where((item) => item.type != 'therapy_shared').toList();
        _isLoading = false;
      });
    } on Object catch (e) {
      if (!mounted) return;
      setState(() {
        _error = friendlyErrorMessage(e);
        _isLoading = false;
      });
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
      'session_reminder' => (Icons.schedule_rounded, MalvaColors.orchid),
      'session_reschedule_offer' || 'session_reschedule_offer_updated' => (
          Icons.event_repeat_rounded,
          MalvaColors.orchid
        ),
      'prescription_created' => (Icons.receipt_long_rounded, MalvaColors.mint),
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
