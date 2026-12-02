import 'dart:async';
import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../models.dart';
import '../models/goal_details.dart';
import '../providers/providers.dart';
import '../services/malva_api_client.dart';
import '../services/client_intent_id.dart';
import '../professional_role.dart';
import 'goals/goal_editor.dart';
import 'goals/goal_reference_widgets.dart';
import 'portal/prescription_wizard_screen.dart';
import '../time/wib.dart';
import '../widgets/friendly_error.dart';
import '../widgets/account_avatar.dart';
import '../widgets/professional_avatar.dart';

const sessionNoteSections = [
  'Keluhan Utama',
  'Asesmen & Evaluasi Klinis',
  'Rekomendasi Praktis',
  'Rencana Terapi & Tindak Lanjut',
  'Target Sesi Berikutnya',
  'Resep Elektronik',
  'Target & Kebiasaan Terapi'
];
const _draftMarker = '\n\n[MALVA_DRAF_SESI_V1]\n';

String formatSessionNotes(List<String> values) => [
      for (var i = 0; i < sessionNoteSections.length; i++)
        if (i < values.length && values[i].trim().isNotEmpty)
          '${sessionNoteSections[i]}\n${values[i].trim()}'
    ].join('\n\n');
List<String> parseSessionNotes(String text) {
  final values = List.filled(sessionNoteSections.length, '');
  if (!sessionNoteSections
      .any((h) => text.startsWith('$h\n') || text.contains('\n\n$h\n'))) {
    values[0] = text;
    return values;
  }
  for (var i = 0; i < sessionNoteSections.length; i++) {
    final header = '${sessionNoteSections[i]}\n';
    final start = text.indexOf(header);
    if (start < 0) continue;
    var end = text.length;
    for (final h in sessionNoteSections) {
      final next = text.indexOf('\n\n$h\n', start + header.length);
      if (next >= 0 && next < end) end = next;
    }
    values[i] = text.substring(start + header.length, end).trim();
  }
  return values;
}

/// Uses existing shared-summary and professional-only private-note contracts.
class ProfessionalSessionNotesScreen extends ConsumerStatefulWidget {
  static final _openEditors = <(String, String), int>{};

  static bool isOpenFor(BackendCareSession session) =>
      _openEditors.containsKey((session.professionalId, session.id));

  const ProfessionalSessionNotesScreen(
      {super.key,
      required this.session,
      this.accessToken,
      this.apiClient,
      this.packageLabel});
  final BackendCareSession session;
  final String? packageLabel;
  final String? accessToken;
  final MalvaApiClient? apiClient;
  @override
  ConsumerState<ProfessionalSessionNotesScreen> createState() =>
      _ProfessionalSessionNotesScreenState();
}

