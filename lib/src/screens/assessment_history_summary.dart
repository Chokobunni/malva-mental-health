part of 'assessment_history_screen.dart';

const _summaryInk = Color(0xff141c2d);
const _summaryMuted = Color(0xff59697b);
const _summaryBorder = Color(0xffe7eaf0);
const _summaryPurple = Color(0xff6333df);
const _wellBeing = Color(0xff078577);
const _red = Color(0xffbd1840);
const _amber = Color(0xffa35c09);
const _depressionIcon = 'assessment-depression.png';
const _anxietyIcon = 'assessment-anxiety.png';
const _stressIcon = 'assessment-stress.png';

Color _severityColor(String level) => switch (level.toLowerCase()) {
      'krisis' || 'sangat berat' || 'sangat rendah' => _red,
      'berat' || 'cukup berat' => const Color(0xffaf451b),
      'sedang' || 'rendah' => _amber,
      'normal' || 'minimal' || 'ringan' || 'cukup' || 'baik' => _wellBeing,
      _ => _summaryMuted,
    };

class _AssessmentHistorySummary extends StatelessWidget {
  const _AssessmentHistorySummary({required this.entry, required this.owner});
  final AssessmentHistoryEntry entry;
  final AuthSession? owner;

  @override
  Widget build(BuildContext context) {
    final screening = entry.screening;
    final isDass = entry.moduleId == 'dass21';
    final (title, caption, description, icon, color) = screening != null
        ? (
            'PHQ-9 + GAD-7',
            'Skrining Komprehensif',
            'Evaluasi gejala depresi & kecemasan 2 minggu terakhir',
            Icons.assignment_turned_in_outlined,
            _summaryPurple
          )
        : isDass
            ? (
                'DASS-21',
                'Evaluasi Tiga Dimensi',
                'Skala Depresi, Kecemasan, dan Stres',
                Icons.auto_awesome_outlined,
                _summaryPurple
              )
            : (
                'WHO-5',
                'Indeks Kesejahteraan',
                'Evaluasi tingkat energi dan suasana hati positif harian',
                Icons.favorite_border_rounded,
                _wellBeing
              );
    final answers = screening == null
        ? worksheetScreeningAnswers(entry.moduleId, entry.answers)
        : clinicalScreeningAnswers(
            screening.phq9.answers, screening.gad7.answers);
    return ColoredBox(
      color: const Color(0xfff5f7fa),
      child: Column(children: [
        ColoredBox(
          color: MalvaColors.seed,
          child: SizedBox(
              height: kToolbarHeight,
              child: NavigationToolbar(
                leading: IconButton(
                  tooltip: 'Kembali',
                  onPressed: () => Navigator.pop(context),
                  icon:
                      const Icon(Icons.arrow_back_rounded, color: Colors.white),
                ),
                middle: const Text('Ringkasan Hasil',
                    style: TextStyle(
                      color: Colors.white,
                      fontSize: 19,
                      fontWeight: FontWeight.w800,
                    )),
              )),
        ),
        Expanded(
            child: SingleChildScrollView(
          padding: const EdgeInsets.all(17),
          child:
              Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            _summaryCard(
                Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Row(children: [
                _AssessmentIcon(icon, color, size: 46),
                const SizedBox(width: 12),
                Expanded(
                    child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                      Text(caption,
                          style: const TextStyle(
                              color: _summaryMuted,
                              fontWeight: FontWeight.w600)),
                      Text(title,
                          style: const TextStyle(
                              color: _summaryInk,
                              fontSize: 22,
                              fontWeight: FontWeight.w900)),
                    ])),
              ]),
              const SizedBox(height: 12),
              Text(description, style: const TextStyle(color: _summaryMuted)),
              const Divider(height: 24, color: _summaryBorder),
              _SummaryDate(date: entry.date, long: true),
            ])),
            const SizedBox(height: 16),
            if (screening != null)
              ..._clinicalSections(context, screening)
            else ...[
              if (isDass)
                ..._dassSections(scoreDass21(entry.answers))
              else
                _whoSection(scoreWho5(entry.answers)),
              const SizedBox(height: 16),
              _triageCard(interpretDassWho5(
                  moduleId: entry.moduleId, answers: entry.answers)),
            ],
            const SizedBox(height: 16),
            _summaryCard(
                ExpansionTile(
                  leading: const Icon(Icons.info_outline_rounded,
                      color: _summaryMuted),
                  title: const Text('Apa arti skormu?',
                      style: TextStyle(fontWeight: FontWeight.w800)),
                  shape: const Border(),
                  childrenPadding: const EdgeInsets.fromLTRB(12, 0, 12, 12),
                  children: [
                    if (screening != null) ...[
                      _rangeGuide('PHQ-9', phq9Ranges),
                      _rangeGuide('GAD-7', gad7Ranges),
                    ] else if (isDass) ...[
                      _rangeGuide('Depresi', dassDepressionRanges),
                      _rangeGuide('Kecemasan', dassAnxietyRanges),
                      _rangeGuide('Stres', dassStressRanges),
                    ] else
                      _rangeGuide('WHO-5', who5Ranges),
                  ],
                ),
                padding: EdgeInsets.zero),
            const SizedBox(height: 16),
            _summaryCard(
              Row(children: [
                const _AssessmentIcon(Icons.checklist_rounded, _summaryPurple),
                const SizedBox(width: 11),
                Expanded(
                    child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                      Text('Lihat Rincian Jawaban (${answers.length} item)',
                          style: const TextStyle(
                              color: _summaryInk, fontWeight: FontWeight.w800)),
                      const SizedBox(height: 4),
                      const Text('Periksa seluruh skor & respons pertanyaan',
                          style: TextStyle(color: _summaryMuted)),
                    ])),
                const Icon(Icons.chevron_right_rounded, color: _summaryMuted),
              ]),
              onTap: () => showModalBottomSheet<void>(
                context: context,
                isScrollControlled: true,
                clipBehavior: Clip.antiAlias,
                backgroundColor: Colors.white,
                shape: const RoundedRectangleBorder(
                  borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
                ),
                builder: (_) => Consumer(builder: (context, ref, _) {
                  if (ref.watch(currentSessionProvider) != owner) {
                    return const SafeArea(
                        child: Padding(
                      padding: EdgeInsets.all(24),
                      child: Text('Detail asesmen sudah tidak tersedia.'),
                    ));
                  }
                  return ScreeningAnswersSheet(
                    module: screening == null ? entry.moduleId : 'phq_gad',
                    subtitle: screening == null
                        ? title
                        : screeningScoreSummary(screening),
                    badge: screening?.crisisFlag == true ? 'Krisis' : '',
                    answers: answers,
                  );
                }),
              ),
            ),
          ]),
        )),
        Material(
          color: Colors.white,
          child: SafeArea(
            top: false,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(17, 10, 17, 8),
              child: Column(mainAxisSize: MainAxisSize.min, children: [
                const Text(
                    'Alat bantu skrining awal, bukan diagnosis medis resmi.',
                    textAlign: TextAlign.center,
                    style: TextStyle(color: _summaryMuted, fontSize: 12)),
                if (owner?.role == UserRole.patient) ...[
                  const SizedBox(height: 8),
                  AssessmentRecordShareActions(
                      entry: entry,
                      shareLabel: 'Kirim ke Ahli',
                      summaryFooter: true),
                ],
              ]),
            ),
          ),
        ),
      ]),
    );
  }
}

