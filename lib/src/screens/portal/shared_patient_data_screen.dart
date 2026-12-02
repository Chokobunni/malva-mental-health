import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../models.dart';
import '../../widgets/diary_body.dart';
import '../../widgets/diary_design.dart';
import '../../models/diary_content.dart';
import '../../services/malva_api_client.dart';
import '../../services/mood_insights.dart';
import '../../widgets/mood_insights.dart';
import '../../providers/providers.dart';
import '../../theme.dart';
import '../../time/wib.dart';
import '../../widgets/friendly_error.dart';
import '../../widgets/malva_components.dart';
import '../../widgets/therapy_library.dart';
import '../assessment_history_screen.dart';
import '../medication_screen.dart';
import '../professional_session_notes_screen.dart';

// ============================================================
// DATA PASIEN DIBAGIKAN (professional) — SATU PINTU dari dashboard.
//
// Menampilkan data yang dibagikan pasien terhubung dalam 6 kategori:
// Mood, Jurnal, Obat, Target, Skrining, Terapi. Semua READ-ONLY.
//
// PENTING:
// - Pemilih pasien HANYA berisi pasien dari link aktif. Data pasien di luar
//   daftar link tidak pernah diminta.
// - 403 per-kategori (consent) dipetakan menjadi "Pasien belum membagikan
//   data ini." untuk kategori itu saja — bukan kegagalan global.
// ============================================================

class SharedPatientDataScreen extends ConsumerStatefulWidget {
  const SharedPatientDataScreen({
    super.key,
    this.session,
    this.apiClient,
    this.initialAssessmentPatientId,
  });

  final String? initialAssessmentPatientId;
  final AuthSession? session;
  final MalvaApiClient? apiClient;

  @override
  ConsumerState<SharedPatientDataScreen> createState() =>
      _SharedPatientDataScreenState();
}

