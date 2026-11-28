export 'prescription_wizard_screen.dart' show EPrescriptionFormScreen;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../models.dart';
import '../../professional_role.dart';
import '../../providers/providers.dart';
import '../../services/malva_api_client.dart';
import '../../time/wib.dart';
import '../../widgets/friendly_error.dart';
import '../../widgets/malva_components.dart';
import 'prescription_widgets.dart';
import 'prescription_wizard_screen.dart';

class EPrescriptionScreen extends ConsumerStatefulWidget {
  const EPrescriptionScreen(
      {super.key,
      this.session,
      this.apiClient,
      this.preselectedPatientId = '',
      this.preselectedPatientName = ''});
  final AuthSession? session;
  final MalvaApiClient? apiClient;
  final String preselectedPatientId;
  final String preselectedPatientName;
  @override
  ConsumerState<EPrescriptionScreen> createState() =>
      _EPrescriptionScreenState();
}

class _EPrescriptionScreenState extends ConsumerState<EPrescriptionScreen> {
  final _search = TextEditingController();
  late final PrescriptionAccountGuard _account;
  List<BackendEPrescription> _prescriptions = [];
  List<BackendPatientProfessionalLink> _links = [];
  bool _loading = true;
  bool _psychiatrist = false;
  String? _error;
  int _request = 0;
  AuthSession? get _session =>
      _account.session(ref.read(authStateProvider).session);
  @override
  void initState() {
    super.initState();
    _account = PrescriptionAccountGuard(
        widget.session, ref.read(authStateProvider).session);
    _load();
  }

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    final generation = ++_request;
    final api = widget.apiClient;
    final session = _session;
    if (api == null || session?.accessToken?.isNotEmpty != true) {
      if (mounted)
        setState(() {
          _loading = false;
          _error = 'Hubungkan ke server untuk melihat resep.';
        });
      return;
    }
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final results = await Future.wait([
        api.listEPrescriptions(accessToken: session!.accessToken!),
        api.listPatientProfessionalLinks(accessToken: session.accessToken!),
        api.getMyCredentials(accessToken: session.accessToken!)
      ]);
      if (!mounted || generation != _request || _session == null) return;
      final credential = results[2] as BackendProfessionalCredential?;
      setState(() {
        _prescriptions = results[0] as List<BackendEPrescription>;
        _links = results[1] as List<BackendPatientProfessionalLink>;
        _psychiatrist = credential != null &&
            isPsychiatristSpecialization(credential.specialization) &&
            credential.verificationStatus.toUpperCase() == 'VERIFIED';
        _loading = false;
      });
    } on Object catch (e) {
      if (mounted && generation == _request && _session != null)
        setState(() {
          _loading = false;
          _error = friendlyErrorMessage(e);
        });
    }
  }

  String _patient(BackendEPrescription rx) =>
      _links
          .where((l) => l.patientId == rx.patientId)
          .firstOrNull
          ?.patientDisplayName ??
      (widget.preselectedPatientId == rx.patientId &&
              widget.preselectedPatientName.isNotEmpty
          ? widget.preselectedPatientName
          : 'Pasien terhubung');
  Future<void> _detail(BackendEPrescription rx) async {
    await Navigator.push<bool>(
        context,
        MaterialPageRoute(
            builder: (_) => EPrescriptionDetailScreen(
                session: _session,
                apiClient: widget.apiClient,
                prescriptionId: rx.id,
                patientName: _patient(rx))));
    if (mounted && _session != null) await _load();
  }

  Future<void> _edit(BackendEPrescription rx) async {
    if (rx.items.isEmpty) return;
    await _openPrescriptionEditor(context, _session, widget.apiClient, rx);
    if (mounted && _session != null) await _load();
  }

  Future<void> _delete(BackendEPrescription rx) async {
    if (!await confirmPrescriptionDelete(context) || !mounted) return;
    final session = _session;
    final api = widget.apiClient;
    if (session?.accessToken == null || api == null) return;
    try {
      await api.deleteEPrescription(
          accessToken: session!.accessToken!, prescriptionId: rx.id);
      if (mounted && _session != null) await _load();
    } on Object catch (e) {
      if (mounted && _session != null)
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text(friendlyErrorMessage(e))));
    }
  }

  @override
  Widget build(BuildContext context) {
    final active = ref.watch(authStateProvider).session;
    final valid = _account.current(active);
    final query = _search.text.trim().toLowerCase();
    final shown = _prescriptions
        .where((rx) => (query.isEmpty ||
            [_patient(rx), rx.qrToken, ...rx.items.map((i) => i.name)]
                .any((s) => s.toLowerCase().contains(query))))
        .toList();
    return Scaffold(
        backgroundColor: prescriptionBackground,
        appBar: prescriptionAppBar(
          title: 'E-Prescription',
          subtitle: 'Manajemen Resep Digital',
        ),
        floatingActionButton: valid && !_loading && _psychiatrist
            ? FloatingActionButton.extended(
                heroTag: 'erx_add_fab',
                backgroundColor: prescriptionPurple,
                foregroundColor: Colors.white,
                icon: const Icon(Icons.add),
                label: const Text('Resep Baru',
                    style: TextStyle(
                        fontFamily: 'Roboto', fontWeight: FontWeight.w800)),
                onPressed: () async {
                  await Navigator.push(
                      context,
                      MaterialPageRoute(
                          builder: (_) => EPrescriptionDraftScreen(
                              session: _session,
                              apiClient: widget.apiClient,
                              links: _links,
                              preselectedPatientId: widget.preselectedPatientId,
                              preselectedPatientName:
                                  widget.preselectedPatientName)));
                  if (mounted && _session != null) await _load();
                })
            : null,
        body: !valid
            ? const Center(
                child: Text('Sesi akun berubah. Buka kembali halaman resep.'))
            : RefreshIndicator(
                onRefresh: _load,
                child: ListView(
                    padding: const EdgeInsets.fromLTRB(18, 20, 18, 100),
                    children: [
                      TextField(
                        controller: _search,
                        onChanged: (_) => setState(() {}),
                        decoration: InputDecoration(
                          hintText: 'Cari nama pasien, obat, atau kode QR…',
                          prefixIcon: const Icon(Icons.search,
                              color: prescriptionHeader),
                          filled: true,
                          fillColor: Colors.white,
                          enabledBorder: OutlineInputBorder(
                            borderRadius: BorderRadius.circular(28),
                            borderSide: const BorderSide(
                                color: Color(0xffa778ae), width: 1.5),
                          ),
                          border: OutlineInputBorder(
                              borderRadius: BorderRadius.circular(28)),
                        ),
                      ),
                      const SizedBox(height: 18),
                      if (_loading)
                        const Center(child: CircularProgressIndicator())
                      else if (_error != null)
                        PrescriptionPanel(
                            child: Column(children: [
                          Text(_error!),
                          TextButton.icon(
                              onPressed: _load,
                              icon: const Icon(Icons.refresh),
                              label: const Text('Coba Lagi'))
                        ]))
                      else if (!_psychiatrist)
                        const PrescriptionPanel(
                            child: Text(
                                'Hanya Psikiater (Sp.KJ) terverifikasi yang dapat meresepkan obat.'))
                      else if (shown.isEmpty)
                        EmptyState(
                            icon: Icons.medication_outlined,
                            title: query.isEmpty
                                ? 'Belum ada resep'
                                : 'Resep tidak ditemukan',
                            subtitle: query.isEmpty
                                ? 'Resep yang diterbitkan akan tercatat di sini.'
                                : 'Coba kata pencarian lain.')
                      else
                        for (final rx in shown) ...[
                          _PrescriptionCard(
                              rx: rx,
                              patientName: _patient(rx),
                              onDetail: () => _detail(rx),
                              onEdit: () => _edit(rx),
                              onDelete: () => _delete(rx)),
                          const SizedBox(height: 16),
                        ],
                    ])));
  }
}