class _ProfessionalSessionNotesScreenState
    extends ConsumerState<ProfessionalSessionNotesScreen> {
  late List<TextEditingController> _fields;
  late TextEditingController _private;
  late final String _initialSummary;
  String _restoredDraftData = '';
  bool _busy = false;
  bool _restoredDraft = false;
  late final List<TextEditingController> _recommendations;
  String? _ownerId;
  bool _ownerChanged = false;
  Timer? _notesWindowTimer;
  late BackendCareSession _editingSession;
  bool _refreshingSession = false;
  List<BackendGoal> _patientGoals = [];
  List<BackendMedication> _patientMedications = [];
  bool _canPrescribe = false;
  final _medicationDrafts = <String, BackendMedication>{};
  String? _saveIntent;
  @override
  void initState() {
    super.initState();
    ProfessionalSessionNotesScreen._openEditors.update(
      (widget.session.professionalId, widget.session.id),
      (count) => count + 1,
      ifAbsent: () => 1,
    );
    _editingSession = widget.session;
    _ownerId = ref.read(currentSessionProvider)?.backendUserId;
    var values = parseSessionNotes(widget.session.summaryForPatient);
    var private = widget.session.privateNote;
    final marker = private.lastIndexOf(_draftMarker);
    if (marker >= 0) {
      try {
        final draft =
            jsonDecode(private.substring(marker + _draftMarker.length));
        if (draft is List &&
            (draft.length == 5 || draft.length == sessionNoteSections.length) &&
            draft.every((v) => v is String)) {
          values = List<String>.of(draft.cast<String>());
          if (values.length == 5) values.addAll(['', '']);
          _restoredDraftData = private.substring(marker);
          private = private.substring(0, marker);
          _restoredDraft = true;
        }
      } catch (_) {/* Preserve unrecognized legacy text intact. */}
    }
    _fields = values.map((v) => TextEditingController(text: v)).toList();
    _initialSummary = formatSessionNotes(values);
    _private = TextEditingController(text: private);
    final recommendations = values[2].trim();
    _recommendations = (RegExp(r'^1[.)]\s').hasMatch(recommendations)
            ? recommendations
                .split(RegExp(r'\n(?=\d+[.)]\s)'))
                .map((line) => line.replaceFirst(RegExp(r'^\d+[.)]\s*'), ''))
            : [if (recommendations.isNotEmpty) recommendations])
        .map((text) => TextEditingController(text: text))
        .toList();
    if (_editingSession.canManageNoteResources) {
      _notesWindowTimer = Timer.periodic(const Duration(seconds: 1), (timer) {
        if (_editingSession.canManageNoteResources) return;
        if (_editingSession.isScheduled && _editingSession.isAfterJoinWindow) {
          if (timer.tick % 5 == 0) unawaited(_refreshEndedSession());
          return;
        }
        timer.cancel();
        if (mounted)
          setState(() {
            _patientGoals = [];
            _patientMedications = [];
          });
      });
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _loadPatientContext();
      });
    }
  }

  Future<void> _refreshEndedSession() async {
    if (_refreshingSession || !mounted) return;
    final owner = ref.read(currentSessionProvider);
    final api = widget.apiClient ?? ref.read(apiClientProvider);
    final token = owner?.accessToken ?? widget.accessToken;
    if (!_isOwner(owner) || api == null || token == null || token.isEmpty)
      return;
    _refreshingSession = true;
    try {
      final sessions = await api.listCareSessions(
          accessToken: token, sessionId: _editingSession.id);
      if (!mounted || !_isOwner(ref.read(currentSessionProvider))) return;
      final updated =
          sessions.where((item) => item.id == _editingSession.id).firstOrNull;
      if (updated != null) setState(() => _editingSession = updated);
    } on MalvaApiException {
      // Keep the open note and retry the session transition.
    } finally {
      _refreshingSession = false;
    }
  }

  Future<void> _loadPatientContext() async {
    final owner = ref.read(currentSessionProvider);
    final api = widget.apiClient ?? ref.read(apiClientProvider);
    final token = owner?.accessToken ?? widget.accessToken;
    if (!_isOwner(owner) || api == null || token == null || token.isEmpty)
      return;
    try {
      final data = await api.getCareSessionNoteContext(
          accessToken: token, sessionId: widget.session.id);
      if (!mounted ||
          !_editingSession.canManageNoteResources ||
          !_isOwner(ref.read(currentSessionProvider))) return;
      setState(() {
        _patientGoals = data.goals.where((goal) => goal.isActive).toList();
        _patientMedications = data.medications;
      });
      final credential = await api.getMyCredentials(accessToken: token);
      if (!mounted ||
          !_editingSession.canManageNoteResources ||
          !_isOwner(ref.read(currentSessionProvider))) return;
      setState(() => _canPrescribe = credential != null &&
          credential.verificationStatus.toUpperCase() == 'VERIFIED' &&
          isPsychiatristSpecialization(credential.specialization));
    } on Object catch (error) {
      if (!mounted ||
          !_editingSession.canManageNoteResources ||
          !_isOwner(ref.read(currentSessionProvider))) return;
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text(friendlyErrorMessage(error))));
    }
  }

  @override
  void dispose() {
    final key = (widget.session.professionalId, widget.session.id);
    final open = ProfessionalSessionNotesScreen._openEditors;
    final remaining = (open[key] ?? 1) - 1;
    if (remaining == 0) {
      open.remove(key);
    } else {
      open[key] = remaining;
    }
    _notesWindowTimer?.cancel();
    for (final c in _fields) {
      c.dispose();
    }
    _private.dispose();
    for (final controller in _recommendations) {
      controller.dispose();
    }
    super.dispose();
  }

  void _updateRecommendations() {
    _fields[2].text = [
      for (final entry
          in _recommendations.where((c) => c.text.trim().isNotEmpty).indexed)
        '${entry.$1 + 1}. ${entry.$2.text.trim()}',
    ].join('\n');
  }

  bool _isOwner(AuthSession? owner) =>
      !_ownerChanged &&
      owner?.role == UserRole.professional &&
      owner?.backendUserId == _ownerId &&
      _ownerId == widget.session.professionalId;

  String _goalLine(BackendGoal goal) => [
        goal.title,
        if (goal.details case final details?) ...[
          'Metode: ${goalMethodLabel(details.method)}',
          if (details.time.isNotEmpty) 'Jam: ${details.time}',
          if (details.reminders.isNotEmpty)
            'Pengingat: ${details.reminders.join(', ')}',
          details.scheduleLabel,
          if (details.method == 'numeric')
            'Nilai: ${goal.todayValue}/${details.target} ${details.unit}',
          'Progres minggu ini: ${goal.doneThisWeek}/${goal.effectiveWeeklyTarget(wibNow())} sesi',
          for (final step in details.steps) '• ${step.label}',
          if (details.note.isNotEmpty)
            'Catatan: ${details.note.replaceAll(RegExp(r'\n{2,}'), '\n')}',
        ],
      ].join('\n');

  String _medicationLine(BackendMedication medication) => [
        medication.name,
        'Dosis: ${[
          medication.dosage,
          medication.form
        ].where((part) => part.isNotEmpty).join(' • ')}',
        'Jadwal: ${medication.schedule?.label ?? medication.reminderTime}',
        'Stok: ${medication.currentStock}',
        if (medication.schedule?.instructions case final instructions?)
          if (instructions.isNotEmpty)
            'Catatan: ${instructions.replaceAll(RegExp(r'\n{2,}'), '\n')}',
      ].join('\n');

  List<String> get _values =>
      _fields.map((controller) => controller.text).toList();

  Future<void> _preview() async {
    final values = _values;
    final session = _editingSession;
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      backgroundColor: Colors.white,
      clipBehavior: Clip.antiAlias,
      shape: const RoundedRectangleBorder(
          borderRadius: BorderRadius.vertical(top: Radius.circular(24))),
      builder: (sheetContext) => Consumer(builder: (context, ref, _) {
        if (!_isOwner(ref.watch(currentSessionProvider))) {
          return const SafeArea(
              child: Padding(
                  padding: EdgeInsets.all(24),
                  child:
                      Text('Catatan ini hanya tersedia untuk profesional.')));
        }
        return FractionallySizedBox(
          heightFactor: .92,
          child:
              Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            DecoratedBox(
              decoration: const BoxDecoration(gradient: _notesGradient),
              child: Padding(
                padding: const EdgeInsets.all(18),
                child: Row(children: [
                  Expanded(
                      child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                        const Text('Pratinjau Ringkasan Sesi',
                            style: TextStyle(
                                color: Colors.white,
                                fontWeight: FontWeight.w800,
                                fontSize: 19)),
                        const SizedBox(height: 4),
                        Text(
                            [
                              session.patientName.isEmpty
                                  ? 'Pasien'
                                  : session.patientName,
                              if (widget.packageLabel case final label?) label,
                              session.id
                            ].join(' • '),
                            style: const TextStyle(color: Colors.white)),
                      ])),
                  IconButton(
                      onPressed: () => Navigator.pop(sheetContext),
                      tooltip: 'Tutup',
                      icon: const Icon(Icons.close, color: Colors.white)),
                ]),
              ),
            ),
            Expanded(
                child: SingleChildScrollView(
              padding: const EdgeInsets.all(16),
              child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: sessionPublishedNoteCards(values)),
            )),
            SafeArea(
                top: false,
                child: Padding(
                  padding: const EdgeInsets.all(14),
                  child: FilledButton(
                    style:
                        FilledButton.styleFrom(backgroundColor: _notesPurple),
                    onPressed: () => Navigator.pop(sheetContext),
                    child: const Text('Tutup Pratinjau'),
                  ),
                )),
          ]),
        );
      }),
    );
  }

  void _append(int section, String line) {
    final prior = _fields[section].text.trim();
    if (prior.split('\n\n').contains(line)) return;
    setState(() => _fields[section].text =
        [if (prior.isNotEmpty) prior, line].join('\n\n'));
  }

  Future<void> _addPrescription() async {
    final owner = ref.read(currentSessionProvider);
    if (!_editingSession.canManageNoteResources ||
        !_isOwner(owner) ||
        owner == null) return;
    final token = owner.accessToken ?? widget.accessToken;
    final api = widget.apiClient ?? ref.read(apiClientProvider);
    if (api == null ||
        token == null ||
        token.isEmpty ||
        widget.session.patientId.isEmpty) return;
    try {
      final credential = await api.getMyCredentials(accessToken: token);
      if (!mounted ||
          !_editingSession.canManageNoteResources ||
          !_isOwner(ref.read(currentSessionProvider))) return;
      if (credential == null ||
          !isPsychiatristSpecialization(credential.specialization) ||
          credential.verificationStatus.toUpperCase() != 'VERIFIED') {
        throw StateError(
            'Resep hanya dapat diterbitkan psikiater terverifikasi.');
      }
      await Navigator.push<bool>(
          context,
          MaterialPageRoute(
              builder: (_) => EPrescriptionFormScreen(
                    session: owner,
                    apiClient: api,
                    preselectedPatientId: widget.session.patientId,
                    preselectedPatientName: widget.session.patientName,
                    lockPatient: true,
                    sessionDraft: true,
                    onSaveMedication: (value) async {
                      final current = ref.read(currentSessionProvider);
                      if (!mounted ||
                          !_isOwner(current) ||
                          !_editingSession.canManageNoteResources) {
                        throw StateError(
                            'Waktu pengisian catatan sesi telah berakhir.');
                      }
                      final draft = _stageMedication(value);
                      _append(5, _medicationLine(draft));
                    },
                  )));
    } catch (error) {
      if (mounted && _isOwner(ref.read(currentSessionProvider))) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
            content: Text(error is StateError
                ? error.message
                : friendlyErrorMessage(error))));
      }
    }
  }

  Future<void> _addGoal([BackendGoal? existing]) async {
    final owner = ref.read(currentSessionProvider);
    if (existing != null && existing.createdByRole != 'professional') return;
    if (!_editingSession.canManageNoteResources ||
        !_isOwner(owner) ||
        owner == null ||
        widget.session.patientId.isEmpty) return;
    final api = widget.apiClient ?? ref.read(apiClientProvider);
    if (api == null) return;
    final intent = newClientIntentId();
    await Navigator.push(
        context,
        MaterialPageRoute(
            builder: (_) => GoalEditor(
                  goal: existing,
                  onSave: (result) async {
                    if (!mounted || !_editingSession.canManageNoteResources)
                      return false;
                    final current = ref.read(currentSessionProvider);
                    if (!_isOwner(current)) return false;
                    final token = current?.accessToken ?? widget.accessToken;
                    if (token == null || token.isEmpty) return false;
                    final goal = existing == null
                        ? await api.createGoal(
                            accessToken: token,
                            sessionId: widget.session.id,
                            patientId: widget.session.patientId,
                            title: result.title,
                            details: result.details,
                            targetPerWeek: result.details.weeklyTarget ??
                                result.details.weekdays.length,
                            idempotencyKey: intent,
                          )
                        : await api.updateGoal(
                            accessToken: token,
                            goalId: existing.id,
                            patientId: widget.session.patientId,
                            sessionId: widget.session.id,
                            title: result.title,
                            details: result.details,
                            targetPerWeek: result.details.weeklyTarget ??
                                result.details.weekdays.length,
                          );
                    if (!mounted || !_isOwner(ref.read(currentSessionProvider)))
                      return false;
                    setState(() => _patientGoals = existing == null
                        ? [..._patientGoals, goal]
                        : [
                            for (final item in _patientGoals)
                              item.id == goal.id ? goal : item
                          ]);
                    if (existing == null) {
                      _append(6, _goalLine(goal));
                    } else {
                      setState(() => _fields[6].text = _fields[6]
                          .text
                          .split('\n\n')
                          .map((line) => line == _goalLine(existing)
                              ? _goalLine(goal)
                              : line)
                          .join('\n\n'));
                    }
                    return true;
                  },
                )));
  }

  Future<void> _deleteGoal(BackendGoal goal) async {
    if (_busy ||
        goal.createdByRole != 'professional' ||
        !_editingSession.canManageNoteResources) return;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Hapus target?'),
        content:
            Text('“${goal.title}” akan dihapus dari daftar target pasien.'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: const Text('Batal'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialogContext, true),
            child: const Text('Hapus'),
          ),
        ],
      ),
    );
    if (!mounted ||
        confirmed != true ||
        !_editingSession.canManageNoteResources) {
      return;
    }
    final owner = ref.read(currentSessionProvider);
    final api = widget.apiClient ?? ref.read(apiClientProvider);
    final token = owner?.accessToken ?? widget.accessToken;
    if (!_isOwner(owner) || api == null || token == null || token.isEmpty)
      return;
    setState(() => _busy = true);
    try {
      await api.deleteGoal(
        accessToken: token,
        goalId: goal.id,
        sessionId: widget.session.id,
        patientId: widget.session.patientId,
      );
      if (!mounted || !_isOwner(ref.read(currentSessionProvider))) return;
      setState(() {
        _patientGoals.removeWhere((item) => item.id == goal.id);
        _fields[6].text = _fields[6]
            .text
            .split('\n\n')
            .where((line) => line != _goalLine(goal))
            .join('\n\n');
      });
    } catch (error) {
      if (mounted && _isOwner(ref.read(currentSessionProvider))) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text(friendlyErrorMessage(error))));
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Widget _sessionGoal(BackendGoal goal) {
    final canEdit = goal.createdByRole == 'professional' &&
        _editingSession.canManageNoteResources &&
        !_busy;
    return SessionGoalCard(
      goal,
      onEdit: canEdit ? () => _addGoal(goal) : null,
      onDelete: canEdit ? () => _deleteGoal(goal) : null,
    );
  }

  Future<void> _editMedication(BackendMedication medication) async {
    final owner = ref.read(currentSessionProvider);
    final api = widget.apiClient ?? ref.read(apiClientProvider);
    if (!_canManageMedication(medication) ||
        !_editingSession.canManageNoteResources ||
        !_isOwner(owner) ||
        !_canPrescribe ||
        owner == null ||
        api == null) return;
    await Navigator.push(
        context,
        MaterialPageRoute(
          builder: (_) => EPrescriptionFormScreen(
            session: owner,
            apiClient: api,
            initialMedication: medication.toMedication(),
            preselectedPatientId: widget.session.patientId,
            preselectedPatientName: widget.session.patientName,
            lockPatient: true,
            onSaveMedication: (value) async {
              final current = ref.read(currentSessionProvider);
              if (!mounted ||
                  !_isOwner(current) ||
                  !_editingSession.canManageNoteResources) {
                throw StateError(
                    'Waktu pengisian catatan sesi telah berakhir.');
              }
              final draft = _stageMedication(value, medication);
              setState(() => _fields[5].text = _fields[5]
                  .text
                  .split('\n\n')
                  .map((line) => line == _medicationLine(medication)
                      ? _medicationLine(draft)
                      : line)
                  .join('\n\n'));
            },
          ),
        ));
  }

  BackendMedication _stageMedication(Medication value,
      [BackendMedication? previous]) {
    final reminder = value.reminders.firstOrNull;
    final draft = BackendMedication(
      id: previous?.id ?? 'draft-${newClientIntentId()}',
      name: value.name,
      dosage: value.dosage,
      form: value.form,
      currentStock: value.currentStock,
      alertBelow: value.alertBelow,
      reminderTime: reminder?.label ?? '',
      relationToMeal:
          reminder?.relationToMeal ?? previous?.relationToMeal ?? '',
      source: previous?.source ?? 'Profesional',
      schedule: value.schedule,
    );
    setState(() {
      _medicationDrafts[draft.id] = draft;
      _saveIntent = null;
    });
    return draft;
  }

  bool _canManageMedication(BackendMedication medication) =>
      _canPrescribe &&
      {'Profesional', 'Resep'}
          .contains(medicationSourceLabel(medication.source));

  Future<void> _deleteMedication(BackendMedication medication) async {
    if (_busy || !_canManageMedication(medication)) return;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialog) => AlertDialog(
        title: const Text('Hapus obat?'),
        content: Text(
            '“${medication.name}” akan dihapus dari daftar obat aktif. Riwayat dosis tetap tersimpan.'),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(dialog, false),
              child: const Text('Batal')),
          FilledButton(
              onPressed: () => Navigator.pop(dialog, true),
              child: const Text('Hapus')),
        ],
      ),
    );
    if (confirmed != true ||
        !mounted ||
        _busy ||
        !_editingSession.canManageNoteResources) return;
    if (medication.id.startsWith('draft-')) {
      setState(() {
        _medicationDrafts.remove(medication.id);
        _saveIntent = null;
        _removeMedicationLine(medication);
      });
      return;
    }
    final owner = ref.read(currentSessionProvider);
    final api = widget.apiClient ?? ref.read(apiClientProvider);
    final token = owner?.accessToken ?? widget.accessToken;
    if (!_isOwner(owner) || api == null || token == null || token.isEmpty)
      return;
    setState(() => _busy = true);
    try {
      await api.deleteMedication(
        accessToken: token,
        medicationId: medication.id,
        patientId: widget.session.patientId,
        sessionId: widget.session.id,
      );
      if (!mounted || !_isOwner(ref.read(currentSessionProvider))) return;
      setState(() {
        _patientMedications.removeWhere((item) => item.id == medication.id);
        _medicationDrafts.remove(medication.id);
        _saveIntent = null;
        _removeMedicationLine(medication);
      });
    } on Object catch (error) {
      if (mounted && _isOwner(ref.read(currentSessionProvider))) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text(friendlyErrorMessage(error))));
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  void _removeMedicationLine(BackendMedication medication) {
    _fields[5].text = _fields[5]
        .text
        .split('\n\n')
        .where((line) => line != _medicationLine(medication))
        .join('\n\n');
  }

  Future<void> _save() async {
    if (_busy || !_editingSession.canWriteNotes) return;
    final owner = ref.read(currentSessionProvider);
    if (!_isOwner(owner)) return;
    final api = widget.apiClient ?? ref.read(apiClientProvider);
    final token = owner?.accessToken ?? widget.accessToken ?? '';
    if (api == null || token.isEmpty) return;
    setState(() => _busy = true);
    try {
      final summary = formatSessionNotes(_values);
      final sharedSummary = summary == _initialSummary ? null : summary;
      final privateNote =
          _private.text + (sharedSummary == null ? _restoredDraftData : '');
      final persistedById = {
        for (final med in _patientMedications) med.id: med
      };
      final items = <BackendEPrescriptionItem>[];
      final keepStock = <String>{};
      for (final draft in _medicationDrafts.values) {
        final previous = persistedById[draft.id];
        if (previous != null &&
            previous.currentStock == draft.currentStock &&
            previous.form == draft.form) {
          keepStock.add(draft.id);
        }
        final unit = draft.dosage.trim().split(RegExp(r'\s+')).last;
        final schedule = draft.schedule;
        items.add(BackendEPrescriptionItem(
          medicationId: previous?.id,
          name: draft.name,
          dosage: draft.dosage,
          form: draft.form,
          unit: {'mg', 'mcg', 'g', 'ml', 'IU', 'tab'}.contains(unit)
              ? unit
              : 'mg',
          frequency: schedule?.label ?? '',
          unitsPerDay: schedule == null
              ? 1
              : schedule.unitsPerDose *
                  (schedule.times.isEmpty ? 1 : schedule.times.length),
          currentStock: draft.currentStock,
          alertBelow: draft.alertBelow,
          schedule: schedule,
        ));
      }
      final updated = items.isEmpty
          ? await api.updateCareSession(
              accessToken: token,
              sessionId: widget.session.id,
              summaryForPatient: sharedSummary,
              privateNote: privateNote)
          : await api.saveCareSessionWithPrescription(
              accessToken: token,
              sessionId: widget.session.id,
              intent: _saveIntent ??= newClientIntentId(),
              summaryForPatient: sharedSummary,
              privateNote: privateNote,
              items: items,
              preserveStockMedicationIds: keepStock,
            );
      if (!mounted ||
          !_isOwner(ref.read(currentSessionProvider)) ||
          ModalRoute.of(context)?.isCurrent != true) return;
      Navigator.pop(context, updated);
    } catch (error) {
      if (mounted)
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text(friendlyErrorMessage(error))));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Widget _field(int index, String hint, {int minLines = 3}) => TextField(
        key: ValueKey(sessionNoteSections[index]),
        controller: _fields[index],
        readOnly: _busy || !_editingSession.canWriteNotes,
        minLines: minLines,
        maxLines: null,
        decoration: _noteInput(hint),
      );

  Widget _add(String label, VoidCallback? action) => SizedBox(
        width: double.infinity,
        child: OutlinedButton.icon(
          onPressed: _busy ? null : action,
          icon: const Icon(Icons.add),
          style: OutlinedButton.styleFrom(
              foregroundColor: _notesPurple,
              backgroundColor: const Color(0xfffaf6fc)),
          label: Text(label),
        ),
      );

  Widget _resource(int index, String empty, String label, VoidCallback action) {
    final goals = index == 6 && _editingSession.canManageNoteResources
        ? _patientGoals
        : <BackendGoal>[];
    final patientGoals =
        goals.where((goal) => goal.createdByRole == 'patient').toList();
    final medications = index == 5 && _editingSession.canManageNoteResources
        ? [
            for (final med in _patientMedications)
              _medicationDrafts[med.id] ?? med,
            for (final med in _medicationDrafts.values)
              if (med.id.startsWith('draft-')) med,
          ]
        : <BackendMedication>[];
    final lines = _fields[index]
        .text
        .trim()
        .split('\n\n')
        .where((text) =>
            text.isNotEmpty &&
            !goals.any((goal) => _goalLine(goal) == text) &&
            !medications
                .any((medication) => _medicationLine(medication) == text))
        .toList();
    final resourceContent =
        Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      if (lines.isEmpty && goals.isEmpty && medications.isEmpty)
        _noteInset(Center(child: Text(empty))),
      for (final goal in goals.where((goal) => goal.createdByRole != 'patient'))
        _sessionGoal(goal),
      if (patientGoals.isNotEmpty) ...[
        const Divider(),
        Padding(
          padding: const EdgeInsets.symmetric(vertical: 8),
          child: Text('TARGET MANDIRI DARI PASIEN (${patientGoals.length})',
              style: const TextStyle(
                  color: Color(0xff657181), fontWeight: FontWeight.w700)),
        ),
        for (final goal in patientGoals) _sessionGoal(goal),
      ],
      for (final med in medications)
        _SessionMedicationCard(
          name: med.name,
          source: medicationSourceLabel(med.source),
          dose: [med.dosage, med.form].where((v) => v.isNotEmpty).join(' • '),
          schedule: med.schedule?.label ?? med.reminderTime,
          stock: '${med.currentStock} stok',
          instructions: med.schedule?.instructions ?? '',
          onEdit: _canManageMedication(med) && !_busy
              ? () => _editMedication(med)
              : null,
          onDelete: _canManageMedication(med) && !_busy
              ? () => _deleteMedication(med)
              : null,
        ),
      for (final (position, line) in lines.indexed)
        Padding(
          padding: const EdgeInsets.only(bottom: 8),
          child: _noteInset(Row(children: [
            Expanded(child: _snapshotRow(line, prescription: index == 5)),
            IconButton(
                tooltip: 'Lepas dari ringkasan',
                icon: const Icon(Icons.link_off),
                onPressed: _busy || !_editingSession.canWriteNotes
                    ? null
                    : () => setState(() {
                          lines.removeAt(position);
                          _fields[index].text = lines.join('\n\n');
                        })),
          ])),
        ),
      const SizedBox(height: 8),
      if (_editingSession.canManageNoteResources &&
          (index != 5 || _canPrescribe))
        _add(label, action),
    ]);
    final count = lines.length + goals.length + medications.length;
    if (index == 6 && count > 0) {
      return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        _NotesPanel(
            section: index, count: count, child: const SizedBox.shrink()),
        resourceContent,
        const SizedBox(height: 14),
      ]);
    }
    return _NotesPanel(section: index, count: count, child: resourceContent);
  }

  @override
  Widget build(BuildContext context) {
    ref.listen(currentSessionProvider, (_, next) {
      if (!_isOwner(next)) _ownerChanged = true;
    });
    if (!_isOwner(ref.watch(currentSessionProvider))) {
      return Scaffold(
          appBar: AppBar(title: const Text('Catatan Sesi')),
          body: const Center(
              child: Text('Catatan ini hanya tersedia untuk profesional.')));
    }
    final session = _editingSession;
    return PopScope(
        canPop: !_busy,
        child: Scaffold(
          backgroundColor: const Color(0xfff7f7fa),
          appBar: AppBar(
            leading: Navigator.of(context).canPop()
                ? IconButton(
                    tooltip:
                        MaterialLocalizations.of(context).backButtonTooltip,
                    onPressed: _busy ? null : () => Navigator.maybePop(context),
                    icon: const BackButtonIcon(),
                  )
                : null,
            toolbarHeight: 78,
            foregroundColor: Colors.white,
            backgroundColor: _notesPurple,
            shape: const RoundedRectangleBorder(
                borderRadius:
                    BorderRadius.vertical(bottom: Radius.circular(25))),
            flexibleSpace: const DecoratedBox(
                decoration: BoxDecoration(
                    gradient: _notesGradient,
                    borderRadius:
                        BorderRadius.vertical(bottom: Radius.circular(25)))),
            title: const Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text('Tulis Catatan Sesi',
                      style:
                          TextStyle(fontWeight: FontWeight.w800, fontSize: 20)),
                  Text('Dokumentasi Sesi & Rencana Tindak Lanjut',
                      style: TextStyle(color: Colors.white70, fontSize: 13)),
                ]),
          ),
          body: ListView(padding: const EdgeInsets.all(15), children: [
            sessionNoteIdentity(session,
                session.patientName.isEmpty ? 'Pasien' : session.patientName,
                packageLabel: widget.packageLabel, patientIdentity: true),
            sessionNoteId(context, session.id),
            if (_restoredDraft)
              const Align(
                  alignment: Alignment.centerLeft,
                  child: Chip(label: Text('Draf tersimpan'))),
            _NotesPanel(
                section: 0,
                child: _field(0,
                    'Tuliskan keluhan utama, durasi gejala, dan pemicu yang disampaikan pasien…')),
            _NotesPanel(
                section: 1,
                child: _field(1,
                    'Catat hasil observasi afek, perilaku, insight, serta perkembangan klinis…')),
            _NotesPanel(
                section: 2,
                count: _recommendations.length,
                child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      if (_recommendations.isEmpty)
                        _noteInset(const Center(
                            child: Text('Belum ada rekomendasi praktis'))),
                      for (var n = 0; n < _recommendations.length; n++)
                        Padding(
                          padding: const EdgeInsets.only(bottom: 8),
                          child: Row(children: [
                            Text('${n + 1}.',
                                style: const TextStyle(
                                    color: _notesPurple,
                                    fontWeight: FontWeight.bold)),
                            const SizedBox(width: 8),
                            Expanded(
                                child: TextField(
                              key: ValueKey(_recommendations[n]),
                              controller: _recommendations[n],
                              readOnly: _busy || !session.canWriteNotes,
                              minLines: 1,
                              maxLines: null,
                              onChanged: (_) => _updateRecommendations(),
                              decoration: _noteInput('Rekomendasi'),
                            )),
                            IconButton(
                                tooltip: 'Hapus rekomendasi ${n + 1}',
                                icon: const Icon(Icons.delete_outline),
                                onPressed: _busy || !session.canWriteNotes
                                    ? null
                                    : () => setState(() {
                                          final removed =
                                              _recommendations.removeAt(n);
                                          WidgetsBinding.instance
                                              .addPostFrameCallback(
                                                  (_) => removed.dispose());
                                          _updateRecommendations();
                                        })),
                          ]),
                        ),
                      const SizedBox(height: 8),
                      _add(
                          'Tambah Rekomendasi',
                          session.canWriteNotes
                              ? () => setState(() =>
                                  _recommendations.add(TextEditingController()))
                              : null),
                    ])),
            _resource(5, 'Tidak ada obat diresepkan', 'Tambah Obat',
                _addPrescription),
            _resource(6, 'Belum ada target kebiasaan',
                'Tambah Target / Kebiasaan Baru', _addGoal),
            _NotesPanel(
                section: 3,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    _field(3,
                        'Tuliskan rencana pendekatan terapi, evaluasi, atau jadwal sesi berikutnya…'),
                    const SizedBox(height: 16),
                    const Text('Target Sesi Berikutnya',
                        style: TextStyle(fontWeight: FontWeight.w700)),
                    const SizedBox(height: 8),
                    _field(
                        4, 'Contoh: Evaluasi pola tidur dan latihan relaksasi',
                        minLines: 1),
                  ],
                )),
            ExpansionTile(
                title: const Text('Catatan pribadi profesional'),
                children: [
                  TextField(
                      controller: _private,
                      readOnly: _busy || !session.canWriteNotes,
                      minLines: 3,
                      maxLines: null,
                      decoration: _noteInput(
                          'Catatan pribadi tidak dibagikan kepada pasien.')),
                ]),
          ]),
          bottomNavigationBar: SafeArea(
              top: false,
              child: Material(
                color: Colors.white,
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(15, 9, 15, 10),
                  child: Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        FilledButton.icon(
                            style: FilledButton.styleFrom(
                                backgroundColor: _notesPurple),
                            onPressed:
                                _busy || !session.canWriteNotes ? null : _save,
                            icon: const Icon(Icons.save_outlined),
                            label:
                                Text(_busy ? 'Menyimpan…' : 'Simpan Catatan')),
                        OutlinedButton.icon(
                            onPressed: _busy ? null : _preview,
                            icon: const Icon(Icons.visibility_outlined),
                            label: const Text('Pratinjau Ringkasan')),
                      ]),
                ),
              )),
        ));
  }
}

