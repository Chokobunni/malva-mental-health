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
import '../../widgets/clinical_profile_cards.dart';
import '../../widgets/friendly_error.dart';
import '../../widgets/therapy_library.dart';
import '../portal/e_prescription_screen.dart';
import '../portal/prescription_widgets.dart';

/// Professional actions remain scoped to the patient and live session supplied
/// by ChatScreen. The server rechecks session eligibility and consent on writes.
class ProfessionalChatTools extends ConsumerStatefulWidget {
  const ProfessionalChatTools({
    super.key,
    required this.apiClient,
    required this.session,
    required this.patientId,
    this.patientName = 'Pasien terhubung',
    required this.sessionId,
    this.sessionEndsAt,
    required this.onMessage,
    this.onOpenSessionNotes,
    this.summaryOnly = false,
    this.openFiles = false,
  });

  final MalvaApiClient apiClient;
  final AuthSession session;
  final String patientId;
  final String patientName;
  final String sessionId;
  final DateTime? sessionEndsAt;
  final ValueChanged<BackendChatMessage> onMessage;
  final bool openFiles;
  final VoidCallback? onOpenSessionNotes;
  final bool summaryOnly;

  @override
  ConsumerState<ProfessionalChatTools> createState() =>
      _ProfessionalChatToolsState();
}