class EPrescriptionDraftScreen extends ConsumerStatefulWidget {
  const EPrescriptionDraftScreen({
    super.key,
    this.session,
    this.apiClient,
    this.links = const [],
    this.preselectedPatientId = '',
    this.preselectedPatientName = '',
    this.canWritePrescription,
  });

  final AuthSession? session;
  final MalvaApiClient? apiClient;
  final List<BackendPatientProfessionalLink> links;
  final String preselectedPatientId, preselectedPatientName;
  final bool Function()? canWritePrescription;

  @override
  ConsumerState<EPrescriptionDraftScreen> createState() =>
      _EPrescriptionDraftState();
}

class _EPrescriptionDraftState extends ConsumerState<EPrescriptionDraftScreen> {
  late final PrescriptionAccountGuard _account;
  late final Map<String, String> _patients;
  late String? _patient;
  final _items = <BackendEPrescriptionItem>[];
  bool _saving = false;
  String? _error;

  AuthSession? get _session =>
      _account.session(ref.read(authStateProvider).session);

  @override
  void initState() {
    super.initState();
    _account = PrescriptionAccountGuard(
        widget.session, ref.read(authStateProvider).session);
    _patients = {
      for (final link in widget.links)
        if (link.status == 'active')
          link.patientId: link.patientDisplayName.isEmpty
              ? 'Pasien terhubung'
              : link.patientDisplayName,
    };
    if (widget.preselectedPatientId.isNotEmpty) {
      _patients.putIfAbsent(
          widget.preselectedPatientId,
          () => widget.preselectedPatientName.isEmpty
              ? 'Pasien terhubung'
              : widget.preselectedPatientName);
    }
    _patient = widget.preselectedPatientId.isNotEmpty
        ? widget.preselectedPatientId
        : _patients.length == 1
            ? _patients.keys.single
            : null;
  }