Widget _summaryCard(
  Widget child, {
  EdgeInsets padding = const EdgeInsets.all(15),
  double radius = 18,
  Color border = _summaryBorder,
  Color color = Colors.white,
  VoidCallback? onTap,
}) {
  final corners = BorderRadius.circular(radius);
  return DecoratedBox(
    decoration: BoxDecoration(borderRadius: corners, boxShadow: const [
      BoxShadow(color: Color(0x0c34465a), blurRadius: 10, offset: Offset(0, 4)),
    ]),
    child: Material(
      color: color,
      shape: RoundedRectangleBorder(
          side: BorderSide(color: border), borderRadius: corners),
      clipBehavior: Clip.antiAlias,
      child:
          InkWell(onTap: onTap, child: Padding(padding: padding, child: child)),
    ),
  );
}

class _AssessmentIcon extends StatelessWidget {
  const _AssessmentIcon(this.icon, this.color, {this.size = 32, this.asset});
  final IconData icon;
  final Color color;
  final double size;
  final String? asset;

  @override
  Widget build(BuildContext context) => Container(
        width: size,
        height: size,
        decoration: BoxDecoration(
          color: color.withValues(alpha: .09),
          borderRadius: BorderRadius.circular(size * .29),
        ),
        child: Center(
            child: asset == null
                ? Icon(icon, size: size * .53, color: color)
                : Image.asset('assets/reference/$asset',
                    width: size * .69,
                    height: size * .69,
                    color: color,
                    excludeFromSemantics: true)),
      );
}