class _SharedPatientDataScreenState
    extends ConsumerState<SharedPatientDataScreen>
    with SingleTickerProviderStateMixin {
  late final TabController _tabController;
  List<BackendPatientProfessionalLink> _links = const [];
  String? _selectedPatientId;
  bool _isLoading = true;
  String? _error;
  late final AuthSession? _owner;

  static const List<_TabSpec> _tabs = [
    _TabSpec('Mood', Icons.mood_rounded),
    _TabSpec('Jurnal', Icons.menu_book_rounded),
    _TabSpec('Obat', Icons.medication_rounded),
    _TabSpec('Target', Icons.flag_rounded),
    _TabSpec('Asesmen', Icons.fact_check_rounded),
    _TabSpec('Terapi', Icons.psychology_rounded),
  ];

  @override
  void initState() {
    super.initState();
    _owner = ref.read(currentSessionProvider);
    _tabController = TabController(
      length: _tabs.length,
      initialIndex: widget.initialAssessmentPatientId == null ? 0 : 4,
      vsync: this,
    );
    unawaited(_loadLinks());
  }

  @override
  void dispose() {
    _tabController.dispose();
    super.dispose();
  }

  Future<void> _loadLinks() async {
    final apiClient = widget.apiClient;
    final accessToken = widget.session?.accessToken;
    if (apiClient == null || accessToken == null || accessToken.isEmpty) {
      if (!mounted) return;
      setState(() {
        _isLoading = false;
        _error = 'Mode offline aktif. Hubungkan ke server untuk melihat '
            'data pasien.';
      });
      return;
    }
    setState(() {
      _isLoading = true;
      _error = null;
    });
    try {
      final links = await apiClient.listPatientProfessionalLinks(
          accessToken: accessToken);
      if (!mounted) return;
      setState(() {
        final initialPatientId = widget.initialAssessmentPatientId;
        _links = links
            .where((link) =>
                link.status == 'active' &&
                (initialPatientId == null ||
                    link.patientId == initialPatientId))
            .toList();
        _selectedPatientId = _links.firstOrNull?.patientId;
        _isLoading = false;
      });
    } on MalvaApiException catch (error) {
      if (!mounted) return;
      setState(() {
        _error = friendlyServerMessage(error.message);
        _isLoading = false;
      });
    } on Object catch (error) {
      if (!mounted) return;
      setState(() {
        _error = friendlyErrorMessage(error);
        _isLoading = false;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    if (ref.watch(currentSessionProvider) != _owner) {
      return const Scaffold(
          body: Center(child: Text('Sesi akun telah berubah.')));
    }
    return Scaffold(
      backgroundColor: const Color(0xfff8f7fa),
      appBar: AppBar(
        centerTitle: true,
        title: Text(widget.initialAssessmentPatientId == null
            ? 'Data Pasien Dibagikan'
            : 'Riwayat Asesmen'),
        backgroundColor: MalvaColors.seed,
        foregroundColor: Colors.white,
      ),
      body: _buildBody(),
    );
  }

  Widget _buildBody() {
    if (_isLoading) {
      return const Center(child: CircularProgressIndicator());
    }
    if (_error != null) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(18),
          child: SoftCard(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  _error!,
                  textAlign: TextAlign.center,
                  style: const TextStyle(
                      color: MalvaColors.danger, fontWeight: FontWeight.w700),
                ),
                const SizedBox(height: 10),
                OutlinedButton.icon(
                  onPressed: _loadLinks,
                  icon: const Icon(Icons.refresh_rounded),
                  label: const Text('Coba Lagi'),
                ),
              ],
            ),
          ),
        ),
      );
    }
    if (_links.isEmpty) {
      return const Padding(
        padding: EdgeInsets.all(18),
        child: EmptyState(
          icon: Icons.folder_shared_outlined,
          title: 'Belum ada pasien terhubung',
          subtitle:
              'Pasien terhubung setelah membeli paket atau booking sesi denganmu. '
              'Data yang mereka bagikan akan tampil di sini.',
        ),
      );
    }

    final patientId = _selectedPatientId!;
    return Column(
      children: [
        _PatientSelector(
          links: _links,
          selectedPatientId: patientId,
          onChanged: (value) => setState(() => _selectedPatientId = value),
        ),
        Material(
          color: Colors.white,
          child: TabBar(
            controller: _tabController,
            isScrollable: true,
            tabAlignment: TabAlignment.start,
            labelColor: const Color(0xff232127),
            unselectedLabelColor: Colors.black54,
            indicatorColor: MalvaColors.seed,
            tabs: [
              for (final tab in _tabs) Tab(text: tab.label),
            ],
          ),
        ),
        const Divider(height: 1),
        Expanded(
          child: TabBarView(
            controller: _tabController,
            children: [
              // Setiap tab memakai ValueKey(patientId) agar memuat ulang saat
              // pasien diganti — data lama tidak tertinggal di layar.
              _MoodTab(
                  key: ValueKey('mood_$patientId'),
                  session: widget.session,
                  apiClient: widget.apiClient,
                  patientId: patientId),
              _DiaryTab(
                  key: ValueKey('diary_$patientId'),
                  session: widget.session,
                  apiClient: widget.apiClient,
                  patientId: patientId),
              _MedicationTab(
                  key: ValueKey('med_$patientId'),
                  session: widget.session,
                  apiClient: widget.apiClient,
                  patientId: patientId),
              _GoalTab(
                  key: ValueKey('goal_$patientId'),
                  session: widget.session,
                  apiClient: widget.apiClient,
                  patientId: patientId),
              _ScreeningTab(
                  key: ValueKey('screening_$patientId'),
                  session: widget.session,
                  apiClient: widget.apiClient,
                  patientId: patientId),
              _TherapyTab(
                  key: ValueKey('therapy_$patientId'),
                  session: widget.session,
                  apiClient: widget.apiClient,
                  patientId: patientId),
            ],
          ),
        ),
      ],
    );
  }
}

class _TabSpec {
  const _TabSpec(this.label, this.icon);

  final String label;
  final IconData icon;
}

class _PatientSelector extends StatelessWidget {
  const _PatientSelector({
    required this.links,
    required this.selectedPatientId,
    required this.onChanged,
  });

  final List<BackendPatientProfessionalLink> links;
  final String selectedPatientId;
  final ValueChanged<String> onChanged;

