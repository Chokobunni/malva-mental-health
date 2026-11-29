import 'dart:ui';

import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../models.dart';
import '../../providers/providers.dart';
import '../../services/malva_api_client.dart';
import '../../theme.dart';
import '../../time/wib.dart';
import '../../widgets/friendly_error.dart';
import 'prescription_widgets.dart';

/// Clinical detail, routine, dose reminders and refill reminders share one draft.
class EPrescriptionFormScreen extends ConsumerStatefulWidget {
  const EPrescriptionFormScreen(
      {super.key,
      this.session,
      this.apiClient,
      this.links = const [],
      this.preselectedPatientId = '',
      this.preselectedPatientName = '',
      this.onCreated,
      this.onIssued,
      this.lockPatient = false,
      this.initialMedication,
      this.prescription,
      this.canWritePrescription,
      this.itemIndex = 0,
      this.onSaveMedication,
      this.sessionDraft = false,
      this.draftItem,
      this.personal = false});
  final AuthSession? session;
  final MalvaApiClient? apiClient;
  final List<BackendPatientProfessionalLink> links;
  final String preselectedPatientId, preselectedPatientName;
  final VoidCallback? onCreated;
  final ValueChanged<BackendEPrescription>? onIssued;
  final bool lockPatient;
  final Medication? initialMedication;
  final BackendEPrescription? prescription;
  final bool Function()? canWritePrescription;
  final int itemIndex;
  final Future<void> Function(Medication)? onSaveMedication;
  final bool sessionDraft;
  final BackendEPrescriptionItem? draftItem;
  final bool personal;
  @override
  ConsumerState<EPrescriptionFormScreen> createState() =>
      _PrescriptionWizardState();
}

enum _Routine { daily, flexible, periodic, high }

class _PrescriptionWizardState extends ConsumerState<EPrescriptionFormScreen> {
  static const _purple = prescriptionPurple;
  static const _teal = Color(0xff30ac97);
  static const _ink = Color(0xff222e3a);
  static const _muted = Color(0xff8190a0);
  static const _line = Color(0xffe6eaf0);
  late final PrescriptionAccountGuard _account;
  final _name = TextEditingController();
  final _dose = TextEditingController();
  final _notes = TextEditingController();
  final _scroll = ScrollController();
  AuthSession? get _session =>
      _account.session(ref.read(authStateProvider).session);
  String? _patientId, _error;
  String _form = 'Tablet', _unit = 'mg', _intervalUnit = 'jam';
  _Routine _mode = _Routine.daily;
  int _step = 0, _dailyCount = 1, _precisionCount = 4, _interval = 8;
  int _stock = 30, _threshold = 3, _units = 1;
  bool _stockHalfUsed = false;
  final _amounts = <String, double>{};
  bool _refill = true, _saving = false;
  DateTime _start = wibNow();
  final _times = <TimeOfDay>[const TimeOfDay(hour: 8, minute: 0)];
  final _weekdays = <int>{1, 2, 3, 4, 5, 6, 7};
  static const _doseUnits = ['mg', 'ml', 'mcg', 'tab'];
  static const _everyDay = [1, 2, 3, 4, 5, 6, 7];
  static const _days = ['Sen', 'Sel', 'Rab', 'Kam', 'Jum', 'Sab', 'Min'];
  bool get _editing => widget.initialMedication != null || _item != null;
  BackendEPrescriptionItem? get _item =>
      widget.draftItem ??
      (widget.itemIndex < 0
          ? null
          : widget.prescription?.items[widget.itemIndex]);
  int get _stockOffset {
    final item = _item;
    // Prescription updates apply the supply difference to the patient's stock.
    return item == null
        ? 0
        : item.currentStock - (item.remainingStock ?? item.currentStock);
  }

  MedicationSchedule? get _initialSchedule =>
      widget.initialMedication?.schedule ?? _item?.schedule;
  String get _meal =>
      _initialSchedule?.relationToMeal ??
      widget.initialMedication?.reminders.firstOrNull?.relationToMeal ??
      '';
  String? _initialDose;
  String? _initialUnit;
  bool _routineChanged = false;
  bool _timingChanged = false;

  String get _stockUnit => medicationStockUnit(_form);
  String get _stockLabel => medicationAmountLabel(
      _stockHalfUsed && _stock > 0 ? _stock - .5 : _stock);
  String get _doseUnit => medicationDoseUnit(_form);
  bool get _usesDays => _mode == _Routine.daily || _mode == _Routine.high;
  (int, int) get _intervalRange => switch (_intervalUnit) {
        'jam' => (2, 12),
        'hari' => (1, 30),
        _ => (1, 12),
      };
  String get _frequency => switch (_mode) {
        _Routine.flexible => 'Fleksibel',
        _Routine.periodic => 'Setiap $_interval $_intervalUnit',
        _Routine.daily || _Routine.high => '${_times.length}x sehari',
      };
  String get _dayLabel => _weekdays.length == 7
      ? 'Setiap hari'
      : [
          for (var day = 1; day <= 7; day++)
            if (_weekdays.contains(day)) _days[day - 1],
        ].join(', ');

  @override
  void initState() {
    super.initState();
    _account = PrescriptionAccountGuard(
        widget.session, ref.read(authStateProvider).session);
    if (widget.preselectedPatientId.isNotEmpty)
      _patientId = widget.preselectedPatientId;
    if (!_editing) return;
    final medication = widget.initialMedication;
    final item = _item;
    final dosage = medication?.dosage ?? item!.dosage;
    final parts =
        RegExp(r'^([0-9]+(?:[.,][0-9]+)?)\s*(.*)$').firstMatch(dosage.trim());
    _name.text = medication?.name ?? item!.name;
    _dose.text = _initialDose = parts?.group(1) ?? dosage;
    final suffix = parts?.group(2);
    _unit = _initialUnit = item != null && item.unit.isNotEmpty
        ? item.unit
        : suffix != null && suffix.isNotEmpty
            ? suffix
            : 'mg';
    _form = medication?.form ?? item!.form;
    _stock =
        medication?.currentStock ?? (item!.remainingStock ?? item.currentStock);
    _stockHalfUsed = medication?.schedule?.stockHalfUsed == true;
    _threshold = medication?.alertBelow ?? item!.alertBelow;
    final schedule = _initialSchedule;
    final reminders = schedule?.reminders(_meal) ?? medication?.reminders;
    _times
      ..clear()
      ..addAll(reminders?.map((r) => r.time) ?? const []);
    if (schedule != null) {
      _start = toWib(schedule.startAt);
      _weekdays
        ..clear()
        ..addAll(schedule.weekdays);
      _units = schedule.unitsPerDose;
      _amounts.addAll(schedule.doseAmounts);
      _refill = schedule.refillEnabled;
      _notes.text = schedule.instructions;
      if (schedule.intervalHours > 0) {
        _interval = schedule.intervalHours;
      } else if (schedule.intervalDays > 0) {
        final weeks = schedule.intervalWeeks > 0 ||
            (_item?.frequency.endsWith(' minggu') == true &&
                schedule.intervalDays % 7 == 0 &&
                schedule.intervalDays <= 84);
        _interval = weeks ? schedule.intervalDays ~/ 7 : schedule.intervalDays;
        _intervalUnit = weeks ? 'minggu' : 'hari';
      } else if (schedule.intervalMonths > 0) {
        _interval = schedule.intervalMonths;
        _intervalUnit = 'bulan';
      }
    }
    _mode = switch (schedule) {
      _ when _times.isEmpty => _Routine.flexible,
      MedicationSchedule(
        :final intervalHours,
        :final intervalDays,
        :final intervalMonths
      )
          when intervalHours > 0 || intervalDays > 0 || intervalMonths > 0 =>
        _Routine.periodic,
      _ when _times.length > 3 => _Routine.high,
      _ => _Routine.daily,
    };
    if (_mode == _Routine.daily) _dailyCount = _times.length;
    if (_mode == _Routine.high) _precisionCount = _times.length;
  }

