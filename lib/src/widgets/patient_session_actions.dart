import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import '../services/malva_api_client.dart';
import '../theme.dart';
import '../services/server_clock.dart';

/// Patient secondary actions shared by Home, Jadwal, and web.
class PatientSessionActions extends StatelessWidget {
  const PatientSessionActions(
      {super.key,
      required this.session,
      this.onProfile,
      this.onCancel,
      this.onReschedule,
      this.initiallyExpanded = false});
  final BackendCareSession session;
  final VoidCallback? onProfile, onCancel, onReschedule;
  final bool initiallyExpanded;
  @override
  Widget build(BuildContext context) => Theme(
        data: Theme.of(context).copyWith(dividerColor: Colors.transparent),
        child: ExpansionTile(
          initiallyExpanded: initiallyExpanded,
          tilePadding: const EdgeInsets.symmetric(horizontal: 13),
          childrenPadding: const EdgeInsets.all(12),
          backgroundColor: const Color(0xfff7f4fa),
          collapsedBackgroundColor: const Color(0xfff7f4fa),
          shape:
              RoundedRectangleBorder(borderRadius: BorderRadius.circular(17)),
          collapsedShape:
              RoundedRectangleBorder(borderRadius: BorderRadius.circular(17)),
          title: const Text('Aksi lain',
              style: TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w800,
                  color: Colors.black54)),
          children: [
            LayoutBuilder(builder: (context, constraints) {
              final columns = session.isVideo &&
                      onProfile != null &&
                      onCancel != null &&
                      !initiallyExpanded
                  ? 3
                  : 2;
              final actionWidth = constraints.maxWidth >=
                      MediaQuery.textScalerOf(context)
                          .scale(columns == 3 ? 285 : 230)
                  ? (constraints.maxWidth - (columns - 1) * 8) / columns
                  : constraints.maxWidth;
              Widget action(IconData icon, String label, VoidCallback? callback,
                      {bool full = false, bool danger = false}) =>
                  SizedBox(
                      width: full ? constraints.maxWidth : actionWidth,
                      child: OutlinedButton.icon(
                          onPressed: callback,
                          style: OutlinedButton.styleFrom(
                              minimumSize: const Size(0, 40),
                              padding: const EdgeInsets.symmetric(
                                  horizontal: 5, vertical: 9),
                              backgroundColor: danger
                                  ? const Color(0xfffff6f7)
                                  : Colors.white,
                              foregroundColor: danger
                                  ? MalvaColors.danger
                                  : MalvaColors.seed,
                              side: BorderSide(
                                  color: danger
                                      ? const Color(0xfff2dadd)
                                      : const Color(0xffece6f1)),
                              shape: RoundedRectangleBorder(
                                  borderRadius: BorderRadius.circular(
                                      initiallyExpanded ? 24 : 12)),
                              textStyle: const TextStyle(fontSize: 12, fontWeight: FontWeight.w700)),
                          icon: Icon(icon, size: 17),
                          label: Text(label, textAlign: TextAlign.center)));
              final reschedule = onReschedule;
              final scheduledAt = session.scheduledDateTime;
              final cutoff = scheduledAt?.subtract(const Duration(hours: 24));
              final locked =
                  cutoff != null && ServerClock.now().isAfter(cutoff);
              final exhausted = session.patientRescheduleRemaining == 0;
              return Wrap(spacing: 8, runSpacing: 8, children: [
                if (reschedule != null && !session.hasPendingRescheduleOffer)
                  SizedBox(
                    width: constraints.maxWidth,
                    child: locked || exhausted
                        ? OutlinedButton(
                            style: OutlinedButton.styleFrom(
                              minimumSize: const Size(0, 40),
                              padding:
                                  const EdgeInsets.symmetric(horizontal: 8),
                              foregroundColor: MalvaColors.seed,
                              backgroundColor: const Color(0xfff6ecfa),
                              side: const BorderSide(color: Color(0xffdec1e8)),
                            ),
                            onPressed: reschedule,
                            child: Row(
                              mainAxisAlignment: MainAxisAlignment.center,
                              children: [
                                const Icon(Icons.lock_outline, size: 15),
                                const SizedBox(width: 7),
                                Flexible(
                                    child: Text(
                                  locked ? 'Reschedule <24 Jam' : 'Reschedule',
                                  textAlign: TextAlign.center,
                                  style: const TextStyle(
                                      fontSize: 12,
                                      fontWeight: FontWeight.w700),
                                )),
                                if (!locked) ...[
                                  const SizedBox(width: 6),
                                  const Flexible(
                                      child: Text('Kuota 0/1',
                                          style: TextStyle(
                                              fontSize: 11,
                                              fontWeight: FontWeight.w700))),
                                ],
                                const SizedBox(width: 6),
                                const Icon(Icons.chevron_right, size: 16),
                              ],
                            ),
                          )
                        : action(Icons.event_repeat, 'Reschedule', reschedule,
                            full: true),
                  ),
                if (onProfile != null)
                  action(Icons.person_outline, 'Profil', onProfile),
                if (onCancel != null && initiallyExpanded)
                  action(Icons.cancel_outlined, 'Batal', onCancel,
                      danger: true),
                if (session.isVideo) ...[
                  Tooltip(
                      message: session.meetingUrl.trim().isEmpty
                          ? 'Menunggu link video dari profesional.'
                          : 'Salin link sesi',
                      child: action(
                          Icons.link,
                          'Link',
                          session.meetingUrl.trim().isEmpty
                              ? null
                              : () async {
                                  await Clipboard.setData(
                                      ClipboardData(text: session.meetingUrl));
                                  if (context.mounted)
                                    ScaffoldMessenger.of(context).showSnackBar(
                                        const SnackBar(
                                            content:
                                                Text('Link sesi disalin.')));
                                },
                          full: initiallyExpanded)),
                ],
                if (onCancel != null && !initiallyExpanded)
                  action(Icons.cancel_outlined, 'Batal', onCancel,
                      danger: true),
              ]);
            })
          ],
        ),
      );
}