  @override
  Widget build(BuildContext context) {
    return ColoredBox(
      color: Colors.white,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 16, 16, 10),
        child:
            Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          const Padding(
            padding: EdgeInsets.only(left: 4, bottom: 7),
            child: Text('Pilih pasien',
                style: TextStyle(
                    color: MalvaColors.seed, fontWeight: FontWeight.w800)),
          ),
          DropdownButtonFormField<String>(
            key: ValueKey(selectedPatientId),
            initialValue: selectedPatientId,
            isExpanded: true,
            decoration: const InputDecoration(
              filled: true,
              fillColor: Color(0xfff3f0f5),
              prefixIcon: Icon(Icons.person_rounded),
              border: OutlineInputBorder(
                  borderRadius: BorderRadius.all(Radius.circular(17)),
                  borderSide: BorderSide.none),
            ),
            items: [
              for (final link in links)
                DropdownMenuItem<String>(
                  value: link.patientId,
                  child: Text(
                      link.patientDisplayName.trim().isEmpty
                          ? 'Pasien Malva'
                          : link.patientDisplayName,
                      overflow: TextOverflow.ellipsis),
                ),
            ],
            onChanged: (value) {
              if (value != null) onChanged(value);
            },
          ),
        ]),
      ),
    );
  }
}

/// Status pemuatan generik untuk satu tab data pasien.
enum _LoadState { loading, ready, notShared, error }

/// Basis bersama untuk tab data read-only: memuat satu sumber data, memetakan
/// 403 menjadi "belum membagikan", dan menyediakan empty/error state yang
/// konsisten. Subclass mengisi [loadData] dan [buildContent].
abstract class _PatientDataTabState<T> extends ConsumerStatefulWidget {
  const _PatientDataTabState({
    super.key,
    required this.session,
    required this.apiClient,
    required this.patientId,
  });

  final AuthSession? session;
  final MalvaApiClient? apiClient;
  final String patientId;
}