class _AssessmentBadge extends StatelessWidget {
  const _AssessmentBadge(this.label, this.color);
  final String label;
  final Color color;

  @override
  Widget build(BuildContext context) => Container(
        padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
        decoration: BoxDecoration(
          color: color.withValues(alpha: .07),
          border: Border.all(color: color.withValues(alpha: .18)),
          borderRadius: BorderRadius.circular(9),
        ),
        child: Text(label,
            style: TextStyle(
                color: color, fontSize: 12, fontWeight: FontWeight.w800)),
      );
}

class _SummaryDate extends StatelessWidget {
  const _SummaryDate({required this.date, this.long = false});
  final DateTime? date;
  final bool long;

  @override
  Widget build(BuildContext context) {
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
    final at = toWibOrNull(date);
    final label = at == null
        ? 'Tanggal tidak tercatat'
        : long
            ? '${at.day.toString().padLeft(2, '0')} ${months[at.month - 1]} ${at.year} • ${formatWibBubbleTime(at)} WIB'
            : '${formatWibDate(at)} • ${formatWibBubbleTime(at)}';
    return Row(children: [
      Icon(long ? Icons.calendar_today_outlined : Icons.schedule_rounded,
          color: _summaryMuted, size: 15),
      const SizedBox(width: 6),
      Flexible(
          child: Text(label,
              style: const TextStyle(color: _summaryMuted, fontSize: 12))),
    ]);
  }
}

Widget _scoreBar(double value, Color color) => LinearProgressIndicator(
      value: value.clamp(0.0, 1.0),
      backgroundColor: const Color(0xffeef1f6),
      color: color,
      minHeight: 6,
      borderRadius: BorderRadius.circular(8),
    );

Widget _sectionLabel(String title, String suffix) => Row(children: [
      Expanded(
          child: Text(title,
              style: const TextStyle(
                color: _summaryMuted,
                fontWeight: FontWeight.w800,
                letterSpacing: .6,
              ))),
      const SizedBox(width: 8),
      Flexible(
          child: Align(
              alignment: Alignment.centerRight,
              child: Text(suffix,
                  textAlign: TextAlign.end,
                  style: const TextStyle(color: _summaryMuted, fontSize: 12)))),
    ]);