const _notesPurple = Color(0xff78349d);
const _notesGradient =
    LinearGradient(colors: [Color(0xff64248b), Color(0xff8c3eac)]);
const _noteAssets = [
  'complaint',
  'assessment',
  'recommendation',
  'followup',
  '',
  'prescription',
  'goals'
];
const _noteSubtitles = [
  'Alasan kunjungan dan gejala yang dirasakan pasien',
  'Observasi objektif, status mental, dan perkembangan klinis',
  'Langkah tindakan cepat yang dapat diterapkan pasien',
  'Fokus intervensi dan jadwal pertemuan selanjutnya',
  '',
  'Hanya diisi oleh dokter atau psikiater berwenang',
  'Aktivitas terstruktur yang dipantau di aplikasi pasien',
];

InputDecoration _noteInput(String hint) => InputDecoration(
      hintText: hint,
      filled: true,
      fillColor: const Color(0xfff7f8fa),
      border: OutlineInputBorder(borderRadius: BorderRadius.circular(14)),
      enabledBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(14),
          borderSide: const BorderSide(color: Color(0xffe8e7ed))),
    );

Widget _noteInset(Widget child) => Container(
      width: double.infinity,
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
          color: const Color(0xfff7f4fa),
          borderRadius: BorderRadius.circular(13),
          border: Border.all(color: const Color(0xffece8f1))),
      child: child,
    );