abstract class _PatientDataTabStateBase<T, W extends _PatientDataTabState<T>>
    extends ConsumerState<W> {
  _LoadState _state = _LoadState.loading;
  T? _data;
  String? _errorMessage;

  /// Muat data dari server untuk [W.patientId]. Boleh melempar
  /// [MalvaApiException] (403 ditangani otomatis).
  Future<T> loadData(MalvaApiClient apiClient, String accessToken);

  /// Nama kategori untuk pesan "belum membagikan data <kategori>".
  String get categoryLabel;

  /// Ikon empty state.
  String get emptyAsset;

  /// Pesan empty state (data kosong tetapi berhasil dimuat).
  String get emptyMessage;

  /// Bangun isi saat data tersedia.
  Widget buildContent(BuildContext context, T data);

  /// True bila [data] dianggap kosong (mis. list kosong).
  bool isEmpty(T data);

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  Future<void> _load() async {
    final apiClient = widget.apiClient;
    final accessToken = widget.session?.accessToken;
    if (apiClient == null || accessToken == null || accessToken.isEmpty) {
      setState(() {
        _state = _LoadState.error;
        _errorMessage = 'Mode offline aktif.';
      });
      return;
    }
    setState(() {
      _state = _LoadState.loading;
      _errorMessage = null;
    });
    try {
      final data = await loadData(apiClient, accessToken);
      if (!mounted) return;
      setState(() {
        _data = data;
        _state = _LoadState.ready;
      });
    } on MalvaApiException catch (error) {
      if (!mounted) return;
      setState(() {
        if (error.statusCode == 403) {
          _state = _LoadState.notShared;
        } else {
          _state = _LoadState.error;
          _errorMessage = friendlyServerMessage(error.message);
        }
      });
    } on Object catch (error) {
      if (!mounted) return;
      setState(() {
        _state = _LoadState.error;
        _errorMessage = friendlyErrorMessage(error);
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    switch (_state) {
      case _LoadState.loading:
        return const Center(child: CircularProgressIndicator());
      case _LoadState.notShared:
        return _DataNotice(
          asset: emptyAsset,
          message: 'Pasien belum membagikan data $categoryLabel.',
        );
      case _LoadState.error:
        return _DataNotice(
          icon: Icons.cloud_off_rounded,
          message: _errorMessage ?? 'Terjadi kendala. Silakan coba lagi.',
          onRetry: _load,
        );
      case _LoadState.ready:
        final data = _data;
        if (data == null || isEmpty(data)) {
          return _DataNotice(asset: emptyAsset, message: emptyMessage);
        }
        return RefreshIndicator(
          onRefresh: _load,
          child: ListView(
            padding: const EdgeInsets.all(16),
            children: [buildContent(context, data)],
          ),
        );
    }
  }
}

class _DataNotice extends StatelessWidget {
  const _DataNotice({
    this.icon,
    this.asset,
    required this.message,
    this.onRetry,
  });

  final IconData? icon;
  final String? asset;
  final String message;
  final VoidCallback? onRetry;

  @override
  Widget build(BuildContext context) {
    return ListView(
      padding: const EdgeInsets.all(18),
      children: [
        SoftCard(
          child: Column(
            children: [
              if (asset case final asset?)
                Image.asset(asset,
                    width: 100,
                    height: 100,
                    cacheWidth: 300,
                    excludeFromSemantics: true)
              else
                Icon(icon, size: 40, color: Colors.black38),
              const SizedBox(height: 12),
              Text(
                message,
                textAlign: TextAlign.center,
                style: const TextStyle(
                    color: Colors.black54, fontWeight: FontWeight.w600),
              ),
              if (onRetry != null) ...[
                const SizedBox(height: 10),
                OutlinedButton.icon(
                  onPressed: onRetry,
                  icon: const Icon(Icons.refresh_rounded),
                  label: const Text('Coba Lagi'),
                ),
              ],
            ],
          ),
        ),
      ],
    );
  }
}

// ---------------- MOOD ----------------

class _MoodTab extends _PatientDataTabState<List<BackendMoodCheckin>> {
  const _MoodTab({
    super.key,
    required super.session,
    required super.apiClient,
    required super.patientId,
  });

  @override
  ConsumerState<_MoodTab> createState() => _MoodTabState();
}

class _MoodTabState
    extends _PatientDataTabStateBase<List<BackendMoodCheckin>, _MoodTab> {
  @override
  String get categoryLabel => 'mood';

  @override
  String get emptyAsset => 'assets/care/shared-empty-mood.png';

  @override
  String get emptyMessage => 'Belum ada catatan mood yang dibagikan.';

  @override
  bool isEmpty(List<BackendMoodCheckin> data) => data.isEmpty;

  @override
  Future<List<BackendMoodCheckin>> loadData(
      MalvaApiClient apiClient, String accessToken) {
    return apiClient.listMoodCheckins(
        accessToken: accessToken, patientId: widget.patientId, limit: 0);
  }

  @override
  Widget buildContent(BuildContext context, List<BackendMoodCheckin> data) {
    return MoodInsights(
        entries: data
            .where((m) => m.occurredAt != null)
            .map(moodEntryFromBackend)
            .toList());
  }
}

// ---------------- DIARY ----------------

class _DiaryTab extends _PatientDataTabState<List<BackendDiaryEntry>> {
  const _DiaryTab({
    super.key,
    required super.session,
    required super.apiClient,
    required super.patientId,
  });

  @override
  ConsumerState<_DiaryTab> createState() => _DiaryTabState();
}

class _DiaryTabState
    extends _PatientDataTabStateBase<List<BackendDiaryEntry>, _DiaryTab> {
  @override
  String get categoryLabel => 'diary';

  @override
  String get emptyAsset => 'assets/care/shared-empty-journal.png';

  @override
  String get emptyMessage => 'Belum ada jurnal yang dibagikan.';

  @override
  bool isEmpty(List<BackendDiaryEntry> data) => data.isEmpty;

  @override
  Future<List<BackendDiaryEntry>> loadData(
      MalvaApiClient apiClient, String accessToken) {
    return apiClient.listDiaryEntries(
        accessToken: accessToken, patientId: widget.patientId);
  }

  @override
  Widget buildContent(BuildContext context, List<BackendDiaryEntry> data) {
    final api =
        widget.apiClient ?? ref.read(apiClientProvider) ?? MalvaApiClient();
    final token =
        (ref.read(currentSessionProvider) ?? widget.session)?.accessToken;
    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 522),
        child: Column(children: [
          for (final entry in data)
            Padding(
              padding: const EdgeInsets.only(bottom: 14),
              child: _SharedDiaryCard(entry: entry, api: api, token: token),
            ),
        ]),
      ),
    );
  }
}

class _SharedDiaryCard extends StatelessWidget {
  const _SharedDiaryCard({required this.entry, required this.api, this.token});
  final BackendDiaryEntry entry;
  final MalvaApiClient api;
  final String? token;