  @override
  void dispose() {
    _name.dispose();
    _dose.dispose();
    _notes.dispose();
    _scroll.dispose();
    super.dispose();
  }

  void _go(int step) {
    FocusScope.of(context).unfocus();
    setState(() {
      _step = step;
      _error = null;
    });
    if (_scroll.hasClients) _scroll.jumpTo(0);
  }

  void _back() {
    if (_saving) return;
    if (_step == 0) {
      Navigator.maybePop(context);
      return;
    }
    _go(0);
  }

  String _timeLabel(TimeOfDay t) =>
      '${t.hour.toString().padLeft(2, '0')}:${t.minute.toString().padLeft(2, '0')}';

  void _setCount(int count) {
    const defaults = <int, List<int>>{
      1: [8],
      2: [8, 20],
      3: [8, 14, 20],
      4: [6, 12, 18, 22],
      5: [6, 10, 14, 18, 22],
      6: [6, 9, 12, 15, 18, 22],
      8: [6, 8, 10, 12, 14, 16, 19, 22],
    };
    _times
      ..clear()
      ..addAll(defaults[count]!.map((h) => TimeOfDay(hour: h, minute: 0)));
    _amounts.clear();
  }

  void _select(_Routine mode, [int? count]) {
    if (mode == _mode && (count == null || count == _dailyCount)) return;
    setState(() {
      _routineChanged = true;
      _mode = mode;
      _error = null;
      if (count != null) _dailyCount = count;
      if (mode == _Routine.flexible) {
        _times.clear();
        _amounts.clear();
      } else {
        if (mode == _Routine.high && ![4, 5, 6, 8].contains(_precisionCount)) {
          _precisionCount = 4;
        }
        if (mode == _Routine.periodic) {
          _weekdays
            ..clear()
            ..addAll(_everyDay);
        }
        _setCount(switch (mode) {
          _Routine.daily => _dailyCount,
          _Routine.high => _precisionCount,
          _ => 1,
        });
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    if (!_account.current(ref.watch(authStateProvider).session)) {
      return const Scaffold(
          body: Center(
        child: Text('Sesi akun berubah. Buka kembali halaman obat.'),
      ));
    }
    return PopScope(
      canPop: _step == 0 && !_saving,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop && _step == 1) _back();
      },
      child: Scaffold(
        backgroundColor: Colors.white,
        appBar: prescriptionAppBar(
          title: _step == 0 ? 'Detail Obat' : 'Atur Rutinitas',
          onBack: _saving ? null : _back,
        ),
        body: SafeArea(
          bottom: false,
          child: SingleChildScrollView(
            controller: _scroll,
            padding: const EdgeInsets.fromLTRB(19, 21, 19, 24),
            child: Center(
                child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 620),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: _step == 0 ? _details() : _routine(),
              ),
            )),
          ),
        ),
        bottomNavigationBar: PrescriptionFooter(
          error: _error,
          busy: _saving,
          keyForButton: const Key('rx-next'),
          onPressed: _next,
          label: _step == 0
              ? 'Lanjut Atur Rutinitas'
              : widget.personal
                  ? 'Simpan Jadwal Obat'
                  : widget.onSaveMedication != null
                      ? 'Simpan Obat'
                      : 'Simpan Obat ke Resep',
          icon: _step == 0 ? Icons.arrow_forward_rounded : Icons.check_rounded,
          trailingIcon: _step == 0,
        ),
      ),
    );
  }

  Widget _heading(String text) =>
      Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text(text,
            style: const TextStyle(
                color: _ink,
                fontSize: 21,
                fontWeight: FontWeight.w800,
                height: 1.15,
                letterSpacing: -.35)),
        const SizedBox(height: 6),
        Image.asset('assets/prescription/pill.png', width: 23, height: 23),
      ]);
  Widget _label(String text, {double top = 22}) => Padding(
      padding: EdgeInsets.only(top: top, bottom: 10),
      child: Text(text,
          style: const TextStyle(
              fontSize: 14,
              fontWeight: FontWeight.w600,
              color: Color(0xff626e79))));
  InputDecoration _decoration(String hint, {Widget? prefix}) => InputDecoration(
        hintText: hint,
        hintStyle: const TextStyle(color: Color(0xffa0a8b4), fontSize: 15),
        filled: true,
        fillColor: const Color(0xfff9fafc),
        prefixIcon: prefix,
        isDense: true,
        border: OutlineInputBorder(
            borderRadius: BorderRadius.circular(17),
            borderSide: const BorderSide(color: Color(0xffe6e7eb))),
        enabledBorder: OutlineInputBorder(
            borderRadius: BorderRadius.circular(17),
            borderSide: const BorderSide(color: Color(0xffe6e7eb))),
        contentPadding:
            const EdgeInsets.symmetric(horizontal: 16, vertical: 16),
      );
  List<Widget> _details() {
    return [
      _heading(widget.personal
          ? 'Obat apa yang ingin kamu catat?'
          : 'Obat apa yang ingin kamu resepkan?'),
      _label('Nama Obat'),
      TextField(
          key: const Key('rx-name'),
          controller: _name,
          style: const TextStyle(fontSize: 16, height: 1.25),
          decoration: _decoration(
              'Contoh: Quetiapine, Sertraline, Lorazepam...',
              prefix: const Icon(CupertinoIcons.capsule,
                  size: 20, color: Color(0xff91a2b2))),
          textCapitalization: TextCapitalization.words),
      _label('Bentuk Obat'),
      LayoutBuilder(
          builder: (context, c) => Wrap(spacing: 12, runSpacing: 12, children: [
                for (final form in [
                  ('Tablet', CupertinoIcons.capsule),
                  ('Kapsul', CupertinoIcons.capsule),
                  ('Sirup', Icons.science_outlined),
                  ('Injeksi', Icons.vaccines_outlined)
                ])
                  SizedBox(
                      width: (c.maxWidth - 12) / 2,
                      child: OutlinedButton.icon(
                          onPressed: () => setState(() => _form = form.$1),
                          icon: Transform.rotate(
                              angle: form.$1 == 'Kapsul' ? -.7 : 0,
                              child: Icon(form.$2,
                                  size: 20,
                                  color: _form == form.$1
                                      ? _purple
                                      : const Color(0xff475564))),
                          label: Text(form.$1),
                          style: OutlinedButton.styleFrom(
                              foregroundColor: _form == form.$1
                                  ? _purple
                                  : const Color(0xff717d87),
                              backgroundColor: _form == form.$1
                                  ? const Color(0xfffbf5ff)
                                  : const Color(0xfff9fafc),
                              minimumSize: const Size(0, 54),
                              padding: const EdgeInsets.symmetric(
                                  vertical: 14, horizontal: 8),
                              side: BorderSide(
                                  color: _form == form.$1
                                      ? _purple
                                      : const Color(0xfff0f1f4),
                                  width: _form == form.$1 ? 1.8 : 1),
                              shape: RoundedRectangleBorder(
                                  borderRadius: BorderRadius.circular(13)),
                              textStyle: const TextStyle(
                                  fontFamily: 'Roboto',
                                  fontSize: 16,
                                  fontWeight: FontWeight.w600))))
              ])),
      _label('Dosis per minum'),
      Row(children: [
        Expanded(
            flex: 2,
            child: TextField(
                key: const Key('rx-dose'),
                controller: _dose,
                style: const TextStyle(fontSize: 16, height: 1.25),
                textAlign: TextAlign.center,
                keyboardType:
                    const TextInputType.numberWithOptions(decimal: true),
                decoration: _decoration(widget.personal ? 'Jumlah' : '0'))),
        const SizedBox(width: 12),
        Expanded(
            child: DropdownButtonFormField<String>(
                initialValue: _unit,
                style: const TextStyle(
                    fontFamily: 'Roboto',
                    fontSize: 16,
                    height: 1.25,
                    color: _ink),
                isExpanded: true,
                decoration: _decoration('Satuan'),
                icon: const Icon(Icons.arrow_drop_down_rounded,
                    color: Color(0xff9ca5b2)),
                items: [
                  for (final u in {..._doseUnits, _unit})
                    DropdownMenuItem(
                        value: u,
                        child: Text(u.toUpperCase(),
                            style: const TextStyle(
                                fontWeight: FontWeight.w600, fontSize: 14)))
                ],
                onChanged: (v) => setState(() => _unit = v!)))
      ]),
      _label('Catatan (opsional)'),
      TextField(
          key: const Key('rx-notes'),
          controller: _notes,
          style: const TextStyle(fontSize: 15, height: 1.3),
          maxLines: 3,
          decoration: _decoration('Contoh: Diminum sesudah makan...')),
    ];
  }

  Widget _summary() => PrescriptionPanel(
      color: prescriptionBackground,
      padding: const EdgeInsets.all(13),
      child: Row(children: [
        const PrescriptionBottle(size: 44),
        const SizedBox(width: 12),
        Expanded(
            child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(_name.text,
                style: const TextStyle(
                    fontWeight: FontWeight.w800, fontSize: 16, color: _ink)),
            const SizedBox(height: 6),
            PrescriptionTag(
              label:
                  '${_form.toUpperCase()} • ${_dose.text}${_unit.toUpperCase()}',
              color: const Color(0xff0c604c),
              background: const Color(0xffcdf7e7),
            ),
          ],
        )),
      ]));
  Widget _frequencyRow(String label, bool selected, VoidCallback tap) =>
      Padding(
          padding: const EdgeInsets.only(bottom: 12),
          child: Semantics(
              selected: selected,
              button: true,
              child: Material(
                  color: selected ? Colors.white : const Color(0xfff9f9ff),
                  borderRadius: BorderRadius.circular(40),
                  child: InkWell(
                      onTap: tap,
                      borderRadius: BorderRadius.circular(40),
                      child: Container(
                        constraints: const BoxConstraints(minHeight: 56),
                        padding: const EdgeInsets.symmetric(
                            horizontal: 24, vertical: 14),
                        decoration: BoxDecoration(
                            border: Border.all(
                                color: selected ? _purple : _line,
                                width: selected ? 1.8 : 1.3),
                            borderRadius: BorderRadius.circular(15),
                            boxShadow: selected
                                ? const [
                                    BoxShadow(
                                        color: Color(0x0791479e),
                                        blurRadius: 7,
                                        offset: Offset(0, 3))
                                  ]
                                : null),
                        child: Row(children: [
                          Expanded(
                              child: Text(label,
                                  style: const TextStyle(
                                      fontWeight: FontWeight.w700,
                                      fontSize: 15))),
                          const SizedBox(width: 12),
                          Icon(
                              selected
                                  ? Icons.radio_button_checked
                                  : Icons.radio_button_unchecked,
                              color:
                                  selected ? _purple : const Color(0xffced7e3),
                              size: 21)
                        ]),
                      )))));
  Widget _pattern(_Routine mode, String title, String subtitle, IconData icon) {
    final selected = _mode == mode;
    return Expanded(
        child: Semantics(
            selected: selected,
            button: true,
            child: Material(
                color: selected ? const Color(0xffeaf8f4) : Colors.white,
                borderRadius: BorderRadius.circular(23),
                child: InkWell(
                    onTap: () => _select(mode),
                    borderRadius: BorderRadius.circular(23),
                    child: Container(
                        constraints: const BoxConstraints(minHeight: 108),
                        padding: const EdgeInsets.symmetric(
                            horizontal: 4, vertical: 14),
                        decoration: BoxDecoration(
                            border: Border.all(
                                color:
                                    selected ? _teal : const Color(0xffedf2f7),
                                width: selected ? 1.7 : 1.3),
                            borderRadius: BorderRadius.circular(16)),
                        child: Column(children: [
                          Container(
                              width: 38,
                              height: 38,
                              decoration: BoxDecoration(
                                  color: selected
                                      ? _teal
                                      : const Color(0xfff8fafc),
                                  borderRadius: BorderRadius.circular(14),
                                  boxShadow: selected
                                      ? [
                                          BoxShadow(
                                              color:
                                                  _teal.withValues(alpha: .2),
                                              blurRadius: 8,
                                              offset: const Offset(0, 4))
                                        ]
                                      : null),
                              child: Icon(icon,
                                  size: 20,
                                  color: selected
                                      ? Colors.white
                                      : const Color(0xffa7b7c9))),
                          const SizedBox(height: 10),
                          Text(title,
                              textAlign: TextAlign.center,
                              style: const TextStyle(
                                  fontSize: 13,
                                  fontWeight: FontWeight.w800,
                                  color: _ink)),
                          const SizedBox(height: 3),
                          Text(subtitle,
                              textAlign: TextAlign.center,
                              style: const TextStyle(
                                  fontSize: 10, color: Color(0xff9baab8)))
                        ]))))));
  }

  List<Widget> _routine() => [
        _summary(),
        const SizedBox(height: 22),
        _heading(widget.personal
            ? 'Bagaimana rutinitas minum obatmu?'
            : 'Bagaimana rutinitas minum obat pasien?'),
        const SizedBox(height: 17),
        for (var n = 1; n <= 3; n++)
          _frequencyRow(
              '${n}x sehari',
              _mode == _Routine.daily && _dailyCount == n,
              () => _select(_Routine.daily, n)),
        _frequencyRow('Fleksibel (Bila perlu)', _mode == _Routine.flexible,
            () => _select(_Routine.flexible)),
        const Padding(
          padding: EdgeInsets.symmetric(vertical: 16),
          child: Row(children: [
            Expanded(child: Divider(color: _line)),
            Padding(
                padding: EdgeInsets.symmetric(horizontal: 11),
                child: Text('POLA KHUSUS',
                    style: TextStyle(
                        color: _muted,
                        fontSize: 11,
                        fontWeight: FontWeight.w800))),
            Expanded(child: Divider(color: _line)),
          ]),
        ),
        Row(children: [
          _pattern(_Routine.periodic, 'Pola Berkala', 'Tiap X waktu',
              CupertinoIcons.hourglass),
          const SizedBox(width: 9),
          _pattern(_Routine.high, 'Frekuensi Tinggi', '4x – 8x sehari',
              CupertinoIcons.clock),
        ]),
        if (_mode == _Routine.periodic) ...[
          const SizedBox(height: 11),
          PrescriptionPanel(
            color: prescriptionBackground,
            padding: const EdgeInsets.all(12),
            child: Column(children: [
              SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  child: Row(children: [
                    for (final unit in const ['jam', 'hari', 'minggu', 'bulan'])
                      Padding(
                        padding: const EdgeInsets.only(right: 7),
                        child: ChoiceChip(
                          label: Text('Tiap X $unit'),
                          selected: _intervalUnit == unit,
                          selectedColor: const Color(0xffe0f6f0),
                          side: BorderSide(
                              color: _intervalUnit == unit ? _teal : _line),
                          onSelected: (_) {
                            if (_intervalUnit == unit) return;
                            setState(() {
                              _routineChanged = true;
                              _intervalUnit = unit;
                              _interval = _interval.clamp(
                                  _intervalRange.$1, _intervalRange.$2);
                              if (unit == 'jam' && _times.length > 1) {
                                _times.removeRange(1, _times.length);
                                _timingChanged = true;
                              }
                            });
                          },
                        ),
                      ),
                  ])),
              const SizedBox(height: 9),
              _choiceRow('Ingatkan setiap', '$_interval $_intervalUnit',
                  () async {
                final range = _intervalRange;
                final value = await _choose(
                    _interval,
                    [for (var i = range.$1; i <= range.$2; i++) i],
                    (n) => '$n $_intervalUnit');
                if (value != null && mounted)
                  setState(() {
                    _routineChanged = _routineChanged || _interval != value;
                    _interval = value;
                  });
              }),
              Row(
                mainAxisAlignment: MainAxisAlignment.end,
                children: [
                  IconButton(
                    tooltip: 'Kurangi interval',
                    onPressed: _interval <= _intervalRange.$1
                        ? null
                        : () => _setInterval(_interval - 1),
                    icon: const Icon(Icons.remove),
                  ),
                  IconButton(
                    tooltip: 'Tambah interval',
                    onPressed: _interval >= _intervalRange.$2
                        ? null
                        : () => _setInterval(_interval + 1),
                    icon: const Icon(Icons.add),
                  ),
                ],
              ),
            ]),
          ),
        ],
        if (_mode == _Routine.high) ...[
          const SizedBox(height: 11),
          PrescriptionPanel(
            color: prescriptionBackground,
            padding: const EdgeInsets.all(12),
            child: _choiceRow('Jumlah konsumsi', '$_precisionCount kali sehari',
                () async {
              final value = await _choose(
                  _precisionCount, const [4, 5, 6, 8], (n) => '$n kali sehari');
              if (value != null && value != _precisionCount && mounted)
                setState(() {
                  _precisionCount = value;
                  _routineChanged = true;
                  _setCount(value);
                });
            }),
          ),
        ],
        if (_usesDays) ...[
          const SizedBox(height: 17),
          _consumptionDays(),
        ],
        const SizedBox(height: 17),
        _reminderSummary(),
      ];

  Widget _choiceRow(String label, String value, VoidCallback onTap) => Material(
        color: Colors.white,
        shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(12),
            side: const BorderSide(color: _line)),
        child: ListTile(
          title: Text(label,
              style: const TextStyle(fontSize: 13, color: prescriptionMuted)),
          trailing: Row(mainAxisSize: MainAxisSize.min, children: [
            Text(value,
                style:
                    const TextStyle(fontSize: 13, fontWeight: FontWeight.w800)),
            const SizedBox(width: 4),
            const Icon(Icons.keyboard_arrow_down, size: 17),
          ]),
          onTap: onTap,
        ),
      );

  void _setInterval(int value) => setState(() {
        _interval = value.clamp(_intervalRange.$1, _intervalRange.$2);
        _routineChanged = true;
      });

  Future<int?> _choose(
          int selection, List<int> options, String Function(int) label) =>
      showDialog<int>(
          context: context,
          builder: (dialog) => Dialog(
                shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(3)),
                backgroundColor: const Color(0xff414141),
                clipBehavior: Clip.antiAlias,
                child: ConstrainedBox(
                  constraints: BoxConstraints(
                      maxHeight: MediaQuery.sizeOf(dialog).height * .65),
                  child: ListView.separated(
                    padding: EdgeInsets.zero,
                    shrinkWrap: true,
                    itemCount: options.length,
                    separatorBuilder: (_, index) =>
                        const Divider(height: 1, color: Color(0xff626262)),
                    itemBuilder: (context, index) {
                      final option = options[index];
                      return ListTile(
                        minTileHeight: 58,
                        title: Text(label(option),
                            style: const TextStyle(
                                color: Colors.white, fontSize: 20)),
                        trailing: Icon(
                            option == selection
                                ? Icons.radio_button_checked
                                : Icons.radio_button_unchecked,
                            color: option == selection
                                ? const Color(0xff89d1ca)
                                : Colors.white70),
                        selected: option == selection,
                        onTap: () => Navigator.pop(dialog, option),
                      );
                    },
                  ),
                ),
              ));

  Widget _consumptionDays() => PrescriptionPanel(
        color: prescriptionBackground,
        padding: const EdgeInsets.all(13),
        child:
            Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Row(children: [
            const Icon(CupertinoIcons.calendar, color: _teal, size: 17),
            const SizedBox(width: 7),
            const Expanded(
                child: Text('Hari Konsumsi',
                    style: TextStyle(fontWeight: FontWeight.w800))),
            TextButton(
              onPressed: _weekdays.length == 7
                  ? null
                  : () => setState(() {
                        _weekdays.addAll(_everyDay);
                        _routineChanged = true;
                      }),
              style: TextButton.styleFrom(
                  padding: EdgeInsets.zero, minimumSize: const Size(0, 43)),
              child: PrescriptionTag(
                label: _weekdays.length == 7 ? 'Setiap Hari' : 'Pilih Semua',
                color: _weekdays.length == 7
                    ? const Color(0xff247d6c)
                    : prescriptionMuted,
                background: _weekdays.length == 7
                    ? const Color(0xffe4f7f2)
                    : Colors.white,
              ),
            ),
          ]),
          const SizedBox(height: 4),
          Row(children: [
            for (var day = 1; day <= 7; day++) ...[
              if (day > 1) const SizedBox(width: 4),
              Expanded(
                  child: Semantics(
                selected: _weekdays.contains(day),
                button: true,
                child: Material(
                  color: _weekdays.contains(day) ? _teal : Colors.white,
                  shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(11),
                      side: BorderSide(
                          color: _weekdays.contains(day) ? _teal : _line)),
                  child: InkWell(
                    borderRadius: BorderRadius.circular(11),
                    onTap: () => setState(() {
                      if (!_weekdays.add(day)) _weekdays.remove(day);
                      _routineChanged = true;
                      _error = null;
                    }),
                    child: SizedBox(
                        height: 44,
                        child: Center(
                          child: FittedBox(
                            fit: BoxFit.scaleDown,
                            child: Text(_days[day - 1],
                                style: TextStyle(
                                    fontSize: 12,
                                    fontWeight: FontWeight.w800,
                                    color: _weekdays.contains(day)
                                        ? Colors.white
                                        : prescriptionMuted)),
                          ),
                        )),
                  ),
                ),
              )),
            ],
          ]),
        ]),
      );

  Widget _reminderSummary() {
    final times = _times.map(_timeLabel).toList()..sort();
    final hourlyTimes = _interval <= 24 && _times.isNotEmpty
        ? dailyHourlyMedicationTimes(_times.first, _interval)
            .map(_timeLabel)
            .join(', ')
        : times.join(', ');
    final timing = switch (_mode) {
      _Routine.flexible => 'Fleksibel • tanpa jam minum',
      _Routine.periodic when _intervalUnit == 'jam' =>
        '$_frequency • $hourlyTimes WIB',
      _Routine.periodic => '$_frequency • Mulai ${times.join(', ')} WIB',
      _ => '$_dayLabel • ${times.join(', ')} WIB',
    };
    final doses = {
      for (final time in times) _amounts[time] ?? _units.toDouble()
    };
    final amount = doses.length > 1
        ? 'Bervariasi'
        : '${medicationAmountLabel(doses.firstOrNull ?? _units)} $_doseUnit';
    return PrescriptionPanel(
        padding: const EdgeInsets.all(13),
        child: Column(children: [
          Row(children: [
            const Icon(Icons.circle, color: _purple, size: 8),
            const SizedBox(width: 6),
            const Expanded(
                child: Wrap(
              spacing: 6,
              runSpacing: 3,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                Text('Pengingat & Stok',
                    style: TextStyle(fontWeight: FontWeight.w800)),
                PrescriptionTag(label: 'Otomatis'),
              ],
            )),
            TextButton(
              onPressed: _customize,
              style: TextButton.styleFrom(
                  foregroundColor: prescriptionHeader,
                  padding: const EdgeInsets.symmetric(horizontal: 5)),
              child: const Row(mainAxisSize: MainAxisSize.min, children: [
                Icon(CupertinoIcons.slider_horizontal_3, size: 15),
                SizedBox(width: 4),
                Text('Ubah'),
              ]),
            ),
          ]),
          PrescriptionPanel(
            color: prescriptionBackground,
            padding: const EdgeInsets.all(11),
            child: Column(children: [
              _summaryRow(CupertinoIcons.bell, 'Waktu Minum', timing,
                  PrescriptionTag(label: amount)),
              const Divider(height: 22, color: _line),
              _summaryRow(
                  CupertinoIcons.cube_box,
                  'Stok & Isi Ulang',
                  '$_stockLabel $_stockUnit',
                  PrescriptionTag(
                      label: _refill
                          ? 'Ingatkan sisa $_threshold $_stockUnit'
                          : 'Pengingat nonaktif',
                      color: const Color(0xff0d725c),
                      background: const Color(0xffe6fbf3)),
                  stock: true),
            ]),
          ),
        ]));
  }

  Widget _summaryRow(
          IconData icon, String label, String value, PrescriptionTag tag,
          {bool stock = false}) =>
      Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Container(
              padding: const EdgeInsets.all(8),
              decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(10),
                  color: stock ? const Color(0xffe6fbf3) : prescriptionTint),
              child: Icon(icon,
                  color: stock ? prescriptionGreen : prescriptionHeader,
                  size: 17)),
          const SizedBox(width: 9),
          Expanded(
              child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                if (stock)
                  Text(label,
                      style: const TextStyle(
                          color: prescriptionMuted, fontSize: 11))
                else
                  Row(children: [
                    Expanded(
                        child: Text(label,
                            style: const TextStyle(
                                color: prescriptionMuted, fontSize: 11))),
                    Flexible(child: tag),
                  ]),
                const SizedBox(height: 4),
                Text(value,
                    style: const TextStyle(
                        fontSize: 12, fontWeight: FontWeight.w800)),
              ])),
          if (stock) ...[const SizedBox(width: 6), Flexible(child: tag)],
        ],
      );

  Future<void> _customize() async {
    final times = [..._times]
      ..sort((a, b) => _timeLabel(a).compareTo(_timeLabel(b)));
    final amounts = [
      for (final time in times) _amounts[_timeLabel(time)] ?? _units.toDouble()
    ];
    var stock = _stock, threshold = _threshold;
    var halfUsed = _stockHalfUsed;
    String? error;
    final applied = await showModalBottomSheet<bool>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      backgroundColor: Colors.white,
      barrierColor: const Color(0x880d1727),
      shape: const RoundedRectangleBorder(
          borderRadius: BorderRadius.vertical(top: Radius.circular(29))),
      builder: (sheet) => StatefulBuilder(
          builder: (context, refresh) => SafeArea(
                top: false,
                child: Padding(
                  padding: EdgeInsets.only(
                      bottom: MediaQuery.viewInsetsOf(context).bottom),
                  child: SingleChildScrollView(
                    padding: const EdgeInsets.fromLTRB(19, 16, 19, 16),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Row(children: [
                          const Expanded(
                              child: Text('Sesuaikan Jam & Stok',
                                  style: TextStyle(
                                      fontSize: 17,
                                      fontWeight: FontWeight.w800))),
                          IconButton.filledTonal(
                              tooltip: 'Tutup',
                              onPressed: () => Navigator.pop(sheet),
                              icon: const Icon(Icons.close)),
                        ]),
                        if (_mode != _Routine.flexible) ...[
                          const SizedBox(height: 6),
                          Row(children: [
                            const Expanded(
                                child: Text('WAKTU & TAKARAN',
                                    style: TextStyle(
                                        color: prescriptionMuted,
                                        fontWeight: FontWeight.w800))),
                            TextButton.icon(
                              onPressed: times.length >= 8 ||
                                      (_mode == _Routine.periodic &&
                                          _intervalUnit == 'jam' &&
                                          times.isNotEmpty)
                                  ? null
                                  : () => refresh(() {
                                        final used =
                                            times.map(_timeLabel).toSet();
                                        final hour = List.generate(
                                                24, (hour) => (hour + 8) % 24)
                                            .firstWhere((hour) => !used
                                                .contains(_timeLabel(TimeOfDay(
                                                    hour: hour, minute: 0))));
                                        times.add(
                                            TimeOfDay(hour: hour, minute: 0));
                                        amounts.add(_units.toDouble());
                                        error = null;
                                      }),
                              style: TextButton.styleFrom(
                                  foregroundColor: prescriptionHeader),
                              icon: const Icon(Icons.add, size: 18),
                              label: const Text('Tambah Jam'),
                            ),
                          ]),
                          PrescriptionPanel(
                            padding: const EdgeInsets.symmetric(horizontal: 6),
                            child: Column(children: [
                              for (var i = 0; i < times.length; i++) ...[
                                if (i > 0)
                                  const Divider(height: 1, color: _line),
                                Row(children: [
                                  const SizedBox(width: 6),
                                  const Icon(CupertinoIcons.clock,
                                      color: prescriptionHeader, size: 16),
                                  const SizedBox(width: 6),
                                  Flexible(
                                      child: _sheetField(_timeLabel(times[i]),
                                          Icons.expand_more, () async {
                                    final value = await showTimePicker(
                                      context: context,
                                      initialTime: times[i],
                                      helpText: 'Jam minum (WIB)',
                                      builder: (context, child) => MediaQuery(
                                        data: MediaQuery.of(context).copyWith(
                                            alwaysUse24HourFormat: true),
                                        child: child!,
                                      ),
                                    );
                                    if (value != null && context.mounted)
                                      refresh(() {
                                        times[i] = value;
                                        error = null;
                                      });
                                  })),
                                  const Spacer(),
                                  Flexible(
                                      child: _sheetField(
                                          '${medicationAmountLabel(amounts[i])} $_doseUnit',
                                          Icons.edit_outlined, () async {
                                    final value = await _pickNumber(
                                        'Takaran minum ($_doseUnit)',
                                        amounts[i],
                                        help:
                                            'Jadwal pukul ${_timeLabel(times[i])} WIB',
                                        unit: _doseUnit,
                                        icon: CupertinoIcons.capsule,
                                        min: .5,
                                        step: .5,
                                        max: 1000);
                                    if (value != null && context.mounted)
                                      refresh(() => amounts[i] = value);
                                  }, tinted: true)),
                                  IconButton(
                                      tooltip:
                                          'Hapus jam ${_timeLabel(times[i])}',
                                      color: const Color(0xff8899ac),
                                      onPressed: () => refresh(() {
                                            times.removeAt(i);
                                            amounts.removeAt(i);
                                            error = null;
                                          }),
                                      icon: const Icon(Icons.delete_outline,
                                          size: 18)),
                                ]),
                              ],
                            ]),
                          ),
                        ],
                        const SizedBox(height: 17),
                        Row(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Expanded(
                                  child: Column(
                                      crossAxisAlignment:
                                          CrossAxisAlignment.stretch,
                                      children: [
                                    const Text('STOK SAAT INI',
                                        style: TextStyle(
                                            color: prescriptionMuted,
                                            fontWeight: FontWeight.w800)),
                                    _sheetField(
                                        '${medicationAmountLabel(halfUsed && stock > 0 ? stock - .5 : stock)} $_stockUnit',
                                        Icons.edit_outlined, () async {
                                      final value = await _pickNumber(
                                          'Stok saat ini ($_stockUnit)',
                                          stock.toDouble(),
                                          help:
                                              'Total obat yang tersedia saat ini',
                                          unit: _stockUnit,
                                          icon: CupertinoIcons.cube_box);
                                      if (value != null && context.mounted) {
                                        refresh(() {
                                          stock = value.toInt();
                                          halfUsed = false;
                                        });
                                      }
                                    }),
                                  ])),
                              const SizedBox(width: 10),
                              Expanded(
                                  child: Column(
                                      crossAxisAlignment:
                                          CrossAxisAlignment.stretch,
                                      children: [
                                    const Text('BATAS MINIMUM',
                                        style: TextStyle(
                                            color: prescriptionMuted,
                                            fontWeight: FontWeight.w800)),
                                    _sheetField('$threshold $_stockUnit',
                                        Icons.edit_outlined, () async {
                                      final value = await _pickNumber(
                                          'Batas minimum ($_stockUnit)',
                                          threshold.toDouble(),
                                          help:
                                              'Ingatkan isi ulang saat stok tersisa',
                                          unit: _stockUnit,
                                          icon: CupertinoIcons.bell,
                                          alert: true);
                                      if (value != null && context.mounted)
                                        refresh(
                                            () => threshold = value.toInt());
                                    }),
                                  ])),
                            ]),
                        if (error != null)
                          Padding(
                              padding: const EdgeInsets.only(top: 8),
                              child: Text(error!,
                                  style: const TextStyle(
                                      color: MalvaColors.danger))),
                        const SizedBox(height: 13),
                        FilledButton(
                          style: FilledButton.styleFrom(
                              backgroundColor: _purple,
                              textStyle: const TextStyle(fontFamily: 'Roboto'),
                              minimumSize: const Size(0, 46),
                              shape: RoundedRectangleBorder(
                                  borderRadius: BorderRadius.circular(15))),
                          onPressed: () {
                            final unchangedCount =
                                times.length == _times.length;
                            final message = _mode == _Routine.flexible
                                ? null
                                : times.isEmpty
                                    ? 'Tambahkan minimal satu jam minum.'
                                    : times.map(_timeLabel).toSet().length !=
                                            times.length
                                        ? 'Jam minum obat tidak boleh sama.'
                                        : _usesDays &&
                                                !unchangedCount &&
                                                ![1, 2, 3, 4, 5, 6, 8]
                                                    .contains(times.length)
                                            ? 'Pilih 1, 2, 3, 4, 5, 6, atau 8 jam minum.'
                                            : null;
                            if (message != null) {
                              refresh(() => error = message);
                              return;
                            }
                            Navigator.pop(sheet, true);
                          },
                          child: const Text('Terapkan Perubahan',
                              style: TextStyle(fontWeight: FontWeight.w800)),
                        ),
                      ],
                    ),
                  ),
                ),
              )),
    );
    if (applied != true || !mounted) return;
    setState(() {
      final labels = times.map(_timeLabel).toList()..sort();
      final previous = _times.map(_timeLabel).toList()..sort();
      _timingChanged = _timingChanged || labels.join(',') != previous.join(',');
      _times
        ..clear()
        ..addAll(times);
      _amounts
        ..clear()
        ..addEntries([
          for (var i = 0; i < times.length; i++)
            if (amounts[i] != _units)
              MapEntry(_timeLabel(times[i]), amounts[i]),
        ]);
      _stock = stock;
      _stockHalfUsed = halfUsed;
      if (_threshold != threshold) _refill = true;
      _threshold = threshold;
      if (_usesDays) {
        if (_times.length <= 3) {
          _mode = _Routine.daily;
          _dailyCount = _times.length;
        } else {
          _mode = _Routine.high;
          _precisionCount = _times.length;
        }
      }
    });
  }

  Widget _sheetField(String label, IconData icon, VoidCallback onTap,
          {bool tinted = false}) =>
      OutlinedButton(
        onPressed: onTap,
        style: OutlinedButton.styleFrom(
          backgroundColor: tinted ? prescriptionTint : prescriptionBackground,
          side: BorderSide(color: tinted ? const Color(0xffd7bedc) : _line),
          minimumSize: const Size(0, 40),
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 7),
          shape:
              RoundedRectangleBorder(borderRadius: BorderRadius.circular(13)),
        ),
        child: Row(children: [
          Expanded(
              child: Text(label,
                  style: TextStyle(
                      fontWeight: FontWeight.w800,
                      color: tinted ? prescriptionHeader : _ink))),
          Icon(icon, size: 15, color: prescriptionHeader),
        ]),
      );

  Future<double?> _pickNumber(
    String title,
    double value, {
    required String help,
    required String unit,
    required IconData icon,
    bool alert = false,
    double min = 0,
    double step = 1,
    double max = 999,
  }) async {
    final controller =
        TextEditingController(text: medicationAmountLabel(value));
    final form = GlobalKey<FormState>();
    double? parsed() =>
        double.tryParse(controller.text.trim().replaceAll(',', '.'));
    final result = await showDialog<double>(
      context: context,
      barrierColor: const Color(0x99222d40),
      builder: (dialog) => BackdropFilter(
        filter: ImageFilter.blur(sigmaX: 3, sigmaY: 3),
        child: Dialog(
          backgroundColor: Colors.white,
          insetPadding:
              const EdgeInsets.symmetric(horizontal: 25, vertical: 16),
          shape:
              RoundedRectangleBorder(borderRadius: BorderRadius.circular(30)),
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 355),
            child: SingleChildScrollView(
              padding: const EdgeInsets.all(19),
              child: Form(
                  key: form,
                  child: Column(mainAxisSize: MainAxisSize.min, children: [
                    Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Container(
                              padding: const EdgeInsets.all(11),
                              decoration: BoxDecoration(
                                  color: alert
                                      ? const Color(0xfffdf7e4)
                                      : prescriptionTint,
                                  borderRadius: BorderRadius.circular(15)),
                              child: Icon(icon,
                                  size: 21,
                                  color: alert
                                      ? const Color(0xffb96e15)
                                      : prescriptionHeader)),
                          const SizedBox(width: 11),
                          Expanded(
                              child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                Text(title,
                                    style: const TextStyle(
                                        fontSize: 17,
                                        fontWeight: FontWeight.w800)),
                                Text(help,
                                    style: const TextStyle(
                                        color: prescriptionMuted,
                                        fontSize: 12)),
                              ])),
                          IconButton(
                              tooltip: 'Tutup',
                              onPressed: () => Navigator.pop(dialog),
                              color: prescriptionMuted,
                              icon: const Icon(Icons.close, size: 19)),
                        ]),
                    const SizedBox(height: 16),
                    Container(
                      padding: const EdgeInsets.all(11),
                      decoration: BoxDecoration(
                          color: const Color(0xfffaf6fb),
                          borderRadius: BorderRadius.circular(15),
                          border: Border.all(color: _purple, width: 1.8)),
                      child: Column(children: [
                        Row(
                            mainAxisAlignment: MainAxisAlignment.spaceBetween,
                            children: [
                              const Text('JUMLAH',
                                  style: TextStyle(
                                      color: prescriptionHeader,
                                      fontWeight: FontWeight.w800)),
                              Text(unit,
                                  style: const TextStyle(
                                      color: prescriptionMuted)),
                            ]),
                        const SizedBox(height: 6),
                        Row(children: [
                          for (final delta in [-step, step]) ...[
                            if (delta > 0)
                              Expanded(
                                  child: TextFormField(
                                controller: controller,
                                textAlign: TextAlign.center,
                                keyboardType: TextInputType.numberWithOptions(
                                    decimal: step < 1),
                                decoration: const InputDecoration(
                                    border: InputBorder.none,
                                    isDense: true,
                                    hintText: 'Jumlah'),
                                style: const TextStyle(
                                    fontSize: 22, fontWeight: FontWeight.w800),
                                validator: (_) {
                                  final n = parsed();
                                  return n != null &&
                                          n >= min &&
                                          n <= max &&
                                          n % step == 0
                                      ? null
                                      : 'Jumlah tidak valid';
                                },
                              )),
                            IconButton.outlined(
                              tooltip: delta < 0
                                  ? 'Kurangi jumlah'
                                  : 'Tambah jumlah',
                              onPressed: () => controller.text =
                                  medicationAmountLabel(
                                      ((parsed() ?? value) + delta)
                                          .clamp(min, max)),
                              icon: Icon(delta < 0 ? Icons.remove : Icons.add,
                                  size: 19),
                            ),
                          ],
                        ]),
                      ]),
                    ),
                    const SizedBox(height: 17),
                    Row(children: [
                      Expanded(
                          child: FilledButton(
                              style: FilledButton.styleFrom(
                                  backgroundColor: prescriptionTint,
                                  textStyle:
                                      const TextStyle(fontFamily: 'Roboto'),
                                  foregroundColor: prescriptionHeader),
                              onPressed: () => Navigator.pop(dialog),
                              child: const Text('Batal'))),
                      const SizedBox(width: 8),
                      Expanded(
                          child: FilledButton(
                              style: FilledButton.styleFrom(
                                  backgroundColor: _purple,
                                  textStyle:
                                      const TextStyle(fontFamily: 'Roboto')),
                              onPressed: () {
                                if (form.currentState!.validate())
                                  Navigator.pop(dialog, parsed());
                              },
                              child: const Text('Simpan'))),
                    ]),
                  ])),
            ),
          ),
        ),
      ),
    );
    await Future<void>.delayed(const Duration(milliseconds: 220));
    controller.dispose();
    return result;
  }

  void _next() {
    if (_step == 1) {
      if (_usesDays && _weekdays.isEmpty) {
        setState(() => _error = 'Pilih minimal satu hari.');
        return;
      }
      _submit();
      return;
    }
    final dose = double.tryParse(_dose.text.replaceAll(',', '.'));
    final error = !widget.personal &&
            !_editing &&
            widget.prescription == null &&
            (_patientId == null || _patientId!.isEmpty)
        ? 'Pilih pasien di draf resep terlebih dahulu.'
        : _name.text.trim().isEmpty
            ? 'Nama obat tidak boleh kosong.'
            : !_doseUnchanged &&
                    (dose == null || !dose.isFinite || dose <= 0 || dose > 1e9)
                ? 'Dosis harus lebih dari 0 dan tidak melebihi 1 miliar.'
                : null;
    if (error == null) {
      _go(1);
    } else {
      setState(() => _error = error);
    }
  }

  bool get _doseUnchanged =>
      _dose.text == _initialDose && _unit == _initialUnit;

  Future<void> _submit() async {
    if (!widget.personal && !_editing && _stock < 1) {
      setState(() => _error = 'Stok yang diberikan harus lebih dari 0.');
      return;
    }
    final times = _mode == _Routine.flexible
        ? <String>[]
        : (_times.map(_timeLabel).toList()..sort());
    final first = times.isEmpty ? null : times.first.split(':');
    final originalSchedule = _initialSchedule;
    final unchangedTiming = originalSchedule != null &&
        _start == toWib(originalSchedule.startAt) &&
        times.join(',') == originalSchedule.times.join(',');
    final schedule = MedicationSchedule(
      times: times,
      weekdays: _mode == _Routine.periodic && _intervalUnit == 'minggu'
          ? [_start.weekday]
          : _usesDays || (!_routineChanged && originalSchedule != null)
              ? (_weekdays.toList()..sort())
              : _everyDay,
      startAt: unchangedTiming
          ? originalSchedule.startAt
          : wibFromParts(
              _start.year,
              _start.month,
              _start.day,
              first == null ? 0 : int.parse(first[0]),
              first == null ? 0 : int.parse(first[1])),
      intervalHours:
          _mode == _Routine.periodic && _intervalUnit == 'jam' ? _interval : 0,
      intervalDays: _mode != _Routine.periodic
          ? 0
          : switch (_intervalUnit) {
              'hari' => _interval,
              'minggu' => _interval * 7,
              _ => 0,
            },
      intervalMonths: _mode == _Routine.periodic && _intervalUnit == 'bulan'
          ? _interval
          : 0,
      unitsPerDose: _units,
      refillEnabled: _refill,
      relationToMeal: _meal,
      instructions: _notes.text.trim(),
      additional: {
        ...?originalSchedule?.additional,
        if (_amounts.isNotEmpty ||
            originalSchedule?.usesDoseAmounts == true ||
            _form == 'Sirup')
          'dose_amounts': {
            for (final time in times)
              if (_amounts.containsKey(time)) time: _amounts[time]
          },
      }
        ..remove('stock_half_used')
        ..addAll(_stockHalfUsed ? {'stock_half_used': true} : const {}),
    );
    final initialMedication = widget.initialMedication;
    final item = _item;
    final dosage = _doseUnchanged
        ? initialMedication?.dosage ?? item!.dosage
        : '${_dose.text.trim()} $_unit';
    if (initialMedication != null || widget.onSaveMedication != null) {
      final keepLegacy = originalSchedule == null &&
          initialMedication != null &&
          !_routineChanged &&
          !_timingChanged &&
          _refill &&
          _notes.text.trim().isEmpty;
      final medication = (initialMedication ??
              const Medication(
                id: '',
                name: '',
                dosage: '',
                form: '',
                reminders: [],
                currentStock: 0,
                alertBelow: 0,
                source: 'Profesional',
              ))
          .copyWith(
        name: _name.text.trim(),
        dosage: dosage,
        form: _form,
        reminders: keepLegacy
            ? initialMedication.reminders
            : schedule.reminders(_meal),
        currentStock: _stock,
        alertBelow: _threshold,
        schedule: keepLegacy ? null : schedule,
      );
      final save = widget.onSaveMedication;
      if (save == null) {
        Navigator.pop(context, medication);
        return;
      }
      setState(() {
        _saving = true;
        _error = null;
      });
      try {
        await save(medication);
        if (mounted && _session != null) Navigator.pop(context, true);
      } on Object catch (e) {
        if (mounted && _session != null)
          setState(() => _error = friendlyErrorMessage(e));
      } finally {
        if (mounted) setState(() => _saving = false);
      }
      return;
    }
    if (widget.personal) {
      Navigator.pop(
          context,
          Medication(
            id: 'med_${wibNow().microsecondsSinceEpoch}',
            name: _name.text.trim(),
            dosage: dosage,
            form: _form,
            reminders: schedule.reminders(''),
            currentStock: _stock,
            alertBelow: _threshold,
            source: 'Pasien',
            schedule: schedule,
          ));
      return;
    }
    final api = widget.apiClient;
    final token = _session?.accessToken;
    if (!widget.sessionDraft &&
        (api == null || token == null || token.isEmpty)) {
      setState(() => _error = 'Hubungkan ke server untuk menerbitkan resep.');
      return;
    }
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      final rx = widget.prescription;
      if (rx != null && widget.canWritePrescription?.call() == false) {
        setState(() => _error = 'Sesi berakhir.');
        return;
      }
      final legacy = item != null &&
          item.schedule == null &&
          !_routineChanged &&
          !_timingChanged &&
          _refill &&
          _notes.text.trim().isEmpty;
      final updated = BackendEPrescriptionItem(
          id: item?.id ?? '',
          medicationId: item?.medicationId,
          name: _name.text.trim(),
          dosage: dosage,
          form: _form,
          unit: legacy && _doseUnchanged ? item.unit : _unit,
          frequency: item != null && !_routineChanged && !_timingChanged
              ? item.frequency
              : _frequency,
          days: item?.days ?? 30,
          unitsPerDay: legacy
              ? item.unitsPerDay
              : _units * (times.isEmpty ? 1 : times.length),
          currentStock: _stock + _stockOffset,
          alertBelow: _threshold,
          schedule: legacy ? null : schedule);
      if (widget.sessionDraft) {
        final save = widget.onSaveMedication;
        if (save != null) {
          await save(Medication(
            id: '',
            name: updated.name,
            dosage: updated.dosage,
            form: updated.form,
            reminders: schedule.reminders(_meal),
            currentStock: updated.currentStock,
            alertBelow: updated.alertBelow,
            source: 'Profesional',
            schedule: updated.schedule,
          ));
          if (mounted && _session != null) Navigator.pop(context, true);
          return;
        }
        Navigator.pop(context, updated);
        return;
      }
      if (rx != null) {
        await api!.updateEPrescription(
            accessToken: token!,
            prescriptionId: rx.id,
            patientId: rx.patientId,
            status: rx.status == 'draft' ? 'draft' : 'issued',
            notes: rx.notes,
            instructions: rx.instructions,
            diagnosis: rx.diagnosis,
            items: widget.itemIndex < 0
                ? [...rx.items, updated]
                : ([...rx.items]..[widget.itemIndex] = updated));
        if (mounted && _session != null) Navigator.pop(context, true);
        return;
      }
      final issued = await api!.createEPrescription(
          accessToken: token!,
          patientId: _patientId!,
          status: 'issued',
          instructions: _notes.text.trim(),
          notes: _notes.text.trim(),
          items: [updated]);
      if (!mounted || _session == null) return;
      widget.onIssued?.call(issued);
      widget.onCreated?.call();
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
          content: Text('Resep dan rutinitas obat dikirim ke pasien.')));
      Navigator.pop(context);
    } on Object catch (e) {
      if (mounted && _session != null)
        setState(() => _error = friendlyErrorMessage(e));
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }
}