class _NotesPanel extends StatelessWidget {
  const _NotesPanel(
      {required this.section,
      required this.child,
      this.count,
      this.readOnly = false});
  final int section;
  final Widget child;
  final int? count;
  final bool readOnly;

  @override
  Widget build(BuildContext context) => Container(
        margin: const EdgeInsets.only(bottom: 14),
        padding: const EdgeInsets.all(15),
        decoration: BoxDecoration(
            color: Colors.white,
            borderRadius: BorderRadius.circular(19),
            border: Border.all(color: const Color(0xffeeecf1)),
            boxShadow: const [
              BoxShadow(
                  color: Color(0x07000000),
                  blurRadius: 12,
                  offset: Offset(0, 3))
            ]),
        child:
            Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Row(children: [
            Image.asset('assets/care/session-note-${_noteAssets[section]}.png',
                width: 34, height: 34, excludeFromSemantics: true),
            const SizedBox(width: 10),
            Expanded(
                child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                  Text(
                      section == 6
                          ? 'Target & Kebiasaan'
                          : sessionNoteSections[section],
                      style: const TextStyle(
                          fontSize: 15, fontWeight: FontWeight.w800)),
                  if (!(readOnly && section == 5))
                    Text(_noteSubtitles[section],
                        style: const TextStyle(
                            color: Color(0xff697684), fontSize: 12)),
                ])),
            if (count case final value?) ...[
              const SizedBox(width: 8),
              CircleAvatar(
                  radius: 13,
                  backgroundColor: const Color(0xfff0e6f7),
                  child: Text('$value',
                      style:
                          const TextStyle(color: _notesPurple, fontSize: 12))),
            ],
          ]),
          const SizedBox(height: 13),
          child,
        ]),
      );
}

