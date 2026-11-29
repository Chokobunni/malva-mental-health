import 'package:flutter/material.dart';
import '../../models.dart';
import '../../theme.dart';
import '../../time/wib.dart';
import '../../widgets/assessment_reference.dart';
import '../../widgets/therapy_library.dart';
import 'session_summary_chat_card.dart';

/// Only server-validated clinical messages use this card. File actions fetch
/// authenticated bytes; no public URL is embedded in the message.
class ClinicalChatCard extends StatelessWidget {
  const ClinicalChatCard(
      {super.key,
      required this.message,
      required this.isPatient,
      this.onAction});
  final ChatMessage message;
  final bool isPatient;
  final VoidCallback? onAction;

  @override
  Widget build(BuildContext context) {
    final meta = message.metadata ?? const <String, dynamic>{};
    if (message.kind == 'clinical_profile' ||
        (message.kind == 'session_summary' && meta['published_note'] == true)) {
      return _ClinicalNotificationCard(message: message, onOpen: onAction);
    }
    if (message.kind == 'session_summary') {
      if (meta['session_id'] is String &&
          meta['summary_for_patient'] is String) {
        return _PublishedNoteCard(message: message, onOpen: onAction);
      }
      return SessionSummaryChatCard(message: message);
    }
    final assessment = message.kind == 'assessment_request';
    final therapy = message.kind == 'therapy_request';
    if (assessment || therapy) {
      return _requestCard(meta['module_id']?.toString() ?? '', assessment);
    }
    final attachment = message.kind == 'attachment';
    final rawGoals = meta['goals'];
    final goals = (rawGoals is List ? rawGoals : const []).whereType<Map>();
    final rawGoalIds = meta['goal_ids'];
    final goalIds = rawGoalIds is List ? rawGoalIds : const [];
    final insight = meta['insight']?.toString() ?? '';
    final filename = meta['filename']?.toString() ?? 'Lampiran';
    if (attachment) {
      final size = meta['size'];
      return Container(
        padding: const EdgeInsets.all(12),
        decoration: BoxDecoration(
          color: Colors.white,
          border: Border.all(color: const Color(0xffece5f2)),
          borderRadius: BorderRadius.circular(16),
        ),
        child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Container(
            width: 38,
            height: 38,
            decoration: BoxDecoration(
                color: const Color(0xfff3e8fc),
                borderRadius: BorderRadius.circular(10)),
            child:
                const Icon(Icons.attach_file_rounded, color: MalvaColors.seed),
          ),
          const SizedBox(width: 10),
          Expanded(
              child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                Text(filename,
                    style: const TextStyle(
                        color: MalvaColors.ink,
                        fontWeight: FontWeight.w900,
                        fontSize: 14)),
                if (size is num && size.isFinite && size > 0) ...[
                  const SizedBox(height: 4),
                  Text('${(size / 1024).ceil()} KB',
                      style: const TextStyle(
                          color: MalvaColors.ink, fontSize: 12)),
                ],
                const SizedBox(height: 7),
                FilledButton.tonalIcon(
                  onPressed: onAction,
                  style: FilledButton.styleFrom(
                    minimumSize: const Size(0, 32),
                    padding: const EdgeInsets.symmetric(horizontal: 12),
                    shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(10)),
                    foregroundColor: MalvaColors.seed,
                    textStyle: const TextStyle(
                        fontSize: 12, fontWeight: FontWeight.w800),
                  ),
                  icon: const Icon(Icons.download_outlined, size: 17),
                  label: const Text('Buka lampiran'),
                ),
              ])),
        ]),
      );
    }
    return InkWell(
        onTap: onAction,
        child: Container(
          padding: const EdgeInsets.all(14),
          decoration: BoxDecoration(
              color: MalvaColors.seed.withValues(alpha: 0.07),
              borderRadius: BorderRadius.circular(16)),
          child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                const Row(children: [
                  Icon(Icons.flag_outlined, color: MalvaColors.seed),
                  SizedBox(width: 8),
                  Expanded(
                      child: Text('Target & Kebiasaan',
                          style: TextStyle(
                              fontWeight: FontWeight.w800,
                              color: MalvaColors.ink)))
                ]),
                if (goalIds.isNotEmpty ||
                    goals.isNotEmpty ||
                    insight.isNotEmpty) ...[
                  const SizedBox(height: 10),
                  if (goals.isEmpty && goalIds.isNotEmpty)
                    Text('${goalIds.length} homework target tersimpan'),
                  for (final goal in goals)
                    Padding(
                        padding: const EdgeInsets.only(bottom: 6),
                        child: Row(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              const Icon(Icons.check_circle_outline,
                                  size: 18, color: MalvaColors.seed),
                              const SizedBox(width: 8),
                              Expanded(
                                  child: Column(
                                      crossAxisAlignment:
                                          CrossAxisAlignment.start,
                                      children: [
                                    Text(goal['title']?.toString() ?? 'Target'),
                                    Text(
                                        '${goal['target_per_week'] ?? 3} kali per minggu',
                                        style: Theme.of(context)
                                            .textTheme
                                            .bodySmall)
                                  ])),
                            ])),
                  if (insight.isNotEmpty) ...[
                    const SizedBox(height: 8),
                    const Text('Insight',
                        style: TextStyle(fontWeight: FontWeight.bold)),
                    const SizedBox(height: 4),
                    Text(insight)
                  ],
                ],
                if (onAction != null)
                  TextButton(
                      onPressed: onAction, child: const Text('Lihat detail')),
              ]),
        ));
  }

  Widget _requestCard(String moduleId, bool assessment) {
    final instrument =
        assessment ? AssessmentInstrument.fromId(moduleId) : null;
    final module = assessment ? null : findTherapyModuleById(moduleId);
    final title = (instrument == AssessmentInstrument.phqGad
            ? 'PHQ-9 & GAD-7'
            : instrument?.title) ??
        module?.title ??
        (assessment ? 'Asesmen' : 'Terapi Psikologis');
    final color = instrument?.color ?? MalvaColors.seed;
    final tint = instrument?.tint ?? const Color(0xfff4e8fb);
    final description = assessment
        ? 'Isi sendiri untuk mencatat kondisi terkini. Hasil tersimpan otomatis di Riwayat Asesmen.'
        : 'Isi lembar kerja dan simpan hasilnya di Riwayat Terapi.';
    return Container(
      padding: const EdgeInsets.all(15),
      decoration: BoxDecoration(
        color: Colors.white,
        border: Border.all(color: tint),
        borderRadius: BorderRadius.circular(19),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (instrument != null)
            instrument.icon(41)
          else if (module != null)
            TherapyModuleIcon(module: module, size: 41)
          else
            Icon(Icons.assignment_outlined, color: color, size: 31),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Expanded(
                      child: Text(title,
                          style: const TextStyle(
                              color: MalvaColors.ink,
                              fontSize: 15,
                              fontWeight: FontWeight.w800))),
                  if (instrument != null) ...[
                    const SizedBox(width: 6),
                    Flexible(
                        child: DecoratedBox(
                      decoration: BoxDecoration(
                          color: tint, borderRadius: BorderRadius.circular(6)),
                      child: Padding(
                        padding: const EdgeInsets.symmetric(
                            horizontal: 7, vertical: 4),
                        child: Text('${instrument.questionCount} Soal',
                            style: TextStyle(
                                color: color,
                                fontSize: 11,
                                fontWeight: FontWeight.w800)),
                      ),
                    )),
                  ],
                ]),
                const SizedBox(height: 6),
                Text(description,
                    style: const TextStyle(
                        color: Color(0xff68727e), fontSize: 13, height: 1.45)),
                const Divider(height: 18, color: Color(0xffeff0f2)),
                Row(
                  crossAxisAlignment: CrossAxisAlignment.end,
                  children: [
                    if (assessment || isPatient)
                      Flexible(
                          child: FilledButton.tonalIcon(
                        onPressed: (instrument != null || module != null)
                            ? onAction
                            : null,
                        style: FilledButton.styleFrom(
                          backgroundColor: tint,
                          foregroundColor: color,
                          minimumSize: const Size(0, 40),
                          padding: const EdgeInsets.symmetric(horizontal: 10),
                          textStyle: const TextStyle(
                              fontSize: 13, fontWeight: FontWeight.w800),
                          shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(10)),
                        ),
                        icon: Icon(
                            isPatient
                                ? Icons.edit_outlined
                                : Icons.history_rounded,
                            size: 16),
                        label: Text(isPatient
                            ? (assessment ? 'Isi asesmen' : 'Isi lembar kerja')
                            : 'Lihat Riwayat'),
                      )),
                    const SizedBox(width: 7),
                    if (!assessment && !isPatient) const Spacer(),
                    Text(formatWibBubbleTime(message.timestamp),
                        style: const TextStyle(
                            color: Color(0xff7a8591), fontSize: 11)),
                  ],
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _ClinicalNotificationCard extends StatelessWidget {
  const _ClinicalNotificationCard({required this.message, this.onOpen});
  final ChatMessage message;
  final VoidCallback? onOpen;

  @override
  Widget build(BuildContext context) {
    final profile = message.kind == 'clinical_profile';
    final color = profile ? const Color(0xff086c91) : const Color(0xff7d248b);
    final tint = profile ? const Color(0xffeff9fd) : const Color(0xfff5e9f5);
    final gradient = LinearGradient(
        colors: profile
            ? const [Color(0xff076b98), Color(0xff11988c)]
            : const [Color(0xff701684), Color(0xffa22b9c)]);
    return Container(
      clipBehavior: Clip.antiAlias,
      decoration: BoxDecoration(
          gradient: gradient,
          borderRadius: BorderRadius.circular(20),
          border: Border.all(color: color.withValues(alpha: .18))),
      padding: const EdgeInsets.only(left: 4),
      child: ColoredBox(
          color: Colors.white,
          child: Padding(
            padding: const EdgeInsets.all(14),
            child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Container(
                        width: 40,
                        height: 40,
                        decoration: BoxDecoration(
                            color: tint,
                            borderRadius: BorderRadius.circular(12)),
                        child: Icon(Icons.description_outlined, color: color)),
                    const SizedBox(width: 12),
                    Expanded(
                        child: Column(
                            mainAxisSize: MainAxisSize.min,
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                          Row(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Expanded(
                                    child: Text(
                                        profile
                                            ? 'Profil Klinis Pasien'
                                            : 'Catatan Sesi Konseling',
                                        style: const TextStyle(
                                            color: Color(0xff192132),
                                            fontSize: 16,
                                            fontWeight: FontWeight.w800))),
                                const SizedBox(width: 8),
                                Container(
                                    padding: const EdgeInsets.symmetric(
                                        horizontal: 9, vertical: 5),
                                    decoration: BoxDecoration(
                                        color: tint,
                                        borderRadius: BorderRadius.circular(9)),
                                    child: Text(
                                        profile ? 'Diperbarui' : 'Ringkasan',
                                        style: TextStyle(
                                            color: color,
                                            fontSize: 11,
                                            fontWeight: FontWeight.w700))),
                              ]),
                          const SizedBox(height: 5),
                          Text('Dibagikan oleh Profesional',
                              style: TextStyle(
                                  color: color,
                                  fontSize: 12,
                                  fontWeight: FontWeight.w600)),
                          const SizedBox(height: 12),
                          Text(
                              profile
                                  ? 'Profesional telah memperbarui Profil Klinis Anda.'
                                  : 'Hasil evaluasi klinis, rekomendasi praktis, resep elektronik, target dan rencana tindak lanjut sesi telah tersedia.',
                              style: const TextStyle(
                                  color: Color(0xff647282), height: 1.5)),
                          if (profile) ...[
                            const Divider(height: 24, color: Color(0xffedf0f2)),
                            Row(
                                mainAxisAlignment:
                                    MainAxisAlignment.spaceBetween,
                                children: [
                                  Flexible(
                                      child: DecoratedBox(
                                          decoration: BoxDecoration(
                                              gradient: gradient,
                                              borderRadius:
                                                  BorderRadius.circular(12)),
                                          child: TextButton.icon(
                                              onPressed: onOpen,
                                              style: TextButton.styleFrom(
                                                  foregroundColor: Colors.white,
                                                  padding:
                                                      const EdgeInsets.symmetric(
                                                          horizontal: 13,
                                                          vertical: 11)),
                                              icon: const Icon(
                                                  Icons.visibility_outlined,
                                                  size: 17),
                                              label: const Text(
                                                  'Lihat Profil Klinis',
                                                  style: TextStyle(
                                                      fontWeight:
                                                          FontWeight.w700))))),
                                  const SizedBox(width: 8),
                                  Text(formatWibBubbleTime(message.timestamp),
                                      style: const TextStyle(
                                          color: Color(0xff8a98a6),
                                          fontSize: 11)),
                                ]),
                          ],
                        ])),
                  ]),
                  if (!profile)
                    _SessionNoteFooter(
                      time: message.timestamp,
                      gradient: gradient,
                      onOpen: onOpen,
                      contentInset: 52,
                    ),
                ]),
          )),
    );
  }
}