List<Widget> _clinicalSections(
    BuildContext context, BackendScreeningSession screening) {
  final level = screening.crisisFlag
      ? 'Krisis'
      : _screeningLevelLabel(screening.overallLevel);
  final color = _severityColor(level);
  final safety = screening.crisisFlag
      ? 'Ya'
      : screening.phq9.answers.containsKey('phq_self_harm')
          ? 'Tidak'
          : 'Belum tersedia';
  return [
    Container(
      padding: const EdgeInsets.all(15),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(18),
        gradient: LinearGradient(
            colors: screening.crisisFlag
                ? const [Color(0xffde1747), Color(0xffad151c)]
                : [color, color.withValues(alpha: .9)]),
      ),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [
          Icon(
              screening.crisisFlag
                  ? Icons.warning_amber_rounded
                  : Icons.insights_rounded,
              color: Colors.white,
              size: 32),
          const SizedBox(width: 12),
          Expanded(
              child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                const Text('TINGKAT GEJALA',
                    style: TextStyle(
                        color: Colors.white,
                        fontWeight: FontWeight.w700,
                        letterSpacing: 1.1)),
                Text(level.isEmpty ? 'Belum tersedia' : level.toUpperCase(),
                    style: const TextStyle(
                      fontWeight: FontWeight.w900,
                      fontSize: 24,
                      color: Colors.white,
                    )),
              ])),
        ]),
        const Divider(color: Colors.white38),
        Wrap(
            spacing: 8,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              DecoratedBox(
                decoration: BoxDecoration(
                    color: Colors.white,
                    borderRadius: BorderRadius.circular(24)),
                child: Padding(
                  padding:
                      const EdgeInsets.symmetric(vertical: 6, horizontal: 9),
                  child: Text('Indikator Keselamatan: $safety',
                      style: TextStyle(
                          color: color,
                          fontWeight: FontWeight.w800,
                          fontSize: 12)),
                ),
              ),
              if (screening.crisisFlag)
                TextButton.icon(
                  iconAlignment: IconAlignment.end,
                  icon: const Icon(Icons.arrow_forward_rounded, size: 15),
                  style: TextButton.styleFrom(foregroundColor: Colors.white),
                  onPressed: () =>
                      Navigator.of(context).push(MaterialPageRoute<void>(
                    builder: (_) =>
                        const EmergencyDashboardScreen(fromCrisisFlag: true),
                  )),
                  label: const Text('Bantuan Darurat',
                      style: TextStyle(decoration: TextDecoration.underline)),
                ),
            ]),
      ]),
    ),
    const SizedBox(height: 16),
    _sectionLabel('RINCIAN SKOR', 'Skala 0–27 / 0–21'),
    const SizedBox(height: 9),
    Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Expanded(
          child: _clinicalScore(
              'PHQ-9', screening.phq9, 27, _red, _depressionIcon)),
      const SizedBox(width: 10),
      Expanded(
          child: _clinicalScore(
              'GAD-7', screening.gad7, 21, _amber, _anxietyIcon)),
    ]),
    const SizedBox(height: 16),
    _summaryCard(
        Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      _sectionLabel('DUKUNGAN ATURAN (CF)', 'Dukungan model'),
      const SizedBox(height: 10),
      _cfPanel('PHQ-9', screening.phq9, const Color(0xff2863c8)),
      const SizedBox(height: 8),
      _cfPanel('GAD-7', screening.gad7, _summaryPurple),
    ])),
  ];
}

Widget _clinicalScore(String name, BackendAssessmentSummary score, int max,
    Color color, String asset) {
  final valid = score.score >= 0 && score.score <= max && score.maxScore == max;
  return _summaryCard(
      Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
    Row(children: [
      Expanded(
          child: Text(name,
              style: const TextStyle(
                  color: _summaryMuted, fontWeight: FontWeight.w800))),
      _AssessmentIcon(Icons.insights_rounded, color, asset: asset),
    ]),
    const SizedBox(height: 8),
    Wrap(crossAxisAlignment: WrapCrossAlignment.center, spacing: 4, children: [
      Text(valid ? '${score.score}' : '—',
          style: const TextStyle(
              fontSize: 31, fontWeight: FontWeight.w900, color: _summaryInk)),
      Text('/$max', style: const TextStyle(color: _summaryMuted)),
    ]),
    _AssessmentBadge(
        valid ? _screeningLevelLabel(score.level) : 'Belum tersedia', color),
    if (valid) ...[
      const SizedBox(height: 14),
      _scoreBar(score.score / max, color),
    ],
  ]));
}

