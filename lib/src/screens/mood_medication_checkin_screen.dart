import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../models.dart';
import '../services/malva_api_client.dart';
import '../services/medication_reminder_service.dart';
import 'history_log_screen.dart';
import 'medication_history_screen.dart';
import 'medication_screen.dart';
import 'mood_screen.dart';

// ============================================================
// MOOD MEDICATION CHECK-IN — screen gabungan (tab Mood / Medication).
// Dibuka dari banner "Mood Medication Check-in" di Home.
// ============================================================

class MoodMedicationCheckinScreen extends ConsumerStatefulWidget {
  const MoodMedicationCheckinScreen({
    super.key,
    this.session,
    this.apiClient,
    this.medicationReminderService,
  });

  final AuthSession? session;
  final MalvaApiClient? apiClient;
  final MedicationReminderService? medicationReminderService;

  @override
  ConsumerState<MoodMedicationCheckinScreen> createState() =>
      _MoodMedicationCheckinScreenState();
}

class _MoodMedicationCheckinScreenState
    extends ConsumerState<MoodMedicationCheckinScreen> {
  int _tab = 0;

  String get _historyLabel => _tab == 0 ? 'Riwayat Mood' : 'Riwayat Obat';

  Future<void> _openHistory() async {
    final screen = _tab == 0
        ? HistoryLogScreen(
            session: widget.session,
            apiClient: widget.apiClient,
          )
        : MedicationHistoryScreen(
            session: widget.session,
            apiClient: widget.apiClient,
          );
    await Navigator.push<void>(
      context,
      MaterialPageRoute(builder: (_) => screen),
    );
    if (mounted) setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: const Color(0xfff7f7f8),
      body: Column(
        children: [
          Container(
            decoration: const BoxDecoration(
              gradient: LinearGradient(
                  colors: [Color(0xff4f265f), Color(0xffbd62d6)]),
              borderRadius: BorderRadius.vertical(bottom: Radius.circular(31)),
            ),
            child: SafeArea(
              bottom: false,
              child: Padding(
                padding: const EdgeInsets.fromLTRB(19, 22, 19, 27),
                child: Row(children: [
                  IconButton(
                    tooltip:
                        MaterialLocalizations.of(context).backButtonTooltip,
                    style: IconButton.styleFrom(
                      backgroundColor: Colors.white,
                      minimumSize: const Size(42, 35),
                      padding: EdgeInsets.zero,
                      shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(11)),
                    ),
                    icon: const Image(
                      image: AssetImage('assets/checkin/header-pulse.png'),
                      width: 27,
                      height: 13,
                      excludeFromSemantics: true,
                    ),
                    onPressed: () => Navigator.maybePop(context),
                  ),
                  const SizedBox(width: 12),
                  const Expanded(
                      child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text('Check-in Mood & Obat',
                          style: TextStyle(
                            fontSize: 19,
                            height: 1.18,
                            fontWeight: FontWeight.w800,
                            color: Colors.white,
                          )),
                      SizedBox(height: 5),
                      Text('Pantau mood harian & kepatuhan obat',
                          style: TextStyle(
                            fontSize: 12,
                            height: 1.2,
                            fontWeight: FontWeight.w500,
                            color: Color(0xfff6e8fa),
                          )),
                    ],
                  )),
                  const SizedBox(width: 8),
                  IconButton(
                    key: const ValueKey('checkin-history'),
                    tooltip: _historyLabel,
                    style: IconButton.styleFrom(
                      backgroundColor: const Color(0x1fffffff),
                      side: const BorderSide(color: Color(0x3dffffff)),
                      minimumSize: const Size.square(40),
                      padding: EdgeInsets.zero,
                    ),
                    icon: _tab == 1
                        ? const Image(
                            image: AssetImage(
                                'assets/checkin/medication-history.png'),
                            width: 20,
                            height: 20,
                            excludeFromSemantics: true)
                        : const Image(
                            image: AssetImage(
                                'assets/checkin/activity-history.png'),
                            width: 20,
                            height: 20,
                            excludeFromSemantics: true,
                          ),
                    onPressed: _openHistory,
                  ),
                ]),
              ),
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(36, 18, 36, 0),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 440),
              child: DecoratedBox(
                decoration: const ShapeDecoration(
                  color: Color(0xffe9eaee),
                  shape: StadiumBorder(),
                ),
                child: Padding(
                  padding: const EdgeInsets.all(5),
                  child: Row(
                    children: [
                      for (final (index, label, icon) in const [
                        (0, 'Mood', Icons.sentiment_satisfied_alt_outlined),
                        (1, 'Obat', Icons.medication_outlined),
                      ])
                        Expanded(
                          child: Semantics(
                            selected: _tab == index,
                            child: TextButton.icon(
                              onPressed: () => setState(() => _tab = index),
                              style: TextButton.styleFrom(
                                minimumSize: const Size(0, 40),
                                tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                                padding: const EdgeInsets.symmetric(
                                    horizontal: 7, vertical: 9),
                                backgroundColor: _tab == index
                                    ? const Color(0xff74358e)
                                    : Colors.transparent,
                                foregroundColor: _tab == index
                                    ? Colors.white
                                    : const Color(0xff4b5563),
                                textStyle: const TextStyle(
                                    fontFamily: 'Roboto',
                                    fontSize: 15,
                                    fontWeight: FontWeight.w700),
                              ),
                              icon: index == 0
                                  ? Icon(icon, size: 19)
                                  : const ImageIcon(
                                      AssetImage(
                                          'assets/prescription/capsule.png'),
                                      size: 17,
                                    ),
                              label: Text(label),
                            ),
                          ),
                        ),
                    ],
                  ),
                ),
              ),
            ),
          ),
          Expanded(
            child: _tab == 0
                ? MoodScreen(
                    session: widget.session,
                    apiClient: widget.apiClient,
                    embedded: true,
                  )
                : MedicationScreen(
                    session: widget.session,
                    apiClient: widget.apiClient,
                    medicationReminderService: widget.medicationReminderService,
                    embedded: true,
                  ),
          ),
        ],
      ),
    );
  }
}