  @override
  Widget build(BuildContext context) {
    final content = DiaryContent.parse(entry.note);
    final palette = diaryPalettes[content.palette];
    final date = entry.occurredAt == null ? null : toWib(entry.occurredAt!);
    final title = entry.title.isEmpty ? 'Catatan jurnal' : entry.title;
    final media = [
      for (final kind in const ['photo', 'drawing'])
        if (content.media.where((item) => item.kind == kind).firstOrNull
            case final DiaryMedia item)
          item,
    ];
    return SoftCard(
      radius: 26,
      color: Colors.white,
      outline: const BorderSide(color: Color(0xffe6ddec)),
      padding: const EdgeInsets.all(18),
      onTap: () => showModalBottomSheet<void>(
        context: context,
        isScrollControlled: true,
        useSafeArea: true,
        builder: (_) => FractionallySizedBox(
          heightFactor: .90,
          child: ListView(padding: const EdgeInsets.all(20), children: [
            Text(title, style: Theme.of(context).textTheme.titleLarge),
            if (date != null)
              Text('${wibWeekdayName(date)}, ${diaryDate(date)}'),
            const SizedBox(height: 12),
            DiaryBody(
                note: entry.note, api: api, token: token, mediaGrid: true),
          ]),
        ),
      ),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          if (date != null) ...[
            Container(
              width: 48,
              padding: const EdgeInsets.symmetric(vertical: 9),
              decoration: BoxDecoration(
                color: palette?.$2 ?? const Color(0xfff3e9f8),
                borderRadius: BorderRadius.circular(16),
              ),
              child: Column(children: [
                Text('${date.day}',
                    style: TextStyle(
                        fontSize: 20,
                        color: palette?.$3 ?? diaryPlum,
                        fontWeight: FontWeight.w900)),
                Text(diaryMonths[date.month - 1].substring(0, 3).toUpperCase(),
                    style: TextStyle(
                        fontSize: 10,
                        color: palette?.$3 ?? diaryPlum,
                        fontWeight: FontWeight.w800)),
              ]),
            ),
            const SizedBox(width: 12),
          ],
          Expanded(
              child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                if (date != null)
                  Text('${wibWeekdayName(date)}, ${diaryDate(date)}',
                      style: const TextStyle(
                          color: Color(0xff7f7b87), fontSize: 12)),
                if (content.inVault) ...[
                  const SizedBox(height: 4),
                  const StatusPill(
                      label: 'Ruang Positif',
                      color: MalvaColors.seed,
                      icon: Icons.bookmark_rounded),
                ],
                const SizedBox(height: 5),
                Text(title,
                    style: const TextStyle(
                        fontSize: 18, fontWeight: FontWeight.w900)),
              ])),
          if (palette != null) ...[
            const SizedBox(width: 5),
            DiaryPalettePill(palette: content.palette),
          ],
        ]),
        if (content.text.isNotEmpty) ...[
          const SizedBox(height: 16),
          Text(content.text,
              maxLines: 3,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(
                  fontSize: 14, height: 1.5, color: Color(0xff47434d))),
        ],
        if (media.isNotEmpty) ...[
          const SizedBox(height: 16),
          Row(children: [
            for (final (index, item) in media.indexed) ...[
              if (index > 0) const SizedBox(width: 10),
              Expanded(
                  child: SizedBox(
                height: 116,
                child: Stack(fit: StackFit.expand, children: [
                  DiaryImage(
                      media: item,
                      api: api,
                      token: token,
                      preview: true,
                      showLabel: false),
                  Positioned(
                      left: 7,
                      bottom: 7,
                      child: DecoratedBox(
                        decoration: BoxDecoration(
                            color: Colors.white,
                            borderRadius: BorderRadius.circular(8)),
                        child: Padding(
                            padding: const EdgeInsets.symmetric(
                                horizontal: 8, vertical: 4),
                            child:
                                Row(mainAxisSize: MainAxisSize.min, children: [
                              Icon(
                                  item.kind == 'drawing'
                                      ? Icons.draw_outlined
                                      : Icons.image_outlined,
                                  size: 13,
                                  color: MalvaColors.seed),
                              const SizedBox(width: 5),
                              Text(item.kind == 'drawing' ? 'Gambar' : 'Foto'),
                            ])),
                      )),
                ]),
              )),
            ],
          ]),
        ],
        const SizedBox(height: 12),
        Row(children: [
          Expanded(child: DiaryTags(tags: content.tags)),
          const Icon(Icons.chevron_right_rounded, color: Color(0xff9a969f)),
        ]),
      ]),
    );
  }
}