Widget sessionNoteIdentity(BackendCareSession session, String name,
    {String? packageLabel, bool patientIdentity = false}) {
  final at = session.scheduledDateTime;
  return Container(
    margin: const EdgeInsets.only(bottom: 14),
    padding: const EdgeInsets.all(16),
    decoration: BoxDecoration(
        gradient: _notesGradient, borderRadius: BorderRadius.circular(21)),
    child: DefaultTextStyle(
      style: const TextStyle(color: Colors.white, fontSize: 13),
      child: Column(children: [
        Row(children: [
          if (patientIdentity)
            LinkedPatientAvatar(
                patientId: session.patientId,
                displayName: name,
                radius: 21.5,
                borderRadius: 13)
          else
            ProfessionalAvatar(
                displayName: name,
                photoUrl: session.photoIntroUrl,
                profileId: session.professionalId,
                radius: 21.5,
                borderRadius: BorderRadius.circular(13)),
          const SizedBox(width: 12),
          Expanded(
              child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                Text(name,
                    style: const TextStyle(
                        fontSize: 17, fontWeight: FontWeight.w800)),
                const SizedBox(height: 3),
                Text(session.isVideo ? 'Konsultasi Video' : 'Konsultasi Chat'),
              ])),
          if (packageLabel case final label?) ...[
            const SizedBox(width: 6),
            Flexible(
                child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
              decoration: BoxDecoration(
                  color: Colors.white24,
                  borderRadius: BorderRadius.circular(20)),
              child: Text(label,
                  style: const TextStyle(fontWeight: FontWeight.w700)),
            )),
          ],
        ]),
        if (at != null) ...[
          const Divider(height: 23, color: Colors.white30),
          Wrap(
              spacing: 18,
              runSpacing: 6,
              alignment: WrapAlignment.spaceBetween,
              children: [
                Text('${wibWeekdayName(at)}, ${formatWibDate(at)}'),
                Text(
                    '${formatWibBubbleTime(at)}–${formatWibBubbleTime(at.add(Duration(minutes: session.durationMinutes)))} WIB'),
              ]),
        ],
      ]),
    ),
  );
}

