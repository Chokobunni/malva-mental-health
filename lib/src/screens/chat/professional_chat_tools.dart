import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../features/diagnosis/diagnosis_search_field.dart';
import '../../../features/diagnosis/diagnosis_summary.dart';
import '../../../features/diagnosis/icd10_service.dart';
import '../../models.dart';
import '../../platform/contracts/ports.dart';
import '../../platform/platform_providers.dart';
import '../../professional_role.dart';
import '../../providers/auth_providers.dart';
import '../../services/client_intent_id.dart';
import '../../services/malva_api_client.dart';
import '../../services/server_clock.dart';
import '../../theme.dart';
import '../../widgets/assessment_reference.dart';
import '../../widgets/friendly_error.dart';
import '../../widgets/therapy_library.dart';
import '../portal/prescription_wizard_screen.dart';

/// Professional actions remain scoped to the patient and live session supplied
/// by ChatScreen. The server rechecks session eligibility and consent on writes.
class ProfessionalChatTools extends ConsumerStatefulWidget {
  const ProfessionalChatTools({
    super.key,
    required this.apiClient,
    required this.session,
    required this.patientId,
    required this.sessionId,
    this.sessionEndsAt,
    required this.onMessage,
    this.openFiles = false,
  });

  final MalvaApiClient apiClient;
  final AuthSession session;
  final String patientId;
  final String sessionId;
  final DateTime? sessionEndsAt;
  final ValueChanged<BackendChatMessage> onMessage;
  final bool openFiles;

  @override
  ConsumerState<ProfessionalChatTools> createState() =>
      _ProfessionalChatToolsState();
}

class _ProfessionalChatToolsState extends ConsumerState<ProfessionalChatTools> {
  String? _section;
  bool _busy = false;
  Object? _error;
  Future<void> Function()? _retry;
  List<BackendGoal>? _goals;
  final _selectedGoals = <String>{};
  final _goalTitle = TextEditingController();
  final _goalTarget = TextEditingController(text: '3');
  final _insight = TextEditingController();
  final _diagnosisCatalog = Icd10Service();
  List<Icd10Diagnosis> _selectedDiagnoses = const [];
  bool _loadedCodedDiagnoses = false;
  String? _goalFingerprint, _goalIntent, _cardFingerprint, _cardIntent;
  BackendHealthRecord? _health;
  List<BackendMedication>? _medications;
  Object? _medicationError;
  Object? _healthError;
  Timer? _expiryTimer;
  bool _expired = false;
  String? _medicationFingerprint, _medicationIntent;
  bool _psychiatrist = false;
  bool _showMedicationEditor = false;
  final _medName = TextEditingController();
  final _medDosage = TextEditingController();
  final _medForm = TextEditingController(text: 'Tablet');
  final _medTime = TextEditingController(text: '08:00');
  final _medMeal = TextEditingController();
  final _medStock = TextEditingController(text: '0');
  final _medAlert = TextEditingController(text: '5');
  PickedFile? _file;
  String? _uploadIntent;

  bool _sameAccount(AuthSession? current) =>
      current != null &&
      current.role == widget.session.role &&
      current.identifier == widget.session.identifier &&
      current.backendUserId == widget.session.backendUserId;

  bool get _sessionOpen =>
      !_expired &&
      (widget.sessionEndsAt == null ||
          ServerClock.now().isBefore(widget.sessionEndsAt!));

  bool get _ownsAccount =>
      mounted && _sessionOpen && _sameAccount(ref.read(currentSessionProvider));

  @override
  void initState() {
    super.initState();
    if (widget.openFiles) _section = 'files';
    _scheduleExpiry();
  }