// ---------------- OBAT ----------------

class _MedicationTab extends _PatientDataTabState<List<Medication>> {
  const _MedicationTab({
    super.key,
    required super.session,
    required super.apiClient,
    required super.patientId,
  });

  @override
  ConsumerState<_MedicationTab> createState() => _MedicationTabState();
}

class _MedicationTabState
    extends _PatientDataTabStateBase<List<Medication>, _MedicationTab> {
  @override
  String get categoryLabel => 'obat';

  @override
  String get emptyAsset => 'assets/care/shared-empty-medication.png';

  @override
  String get emptyMessage => 'Belum ada data obat yang dibagikan.';

  @override
  bool isEmpty(List<Medication> data) => data.isEmpty;

  @override
  Future<List<Medication>> loadData(
      MalvaApiClient apiClient, String accessToken) async {
    final results = await Future.wait([
      apiClient.listMedications(
          accessToken: accessToken, patientId: widget.patientId),
      apiClient.listMedicationLogs(
          accessToken: accessToken, patientId: widget.patientId, limit: 0),
    ]);
    final items = results[0] as List<BackendMedication>;
    final logs = results[1] as List<BackendMedicationLog>;
    final byId = <String, DateTime>{};
    final byName = <String, DateTime>{};
    for (final log in logs) {
      if (log.status != 'taken' && log.status != 'partial') continue;
      final time = log.takenAt ?? log.createdAt;
      if (time == null) continue;
      final legacy = isTemporaryMedicationId(log.medicationId);
      final index = legacy ? byName : byId;
      final key =
          legacy ? log.medicationName.trim().toLowerCase() : log.medicationId;
      final previous = index[key];
      if (previous == null || time.isAfter(previous)) index[key] = time;
    }
    return items.map((item) {
      final current = byId[item.id];
      final legacy = byName[item.name.trim().toLowerCase()];
      final lastTaken = current == null || (legacy?.isAfter(current) ?? false)
          ? legacy
          : current;
      return item.toMedication().copyWith(lastTakenAt: lastTaken);
    }).toList(growable: false);
  }

  @override
  Widget buildContent(BuildContext context, List<Medication> data) =>
      Column(children: [
        for (final item in data)
          Padding(
            padding: const EdgeInsets.only(bottom: 14),
            child: MedicationCard(medication: item, readOnly: true),
          ),
      ]);
}

// ---------------- GOALS ----------------

class _GoalTab extends _PatientDataTabState<List<BackendGoal>> {
  const _GoalTab({
    super.key,
    required super.session,
    required super.apiClient,
    required super.patientId,
  });

  @override
  ConsumerState<_GoalTab> createState() => _GoalTabState();
}

class _GoalTabState
    extends _PatientDataTabStateBase<List<BackendGoal>, _GoalTab> {
  @override
  String get categoryLabel => 'tujuan terapi';

  @override
  String get emptyAsset => 'assets/care/shared-empty-goal.png';

  @override
  String get emptyMessage => 'Belum ada tujuan terapi yang dibagikan.';

  @override
  bool isEmpty(List<BackendGoal> data) => data.isEmpty;

  @override
  Future<List<BackendGoal>> loadData(
      MalvaApiClient apiClient, String accessToken) {
    return apiClient.listGoals(
        accessToken: accessToken, patientId: widget.patientId);
  }

  @override
  Widget buildContent(BuildContext context, List<BackendGoal> data) =>
      Column(children: [
        for (final goal in data) SessionGoalCard(goal, sharedView: true),
      ]);
}

// ---------------- SCREENING ----------------

class _ScreeningTab extends _PatientDataTabState<List<AssessmentHistoryEntry>> {
  const _ScreeningTab({
    super.key,
    required super.session,
    required super.apiClient,
    required super.patientId,
  });

  @override
  ConsumerState<_ScreeningTab> createState() => _ScreeningTabState();
}