Widget sessionNoteId(BuildContext context, String id) => Container(
      margin: const EdgeInsets.only(bottom: 14),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
          color: Colors.white, borderRadius: BorderRadius.circular(16)),
      child: Row(children: [
        const Icon(Icons.tag, color: _notesPurple),
        const SizedBox(width: 10),
        Expanded(
            child:
                Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          const Text('ID Sesi Konsultasi',
              style: TextStyle(fontSize: 12, color: Color(0xff657181))),
          SelectableText(id,
              style: const TextStyle(fontWeight: FontWeight.w800)),
        ])),
        TextButton.icon(
            onPressed: () => Clipboard.setData(ClipboardData(text: id)),
            icon: const Icon(Icons.copy_outlined, size: 16),
            label: const Text('Salin')),
      ]),
    );

class SessionGoalCard extends StatelessWidget {
  const SessionGoalCard(this.goal,
      {super.key, this.onEdit, this.onDelete, this.sharedView = false});
  final BackendGoal goal;
  final bool sharedView;
  final VoidCallback? onEdit, onDelete;

  @override
  Widget build(BuildContext context) {
    final details = goal.details;
    final method = details?.method ?? 'yes_no';
    final target = goal.effectiveWeeklyTarget(wibNow());
    final steps = details?.steps ?? const <GoalStep>[];
    final (ink, tint) = switch (method) {
      'numeric' => (const Color(0xff8b6419), const Color(0xfffff3c9)),
      'checklist' => (const Color(0xff983658), const Color(0xfff9e0e8)),
      _ => (const Color(0xff6b378b), const Color(0xffefe6f5)),
    };
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: GoalSurface(
          radius: sharedView ? 26 : 22,
          padding: EdgeInsets.all(sharedView ? 19 : 16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(children: [
                Expanded(
                    child: Wrap(spacing: 6, runSpacing: 5, children: [
                  GoalPill(goalMethodLabel(method).toUpperCase(),
                      icon: goalMethodIcon(method),
                      color: ink,
                      background: tint),
                  if (goal.createdByRole != null &&
                      (!sharedView || goal.createdByRole == 'professional'))
                    GoalSourcePill(goal.createdByRole),
                ])),
                if (onEdit != null)
                  IconButton(
                      tooltip: 'Edit target',
                      onPressed: onEdit,
                      icon: const Icon(Icons.edit_outlined,
                          size: 18, color: goalMuted)),
                if (onDelete != null)
                  IconButton(
                      tooltip: 'Hapus target',
                      onPressed: onDelete,
                      icon: const Icon(Icons.delete_outline,
                          size: 18, color: goalMuted)),
              ]),
              GoalTimingPills(details, archived: !goal.isActive),
              const SizedBox(height: 6),
              Text(goal.title,
                  style: TextStyle(
                      fontSize: sharedView ? 18 : 17,
                      fontWeight: FontWeight.w800)),
              if (details != null && details.note.isNotEmpty) ...[
                const SizedBox(height: 5),
                Text(details.note,
                    style: const TextStyle(
                        color: Color(0xff697482), height: 1.45)),
              ],
              if (details != null &&
                  method == 'checklist' &&
                  details.recurrence == 'weekly' &&
                  details.weeklyTarget == null) ...[
                const SizedBox(height: 12),
                Row(children: [
                  Expanded(
                      child: Text(
                          'Hari terpilih (${details.weekdays.length}×/minggu)')),
                  if (goal.isDue)
                    const Text('Jadwal hari ini',
                        style: TextStyle(color: goalPurple)),
                ]),
                const SizedBox(height: 7),
                Wrap(spacing: 4, runSpacing: 4, children: [
                  for (final (index, day) in const [
                    'Sen',
                    'Sel',
                    'Rab',
                    'Kam',
                    'Jum',
                    'Sab',
                    'Min'
                  ].indexed)
                    GoalPill(day,
                        color: details.weekdays.contains(index + 1)
                            ? goalPurple
                            : goalMuted,
                        background: details.weekdays.contains(index + 1)
                            ? goalTint
                            : const Color(0xfff5f5f7)),
                ]),
              ],
              if (steps.isNotEmpty) ...[
                const SizedBox(height: 12),
                ...(method == 'checklist'
                    ? [_noteInset(_steps(steps, true))]
                    : [_steps(steps, false)]),
              ],
              if (target > 0 &&
                  (method != 'checklist' || details?.weeklyTarget != null)) ...[
                const SizedBox(height: 12),
                Row(children: [
                  const Expanded(
                      child: Text('Minggu ini',
                          style: TextStyle(color: Color(0xff697482)))),
                  Text('${goal.doneThisWeek}/$target sesi',
                      style: const TextStyle(
                          color: goalPurple, fontWeight: FontWeight.w700)),
                ]),
                const SizedBox(height: 5),
                LinearProgressIndicator(
                  value: (goal.doneThisWeek / target).clamp(0.0, 1.0),
                  minHeight: 5,
                  borderRadius: BorderRadius.circular(12),
                  color: goalPurple,
                  backgroundColor: goalTint,
                ),
              ],
              if (method == 'numeric' &&
                  details != null &&
                  details.target > 0) ...[
                const SizedBox(height: 12),
                _noteInset(Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Text(
                          'Progres: ${goal.todayValue} / ${details.target} ${details.unit}',
                          style: const TextStyle(fontWeight: FontWeight.w700)),
                      const SizedBox(height: 6),
                      LinearProgressIndicator(
                        value:
                            (goal.todayValue / details.target).clamp(0.0, 1.0),
                        minHeight: 5,
                        color: goalPurple,
                        backgroundColor: Colors.white,
                        borderRadius: BorderRadius.circular(12),
                      ),
                    ])),
              ],
            ],
          )),
    );
  }

  Widget _steps(List<GoalStep> steps, bool checklist) => Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(children: [
            Expanded(
                child: Text(checklist ? 'Daftar Langkah' : 'Rincian Aktivitas',
                    style: const TextStyle(fontWeight: FontWeight.w700))),
            if (checklist)
              Text(
                  '${steps.where((step) => goal.todayCompletedStepIds.contains(step.id)).length}/${steps.length} selesai',
                  style: const TextStyle(
                      color: goalPurple, fontWeight: FontWeight.w700)),
          ]),
          for (final step in steps)
            Padding(
                padding: const EdgeInsets.only(top: 7),
                child: Row(children: [
                  Icon(
                      checklist
                          ? goal.todayCompletedStepIds.contains(step.id)
                              ? Icons.check_box
                              : Icons.square_rounded
                          : Icons.circle,
                      color: goalPurple,
                      size: checklist ? 15 : 6),
                  const SizedBox(width: 9),
                  Expanded(child: Text(step.label)),
                ])),
        ],
      );
}