class _SessionNoteFooter extends StatelessWidget {
  const _SessionNoteFooter({
    required this.time,
    required this.gradient,
    required this.onOpen,
    this.contentInset = 0,
  });

  static const _label = 'Lihat Isi Catatan Sesi';
  static const _style = TextStyle(fontSize: 14, fontWeight: FontWeight.w700);
  static const _padding = 14.0;
  static const _iconSize = 17.0;
  static const _iconGap = 8.0;
  final DateTime time;
  final Gradient gradient;
  final VoidCallback? onOpen;
  final double contentInset;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
        builder: (context, constraints) {
          final painter = TextPainter(
            text: TextSpan(
              text: _label,
              style: Theme.of(context).textTheme.labelLarge?.merge(_style) ??
                  _style,
            ),
            textDirection: Directionality.of(context),
            textScaler: MediaQuery.textScalerOf(context),
          )..layout();
          final buttonWidth = painter.width.ceilToDouble() +
              2 * _padding +
              _iconSize +
              _iconGap;
          painter.dispose();
          final inset = constraints.maxWidth >= buttonWidth + contentInset
              ? contentInset
              : 0.0;
          final button = DecoratedBox(
            decoration: BoxDecoration(
              gradient: gradient,
              borderRadius: BorderRadius.circular(12),
              boxShadow: const [
                BoxShadow(
                  color: Color(0x327d248b),
                  blurRadius: 4,
                  offset: Offset(0, 2),
                ),
              ],
            ),
            child: TextButton(
              onPressed: onOpen,
              style: TextButton.styleFrom(
                foregroundColor: Colors.white,
                padding: const EdgeInsets.symmetric(horizontal: _padding),
                shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(12)),
              ),
              child: const Row(mainAxisSize: MainAxisSize.min, children: [
                Icon(Icons.visibility_outlined, size: _iconSize),
                SizedBox(width: _iconGap),
                Text(_label, maxLines: 1, softWrap: false, style: _style),
              ]),
            ),
          );
          return Padding(
            padding: EdgeInsetsDirectional.only(start: inset),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                const Divider(height: 24, color: Color(0xffedf0f2)),
                Wrap(
                  alignment: WrapAlignment.spaceBetween,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  spacing: 8,
                  runSpacing: 6,
                  children: [
                    if (buttonWidth > constraints.maxWidth)
                      SingleChildScrollView(
                        scrollDirection: Axis.horizontal,
                        child: button,
                      )
                    else
                      button,
                    Text(formatWibBubbleTime(time),
                        style: const TextStyle(
                            color: Color(0xff8a98a6), fontSize: 11)),
                  ],
                ),
              ],
            ),
          );
        },
      );
}