  Future<void> _edit([int? index]) async {
    final patient = _patient;
    if (patient == null || _saving) return;
    final item = await Navigator.of(context).push<BackendEPrescriptionItem>(
      MaterialPageRoute(
          builder: (_) => EPrescriptionFormScreen(
                session: _session,
                preselectedPatientId: patient,
                sessionDraft: true,
                draftItem: index == null ? null : _items[index],
              )),
    );
    if (!mounted || _session == null || item == null) return;
    setState(() {
      _error = null;
      if (index == null) {
        _items.add(item);
      } else {
        _items[index] = item;
      }
    });
  }

  Future<void> _issue() async {
    final patient = _patient;
    final session = _session;
    final api = widget.apiClient;
    final token = session?.accessToken;
    if (_saving ||
        patient == null ||
        _items.isEmpty ||
        token == null ||
        api == null) return;
    if (widget.canWritePrescription?.call() == false) {
      setState(() => _error = 'Sesi berakhir.');
      return;
    }
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      final rx = await api.createEPrescription(
          accessToken: token, patientId: patient, items: List.of(_items));
      if (!mounted || _session == null) return;
      Navigator.of(context).pushReplacement(MaterialPageRoute(
        builder: (_) => EPrescriptionDetailScreen(
          session: _session,
          apiClient: api,
          prescriptionId: rx.id,
          patientName: _patients[patient]!,
          initial: rx,
          canWritePrescription: widget.canWritePrescription,
        ),
      ));
    } on Object catch (e) {
      if (mounted && _session != null)
        setState(() => _error = friendlyErrorMessage(e));
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final valid = _account.current(ref.watch(authStateProvider).session);
    final patientName = _patients[_patient];
    return PopScope(
        canPop: !_saving,
        child: Scaffold(
          backgroundColor: prescriptionBackground,
          appBar: prescriptionAppBar(
              title: 'Buat Resep Baru',
              subtitle: '1 QR Code untuk banyak obat'),
          bottomNavigationBar: valid
              ? PrescriptionFooter(
                  busy: _saving,
                  error: _error,
                  icon: Icons.qr_code_rounded,
                  label: 'Terbitkan Resep (${_items.length} Obat)',
                  onPressed:
                      _items.isNotEmpty && _patient != null ? _issue : null,
                )
              : null,
          body: !valid
              ? const Center(
                  child: Text('Sesi akun berubah. Buka kembali halaman resep.'))
              : ListView(
                  padding: const EdgeInsets.fromLTRB(19, 16, 19, 22),
                  children: [
                      PrescriptionPanel(
                          padding: const EdgeInsets.all(15),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              const Text('PASIEN PENERIMA RESEP',
                                  style: _sectionStyle),
                              const SizedBox(height: 8),
                              DropdownButtonFormField<String>(
                                initialValue: _patient,
                                hint: const Text('Pilih pasien'),
                                isExpanded: true,
                                style: const TextStyle(
                                    fontSize: 15,
                                    fontWeight: FontWeight.w700,
                                    color: Color(0xff1d2939)),
                                decoration: InputDecoration(
                                  filled: true,
                                  fillColor: prescriptionBackground,
                                  contentPadding: const EdgeInsets.symmetric(
                                      horizontal: 15, vertical: 10),
                                  border: OutlineInputBorder(
                                      borderRadius: BorderRadius.circular(15),
                                      borderSide: const BorderSide(
                                          color: Color(0xffdce2e8))),
                                ),
                                items: [
                                  for (final p in _patients.entries)
                                    DropdownMenuItem(
                                        value: p.key,
                                        child: Text(p.value,
                                            overflow: TextOverflow.ellipsis)),
                                ],
                                onChanged: _saving || _patients.isEmpty
                                    ? null
                                    : (value) => setState(() {
                                          _patient = value;
                                          _error = null;
                                        }),
                              ),
                              if (_patients.isEmpty)
                                const Padding(
                                    padding: EdgeInsets.only(top: 8),
                                    child: Text('Belum ada pasien terhubung.')),
                            ],
                          )),
                      const SizedBox(height: 18),
                      _PrescriptionHeading(
                          label: 'DAFTAR OBAT DALAM RESEP',
                          count: _items.length),
                      const SizedBox(height: 18),
                      if (_items.isEmpty)
                        PrescriptionPanel(
                            padding: const EdgeInsets.all(22),
                            child: Column(children: [
                              Container(
                                  width: 46,
                                  height: 46,
                                  alignment: Alignment.center,
                                  decoration: BoxDecoration(
                                      color: prescriptionTint,
                                      borderRadius: BorderRadius.circular(16)),
                                  child: const Icon(Icons.assignment_add,
                                      color: prescriptionHeader, size: 24)),
                              const SizedBox(height: 10),
                              const Text('Belum ada obat ditambahkan',
                                  textAlign: TextAlign.center,
                                  style: TextStyle(
                                      fontSize: 15,
                                      fontWeight: FontWeight.w800)),
                              const SizedBox(height: 8),
                              Text(
                                  patientName == null
                                      ? 'Pilih pasien untuk menambahkan obat.'
                                      : 'Tambahkan satu atau beberapa obat untuk pasien $patientName dalam 1 QR Code.',
                                  style:
                                      const TextStyle(color: prescriptionMuted),
                                  textAlign: TextAlign.center),
                            ])),
                      for (var i = 0; i < _items.length; i++) ...[
                        if (i > 0) const SizedBox(height: 10),
                        _PrescriptionDrugCard(
                            item: _items[i],
                            onEdit: _saving ? null : () => _edit(i),
                            onDelete: _saving
                                ? null
                                : () => setState(() {
                                      _items.removeAt(i);
                                      _error = null;
                                    })),
                      ],
                      const SizedBox(height: 16),
                      CustomPaint(
                        foregroundPainter: const _DashedPrescriptionBorder(),
                        child: FilledButton.icon(
                          onPressed:
                              _patient == null || _saving || _items.length >= 50
                                  ? null
                                  : _edit,
                          style: FilledButton.styleFrom(
                            backgroundColor: const Color(0xfff5eef8),
                            foregroundColor: prescriptionHeader,
                            textStyle: const TextStyle(fontFamily: 'Roboto'),
                            minimumSize: const Size(0, 49),
                            shape: RoundedRectangleBorder(
                                borderRadius: BorderRadius.circular(15)),
                          ),
                          icon: const Icon(Icons.add_circle_outline, size: 21),
                          label: Text(
                              _items.isEmpty
                                  ? 'Tambah Obat Pertama'
                                  : 'Tambah Obat Lain',
                              style:
                                  const TextStyle(fontWeight: FontWeight.w800)),
                        ),
                      ),
                    ]),
        ));
  }
}