class _SessionMedicationCard extends StatelessWidget {
  const _SessionMedicationCard({
    required this.name,
    required this.source,
    required this.dose,
    required this.schedule,
    required this.stock,
    required this.instructions,
    this.onEdit,
    this.onDelete,
  });
  final String name, source, dose, schedule, stock, instructions;
  final VoidCallback? onEdit, onDelete;

  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.only(bottom: 12),
        child: GoalSurface(
            radius: 22,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Image.asset('assets/care/session-note-medication-row.png',
                      width: 52, height: 52, excludeFromSemantics: true),
                  const SizedBox(width: 10),
                  Expanded(
                      child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                        Text(name,
                            style: const TextStyle(
                                fontSize: 18, fontWeight: FontWeight.w800)),
                        if (source.isNotEmpty) ...[
                          const SizedBox(height: 5),
                          GoalPill(source,
                              icon: Icons.verified_user_rounded,
                              color: const Color(0xff9b6719),
                              background: const Color(0xfffcf3df)),
                        ],
                        if (dose.isNotEmpty) ...[
                          const SizedBox(height: 6),
                          Text(dose,
                              style: const TextStyle(color: Color(0xff69727c))),
                        ],
                      ])),
                  if (onEdit != null)
                    IconButton(
                        tooltip: 'Edit obat',
                        onPressed: onEdit,
                        icon: const Icon(Icons.edit_outlined, size: 19)),
                  if (onDelete != null)
                    IconButton(
                        tooltip: 'Hapus obat',
                        onPressed: onDelete,
                        color: const Color(0xffc83232),
                        icon: const Icon(Icons.delete_outline, size: 19)),
                ]),
                if (schedule.isNotEmpty) ...[
                  const SizedBox(height: 14),
                  _band(Icons.schedule, schedule, const Color(0xfff2e8f9),
                      const Color(0xff7928a3)),
                ],
                if (stock.isNotEmpty) ...[
                  const SizedBox(height: 9),
                  _band(Icons.inventory_2_rounded, stock,
                      const Color(0xffe6f8f3), const Color(0xff168f7a),
                      center: true),
                ],
                if (instructions.isNotEmpty) ...[
                  const SizedBox(height: 9),
                  _band(Icons.description_outlined, instructions,
                      const Color(0xfff5f6f8), const Color(0xff69727c)),
                ],
              ],
            )),
      );

  Widget _band(IconData icon, String value, Color background, Color color,
          {bool center = false}) =>
      Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
        decoration: BoxDecoration(
            color: background, borderRadius: BorderRadius.circular(13)),
        child: Row(
            mainAxisAlignment:
                center ? MainAxisAlignment.center : MainAxisAlignment.start,
            children: [
              Icon(icon, color: color, size: 18),
              const SizedBox(width: 8),
              Flexible(
                  child: Text(value,
                      style: TextStyle(
                          color: color, fontWeight: FontWeight.w600))),
            ]),
      );
}