  @override
  void didUpdateWidget(covariant ProfessionalChatTools oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.sessionEndsAt != widget.sessionEndsAt) _scheduleExpiry();
  }

  void _scheduleExpiry() {
    _expiryTimer?.cancel();
    final end = widget.sessionEndsAt;
    _expired = end != null && !ServerClock.now().isBefore(end);
    if (end == null || _expired) return;
    _expiryTimer = Timer(end.difference(ServerClock.now()), () {
      if (!mounted) return;
      setState(() {
        _expired = true;
        _busy = false;
        _error = null;
        _retry = null;
      });
    });
  }

  String get _token {
    if (!_sessionOpen) throw const AuthFailure('Sesi berakhir.');
    final current = ref.read(currentSessionProvider);
    if (!_sameAccount(current)) {
      throw const AuthFailure(
          'Sesi telah berubah. Buka kembali chat dari akun aktif.');
    }
    final token = current?.accessToken;
    if (token == null || token.isEmpty)
      throw const AuthFailure('Sesi login berakhir. Silakan masuk kembali.');
    return token;
  }

  @override
  void dispose() {
    _expiryTimer?.cancel();
    for (final controller in [
      _goalTitle,
      _goalTarget,
      _insight,
      _medName,
      _medDosage,
      _medForm,
      _medTime,
      _medMeal,
      _medStock,
      _medAlert
    ]) {
      controller.dispose();
    }
    super.dispose();
  }

  Future<void> _run(Future<void> Function() action) async {
    if (_busy || !_ownsAccount) return;
    setState(() {
      _busy = true;
      _error = null;
      _retry = action;
    });
    try {
      await action();
    } on Object catch (error) {
      if (_ownsAccount) setState(() => _error = error);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  void _select(String section) {
    setState(() {
      _section = section;
      _error = null;
      _retry = null;
    });
    if (section == 'goals' || section == 'summary') {
      setState(() => _goals = null);
      _run(_loadGoals);
    } else if (section == 'health') {
      setState(() {
        _health = null;
        _medications = null;
        _medicationError = null;
        _psychiatrist = false;
      });
      _run(_loadHealth);
    }
  }

  Future<void> _loadGoals() async {
    final goals = await widget.apiClient
        .listGoals(accessToken: _token, patientId: widget.patientId);
    if (!_ownsAccount) return;
    setState(() {
      _goals = goals.where((goal) => goal.isActive).toList();
      _selectedGoals.removeWhere((id) => !_goals!.any((goal) => goal.id == id));
    });
  }

  Future<void> _loadHealth() async {
    await Future.wait([_loadDiagnosis(), _loadMedications()]);
  }

  Future<void> _loadDiagnosis() async {
    if (_ownsAccount)
      setState(() {
        _health = null;
        _healthError = null;
      });
    try {
      final record = await widget.apiClient
          .getHealthRecord(accessToken: _token, patientId: widget.patientId);
      final catalog = await _diagnosisCatalog.load();
      if (!_ownsAccount) return;
      setState(() {
        _health = record;
        _selectedDiagnoses =
            selectedDiagnosesFrom(record.diagnosisSummary, catalog);
        _loadedCodedDiagnoses = _selectedDiagnoses.isNotEmpty;
      });
    } on Object catch (error) {
      if (_ownsAccount) setState(() => _healthError = error);
    }
  }

  Future<void> _loadMedications() async {
    if (_ownsAccount) setState(() => _medicationError = null);
    try {
      final credentials =
          await widget.apiClient.getMyCredentials(accessToken: _token);
      final medications = await widget.apiClient
          .listMedications(accessToken: _token, patientId: widget.patientId);
      if (!_ownsAccount) return;
      setState(() {
        _psychiatrist = credentials != null &&
            isPsychiatristSpecialization(credentials.specialization) &&
            credentials.verificationStatus.toUpperCase() == 'VERIFIED';
        _medications = medications;
      });
    } on Object catch (error) {
      if (_ownsAccount)
        setState(() {
          _medicationError = error;
          _medications = null;
          _psychiatrist = false;
        });
    }
  }

  void _saveGoal() {
    final title = _goalTitle.text.trim();
    final target = int.tryParse(_goalTarget.text.trim());
    if (title.isEmpty || target == null || target < 1 || target > 7) {
      _invalid('Isi judul goal dan target 1–7 kali per minggu.');
      return;
    }
    final fingerprint = jsonEncode([title, target]);
    if (_goalFingerprint != fingerprint) {
      _goalFingerprint = fingerprint;
      _goalIntent = newClientIntentId();
    }
    final intent = _goalIntent!;
    _run(() async {
      final goal = await widget.apiClient.createGoal(
          accessToken: _token,
          patientId: widget.patientId,
          title: title,
          targetPerWeek: target,
          idempotencyKey: intent);
      if (!_ownsAccount) return;
      setState(() {
        _goals = [...?_goals?.where((item) => item.id != goal.id), goal];
        if (_selectedGoals.length < 20) _selectedGoals.add(goal.id);
        _goalTitle.clear();
        _goalFingerprint = null;
        _goalIntent = null;
      });
    });
  }

  void _sendCard(String kind, String text, Map<String, dynamic> metadata) {
    final fingerprint = jsonEncode([kind, text, metadata]);
    if (_cardFingerprint != fingerprint) {
      _cardFingerprint = fingerprint;
      _cardIntent = newClientIntentId();
    }
    final intent = _cardIntent!;
    _run(() async {
      final message = await widget.apiClient.sendChatMessage(
          accessToken: _token,
          recipientId: widget.patientId,
          text: text,
          kind: kind,
          metadata: metadata,
          clientMessageId: intent);
      if (!_ownsAccount) return;
      widget.onMessage(message);
      _cardFingerprint = null;
      _cardIntent = null;
      _notice('Pesan tersimpan di chat.');
      final navigator = Navigator.of(context);
      if (navigator.canPop()) navigator.pop();
    });
  }

  void _sendSummary() {
    final insight = _insight.text.trim();
    if ((_selectedGoals.isEmpty && insight.isEmpty) ||
        utf8.encode(insight).length > 2000) {
      _invalid(
          'Pilih goal atau isi insight singkat untuk pasien. Ringkas teks jika terlalu panjang.');
      return;
    }
    _sendCard('session_summary', 'Rangkuman sesi', {
      'session_id': widget.sessionId,
      'goal_ids': _selectedGoals.toList()..sort(),
      'insight': insight,
    });
  }

  void _notice(String text) {
    if (_ownsAccount)
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(text)));
  }

  void _invalid(String message) {
    setState(() {
      _error = AuthFailure(message);
      _retry = null;
    });
  }

  Future<void> _pickFile() async {
    await _run(() async {
      final file = await ref.read(filePickerProvider).pick('file');
      if (file == null || !_ownsAccount) return;
      final name = file.name.toLowerCase();
      const extensions = ['.jpg', '.jpeg', '.png', '.webp', '.pdf'];
      if (file.size == 0 ||
          file.size > 10 * 1024 * 1024 ||
          !extensions.any(name.endsWith)) {
        throw const AuthFailure(
            'Pilih gambar JPEG, PNG, WebP atau PDF, maksimal 10 MiB.');
      }
      setState(() {
        _file = file;
        _uploadIntent = newClientIntentId();
      });
    });
  }

  void _upload() {
    final file = _file;
    if (file == null) return;
    final intent = _uploadIntent!;
    _run(() async {
      final message = await widget.apiClient.uploadChatAttachment(
          accessToken: _token,
          recipientId: widget.patientId,
          file: file,
          clientMessageId: intent);
      if (!_ownsAccount) return;
      widget.onMessage(message);
      setState(() {
        _file = null;
        _uploadIntent = null;
      });
      _notice('Berkas tersimpan di chat.');
      final navigator = Navigator.of(context);
      if (navigator.canPop()) navigator.pop();
    });
  }

  Future<void> _editMedication(BackendMedication medication) async {
    if (!_ownsAccount || !_psychiatrist) return;
    BackendMedication? updated;
    final saved = await Navigator.of(context).push<bool>(MaterialPageRoute(
      builder: (_) => EPrescriptionFormScreen(
        session: widget.session,
        initialMedication: medication.toMedication(),
        onSaveMedication: (value) async {
          final reminder = value.reminders.firstOrNull;
          updated = await widget.apiClient.updateMedication(
            accessToken: _token,
            patientId: widget.patientId,
            medicationId: medication.id,
            name: value.name,
            dosage: value.dosage,
            form: value.form,
            reminderTime: reminder?.label ?? '',
            relationToMeal:
                reminder?.relationToMeal ?? medication.relationToMeal,
            currentStock: value.currentStock,
            preserveStock: value.currentStock == medication.currentStock &&
                value.form == medication.form,
            alertBelow: value.alertBelow,
            source: medication.source,
            schedule: value.schedule,
          );
        },
      ),
    ));
    if (saved != true || updated == null || !_ownsAccount) return;
    setState(() => _medications = [
          ...?_medications?.where((item) => item.id != medication.id),
          updated!,
        ]);
    _notice('Obat tersimpan.');
  }

  void _addMedication() {
    setState(() {
      _showMedicationEditor = true;
      _medName.clear();
      _medDosage.clear();
      _medForm.text = 'Tablet';
      _medTime.text = '08:00';
      _medMeal.clear();
      _medStock.text = '0';
      _medAlert.text = '5';
    });
  }

  void _saveMedication() {
    final stock = int.tryParse(_medStock.text),
        alert = int.tryParse(_medAlert.text);
    if (_medName.text.trim().isEmpty ||
        stock == null ||
        alert == null ||
        stock < 0 ||
        alert < 0) {
      _invalid('Isi nama obat serta stok dan batas pengingat yang valid.');
      return;
    }
    final name = _medName.text.trim(),
        dosage = _medDosage.text.trim(),
        form = _medForm.text.trim();
    final reminder = _medTime.text.trim(), meal = _medMeal.text.trim();
    final fingerprint =
        jsonEncode([name, dosage, form, reminder, meal, stock, alert]);
    if (_medicationFingerprint != fingerprint) {
      _medicationFingerprint = fingerprint;
      _medicationIntent = newClientIntentId();
    }
    final intent = _medicationIntent;
    _run(() async {
      final medication = await widget.apiClient.createMedication(
          accessToken: _token,
          patientId: widget.patientId,
          name: name,
          dosage: dosage,
          form: form,
          reminderTime: reminder,
          relationToMeal: meal,
          currentStock: stock,
          alertBelow: alert,
          source: 'Profesional',
          idempotencyKey: intent);
      if (!_ownsAccount) return;
      setState(() {
        _medications = [
          ...?_medications?.where((item) => item.id != medication.id),
          medication
        ];
        _showMedicationEditor = false;
        _medicationFingerprint = null;
        _medicationIntent = null;
      });
      _notice('Obat tersimpan.');
    });
  }

  Future<void> _deleteMedication(BackendMedication medication) async {
    final confirmed = await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
              title: const Text('Hapus obat?'),
              content: Text(medication.name),
              actions: [
                TextButton(
                    onPressed: () => Navigator.pop(context, false),
                    child: const Text('Batal')),
                FilledButton(
                    onPressed: () => Navigator.pop(context, true),
                    child: const Text('Hapus')),
              ],
            ));
    if (confirmed != true || !_ownsAccount) return;
    await _run(() async {
      await widget.apiClient.deleteMedication(
          accessToken: _token,
          patientId: widget.patientId,
          medicationId: medication.id);
      if (_ownsAccount)
        setState(() => _medications =
            _medications?.where((item) => item.id != medication.id).toList());
    });
  }

  @override
  Widget build(BuildContext context) {
    final current = ref.watch(currentSessionProvider);
    final allowed = _sessionOpen &&
        _sameAccount(current) &&
        widget.session.role == UserRole.professional &&
        widget.sessionId.isNotEmpty &&
        widget.patientId.isNotEmpty;
    final (title, subtitle) = switch (_section) {
      'goals' => ('Target / Kebiasaan', 'Lihat progres dan buat tujuan pasien'),
      'assessment' => ('Asesmen Klinis', 'Kirim instrumen skrining ke pasien'),
      'therapy' => (
          'Kirim Terapi Psikologis',
          'Pilih lembar kerja untuk diisi pasien'
        ),
      'health' => ('Isikan Profil Klinis', 'Kelola diagnosis dan resep pasien'),
      'files' => ('Berkas', 'Kirim gambar atau PDF ke chat'),
      'summary' => (
          'Rangkuman sesi',
          'Bagikan target dan insight untuk pasien'
        ),
      _ => ('Alat Sesi', 'Pilih tindakan atau instrumen untuk pasien'),
    };
    return PopScope(
      canPop: !_busy,
      child: ConstrainedBox(
        constraints: BoxConstraints(
          maxHeight: _section == null
              ? (MediaQuery.sizeOf(context).height * .70)
                  .clamp(0.0, 480.0)
                  .toDouble()
              : double.infinity,
        ),
        child: Material(
          color: const Color(0xfff5f6fa),
          borderRadius: const BorderRadius.vertical(top: Radius.circular(24)),
          clipBehavior: Clip.antiAlias,
          child: SafeArea(
            top: false,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Container(
                  color: Colors.white,
                  padding: const EdgeInsets.fromLTRB(16, 11, 16, 15),
                  child: Column(
                    children: [
                      Container(
                        width: 38,
                        height: 5,
                        decoration: BoxDecoration(
                            color: const Color(0xffcfd3d9),
                            borderRadius: BorderRadius.circular(10)),
                      ),
                      const SizedBox(height: 12),
                      Row(children: [
                        if (_section != null) ...[
                          _headerButton(Icons.chevron_left_rounded, 'Kembali',
                              () => _selectMenu()),
                          const SizedBox(width: 10),
                        ],
                        Expanded(
                            child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(title,
                                style: const TextStyle(
                                    color: MalvaColors.ink,
                                    fontSize: 21,
                                    fontWeight: FontWeight.w800)),
                            Text(subtitle,
                                style: const TextStyle(
                                    color: Color(0xff68727e), fontSize: 13)),
                          ],
                        )),
                        const SizedBox(width: 6),
                        _headerButton(Icons.close_rounded, 'Tutup',
                            () => Navigator.maybePop(context)),
                      ]),
                    ],
                  ),
                ),
                const Divider(height: 1, color: Color(0xffe6e9ee)),
                if (!allowed)
                  Padding(
                    padding: const EdgeInsets.all(24),
                    child: Text(_sessionOpen
                        ? 'Alat profesional hanya tersedia pada sesi aktif.'
                        : 'Sesi berakhir'),
                  )
                else
                  Flexible(
                    child: ListView(
                      shrinkWrap: true,
                      padding: const EdgeInsets.all(16),
                      children: [
                        if (_busy)
                          const Padding(
                              padding: EdgeInsets.only(bottom: 12),
                              child: LinearProgressIndicator()),
                        if (_error != null)
                          Padding(
                              padding: const EdgeInsets.only(bottom: 16),
                              child: FriendlyErrorCard(
                                  error: _error!,
                                  onRetry: () {
                                    if (_busy) return;
                                    final retry = _retry;
                                    if (retry != null) {
                                      _run(retry);
                                    } else {
                                      setState(() => _error = null);
                                    }
                                  })),
                        ...switch (_section) {
                          'goals' => _goalsPanel(false),
                          'assessment' => _assessmentPanel(),
                          'therapy' => _therapyPanel(),
                          'health' => _healthPanel(),
                          'files' => _filesPanel(),
                          'summary' => _goalsPanel(true),
                          _ => _menu(),
                        },
                      ],
                    ),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  void _selectMenu() {
    setState(() {
      _section = null;
      _error = null;
      _retry = null;
    });
  }

  Widget _headerButton(IconData icon, String label, VoidCallback onPressed) =>
      IconButton.filledTonal(
        tooltip: label,
        onPressed: _busy ? null : onPressed,
        style: IconButton.styleFrom(
          backgroundColor: const Color(0xfff1f2f4),
          foregroundColor: const Color(0xff596370),
        ),
        icon: Icon(icon),
      );

  List<Widget> _menu() => [
        for (final item in const [
          (
            'assessment',
            'Asesmen',
            'Kirim permintaan skrining, DASS-21, atau WHO-5',
            Icons.assignment_outlined,
            Color(0xff5146bd)
          ),
          (
            'therapy',
            'Terapi Psikologis',
            'Kirim lembar kerja CBT, DBT, atau latihan relaksasi',
            Icons.lightbulb_outline_rounded,
            Color(0xff8036bd)
          ),
          (
            'health',
            'Isikan Profil Klinis',
            'Kelola diagnosis ICD-10 dan terbitkan resep obat',
            Icons.badge_outlined,
            Color(0xffab2ab1)
          ),
          (
            'summary',
            'Rangkuman sesi',
            'Bagikan target dan insight untuk pasien',
            Icons.description_outlined,
            Color(0xff07836b)
          ),
          (
            'goals',
            'Target / Kebiasaan',
            'Lihat progres dan buat tujuan pasien',
            Icons.task_alt,
            MalvaColors.seed
          ),
          (
            'files',
            'Berkas',
            'Kirim gambar atau PDF ke chat',
            Icons.attach_file,
            MalvaColors.seed
          ),
        ])
          _toolRow(
            key: Key('tool-${item.$1}'),
            icon: Container(
              width: 43,
              height: 43,
              decoration: BoxDecoration(
                color: item.$5.withValues(alpha: .10),
                borderRadius: BorderRadius.circular(13),
              ),
              child: Icon(item.$4, color: item.$5, size: 22),
            ),
            title: item.$2,
            subtitle: item.$3,
            onTap: _busy ? null : () => _select(item.$1),
          ),
      ];

  List<Widget> _goalsPanel(bool summary) {
    if (_goals == null) return [];
    return [
      Text(
          summary
              ? 'Pilih target untuk rangkuman'
              : 'Target dan progres pasien',
          style: Theme.of(context).textTheme.titleMedium),
      if (_goals!.isEmpty)
        const Padding(
            padding: EdgeInsets.symmetric(vertical: 12),
            child: Text('Belum ada goal aktif.')),
      for (final goal in _goals!)
        CheckboxListTile(
            contentPadding: EdgeInsets.zero,
            key: Key('select-goal-${goal.id}'),
            value: _selectedGoals.contains(goal.id),
            title: Text(goal.title),
            subtitle: Text(
                '${goal.doneThisWeek}/${goal.targetPerWeek} kali minggu ini'),
            onChanged: _busy
                ? null
                : (selected) => setState(() {
                      if (selected == true && _selectedGoals.length < 20) {
                        _selectedGoals.add(goal.id);
                      } else {
                        _selectedGoals.remove(goal.id);
                      }
                    })),
      const SizedBox(height: 12),
      TextField(
          key: const Key('new-goal-title'),
          controller: _goalTitle,
          enabled: !_busy,
          maxLength: 200,
          decoration: const InputDecoration(labelText: 'Goal baru')),
      const SizedBox(height: 8),
      TextField(
          key: const Key('new-goal-target'),
          controller: _goalTarget,
          enabled: !_busy,
          keyboardType: TextInputType.number,
          decoration:
              const InputDecoration(labelText: 'Target per minggu (1–7)')),
      const SizedBox(height: 8),
      OutlinedButton.icon(
          key: const Key('save-goal'),
          onPressed: _busy ? null : _saveGoal,
          icon: const Icon(Icons.add),
          label: const Text('Simpan goal')),
      if (summary) ...[
        const SizedBox(height: 16),
        TextField(
            key: const Key('summary-insight'),
            controller: _insight,
            enabled: !_busy,
            maxLines: 4,
            maxLength: 2000,
            decoration:
                const InputDecoration(labelText: 'Insight untuk pasien')),
        const SizedBox(height: 12),
        FilledButton(
            key: const Key('send-summary'),
            onPressed: _busy ? null : _sendSummary,
            child: const Text('Kirim rangkuman')),
      ] else ...[
        const SizedBox(height: 12),
        FilledButton(
            onPressed: _busy || _selectedGoals.isEmpty
                ? null
                : () => _sendCard('goals', 'Target untuk pasien', {
                      'session_id': widget.sessionId,
                      'goal_ids': _selectedGoals.toList()..sort()
                    }),
            child: const Text('Bagikan target')),
      ],
    ];
  }

  List<Widget> _assessmentPanel() => [
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            Flexible(
                child: Text('Pilih Skrining',
                    style: Theme.of(context)
                        .textTheme
                        .titleMedium
                        ?.copyWith(fontWeight: FontWeight.w800))),
            const SizedBox(width: 8),
            Text('${AssessmentInstrument.values.length} Tersedia',
                style: const TextStyle(color: Color(0xff68727e))),
          ],
        ),
        const SizedBox(height: 12),
        for (final instrument in AssessmentInstrument.values) ...[
          AssessmentChoiceCard(
            key: Key('send-assessment-${instrument.id}'),
            instrument: instrument,
            onTap: _busy
                ? null
                : () => _sendCard(
                      'assessment_request',
                      'Permintaan asesmen',
                      {
                        'session_id': widget.sessionId,
                        'module_id': instrument.id
                      },
                    ),
          ),
          const SizedBox(height: 10),
        ],
      ];

  List<Widget> _therapyPanel() => [
        for (final (category, description) in const [
          ('CBT', 'Cognitive Behavioral'),
          ('DBT', 'Dialectical Behavior'),
          ('Relaksasi', 'Ketenangan Diri'),
          ('Psikoedukasi', 'Pemahaman Psikologis'),
        ]) ...[
          Padding(
            padding: const EdgeInsets.fromLTRB(4, 4, 4, 10),
            child: Wrap(
              spacing: 8,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                Text(category.toUpperCase(),
                    style: const TextStyle(
                        color: Color(0xff68727e), fontWeight: FontWeight.w800)),
                DecoratedBox(
                  decoration: BoxDecoration(
                    color: category == 'CBT'
                        ? const Color(0xfff2e6fa)
                        : const Color(0xffd5f8e9),
                    borderRadius: BorderRadius.circular(8),
                  ),
                  child: Padding(
                    padding:
                        const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                    child: Text(description,
                        style: TextStyle(
                            color: category == 'CBT'
                                ? const Color(0xff762b9e)
                                : const Color(0xff116d57),
                            fontWeight: FontWeight.w700)),
                  ),
                ),
              ],
            ),
          ),
          for (final module
              in allTherapyModules.where((m) => m.category == category))
            _toolRow(
              key: Key('send-therapy-${module.id}'),
              icon: TherapyModuleIcon(module: module, size: 42),
              title: module.title,
              subtitle: _therapyRequestSubtitle(module.id),
              send: true,
              onTap: _busy
                  ? null
                  : () => _sendCard(
                        'therapy_request',
                        'Permintaan terapi psikologis',
                        {
                          'session_id': widget.sessionId,
                          'module_id': module.id
                        },
                      ),
            ),
        ],
      ];

  Widget _toolRow({
    required Key key,
    required Widget icon,
    required String title,
    required String subtitle,
    required VoidCallback? onTap,
    bool send = false,
  }) =>
      Padding(
        padding: const EdgeInsets.only(bottom: 10),
        child: Material(
          color: Colors.white,
          shape: RoundedRectangleBorder(
            side: const BorderSide(color: Color(0xffedf0f3)),
            borderRadius: BorderRadius.circular(17),
          ),
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            key: send ? null : key,
            onTap: send ? null : onTap,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 12),
              child: Row(
                children: [
                  icon,
                  const SizedBox(width: 12),
                  Expanded(
                      child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(title,
                          style: const TextStyle(
                              color: MalvaColors.ink,
                              fontSize: 15,
                              fontWeight: FontWeight.w800)),
                      const SizedBox(height: 3),
                      Text(subtitle,
                          style: const TextStyle(
                              color: Color(0xff68727e),
                              fontSize: 13,
                              height: 1.35)),
                    ],
                  )),
                  const SizedBox(width: 6),
                  if (send)
                    TextButton(
                      key: key,
                      onPressed: onTap,
                      style: TextButton.styleFrom(
                        backgroundColor: const Color(0xfff8f1fc),
                        foregroundColor: const Color(0xff7b2ba7),
                        padding: const EdgeInsets.symmetric(horizontal: 9),
                        shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(10)),
                      ),
                      child: const Text('Kirim'),
                    )
                  else
                    const Icon(Icons.chevron_right_rounded,
                        color: Color(0xff98a4b0)),
                ],
              ),
            ),
          ),
        ),
      );

  String _therapyRequestSubtitle(String id) => switch (id) {
        'abcde' => 'Analisis pemicu, keyakinan, & konsekuensi',
        'thinking_traps' => 'Deteksi pola pikir bias & overthinking',
        'behavioral_activation' =>
          'Susun langkah kecil untuk rutinitas positif',
        'grounding' => 'Kembali fokus ke saat ini melalui 5 indra',
        'tipp' => 'Redakan lonjakan emosi lewat respons fisik',
        'breathing' => 'Latihan pernapasan dengan ritme 4–2–6',
        'pmr' => 'Lepaskan ketegangan fisik secara bertahap',
        _ => 'Pahami kondisi psikologis dengan panduan terstruktur',
      };

  List<Widget> _filesPanel() => [
        const Text('Gambar JPEG, PNG, WebP atau PDF, maksimal 10 MiB.'),
        const SizedBox(height: 12),
        OutlinedButton.icon(
            key: const Key('pick-chat-file'),
            onPressed: _busy ? null : _pickFile,
            icon: const Icon(Icons.attach_file),
            label: const Text('Pilih berkas')),
        if (_file != null) ...[
          Padding(
              padding: const EdgeInsets.symmetric(vertical: 12),
              child:
                  Text('${_file!.name} • ${(_file!.size / 1024).ceil()} KiB')),
          FilledButton(
              key: const Key('upload-chat-file'),
              onPressed: _busy ? null : _upload,
              child: const Text('Kirim berkas')),
        ],
      ];

  List<Widget> _healthPanel() {
    final original = _health?.diagnosisSummary ?? '';
    final summary = diagnosisSummaryFor(_selectedDiagnoses);
    final canSave = !_busy &&
        summary != original &&
        (_selectedDiagnoses.isNotEmpty ||
            original.trim().isEmpty ||
            _loadedCodedDiagnoses);
    return [
      if (_healthError != null)
        FriendlyErrorCard(
            error: _healthError!,
            onRetry: () {
              if (!_busy) _run(_loadDiagnosis);
            }),
      if (_health != null) ...[
        if (original.isNotEmpty && !_loadedCodedDiagnoses) ...[
          const Text('Diagnosis sebelumnya',
              style: TextStyle(fontWeight: FontWeight.w700)),
          Text(original),
          const SizedBox(height: 12),
        ],
        DiagnosisSearchField(
            key: const Key('diagnosis-summary'),
            service: _diagnosisCatalog,
            selected: _selectedDiagnoses,
            enabled: !_busy,
            onChanged: (value) => setState(() => _selectedDiagnoses = value)),
        const SizedBox(height: 12),
        FilledButton(
            key: const Key('save-diagnosis'),
            onPressed: !canSave
                ? null
                : () {
                    _run(() async {
                      if (utf8.encode(summary).length > 2000) {
                        _notice('Diagnosis melebihi batas 2.000 byte.');
                        return;
                      }
                      final record = await widget.apiClient
                          .updateHealthRecordDiagnosis(
                              accessToken: _token,
                              patientId: widget.patientId,
                              diagnosisSummary: summary);
                      if (_ownsAccount) {
                        setState(() {
                          _health = record;
                          _loadedCodedDiagnoses = _selectedDiagnoses.isNotEmpty;
                        });
                        _notice('Diagnosis tersimpan.');
                      }
                    });
                  },
            child: const Text('Simpan diagnosis')),
      ],
      const SizedBox(height: 20),
      Text('Obat pasien', style: Theme.of(context).textTheme.titleMedium),
      if (_medicationError != null)
        FriendlyErrorCard(
            error: _medicationError!,
            onRetry: () {
              if (!_busy) _run(_loadMedications);
            }),
      if (!_psychiatrist)
        const Padding(
            padding: EdgeInsets.symmetric(vertical: 12),
            child: Text(
                'Pengelolaan obat hanya tersedia untuk psikiater terverifikasi.')),
      for (final medication in _medications ?? <BackendMedication>[])
        Card(
            child: ListTile(
          title: Text(medication.name),
          subtitle: Text('${medication.dosage} • ${medication.reminderTime}'),
          trailing: !_psychiatrist
              ? null
              : Row(mainAxisSize: MainAxisSize.min, children: [
                  IconButton(
                      key: Key('edit-medication-${medication.id}'),
                      tooltip: 'Ubah obat',
                      onPressed:
                          _busy ? null : () => _editMedication(medication),
                      icon: const Icon(Icons.edit_outlined)),
                  IconButton(
                      key: Key('delete-medication-${medication.id}'),
                      tooltip: 'Hapus obat',
                      onPressed:
                          _busy ? null : () => _deleteMedication(medication),
                      icon: const Icon(Icons.delete_outline)),
                ]),
        )),
      if (_psychiatrist)
        OutlinedButton.icon(
            key: const Key('add-medication'),
            onPressed: _busy ? null : _addMedication,
            icon: const Icon(Icons.add),
            label: const Text('Tambah obat')),
      if (_psychiatrist && _showMedicationEditor) ...[
        for (final field in [
          ('medication-name', 'Nama obat', _medName),
          ('medication-dosage', 'Dosis', _medDosage),
          ('medication-form', 'Bentuk', _medForm),
          ('medication-time', 'Jam minum (WIB)', _medTime),
          ('medication-meal', 'Kaitan makan', _medMeal),
          ('medication-stock', 'Stok', _medStock),
          ('medication-alert', 'Batas pengingat stok', _medAlert),
        ])
          Padding(
              padding: const EdgeInsets.only(top: 10),
              child: TextField(
                  key: Key(field.$1),
                  controller: field.$3,
                  enabled: !_busy,
                  decoration: InputDecoration(labelText: field.$2))),
        const SizedBox(height: 12),
        FilledButton(
            key: const Key('save-medication'),
            onPressed: _busy ? null : _saveMedication,
            child: const Text('Simpan obat')),
        TextButton(
            onPressed: _busy
                ? null
                : () => setState(() => _showMedicationEditor = false),
            child: const Text('Batal')),
      ],
    ];
  }
}