const _sectionStyle = TextStyle(
    color: prescriptionMuted,
    fontSize: 12,
    fontWeight: FontWeight.w800,
    letterSpacing: .45);

class _PrescriptionHeading extends StatelessWidget {
  const _PrescriptionHeading({required this.label, required this.count});
  final String label;
  final int count;
  @override
  Widget build(BuildContext context) => Row(children: [
        Expanded(child: Text(label, style: _sectionStyle)),
        const SizedBox(width: 8),
        Text('$count Item',
            style: const TextStyle(
                color: prescriptionHeader, fontWeight: FontWeight.w800)),
      ]);
}

class _DashedPrescriptionBorder extends CustomPainter {
  const _DashedPrescriptionBorder();
  @override
  void paint(Canvas canvas, Size size) {
    final frame = Path()
      ..addRRect(RRect.fromRectAndRadius(
          (Offset.zero & size).deflate(1), const Radius.circular(15)));
    final border = Paint()
      ..color = const Color(0xffbe98c5)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.5;
    for (final edge in frame.computeMetrics()) {
      for (var at = 0.0; at < edge.length; at += 6) {
        canvas.drawPath(
            edge.extractPath(at, (at + 3.7).clamp(0, edge.length)), border);
      }
    }
  }

  @override
  bool shouldRepaint(covariant _DashedPrescriptionBorder oldDelegate) => false;
}

class _PrescriptionDrugCard extends StatelessWidget {
  const _PrescriptionDrugCard({required this.item, this.onEdit, this.onDelete});
  final BackendEPrescriptionItem item;
  final VoidCallback? onEdit, onDelete;

  @override
  Widget build(BuildContext context) {
    final schedule = item.schedule;
    final note = schedule?.instructions.trim() ?? '';
    final daily = schedule != null &&
        schedule.times.isNotEmpty &&
        schedule.intervalHours == 0 &&
        schedule.intervalDays <= 1 &&
        schedule.intervalMonths == 0;
    final timing = daily
        ? '${schedule.times.length}x sehari (${schedule.label.replaceFirst(' • ', ') • ')}'
        : schedule?.label ?? item.frequency;
    return PrescriptionPanel(
        padding: const EdgeInsets.all(15),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
              const PrescriptionBottle(size: 43),
              const SizedBox(width: 11),
              Expanded(
                  child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                    Text.rich(TextSpan(
                        text: item.name,
                        style: const TextStyle(
                            fontWeight: FontWeight.w800, fontSize: 15),
                        children: [
                          if (item.dosage.isNotEmpty)
                            TextSpan(
                                text:
                                    ' (${item.dosage.replaceFirst(RegExp(r'\s+'), '')})',
                                style:
                                    const TextStyle(color: prescriptionHeader)),
                        ])),
                    const SizedBox(height: 4),
                    Text(timing,
                        style: const TextStyle(
                            color: prescriptionMuted, fontSize: 13)),
                  ])),
              if (onEdit != null)
                IconButton(
                    tooltip: 'Edit Obat',
                    onPressed: onEdit,
                    constraints:
                        const BoxConstraints(minWidth: 34, minHeight: 42),
                    padding: EdgeInsets.zero,
                    icon: const Icon(Icons.edit_outlined,
                        size: 19, color: Color(0xff8292a4))),
              if (onDelete != null)
                IconButton(
                    tooltip: 'Hapus obat',
                    onPressed: onDelete,
                    constraints:
                        const BoxConstraints(minWidth: 34, minHeight: 42),
                    padding: EdgeInsets.zero,
                    icon: const Icon(Icons.delete_outline_rounded,
                        size: 19, color: Color(0xff8292a4))),
            ]),
            const Divider(height: 18, color: Color(0xffebedf1)),
            Row(children: [
              Expanded(
                  child: Text(note.isEmpty ? 'Tanpa catatan' : 'Catatan: $note',
                      style: const TextStyle(
                          color: prescriptionMuted, fontSize: 12))),
              const SizedBox(width: 8),
              PrescriptionTag(
                  label:
                      '${item.currentStock} ${medicationStockUnit(item.form)}',
                  color: const Color(0xff0d725c),
                  background: const Color(0xffe6fbf3)),
            ]),
          ],
        ));
  }
}