Widget _snapshotRow(String text, {bool prescription = false}) {
  final parts = text.split('\n');
  String value(String prefix) =>
      parts
          .skip(1)
          .where((line) => line.startsWith(prefix))
          .firstOrNull
          ?.substring(prefix.length)
          .trim() ??
      '';
  final noteStart = text.indexOf('\nCatatan:');
  final note = noteStart >= 0 ? text.substring(noteStart + 9).trim() : '';
  if (prescription) {
    final stock = value('Stok:');
    return _SessionMedicationCard(
      name: parts.first,
      source: 'Profesional',
      dose: value('Dosis:'),
      schedule: value('Jadwal:'),
      stock: stock.isEmpty ? '' : '$stock stok',
      instructions: noteStart >= 0
          ? note
          : stock.isEmpty
              ? parts.skip(1).join('\n')
              : '',
    );
  }
  final method = value('Metode:');
  if (method.isNotEmpty) {
    final numeric = RegExp(r'^(\d+)/(\d+)\s*(.*)$').firstMatch(value('Nilai:'));
    final weekly =
        RegExp(r'^(\d+)/(\d+)').firstMatch(value('Progres minggu ini:'));
    final snapshotBody = noteStart < 0 ? text : text.substring(0, noteStart);
    return SessionGoalCard(BackendGoal(
      id: '',
      title: parts.first,
      category: 'general',
      isActive: true,
      targetPerWeek: 0,
      doneThisWeek: int.tryParse(weekly?.group(1) ?? '') ?? 0,
      todayValue: int.tryParse(numeric?.group(1) ?? '') ?? 0,
      createdByRole: 'professional',
      isDue: false,
      details: GoalDetails(
        startDate: '',
        note: note,
        method: method == goalMethodLabel('numeric')
            ? 'numeric'
            : method == goalMethodLabel('checklist')
                ? 'checklist'
                : 'yes_no',
        target: int.tryParse(numeric?.group(2) ?? '') ?? 1,
        unit: numeric?.group(3) ?? '',
        weeklyTarget: int.tryParse(weekly?.group(2) ?? ''),
        time: value('Jam:'),
        reminders: value('Pengingat:')
            .split(',')
            .map((n) => int.tryParse(n.trim()))
            .whereType<int>()
            .toList(),
        steps: [
          for (final (index, line) in snapshotBody.split('\n').indexed)
            if (line.startsWith('• '))
              GoalStep(id: '$index', label: line.substring(2)),
        ],
      ),
    ));
  }
  final details =
      Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
    Text(parts.first, style: const TextStyle(fontWeight: FontWeight.w800)),
    if (parts.length > 1)
      Text(parts.skip(1).join('\n'),
          style: const TextStyle(height: 1.45, color: Color(0xff657181))),
  ]);
  return details;
}

List<Widget> sessionPublishedNoteCards(List<String> values) => [
      for (final section in [0, 1, 2, 5, 6, 3])
        if (values[section].trim().isNotEmpty ||
            (section == 3 && values[4].trim().isNotEmpty))
          _NotesPanel(
            section: section,
            readOnly: true,
            count: section == 5 || section == 6
                ? values[section].trim().split('\n\n').length
                : null,
            child: section == 5 || section == 6
                ? Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                        for (final row in values[section].trim().split('\n\n'))
                          Padding(
                              padding: const EdgeInsets.only(bottom: 8),
                              child: section == 5
                                  ? _snapshotRow(row, prescription: true)
                                  : _noteInset(_snapshotRow(row))),
                      ])
                : Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                        if (values[section].trim().isNotEmpty)
                          _noteInset(Text(values[section].trim(),
                              style: const TextStyle(height: 1.55))),
                        if (section == 3 && values[4].trim().isNotEmpty) ...[
                          const SizedBox(height: 12),
                          const Text('Target Sesi Berikutnya',
                              style: TextStyle(fontWeight: FontWeight.w700)),
                          const SizedBox(height: 6),
                          _noteInset(Text(values[4].trim())),
                        ],
                      ]),
          ),
    ];