class _ScreeningTabState extends _PatientDataTabStateBase<
    List<AssessmentHistoryEntry>, _ScreeningTab> {
  @override
  String get categoryLabel => 'screening';

  @override
  String get emptyAsset => 'assets/care/shared-empty-screening.png';

  @override
  String get emptyMessage => 'Belum ada hasil skrining yang dibagikan.';

  @override
  bool isEmpty(List<AssessmentHistoryEntry> data) => data.isEmpty;

  @override
  Future<List<AssessmentHistoryEntry>> loadData(
          MalvaApiClient apiClient, String accessToken) =>
      loadAssessmentHistory(
          api: apiClient,
          accessToken: accessToken,
          patientId: widget.patientId);

  @override
  Widget buildContent(
          BuildContext context, List<AssessmentHistoryEntry> data) =>
      Column(children: [
        for (final entry in data) ...[
          AssessmentHistoryCard(
              entry: entry,
              onTap: () => showAssessmentHistoryDetail(context, entry)),
          const SizedBox(height: 12),
        ],
      ]);
}

// ---------------- TERAPI ----------------

class _TherapyTab extends _PatientDataTabState<List<BackendTherapySubmission>> {
  const _TherapyTab({
    super.key,
    required super.session,
    required super.apiClient,
    required super.patientId,
  });

  @override
  ConsumerState<_TherapyTab> createState() => _TherapyTabState();
}

class _TherapyTabState extends _PatientDataTabStateBase<
    List<BackendTherapySubmission>, _TherapyTab> {
  @override
  String get categoryLabel => 'terapi';

  @override
  String get emptyAsset => 'assets/care/shared-empty-therapy.png';

  @override
  String get emptyMessage => 'Belum ada lembar kerja terapi yang dibagikan.';

  @override
  bool isEmpty(List<BackendTherapySubmission> data) => data.isEmpty;

  @override
  Future<List<BackendTherapySubmission>> loadData(
      MalvaApiClient apiClient, String accessToken) async {
    final submissions = await apiClient.listTherapySubmissions(
        accessToken: accessToken, patientId: widget.patientId, limit: 0);
    return submissions.where(isTherapyRecordSubmission).toList();
  }

  @override
  Widget buildContent(
      BuildContext context, List<BackendTherapySubmission> data) {
    return Column(children: [
      for (final submission in data)
        Padding(
          padding: const EdgeInsets.only(bottom: 12),
          child: _therapyCard(context, submission),
        ),
    ]);
  }

  Widget _therapyCard(
      BuildContext context, BackendTherapySubmission submission) {
    final (icon, color, tint) = switch (submission.moduleId) {
      'tipp' => (
          Icons.monitor_heart_outlined,
          MalvaColors.seed,
          const Color(0xfff4edf9)
        ),
      'abcde' => (
          Icons.self_improvement_rounded,
          MalvaColors.seed,
          const Color(0xfff4edf9)
        ),
      'breathing' || 'paced_breathing' => (
          Icons.air_rounded,
          const Color(0xff138b83),
          const Color(0xffe3f5f1)
        ),
      'pmr' => (
          Icons.accessibility_new_rounded,
          MalvaColors.seed,
          const Color(0xfff4edf9)
        ),
      _ => (
          Icons.psychology_outlined,
          MalvaColors.seed,
          const Color(0xfff4edf9)
        ),
    };
    final date = submission.createdDateTime;
    return SoftCard(
      onTap: () => showTherapyRecordDetail(context, submission),
      radius: 24,
      color: Colors.white,
      outline: const BorderSide(color: Color(0xffeae7ee)),
      padding: const EdgeInsets.all(18),
      child: Row(children: [
        CircleAvatar(
            radius: 22, backgroundColor: tint, child: Icon(icon, color: color)),
        const SizedBox(width: 14),
        Expanded(
            child:
                Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(
              submission.title.isEmpty
                  ? 'Lembar Kerja Terapi'
                  : submission.title,
              style:
                  const TextStyle(fontWeight: FontWeight.w800, fontSize: 16)),
          if (date != null) ...[
            const SizedBox(height: 7),
            Row(children: [
              const Icon(Icons.schedule, size: 14, color: Color(0xff85808d)),
              const SizedBox(width: 6),
              Flexible(
                  child: Text(
                      '${formatWibDate(date)} • ${formatWibBubbleTime(date)}',
                      style: const TextStyle(
                          color: Color(0xff797482), fontSize: 13))),
            ]),
          ],
        ])),
        const SizedBox(width: 6),
        const Icon(Icons.chevron_right_rounded, color: Color(0xff9a969f)),
      ]),
    );
  }
}