class _PrescriptionCode extends StatelessWidget {
  const _PrescriptionCode({required this.token, this.detail = false});
  final String token;
  final bool detail;

  @override
  Widget build(BuildContext context) {
    final copy = IconButton(
      tooltip: 'Salin kode QR',
      onPressed: () => Clipboard.setData(ClipboardData(text: token)),
      icon: const Icon(Icons.copy_outlined, color: prescriptionMuted, size: 18),
    );
    const codeStyle = TextStyle(
        fontFamily: 'monospace',
        fontSize: 12,
        fontWeight: FontWeight.w600,
        color: Color(0xff384453));
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 2),
      decoration: BoxDecoration(
        color: prescriptionBackground,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: const Color(0xffe8ebef)),
      ),
      child: Row(children: [
        if (!detail) ...[
          const Text('QR', style: _sectionStyle),
          const SizedBox(width: 8)
        ],
        Expanded(
            child: Text(token,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: codeStyle)),
        copy,
      ]),
    );
  }
}

Future<bool?> _openPrescriptionEditor(BuildContext context,
        AuthSession? session, MalvaApiClient? api, BackendEPrescription rx,
        {int itemIndex = 0, bool Function()? canWritePrescription}) =>
    Navigator.push<bool>(
      context,
      MaterialPageRoute(
          builder: (_) => EPrescriptionFormScreen(
                session: session,
                apiClient: api,
                prescription: rx,
                itemIndex: itemIndex,
                canWritePrescription: canWritePrescription,
              )),
    );

class _PrescriptionCard extends StatelessWidget {
  const _PrescriptionCard(
      {required this.rx,
      required this.patientName,
      required this.onDetail,
      required this.onEdit,
      required this.onDelete});
  final BackendEPrescription rx;
  final String patientName;
  final VoidCallback onDetail, onEdit, onDelete;
  @override
  Widget build(BuildContext context) => PrescriptionPanel(
        child: InkWell(
          borderRadius: BorderRadius.circular(20),
          onLongPress: () async {
            final action = await showModalBottomSheet<String>(
              context: context,
              builder: (sheet) => SafeArea(
                  child: Column(mainAxisSize: MainAxisSize.min, children: [
                if (rx.items.isNotEmpty)
                  ListTile(
                      leading: const Icon(Icons.edit_outlined),
                      title: const Text('Edit resep'),
                      onTap: () => Navigator.pop(sheet, 'edit')),
                ListTile(
                    leading: const Icon(Icons.delete_outline),
                    title: const Text('Hapus resep'),
                    onTap: () => Navigator.pop(sheet, 'delete')),
              ])),
            );
            if (!context.mounted) return;
            if (action == 'edit') onEdit();
            if (action == 'delete') onDelete();
          },
          child:
              Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Container(
                  padding: const EdgeInsets.all(12),
                  decoration: const BoxDecoration(
                      color: Color(0xffe3f8f3),
                      borderRadius: BorderRadius.all(Radius.circular(14))),
                  child: const Icon(Icons.medication_rounded,
                      color: prescriptionGreen, size: 25)),
              const SizedBox(width: 12),
              Expanded(
                  child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                    Text(patientName,
                        style: const TextStyle(
                            fontWeight: FontWeight.w800, fontSize: 17)),
                    const SizedBox(height: 4),
                    Text('${rx.items.length} item obat',
                        style: const TextStyle(color: prescriptionMuted)),
                  ])),
              const SizedBox(width: 5),
              PrescriptionStatus(status: rx.status)
            ]),
            const SizedBox(height: 10),
            if (rx.status == 'issued' && rx.qrToken.isNotEmpty) ...[
              _PrescriptionCode(token: rx.qrToken),
              const SizedBox(height: 10),
            ],
            const SizedBox(height: 11),
            Row(children: [
              Expanded(
                  child: Row(children: [
                const Icon(Icons.calendar_today_outlined,
                    size: 14, color: prescriptionMuted),
                const SizedBox(width: 6),
                if (rx.createdAt case final created?)
                  Flexible(
                      child: Text(formatWibDateTime(created),
                          style: const TextStyle(
                              fontSize: 12, color: prescriptionMuted))),
              ])),
              TextButton.icon(
                  key: Key('rx-detail-${rx.id}'),
                  style: TextButton.styleFrom(
                      backgroundColor: prescriptionTint,
                      foregroundColor: prescriptionHeader),
                  onPressed: onDetail,
                  icon: const Icon(Icons.qr_code, size: 16),
                  label: const Text('QR & Detail',
                      style: TextStyle(fontWeight: FontWeight.w800))),
            ]),
          ]),
        ),
      );
}