class _PublishedNoteCard extends StatelessWidget {
  const _PublishedNoteCard({required this.message, required this.onOpen});

  final ChatMessage message;
  final VoidCallback? onOpen;
  static const _purple = Color(0xff7d248b);
  static const _gradient =
      LinearGradient(colors: [Color(0xff611b80), Color(0xff9b2b97)]);

  @override
  Widget build(BuildContext context) {
    final hasSummary =
        (message.metadata!['summary_for_patient'] as String).trim().isNotEmpty;
    return Container(
      clipBehavior: Clip.antiAlias,
      decoration: BoxDecoration(
        gradient: _gradient,
        borderRadius: BorderRadius.circular(17),
        border: Border.all(color: const Color(0xffeadcea)),
        boxShadow: const [
          BoxShadow(
              color: Color(0x10000000), blurRadius: 3, offset: Offset(0, 2)),
        ],
      ),
      padding: const EdgeInsets.only(left: 4),
      child: ColoredBox(
        color: Colors.white,
        child: Padding(
          padding: const EdgeInsets.all(12),
          child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Container(
              width: 40,
              height: 40,
              decoration: BoxDecoration(
                color: const Color(0xfff5e9f5),
                borderRadius: BorderRadius.circular(12),
              ),
              child: const Icon(Icons.description_outlined, color: _purple),
            ),
            const SizedBox(width: 11),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Wrap(
                    spacing: 8,
                    runSpacing: 4,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      Text('Catatan Sesi Konseling',
                          style: TextStyle(
                              color: Color(0xff192132),
                              fontSize: 16,
                              fontWeight: FontWeight.w800)),
                      DecoratedBox(
                        decoration: BoxDecoration(
                          color: Color(0xfff5e9f5),
                          borderRadius: BorderRadius.all(Radius.circular(8)),
                        ),
                        child: Padding(
                          padding:
                              EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                          child: Text('Ringkasan',
                              style: TextStyle(
                                  color: _purple,
                                  fontSize: 11,
                                  fontWeight: FontWeight.w700)),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 4),
                  const Text('Dibagikan oleh Profesional',
                      style: TextStyle(
                          color: _purple,
                          fontWeight: FontWeight.w600,
                          fontSize: 12)),
                  const SizedBox(height: 9),
                  Text(
                    hasSummary
                        ? 'Hasil evaluasi klinis, rekomendasi praktis, resep elektronik, target dan rencana tindak lanjut sesi telah tersedia.'
                        : 'Ringkasan sesi ini sudah ditarik.',
                    style:
                        const TextStyle(color: Color(0xff647282), height: 1.45),
                  ),
                  if (hasSummary)
                    _SessionNoteFooter(
                      time: message.timestamp,
                      gradient: _gradient,
                      onOpen: onOpen,
                    )
                  else ...[
                    const Divider(height: 20),
                    Text(formatWibBubbleTime(message.timestamp),
                        style: const TextStyle(color: Color(0xff788899))),
                  ],
                ],
              ),
            ),
          ]),
        ),
      ),
    );
  }
}