Widget _cfPanel(String name, BackendAssessmentSummary score, Color color) {
  final cf = score.hasCertaintyFactor ? score.certaintyFactor : null;
  return Container(
    padding: const EdgeInsets.all(9),
    decoration: BoxDecoration(
        color: const Color(0xfff5f7fa),
        borderRadius: BorderRadius.circular(11)),
    child: Row(children: [
      if (cf != null) ...[
        _AssessmentBadge('${(cf * 100).round()}%', color),
        const SizedBox(width: 8),
      ],
      Expanded(
          child:
              Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text('$name Internal Rule',
            style: const TextStyle(
                fontWeight: FontWeight.w800, color: _summaryInk)),
        Text(
            cf == null
                ? 'CF belum tersedia'
                : 'Nilai CF: ${cf.toStringAsFixed(2)}',
            style: const TextStyle(fontSize: 12, color: _summaryMuted)),
      ])),
      if (cf != null) ...[
        const SizedBox(width: 8),
        SizedBox(width: 45, child: _scoreBar(cf, color)),
      ],
    ]),
  );
}

List<Widget> _dassSections(Dass21Score score) => [
      _sectionLabel('HASIL PER DIMENSI', 'Skor Terkalibrasi'),
      for (final (name, value, ranges, asset) in [
        ('Depresi', score.depression, dassDepressionRanges, _depressionIcon),
        ('Kecemasan', score.anxiety, dassAnxietyRanges, _anxietyIcon),
        ('Stres', score.stress, dassStressRanges, _stressIcon),
      ]) ...[
        const SizedBox(height: 10),
        Builder(builder: (context) {
          final range = ranges.firstWhere((range) => range.contains(value));
          final color =
              range.label == 'Berat' ? _amber : _severityColor(range.label);
          return _summaryCard(Column(children: [
            Row(children: [
              _AssessmentIcon(Icons.insights_rounded, color, asset: asset),
              const SizedBox(width: 9),
              Expanded(
                  child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                    Text(name,
                        style: const TextStyle(
                            fontWeight: FontWeight.w900, color: _summaryInk)),
                    Text(
                        range.max == 42
                            ? 'Ambang ${range.label.toLowerCase()}: ≥ ${range.min}'
                            : 'Rentang ${range.label.toLowerCase()}: ${range.rangeLabel}',
                        style: const TextStyle(
                            color: _summaryMuted, fontSize: 12)),
                  ])),
              const SizedBox(width: 4),
              Text('$value',
                  style: const TextStyle(
                      color: _summaryInk,
                      fontSize: 22,
                      fontWeight: FontWeight.w900)),
              const SizedBox(width: 6),
              _AssessmentBadge(range.label, color),
            ]),
            const SizedBox(height: 9),
            _scoreBar(value / 42, color),
          ]));
        }),
      ],
    ];