class ClinicalPrescriptionCard extends StatelessWidget {
  const ClinicalPrescriptionCard({
    super.key,
    required this.rx,
    required this.patientName,
    required this.onDetail,
    this.onEdit,
    this.onDelete,
  });

  final BackendEPrescription rx;
  final String patientName;
  final VoidCallback? onDetail, onEdit, onDelete;

  @override
  Widget build(BuildContext context) => PrescriptionPanel(
        padding: const EdgeInsets.all(15),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(children: [
              Container(
                padding: const EdgeInsets.all(10),
                decoration: BoxDecoration(
                  color: const Color(0xffe3f6f0),
                  borderRadius: BorderRadius.circular(14),
                ),
                child: const Icon(Icons.medication_rounded,
                    color: prescriptionGreen),
              ),
              const SizedBox(width: 11),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(patientName,
                        style: const TextStyle(
                            fontSize: 16, fontWeight: FontWeight.w800)),
                    Text('${rx.items.length} item obat',
                        style: const TextStyle(color: prescriptionMuted)),
                  ],
                ),
              ),
              const SizedBox(width: 6),
              PrescriptionStatus(status: rx.status),
            ]),
            if (rx.qrToken.isNotEmpty) ...[
              const SizedBox(height: 13),
              _PrescriptionCode(token: rx.qrToken),
            ],
            for (final item in rx.items) ...[
              const SizedBox(height: 13),
              _ClinicalPrescriptionItem(item: item),
            ],
            const SizedBox(height: 11),
            Wrap(
              spacing: 5,
              crossAxisAlignment: WrapCrossAlignment.center,
              alignment: WrapAlignment.spaceBetween,
              children: [
                if (rx.createdAt case final created?)
                  Row(mainAxisSize: MainAxisSize.min, children: [
                    const Icon(Icons.calendar_today_outlined,
                        size: 14, color: prescriptionMuted),
                    const SizedBox(width: 5),
                    Text(formatWibDateTime(created),
                        style: const TextStyle(
                            fontSize: 12, color: prescriptionMuted)),
                  ]),
                Row(mainAxisSize: MainAxisSize.min, children: [
                  TextButton.icon(
                    key: Key('rx-detail-${rx.id}'),
                    style: TextButton.styleFrom(
                        backgroundColor: const Color(0xfff4e7fb),
                        foregroundColor: const Color(0xff7925a1)),
                    onPressed: onDetail,
                    icon: const Icon(Icons.qr_code, size: 16),
                    label: const Text('QR & Detail',
                        style: TextStyle(fontWeight: FontWeight.w800)),
                  ),
                  if (onEdit != null)
                    IconButton(
                        tooltip: 'Edit resep',
                        onPressed: onEdit,
                        icon: const Icon(Icons.edit_outlined,
                            size: 20, color: prescriptionMuted)),
                  if (onDelete != null)
                    IconButton(
                        tooltip: 'Hapus resep',
                        onPressed: onDelete,
                        icon: const Icon(Icons.delete_outline,
                            size: 20, color: prescriptionMuted)),
                ]),
              ],
            ),
          ],
        ),
      );
}

class _ClinicalPrescriptionItem extends StatelessWidget {
  const _ClinicalPrescriptionItem({required this.item});

  final BackendEPrescriptionItem item;

  @override
  Widget build(BuildContext context) {
    final schedule = item.schedule?.label ?? item.frequency;
    final notes = item.schedule?.instructions.trim() ?? '';
    return Container(
      padding: const EdgeInsets.all(13),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: const Color(0xffeeeaf0)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(children: [
            const PrescriptionBottle(size: 43),
            const SizedBox(width: 11),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(item.name,
                      style: const TextStyle(
                          fontSize: 16, fontWeight: FontWeight.w800)),
                  Text(
                      [item.dosage, item.form]
                          .where((value) => value.isNotEmpty)
                          .join(' • '),
                      style: const TextStyle(color: prescriptionMuted)),
                ],
              ),
            ),
          ]),
          if (schedule.isNotEmpty)
            _clinicalBand(Icons.schedule, schedule, const Color(0xfff4e7fb),
                const Color(0xff7925a1)),
          _clinicalBand(
              Icons.inventory_2,
              '${item.remainingStock ?? item.currentStock} stok',
              const Color(0xffe3f6f0),
              const Color(0xff147545)),
          if (notes.isNotEmpty)
            _clinicalBand(Icons.description_outlined, notes,
                const Color(0xfff5f6f8), prescriptionMuted,
                note: true),
        ],
      ),
    );
  }

  Widget _clinicalBand(IconData icon, String label, Color background, Color ink,
          {bool note = false}) =>
      Container(
        margin: const EdgeInsets.only(top: 9),
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
        decoration: BoxDecoration(
            color: background, borderRadius: BorderRadius.circular(13)),
        child: Row(
          mainAxisAlignment:
              note ? MainAxisAlignment.start : MainAxisAlignment.center,
          children: [
            Icon(icon, size: 16, color: ink),
            const SizedBox(width: 8),
            Flexible(
              child: Text(label,
                  textAlign: note ? TextAlign.start : TextAlign.center,
                  style: TextStyle(
                      color: ink,
                      fontWeight: note ? FontWeight.w400 : FontWeight.w700)),
            ),
          ],
        ),
      );
}