class _ProfessionalChatToolsState extends ConsumerState<ProfessionalChatTools> {
  String? _section;
  bool _busy = false;
  Object? _error;
  Future<void> Function()? _retry;
  final _diagnosisCatalog = Icd10Service();
  List<Icd10Diagnosis> _selectedDiagnoses = const [];
  bool _loadedCodedDiagnoses = false;
  bool _showDiagnosisEditor = false;
  String? _cardFingerprint, _cardIntent;
  BackendHealthRecord? _health;
  List<BackendMedication>? _medications;
  List<BackendEPrescription> _prescriptions = const [];
  Object? _prescriptionError;
  Object? _medicationError;
  Object? _healthError;
  Timer? _expiryTimer;
  bool _expired = false;
  bool _psychiatrist = false;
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
    for (final controller in []) {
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
    if (section == 'health') {
      setState(() {
        _health = null;
        _showDiagnosisEditor = false;
        _medications = null;
        _prescriptions = const [];
        _prescriptionError = null;
        _medicationError = null;
        _psychiatrist = false;
      });
      _run(_loadHealth);
    }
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
      await _loadPrescriptions();
    } on Object catch (error) {
      if (_ownsAccount)
        setState(() {
          _medicationError = error;
          _medications = null;
          _prescriptions = const [];
          _prescriptionError = null;
          _psychiatrist = false;
        });
    }
  }

  Future<void> _loadPrescriptions() async {
    if (!_ownsAccount || _medications == null) return;
    setState(() => _prescriptionError = null);
    try {
      final prescriptions =
          await widget.apiClient.listEPrescriptions(accessToken: _token);
      if (!_ownsAccount) return;
      setState(() => _prescriptions = prescriptions
          .where((rx) =>
              rx.patientId == widget.patientId &&
              rx.professionalId == widget.session.backendUserId &&
              rx.status == 'issued')
          .toList());
    } on Object catch (error) {
      if (_ownsAccount) {
        setState(() {
          _prescriptions = const [];
          _prescriptionError = error;
        });
      }
    }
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

  void _notice(String text) {
    if (_ownsAccount)
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(text)));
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

  Future<void> _editMedication([BackendMedication? medication]) async {
    if (!_ownsAccount || !_psychiatrist) return;
    final intent = newClientIntentId();
    BackendMedication? updated;
    final saved = await Navigator.of(context).push<bool>(MaterialPageRoute(
      builder: (_) => EPrescriptionFormScreen(
        session: widget.session,
        initialMedication: medication?.toMedication(),
        preselectedPatientId: widget.patientId,
        preselectedPatientName: widget.patientName,
        lockPatient: true,
        onSaveMedication: (value) async {
          final reminder = value.reminders.firstOrNull;
          if (medication == null) {
            updated = await widget.apiClient.createMedication(
              accessToken: _token,
              patientId: widget.patientId,
              sessionId: widget.sessionId,
              idempotencyKey: intent,
              name: value.name,
              dosage: value.dosage,
              form: value.form,
              reminderTime: reminder?.label ?? '',
              relationToMeal: reminder?.relationToMeal ?? '',
              currentStock: value.currentStock,
              alertBelow: value.alertBelow,
              source: 'Profesional',
              schedule: value.schedule,
            );
            return;
          }
          updated = await widget.apiClient.updateMedication(
            accessToken: _token,
            patientId: widget.patientId,
            sessionId: widget.sessionId,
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
          ...?_medications?.where((item) => item.id != updated!.id),
          updated!,
        ]);
    _notice('Obat tersimpan.');
  }

  Future<void> _openPrescription(
      [BackendEPrescription? rx, bool edit = false]) async {
    if (!_ownsAccount) return;
    await Navigator.of(context).push<Object?>(MaterialPageRoute(
      builder: (_) => rx == null
          ? EPrescriptionDraftScreen(
              session: widget.session,
              apiClient: widget.apiClient,
              preselectedPatientId: widget.patientId,
              preselectedPatientName: widget.patientName,
              canWritePrescription: () => _ownsAccount && _psychiatrist,
            )
          : edit && rx.items.length == 1
              ? EPrescriptionFormScreen(
                  session: widget.session,
                  apiClient: widget.apiClient,
                  prescription: rx,
                  canWritePrescription: () => _ownsAccount && _psychiatrist,
                )
              : EPrescriptionDetailScreen(
                  session: widget.session,
                  apiClient: widget.apiClient,
                  prescriptionId: rx.id,
                  patientName: widget.patientName,
                  initial: rx,
                  canWritePrescription: () => _ownsAccount && _psychiatrist,
                ),
    ));
    if (_ownsAccount) await _run(_loadMedications);
  }

  Future<void> _deletePrescription(BackendEPrescription rx) async {
    if (!_psychiatrist || !await confirmPrescriptionDelete(context)) return;
    await _run(() async {
      await widget.apiClient.deleteEPrescription(
        accessToken: _token,
        prescriptionId: rx.id,
      );
      await _loadMedications();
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
    final clinical = _section == 'health';
    final allowed = _sessionOpen &&
        _sameAccount(current) &&
        widget.session.role == UserRole.professional &&
        widget.sessionId.isNotEmpty &&
        widget.patientId.isNotEmpty;
    final (title, subtitle) = switch (_section) {
      'assessment' => ('Asesmen Klinis', 'Kirim instrumen skrining ke pasien'),
      'therapy' => (
          'Kirim Terapi Psikologis',
          'Pilih lembar kerja untuk diisi pasien'
        ),
      'health' => ('Isikan Profil Klinis', 'Kelola diagnosis dan resep pasien'),
      'files' => ('Berkas', 'Kirim gambar atau PDF ke chat'),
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
          color: clinical ? const Color(0xfff6f6f8) : const Color(0xfff5f6fa),
          borderRadius: const BorderRadius.vertical(top: Radius.circular(24)),
          clipBehavior: Clip.antiAlias,
          child: SafeArea(
            top: false,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Container(
                  color: clinical ? const Color(0xff8630a0) : Colors.white,
                  padding: const EdgeInsets.fromLTRB(16, 11, 16, 15),
                  child: Column(
                    children: [
                      Container(
                        width: 38,
                        height: 5,
                        decoration: BoxDecoration(
                            color: clinical
                                ? Colors.white38
                                : const Color(0xffcfd3d9),
                            borderRadius: BorderRadius.circular(10)),
                      ),
                      const SizedBox(height: 12),
                      Row(children: [
                        if (_section != null) ...[
                          _headerButton(
                              clinical
                                  ? Icons.arrow_back_rounded
                                  : Icons.chevron_left_rounded,
                              'Kembali',
                              () => _selectMenu(),
                              clinical: clinical),
                          const SizedBox(width: 10),
                        ],
                        Expanded(
                            child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(title,
                                style: TextStyle(
                                    color: clinical
                                        ? Colors.white
                                        : MalvaColors.ink,
                                    fontSize: 21,
                                    fontWeight: FontWeight.w800)),
                            Text(subtitle,
                                style: TextStyle(
                                    color: clinical
                                        ? Colors.white.withValues(alpha: .86)
                                        : const Color(0xff68727e),
                                    fontSize: 13)),
                          ],
                        )),
                        const SizedBox(width: 6),
                        _headerButton(Icons.close_rounded, 'Tutup',
                            () => Navigator.maybePop(context),
                            clinical: clinical),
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
                    fit: clinical ? FlexFit.tight : FlexFit.loose,
                    child: ListView(
                      shrinkWrap: !clinical,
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
                          'assessment' => _assessmentPanel(),
                          'therapy' => _therapyPanel(),
                          'health' => _healthPanel(),
                          'files' => _filesPanel(),
                          _ => _menu(),
                        },
                      ],
                    ),
                  ),
                if (allowed && clinical && _psychiatrist)
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 6, 16, 8),
                    child: DecoratedBox(
                      decoration: const ShapeDecoration(
                        shape: StadiumBorder(),
                        gradient: LinearGradient(
                            colors: [Color(0xff681d89), Color(0xff9229dd)]),
                      ),
                      child: FilledButton.icon(
                        key: const Key('add-medication'),
                        onPressed: _busy ? null : _openPrescription,
                        style: FilledButton.styleFrom(
                          backgroundColor: Colors.transparent,
                          foregroundColor: Colors.white,
                          minimumSize: const Size.fromHeight(49),
                        ),
                        icon: const Icon(Icons.add),
                        label: const Text('Tambah Obat',
                            style: TextStyle(fontWeight: FontWeight.w800)),
                      ),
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

  Widget _headerButton(IconData icon, String label, VoidCallback onPressed,
          {bool clinical = false}) =>
      IconButton.filledTonal(
        tooltip: label,
        onPressed: _busy ? null : onPressed,
        style: IconButton.styleFrom(
          backgroundColor: clinical
              ? Colors.white.withValues(alpha: .15)
              : const Color(0xfff1f2f4),
          foregroundColor: clinical ? Colors.white : const Color(0xff596370),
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
            'Tulis dan bagikan catatan sesi kepada pasien',
            Icons.description_outlined,
            Color(0xff07836b)
          ),
          (
            'files',
            'Berkas',
            'Kirim gambar atau PDF ke chat',
            Icons.attach_file,
            MalvaColors.seed
          ),
        ])
          if (!widget.summaryOnly || item.$1 == 'summary')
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
              onTap: _busy
                  ? null
                  : item.$1 == 'summary'
                      ? widget.onOpenSessionNotes
                      : () => _select(item.$1),
            ),
      ];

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
    final record = _health;
    final linked = {
      for (final rx in _prescriptions)
        for (final item in rx.items) item.medicationId,
    };
    return [
      ClinicalProfileSection(
        title: 'Diagnosis Klinis (ICD-10)',
        art: 'diagnosis',
        action: record == null
            ? null
            : TextButton(
                key: const Key('open-diagnosis-editor'),
                onPressed: _busy
                    ? null
                    : () => setState(() => _showDiagnosisEditor = true),
                child: const Text('+ Isi diagnosis'),
              ),
        children: [
          if (_healthError case final error?)
            FriendlyErrorCard(
                error: error, onRetry: () => _run(_loadDiagnosis)),
          if (record != null && record.diagnosisSummary.trim().isNotEmpty)
            ClinicalDiagnosisCard(
              record: record,
              stacked: true,
              onEdit: _busy
                  ? null
                  : () => setState(() => _showDiagnosisEditor = true),
            ),
          if (_showDiagnosisEditor && record != null)
            ..._diagnosisEditor(record),
        ],
      ),
      const SizedBox(height: 20),
      Text('Obat pasien', style: Theme.of(context).textTheme.titleMedium),
      if (_psychiatrist && _medications != null)
        Align(
          alignment: Alignment.centerRight,
          child: TextButton.icon(
            onPressed: _busy ? null : () => _editMedication(),
            icon: const Icon(Icons.add),
            label: const Text('Tambah obat'),
          ),
        ),
      const SizedBox(height: 12),
      if (_medicationError case final error?)
        FriendlyErrorCard(error: error, onRetry: () => _run(_loadMedications)),
      if (_prescriptionError case final error?)
        FriendlyErrorCard(
            error: error, onRetry: () => _run(_loadPrescriptions)),
      if (_medications != null && !_psychiatrist)
        const Padding(
            padding: EdgeInsets.symmetric(vertical: 12),
            child: Text(
                'Pengelolaan obat hanya tersedia untuk psikiater terverifikasi.')),
      for (final rx in _prescriptions)
        Padding(
          padding: const EdgeInsets.only(bottom: 12),
          child: ClinicalPrescriptionCard(
            rx: rx,
            patientName: widget.patientName,
            onDetail: _busy ? null : () => _openPrescription(rx),
            onEdit: !_busy && _psychiatrist && rx.items.length == 1
                ? () {
                    final med = _medications
                        ?.where((med) => med.id == rx.items.single.medicationId)
                        .firstOrNull;
                    if (med != null) _editMedication(med);
                  }
                : null,
            onDelete:
                !_busy && _psychiatrist ? () => _deletePrescription(rx) : null,
          ),
        ),
      for (final medication in _medications ?? <BackendMedication>[])
        if (!linked.contains(medication.id))
          Padding(
            padding: const EdgeInsets.only(bottom: 12),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                ClinicalMedicationCard(med: medication),
                if (_psychiatrist)
                  Row(mainAxisAlignment: MainAxisAlignment.end, children: [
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
              ],
            ),
          ),
    ];
  }

  List<Widget> _diagnosisEditor(BackendHealthRecord record) {
    final original = record.diagnosisSummary;
    final summary = diagnosisSummaryFor(_selectedDiagnoses);
    final canSave = !_busy &&
        summary != original &&
        (_selectedDiagnoses.isNotEmpty ||
            original.trim().isEmpty ||
            _loadedCodedDiagnoses);
    return [
      const SizedBox(height: 12),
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
              : () => _run(() async {
                    if (utf8.encode(summary).length > 2000) {
                      _notice('Diagnosis melebihi batas 2.000 byte.');
                      return;
                    }
                    final record = await widget.apiClient
                        .updateHealthRecordDiagnosis(
                            accessToken: _token,
                            patientId: widget.patientId,
                            sessionId: widget.sessionId,
                            diagnosisSummary: summary);
                    if (!_ownsAccount) return;
                    setState(() {
                      _health = record;
                      _loadedCodedDiagnoses = _selectedDiagnoses.isNotEmpty;
                      _showDiagnosisEditor = false;
                    });
                    _notice('Diagnosis tersimpan.');
                  }),
          child: const Text('Simpan diagnosis')),
    ];
  }
}