Widget _whoSection(Who5Score score) => _summaryCard(
      Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Row(children: [
          const Expanded(
              child: Text('SKOR KESEJAHTERAAN',
                  style: TextStyle(
                      color: _summaryMuted, fontWeight: FontWeight.w800))),
          _AssessmentBadge(score.level, _severityColor(score.level)),
        ]),
        const SizedBox(height: 12),
        Row(crossAxisAlignment: CrossAxisAlignment.end, children: [
          Expanded(
              child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                Text.rich(TextSpan(children: [
                  TextSpan(
                      text: '${score.raw}',
                      style: const TextStyle(
                          color: _summaryInk,
                          fontSize: 36,
                          fontWeight: FontWeight.w900)),
                  const TextSpan(
                      text: ' / 25',
                      style: TextStyle(color: _summaryMuted, fontSize: 16)),
                ])),
                const Text('Skor mentah dalam 2 minggu terakhir',
                    style: TextStyle(color: _summaryMuted)),
              ])),
          const SizedBox(width: 10),
          Column(crossAxisAlignment: CrossAxisAlignment.end, children: [
            Text('${score.percent}%',
                style: const TextStyle(
                    color: _wellBeing,
                    fontSize: 27,
                    fontWeight: FontWeight.w900)),
            const Text('Persentase',
                style: TextStyle(color: _summaryMuted, fontSize: 12)),
          ]),
        ]),
        const SizedBox(height: 12),
        ClipRRect(
          borderRadius: BorderRadius.circular(8),
          child: ColoredBox(
            color: const Color(0xffeef1f6),
            child: SizedBox(
              height: 8,
              child: FractionallySizedBox(
                alignment: Alignment.centerLeft,
                widthFactor: (score.percent / 100).clamp(0.0, 1.0),
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(8),
                    gradient: LinearGradient(
                      colors: score.lowWellbeing
                          ? const [Color(0xffee4059), Color(0xffef990d)]
                          : const [Color(0xff0bb999), _wellBeing],
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
        const SizedBox(height: 7),
        const Row(mainAxisAlignment: MainAxisAlignment.spaceBetween, children: [
          Text('0%', style: TextStyle(color: _summaryMuted, fontSize: 12)),
          Flexible(
              child: Text('Batas Skrining (≤ 28%)',
                  textAlign: TextAlign.center,
                  style: TextStyle(
                      color: _red, fontSize: 12, fontWeight: FontWeight.w700))),
          Text('100%', style: TextStyle(color: _summaryMuted, fontSize: 12)),
        ]),
        const SizedBox(height: 12),
        Container(
          padding: const EdgeInsets.all(12),
          decoration: BoxDecoration(
              color: const Color(0xfff5f7fa),
              borderRadius: BorderRadius.circular(13)),
          child: const Text(
              'Skor ≤ 7 (28%) menunjukkan kesejahteraan sangat rendah. '
              'Disarankan skrining lanjutan dan konsultasi profesional.',
              style: TextStyle(color: _summaryMuted, height: 1.45)),
        ),
      ]),
    );

Widget _triageCard(AssessmentInterpretation interpretation) {
  final color = switch (interpretation.triageRank) {
    >= 2 => _red,
    1 => _amber,
    _ => _wellBeing,
  };
  return _summaryCard(
    color: Color.alphaBlend(color.withValues(alpha: .05), Colors.white),
    border: color.withValues(alpha: .15),
    Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      Row(children: [
        _AssessmentIcon(Icons.support_agent_rounded, color),
        const SizedBox(width: 8),
        Expanded(
            child: Text('Arahan Tindak Lanjut: ${interpretation.triageLabel}',
                style: TextStyle(color: color, fontWeight: FontWeight.w900))),
      ]),
      const SizedBox(height: 10),
      _summaryCard(
          Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Wrap(
            crossAxisAlignment: WrapCrossAlignment.center,
            spacing: 6,
            runSpacing: 5,
            children: [
              const Text('Dukungan Aturan Triage (CF)',
                  style: TextStyle(
                      color: _summaryInk, fontWeight: FontWeight.w800)),
              _AssessmentBadge(
                  '${interpretation.certaintyFactor.toStringAsFixed(2)} (${interpretation.certaintyPercent}%)',
                  color),
            ]),
        const SizedBox(height: 7),
        const Text(
            'CF adalah dukungan aturan model, bukan probabilitas diagnosis atau tingkat keparahan medis.',
            style: TextStyle(color: _summaryMuted)),
      ])),
      for (final reason in interpretation.reasons) ...[
        const SizedBox(height: 10),
        Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Icon(Icons.info_outline_rounded, size: 16, color: color),
          const SizedBox(width: 6),
          Expanded(child: Text(reason, style: TextStyle(color: color))),
        ]),
      ],
    ]),
  );
}

Widget _rangeGuide(String title, List<ScoreRangeRow> ranges) => Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(title,
            style: const TextStyle(
                color: _summaryInk, fontWeight: FontWeight.w800)),
        for (final range in ranges)
          Padding(
            padding: const EdgeInsets.only(top: 5),
            child: Text('${range.rangeLabel} • ${range.label}. ${range.advice}',
                style: const TextStyle(color: _summaryMuted, fontSize: 12)),
          ),
        const SizedBox(height: 10),
      ],
    );