class EPrescriptionDetailScreen extends ConsumerStatefulWidget {
  const EPrescriptionDetailScreen(
      {super.key,
      this.session,
      this.apiClient,
      required this.prescriptionId,
      this.patientName = 'Pasien terhubung',
      this.canWritePrescription,
      this.initial});
  final AuthSession? session;
  final MalvaApiClient? apiClient;
  final String prescriptionId;
  final String patientName;
  final BackendEPrescription? initial;
  final bool Function()? canWritePrescription;
  @override
  ConsumerState<EPrescriptionDetailScreen> createState() =>
      _EPrescriptionDetailScreenState();
}

class _EPrescriptionDetailScreenState
    extends ConsumerState<EPrescriptionDetailScreen> {
  late final PrescriptionAccountGuard _account;
  BackendEPrescription? _rx;
  String? _error;
  bool _loading = true, _busy = false;
  AuthSession? get _session =>
      _account.session(ref.read(authStateProvider).session);
  @override
  void initState() {
    super.initState();
    _account = PrescriptionAccountGuard(
        widget.session, ref.read(authStateProvider).session);
    _rx = widget.initial;
    if (_rx == null) {
      _load();
    } else {
      _loading = false;
    }
  }

  Future<void> _load() async {
    final api = widget.apiClient;
    final token = _session?.accessToken;
    if (api == null || token == null) {
      setState(() {
        _loading = false;
        _error = 'Hubungkan ke server untuk melihat detail resep.';
      });
      return;
    }
    try {
      final rx = await api.getEPrescription(
          accessToken: token, prescriptionId: widget.prescriptionId);
      if (mounted && _session != null)
        setState(() {
          _rx = rx;
          _loading = false;
          _error = null;
        });
    } on Object catch (e) {
      if (mounted && _session != null)
        setState(() {
          _error = friendlyErrorMessage(e);
          _loading = false;
        });
    }
  }

  Future<void> _edit(BackendEPrescription rx, int index) async {
    if (_busy || widget.canWritePrescription?.call() == false) return;
    final changed = await _openPrescriptionEditor(
        context, _session, widget.apiClient, rx,
        itemIndex: index, canWritePrescription: widget.canWritePrescription);
    if (changed == true && mounted && _session != null) await _load();
  }

  Future<void> _removeItem(BackendEPrescription rx, int index) async {
    if (_busy || widget.canWritePrescription?.call() == false) return;
    final removePrescription = rx.items.length == 1 && rx.status == 'issued';
    final confirmed = removePrescription
        ? await confirmPrescriptionDelete(context)
        : await showDialog<bool>(
              context: context,
              builder: (dialog) => AlertDialog(
                title: const Text('Hapus obat dari resep?'),
                content: Text(
                    '${rx.items[index].name} akan dihapus. Riwayat dosis tetap tersimpan.'),
                actions: [
                  TextButton(
                      onPressed: () => Navigator.pop(dialog, false),
                      child: const Text('Batal')),
                  FilledButton(
                      onPressed: () => Navigator.pop(dialog, true),
                      child: const Text('Hapus Obat')),
                ],
              ),
            ) ==
            true;
    if (!confirmed || !mounted || _busy || _rx?.qrToken != rx.qrToken) return;
    if (widget.canWritePrescription?.call() == false) return;
    final token = _session?.accessToken;
    final api = widget.apiClient;
    if (token == null || api == null) return;
    setState(() => _busy = true);
    try {
      if (removePrescription) {
        await api.deleteEPrescription(
            accessToken: token, prescriptionId: rx.id);
        if (mounted && _session != null) Navigator.pop(context, true);
      } else {
        final updated = await api.updateEPrescription(
            accessToken: token,
            prescriptionId: rx.id,
            patientId: rx.patientId,
            status: rx.status,
            notes: rx.notes,
            diagnosis: rx.diagnosis,
            instructions: rx.instructions,
            items: [...rx.items]..removeAt(index));
        if (mounted && _session != null) setState(() => _rx = updated);
      }
    } on Object catch (e) {
      if (mounted && _session != null) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text(friendlyErrorMessage(e))));
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final valid = _account.current(ref.watch(authStateProvider).session);
    final rx = _rx;
    final canEdit = valid &&
        widget.canWritePrescription?.call() != false &&
        rx != null &&
        _session?.role == UserRole.professional &&
        _session?.backendUserId == rx.professionalId;
    return Scaffold(
      backgroundColor: prescriptionBackground,
      appBar: prescriptionAppBar(
          title: valid ? widget.patientName : 'Detail Resep',
          subtitle: 'DETAIL E-PRESCRIPTION',
          detail: true),
      bottomNavigationBar: canEdit
          ? PrescriptionFooter(
              busy: _busy,
              label: 'Tambah Obat',
              icon: Icons.add_rounded,
              onPressed: rx.items.length >= 50 ? null : () => _edit(rx, -1),
            )
          : null,
      body: !valid
          ? const Center(
              child: Text('Sesi akun berubah. Buka kembali halaman resep.'))
          : _loading
              ? const Center(child: CircularProgressIndicator())
              : _error != null
                  ? Center(
                      child: Column(mainAxisSize: MainAxisSize.min, children: [
                      Text(_error!),
                      TextButton(
                          onPressed: _load, child: const Text('Coba Lagi')),
                    ]))
                  : rx == null
                      ? const Center(child: Text('Resep tidak ditemukan.'))
                      : ListView(
                          padding: const EdgeInsets.fromLTRB(19, 16, 19, 22),
                          children: [
                              _issuedPanel(rx),
                              const SizedBox(height: 20),
                              _PrescriptionHeading(
                                  label: 'RINCIAN OBAT DIRESEPKAN',
                                  count: rx.items.length),
                              const SizedBox(height: 18),
                              for (var i = 0; i < rx.items.length; i++) ...[
                                _PrescriptionDrugCard(
                                    item: rx.items[i],
                                    onEdit: canEdit && !_busy
                                        ? () => _edit(rx, i)
                                        : null,
                                    onDelete: canEdit && !_busy
                                        ? () => _removeItem(rx, i)
                                        : null),
                                const SizedBox(height: 12),
                              ],
                              if (rx.diagnosis.isNotEmpty ||
                                  rx.notes.isNotEmpty ||
                                  rx.instructions.isNotEmpty)
                                PrescriptionPanel(
                                    child: Column(
                                        crossAxisAlignment:
                                            CrossAxisAlignment.stretch,
                                        children: [
                                      if (rx.diagnosis.isNotEmpty) ...[
                                        const Text('Diagnosis Klinis',
                                            style: _sectionStyle),
                                        Text(rx.diagnosis)
                                      ],
                                      if (rx.notes.isNotEmpty) ...[
                                        const Text('Catatan Psikiater',
                                            style: _sectionStyle),
                                        Text(rx.notes)
                                      ],
                                      if (rx.instructions.isNotEmpty &&
                                          rx.notes != rx.instructions) ...[
                                        const Text('Instruksi umum',
                                            style: _sectionStyle),
                                        Text(rx.instructions)
                                      ],
                                    ])),
                            ]),
    );
  }

  Widget _issuedPanel(BackendEPrescription rx) {
    final token = rx.qrToken;
    final verify = token.isNotEmpty && rx.status == 'issued'
        ? widget.apiClient?.baseUri.replace(
            path: '/v1/e-prescriptions/verify',
            queryParameters: {'token': token}).toString()
        : null;
    final credentials = [
      rx.signatureData['str_number'],
      rx.signatureData['sip_number']
    ].whereType<String>().where((value) => value.isNotEmpty).join(' / ');
    return PrescriptionPanel(
        padding: const EdgeInsets.all(15),
        child: Column(children: [
          Row(children: [
            if (verify != null) ...[
              Container(
                  padding: const EdgeInsets.all(5),
                  decoration: BoxDecoration(
                      color: prescriptionBackground,
                      border: Border.all(color: const Color(0xffdfe4ea)),
                      borderRadius: BorderRadius.circular(15)),
                  child: PrescriptionQr(value: verify, size: 82)),
              const SizedBox(width: 12),
            ],
            Expanded(
                child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                  PrescriptionStatus(status: rx.status),
                  if (rx.createdAt case final created?)
                    Padding(
                        padding: const EdgeInsets.symmetric(vertical: 7),
                        child: Text(formatWibDateTime(created),
                            style: const TextStyle(color: prescriptionMuted))),
                  if (verify != null)
                    _PrescriptionCode(token: token, detail: true)
                  else if (rx.status != 'issued')
                    const Text('Draft belum memiliki QR yang berlaku.'),
                ])),
          ]),
          if (rx.status == 'issued') ...[
            const Divider(height: 24, color: Color(0xffebedf1)),
            Row(children: [
              Container(
                  padding: const EdgeInsets.all(8),
                  decoration: BoxDecoration(
                      color: prescriptionTint,
                      borderRadius: BorderRadius.circular(30)),
                  child: const Icon(Icons.verified_user_outlined,
                      size: 18, color: prescriptionHeader)),
              const SizedBox(width: 10),
              Expanded(
                  child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                    const Text('Ditandatangani secara digital',
                        style: TextStyle(fontWeight: FontWeight.w800)),
                    Text(
                        'STR/SIP ${credentials.isEmpty ? 'Belum tersedia' : credentials}',
                        style: const TextStyle(
                            color: prescriptionMuted, fontSize: 12)),
                  ])),
            ]),
          ],
        ]));
  }
}
