import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'delete_confirmation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:url_launcher/url_launcher.dart';

import '../ai/assessment_interpretation.dart';
import '../ai/assessment_scoring.dart';
import 'score_meaning.dart';
import '../models.dart' show AuthSession, UserRole;
import '../platform/platform_providers.dart';
import '../providers/providers.dart';
import '../services/malva_api_client.dart';
import '../theme.dart';
import 'friendly_error.dart';
import 'malva_components.dart';
import 'share_professional_sheet.dart';
import '../time/wib.dart';

// Skoring baku DASS-21/WHO-5 kini tinggal di `ai/assessment_scoring.dart`
// agar lapisan interpretasi (CF) bisa memakainya tanpa impor melingkar.
// Diekspor ulang supaya pemanggil lama (mis. layar profesional) tetap jalan.
export '../ai/assessment_scoring.dart';

part 'therapy_submission_detail.dart';

/// Waktu therapy record (`d/M/yyyy HH:mm`) dalam waktu WIB.
///
/// `createdDateTime` berasal dari server (UTC), jadi WAJIB `toWib()` lebih
/// dulu. Satu helper dipakai oleh daftar Therapy Record maupun kartu pratinjau
/// supaya kedua tempat tidak pernah menampilkan tanggal yang berbeda.
/// Tanggal sengaja TANPA padding (jam tetap `HH:mm`) seperti format yang sudah
/// dirilis. Mengembalikan string kosong bila waktunya tidak tersedia.
String formatTherapyRecordDate(DateTime? value) {
  if (value == null) return '';
  return formatWibDateTimeShort(value);
}

// ============================================================
// TERAPI LIBRARY — konten edukasi dengan penjelasan singkat
// dan langkah-langkah (tutorial) untuk setiap modul:
//   - Assessment tambahan: DASS-21, WHO-5 (dengan skor otomatis)
//   - Terapi Kognitif Perilaku (CBT): ABCDE, Thinking Traps,
//     Behavioral Activation
//   - Grounding 5-4-3-2-1, Pernapasan, Mindfulness, dan Rujukan TPT®
//   - Terapi Relaksasi & Regulasi Somatik: Pernapasan Teratur,
//     Relaksasi Otot Progresif
//   - Lembar Kerja Psikoedukasi
//
// Aturan kolom isian:
//   - Penomoran (1, 2, 3 / A, B, C / 5-4-3-2-1) adalah label TETAP
//     yang dirender sebagai badge — pasien tidak bisa mengeditnya,
//     hanya mengisi jawabannya.
//   - Skala (DASS-21 0-3, WHO-5 0-5, intensitas 0-10) berupa pilihan
//     tombol berlabel, bukan ketikan angka.
//   - Poin jamak ("3 poin penting", "5 hal yang dilihat") berupa
//     kolom terpisah per poin dengan nomor tetap.
// ============================================================

/// Jenis kolom isian worksheet.
enum TherapyFieldKind {
  /// Teks bebas (satu baris / paragraf).
  text,

  /// Skala pilihan tetap [minValue..maxValue] dengan label tiap nilai.
  /// Pasien memilih tombol — tidak mengetik angka.
  scale,

  /// Angka cacah (stepper +/-), mis. jumlah siklus napas.
  number,

  /// Daftar N poin tetap (mis. 3 poin penting, 5 hal yang dilihat).
  /// Nomor poin dirender tetap; pasien mengisi isi tiap poin.
  points,

  /// Pilihan tunggal (chips).
  choice,

  /// Pilihan jamak (chips, boleh lebih dari satu).
  choiceMulti,

  /// Perbandingan sebelum & sesudah (dua skala 0-10).
  beforeAfter,
}

class TherapyModule {
  const TherapyModule({
    required this.title,
    required this.description,
    required this.steps,
    this.id = '',
    this.icon,
    this.color,
    this.category,
    this.worksheetFields = const [],
  });

  final String title;
  final String description;
  final List<String> steps;

  /// Identifier modul untuk submission server (mis. 'abcde').
  final String id;
  final IconData? icon;
  final Color? color;
  final String? category;

  /// Field worksheet yang bisa diisi pasien lalu disimpan/dibagikan.
  final List<TherapyWorksheetField> worksheetFields;

  /// True bila modul ini assessment yang wajib dijawab lengkap.
  bool get isAssessment => id == 'dass21' || id == 'who5';
}

/// Satu pertanyaan/isian pada worksheet modul terapi.
class TherapyWorksheetField {
  const TherapyWorksheetField({
    required this.id,
    required this.label,
    this.badge = '',
    this.hint = '',
    this.kind = TherapyFieldKind.text,
    this.multiline = true,
    this.minValue,
    this.maxValue,
    this.scaleLabels = const [],
    this.scaleShortLabels = const [],
    this.choices = const [],
    this.pointCount = 0,
    this.pointLabels = const [],
  });

  final String id;

  /// Teks pertanyaan TANPA nomor (nomor dirender dari [badge]).
  final String label;

  /// Nomor/huruf tetap yang tampil sebagai badge (mis. '1', 'A', '5').
  /// Pasien tidak bisa mengedit badge ini.
  final String badge;
  final String hint;
  final TherapyFieldKind kind;
  final bool multiline;

  /// Rentang untuk [TherapyFieldKind.scale], [number], [beforeAfter].
  final int? minValue;
  final int? maxValue;

  /// Label tiap nilai skala, urut dari minValue ke maxValue.
  /// Bila kosong, dipakai label angka saja.
  final List<String> scaleLabels;

  /// Label PENDEK tiap nilai skala (opsional), dipakai pada tombol pilihan
  /// agar semua opsi muat dalam satu baris. Bila kosong, dipakai
  /// [scaleLabels].
  final List<String> scaleShortLabels;

  /// Opsi untuk [TherapyFieldKind.choice] / [choiceMulti].
  final List<String> choices;

  /// Jumlah poin tetap untuk [TherapyFieldKind.points].
  final int pointCount;

  /// Label tiap poin (opsional). Bila kosong, dipakai "Poin 1..N".
  final List<String> pointLabels;

  bool get isScale =>
      kind == TherapyFieldKind.scale && minValue != null && maxValue != null;

  List<int> get scaleValues =>
      isScale ? [for (var v = minValue!; v <= maxValue!; v++) v] : const [];

  String scaleLabel(int value) {
    if (scaleLabels.isEmpty || !isScale) return '$value';
    final idx = value - minValue!;
    if (idx < 0 || idx >= scaleLabels.length) return '$value';
    return scaleLabels[idx];
  }

  /// Label pendek untuk tombol pilihan; fallback ke [scaleLabel].
  String scaleShortLabel(int value) {
    if (scaleShortLabels.isEmpty) return scaleLabel(value);
    final idx = value - (minValue ?? 0);
    if (idx < 0 || idx >= scaleShortLabels.length) return scaleLabel(value);
    return scaleShortLabels[idx];
  }

  List<String> effectivePointLabels() {
    if (pointLabels.isNotEmpty) return pointLabels;
    return [for (var i = 1; i <= pointCount; i++) 'Poin $i'];
  }
}

// ============================================================
// SKORING DASS-21 & WHO-5
// ============================================================
//
// Rumus skoring baku (termasuk kompatibilitas submission lama) tinggal di
// `ai/assessment_scoring.dart` dan diekspor ulang oleh berkas ini, sehingga
// `scoreDass21`, `scoreWho5`, `dass21Summary`, `who5Summary`, dan
// `assessmentSummary` tetap dapat dipakai dari sini.
//
// Lapisan interpretasi triage (Forward Chaining + Certainty Factor) ada di
// `ai/assessment_interpretation.dart`. CF HANYA menilai dukungan aturan dan
// TIDAK PERNAH mengubah skor/level instrumen.

/// Jumlah item skala yang belum dijawab (untuk validasi assessment).
int countUnansweredScale(TherapyModule module, Map<String, int?> scaleValues) {
  var n = 0;
  for (final f in module.worksheetFields) {
    if (f.isScale && scaleValues[f.id] == null) n++;
  }
  return n;
}

// ============================================================
// MODUL: DASS-21
// ============================================================

/// DASS-21: 21 item dengan jawaban BAKU 0-3 untuk "minggu terakhir".
///
/// 0 = Tidak pernah (tidak sesuai dengan saya sama sekali)
/// 1 = Kadang-kadang (sesuai sampai tingkat tertentu)
/// 2 = Sering (sesuai sampai tingkat yang cukup besar)
/// 3 = Hampir selalu (sangat sesuai dengan saya)
const List<String> _dassScaleLabels = [
  'Tidak pernah',
  'Kadang-kadang',
  'Sering',
  'Hampir selalu',
];

/// Label pendek tombol DASS-21. 4 opsi muat dalam satu baris sehingga teks
/// penuh tetap dipakai (tidak ada singkatan yang mengubah makna klinis).
const List<String> _dassScaleShort = [
  'Tidak pernah',
  'Kadang-kadang',
  'Sering',
  'Hampir selalu',
];

const dass21Module = TherapyModule(
  id: 'dass21',
  title: 'DASS-21 (Skala Depresi, Kecemasan, dan Stres)',
  description:
      'DASS-21 menilai gejala depresi, kecemasan, dan stres selama 1 minggu terakhir melalui 21 pernyataan. Hasil ini adalah skrining, bukan diagnosis.',
  icon: Icons.assignment_rounded,
  color: MalvaColors.seed,
  category: 'Asesmen',
  worksheetFields: dass21WorksheetFields,
  steps: [],
);

/// Field worksheet DASS-21 (21 item, skala 0-3 berlabel).
const dass21WorksheetFields = <TherapyWorksheetField>[
  TherapyWorksheetField(
      id: 'q1',
      badge: '1',
      label: 'Saya merasa sulit untuk menenangkan diri',
      kind: TherapyFieldKind.scale,
      minValue: 0,
      maxValue: 3,
      scaleLabels: _dassScaleLabels,
      scaleShortLabels: _dassScaleShort),
  TherapyWorksheetField(
      id: 'q2',
      badge: '2',
      label: 'Saya menyadari mulut saya terasa kering',
      kind: TherapyFieldKind.scale,
      minValue: 0,
      maxValue: 3,
      scaleLabels: _dassScaleLabels,
      scaleShortLabels: _dassScaleShort),
  TherapyWorksheetField(
      id: 'q3',
      badge: '3',
      label: 'Saya tidak dapat merasakan perasaan positif sama sekali',
      kind: TherapyFieldKind.scale,
      minValue: 0,
      maxValue: 3,
      scaleLabels: _dassScaleLabels,
      scaleShortLabels: _dassScaleShort),
  TherapyWorksheetField(
      id: 'q4',
      badge: '4',
      label: 'Saya mengalami kesulitan bernapas',
      kind: TherapyFieldKind.scale,
      minValue: 0,
      maxValue: 3,
      scaleLabels: _dassScaleLabels,
      scaleShortLabels: _dassScaleShort),
  TherapyWorksheetField(
      id: 'q5',
      badge: '5',
      label: 'Saya merasa sulit berinisiatif mengerjakan sesuatu',
      kind: TherapyFieldKind.scale,
      minValue: 0,
      maxValue: 3,
      scaleLabels: _dassScaleLabels,
      scaleShortLabels: _dassScaleShort),
  TherapyWorksheetField(
      id: 'q6',
      badge: '6',
      label: 'Saya cenderung bereaksi berlebihan terhadap situasi',
      kind: TherapyFieldKind.scale,
      minValue: 0,
      maxValue: 3,
      scaleLabels: _dassScaleLabels,
      scaleShortLabels: _dassScaleShort),
  TherapyWorksheetField(
      id: 'q7',
      badge: '7',
      label: 'Saya mengalami gemetar (mis. di tangan)',
      kind: TherapyFieldKind.scale,
      minValue: 0,
      maxValue: 3,
      scaleLabels: _dassScaleLabels,
      scaleShortLabels: _dassScaleShort),
  TherapyWorksheetField(
      id: 'q8',
      badge: '8',
      label: 'Saya merasa banyak menggunakan energi untuk cemas',
      kind: TherapyFieldKind.scale,
      minValue: 0,
      maxValue: 3,
      scaleLabels: _dassScaleLabels,
      scaleShortLabels: _dassScaleShort),
  TherapyWorksheetField(
      id: 'q9',
      badge: '9',
      label: 'Saya khawatir akan situasi di mana saya panik',
      kind: TherapyFieldKind.scale,
      minValue: 0,
      maxValue: 3,
      scaleLabels: _dassScaleLabels,
      scaleShortLabels: _dassScaleShort),
  TherapyWorksheetField(
      id: 'q10',
      badge: '10',
      label: 'Saya merasa tidak ada hal yang dapat saya nantikan',
      kind: TherapyFieldKind.scale,
      minValue: 0,
      maxValue: 3,
      scaleLabels: _dassScaleLabels,
      scaleShortLabels: _dassScaleShort),
  TherapyWorksheetField(
      id: 'q11',
      badge: '11',
      label: 'Saya merasa gelisah',
      kind: TherapyFieldKind.scale,
      minValue: 0,
      maxValue: 3,
      scaleLabels: _dassScaleLabels,
      scaleShortLabels: _dassScaleShort),
  TherapyWorksheetField(
      id: 'q12',
      badge: '12',
      label: 'Saya sulit untuk rileks',
      kind: TherapyFieldKind.scale,
      minValue: 0,
      maxValue: 3,
      scaleLabels: _dassScaleLabels,
      scaleShortLabels: _dassScaleShort),
  TherapyWorksheetField(
      id: 'q13',
      badge: '13',
      label: 'Saya merasa sedih dan tertekan',
      kind: TherapyFieldKind.scale,
      minValue: 0,
      maxValue: 3,
      scaleLabels: _dassScaleLabels,
      scaleShortLabels: _dassScaleShort),
  TherapyWorksheetField(
      id: 'q14',
      badge: '14',
      label: 'Saya tidak sabar terhadap hal yang menghalangi pekerjaan',
      kind: TherapyFieldKind.scale,
      minValue: 0,
      maxValue: 3,
      scaleLabels: _dassScaleLabels,
      scaleShortLabels: _dassScaleShort),
  TherapyWorksheetField(
      id: 'q15',
      badge: '15',
      label: 'Saya merasa hampir panik',
      kind: TherapyFieldKind.scale,
      minValue: 0,
      maxValue: 3,
      scaleLabels: _dassScaleLabels,
      scaleShortLabels: _dassScaleShort),
  TherapyWorksheetField(
      id: 'q16',
      badge: '16',
      label: 'Saya tidak bisa menjadi antusias terhadap apa pun',
      kind: TherapyFieldKind.scale,
      minValue: 0,
      maxValue: 3,
      scaleLabels: _dassScaleLabels,
      scaleShortLabels: _dassScaleShort),
  TherapyWorksheetField(
      id: 'q17',
      badge: '17',
      label: 'Saya merasa tidak berharga',
      kind: TherapyFieldKind.scale,
      minValue: 0,
      maxValue: 3,
      scaleLabels: _dassScaleLabels,
      scaleShortLabels: _dassScaleShort),
  TherapyWorksheetField(
      id: 'q18',
      badge: '18',
      label: 'Saya merasa mudah tersinggung',
      kind: TherapyFieldKind.scale,
      minValue: 0,
      maxValue: 3,
      scaleLabels: _dassScaleLabels,
      scaleShortLabels: _dassScaleShort),
  TherapyWorksheetField(
      id: 'q19',
      badge: '19',
      label: 'Saya menyadari perubahan detak jantung saat cemas',
      kind: TherapyFieldKind.scale,
      minValue: 0,
      maxValue: 3,
      scaleLabels: _dassScaleLabels,
      scaleShortLabels: _dassScaleShort),
  TherapyWorksheetField(
      id: 'q20',
      badge: '20',
      label: 'Saya merasa takut tanpa alasan yang jelas',
      kind: TherapyFieldKind.scale,
      minValue: 0,
      maxValue: 3,
      scaleLabels: _dassScaleLabels,
      scaleShortLabels: _dassScaleShort),
  TherapyWorksheetField(
      id: 'q21',
      badge: '21',
      label: 'Saya merasa hidup tidak berarti',
      kind: TherapyFieldKind.scale,
      minValue: 0,
      maxValue: 3,
      scaleLabels: _dassScaleLabels,
      scaleShortLabels: _dassScaleShort),
];

// ============================================================
// MODUL: WHO-5
// ============================================================

/// WHO-5: 5 item dengan jawaban BAKU 0-5 untuk "2 minggu terakhir".
///
/// 0 = Tidak pernah, 1 = Jarang, 2 = Kurang dari setengah waktu,
/// 3 = Lebih dari setengah waktu, 4 = Sebagian besar waktu, 5 = Selalu.
const List<String> _who5ScaleLabels = [
  'Tidak pernah',
  'Jarang',
  'Kurang dari setengah waktu',
  'Lebih dari setengah waktu',
  'Sebagian besar waktu',
  'Selalu',
];

/// Label pendek untuk tombol pilihan WHO-5 (0..5).
///
/// Tombol disusun 3 per baris (2 baris) agar tiap tombol cukup lebar; teks
/// lengkap tiap angka tetap tampil pada legenda "0 = ..." di atas tombol.
const List<String> _who5ScaleShort = [
  'Tidak pernah',
  'Jarang',
  'Kurang dari ½',
  'Lebih dari ½',
  'Sering',
  'Selalu',
];

const who5Module = TherapyModule(
  id: 'who5',
  title: 'WHO-5 (Indeks Kesejahteraan)',
  description:
      'WHO-5 menilai kesejahteraan psikologis selama 2 minggu terakhir melalui 5 pernyataan. Hasil ini adalah skrining, bukan diagnosis.',
  icon: Icons.favorite_rounded,
  color: MalvaColors.mint,
  category: 'Asesmen',
  worksheetFields: who5WorksheetFields,
  steps: [],
);

/// Field worksheet WHO-5 (5 item, skala 0-5 berlabel).
const who5WorksheetFields = <TherapyWorksheetField>[
  TherapyWorksheetField(
      id: 'q1',
      badge: '1',
      label: 'Saya merasa cerah dan bersemangat',
      kind: TherapyFieldKind.scale,
      minValue: 0,
      maxValue: 5,
      scaleLabels: _who5ScaleLabels,
      scaleShortLabels: _who5ScaleShort),
  TherapyWorksheetField(
      id: 'q2',
      badge: '2',
      label: 'Saya merasa tenang dan rileks',
      kind: TherapyFieldKind.scale,
      minValue: 0,
      maxValue: 5,
      scaleLabels: _who5ScaleLabels,
      scaleShortLabels: _who5ScaleShort),
  TherapyWorksheetField(
      id: 'q3',
      badge: '3',
      label: 'Saya merasa aktif dan penuh energi',
      kind: TherapyFieldKind.scale,
      minValue: 0,
      maxValue: 5,
      scaleLabels: _who5ScaleLabels,
      scaleShortLabels: _who5ScaleShort),
  TherapyWorksheetField(
      id: 'q4',
      badge: '4',
      label: 'Saya bangun dengan perasaan segar',
      kind: TherapyFieldKind.scale,
      minValue: 0,
      maxValue: 5,
      scaleLabels: _who5ScaleLabels,
      scaleShortLabels: _who5ScaleShort),
  TherapyWorksheetField(
      id: 'q5',
      badge: '5',
      label: 'Hidup saya dipenuhi hal-hal yang menarik',
      kind: TherapyFieldKind.scale,
      minValue: 0,
      maxValue: 5,
      scaleLabels: _who5ScaleLabels,
      scaleShortLabels: _who5ScaleShort)
];

// ============================================================
// MODUL TERAPI, LATIHAN MANDIRI, DAN RUJUKAN
// ============================================================

const List<String> _weekdayChoices = [
  'Senin',
  'Selasa',
  'Rabu',
  'Kamis',
  'Jumat',
  'Sabtu',
  'Minggu',
];

const abcdeModule = TherapyModule(
  id: 'abcde',
  title: 'Restrukturisasi Kognitif (ABCDE)',
  description:
      'Teknik inti CBT untuk mengidentifikasi dan mengubah pola pikir negatif. '
      'ABCDE = Kejadian Pemicu (Activating Event), Keyakinan/Pikiran Otomatis (Belief), '
      'Konsekuensi/Dampak (Consequence), Bantahan/Evaluasi Pikiran (Dispute), '
      'Keyakinan Baru yang Efektif (Effective New Belief).',
  icon: Icons.psychology_alt_rounded,
  color: MalvaColors.orchid,
  category: 'CBT',
  worksheetFields: abcdeWorksheetFields,
  steps: [
    'A — Tulis kejadian pemicu secara faktual ("Presentasi ditolak bos").',
    'B — Catat pikiran otomatis yang muncul ("Saya gagal total").',
    'C — Kenali perasaan & perilaku yang muncul (malu, menarik diri).',
    'D — Bantah: bukti apa yang mendukung/menentang pikiran itu?',
    'E — Rumuskan pikiran baru yang seimbang ("Ini satu proyek, '
        'bukan definisi kemampuan saya").',
    'Latih dengan satu kejadian per hari melalui menu ABCDE CBT.',
  ],
);

/// Field worksheet ABCDE (badge huruf tetap, isi bebas).
const abcdeWorksheetFields = <TherapyWorksheetField>[
  TherapyWorksheetField(
    id: 'activating',
    badge: 'A',
    label: 'Kejadian Pemicu (Activating Event)',
    hint: 'Tulis fakta kejadiannya, bukan tafsirannya…',
  ),
  TherapyWorksheetField(
    id: 'belief',
    badge: 'B',
    label: 'Keyakinan / Pikiran Otomatis (Belief)',
    hint: 'Pikiran yang muncul saat kejadian itu…',
  ),
  TherapyWorksheetField(
    id: 'consequence_physical',
    badge: 'C1',
    label: 'Konsekuensi: Reaksi Fisik',
    hint: 'Jantung berdebar, tegang, dll…',
  ),
  TherapyWorksheetField(
    id: 'consequence_emotional',
    badge: 'C2',
    label: 'Konsekuensi: Emosi & Perilaku',
    hint: 'Malu, cemas, menghindar, dll…',
  ),
  TherapyWorksheetField(
    id: 'dispute',
    badge: 'D',
    label: 'Bantahan Pikiran (Dispute)',
    hint: 'Bukti yang mendukung/menentang pikiran itu…',
  ),
  TherapyWorksheetField(
    id: 'effective',
    badge: 'E',
    label: 'Keyakinan Baru yang Efektif (Effective New Belief)',
    hint: 'Versi pikiran yang lebih seimbang & realistis…',
  ),
];

const thinkingTrapsModule = TherapyModule(
  id: 'thinking_traps',
  title: 'Identifikasi Distorsi Kognitif (Jebakan Pikiran)',
  description:
      'Distorsi kognitif adalah "jebakan pikiran" — cara berpikir otomatis '
      'yang menyimpang dari fakta, seperti kata-kata harus (should), '
      'membaca pikiran orang lain, membesar-besarkan (catastrophizing), '
      'dan pemikiran hitam-putih. Mengenali jebakan adalah langkah pertama '
      'untuk keluar darinya.',
  icon: Icons.psychology_rounded,
  color: MalvaColors.amber,
  category: 'CBT',
  worksheetFields: thinkingTrapsWorksheetFields,
  steps: [
    'Tuliskan pikiran negatif yang muncul hari ini.',
    'Pilih jenis jebakan yang cocok (boleh lebih dari satu).',
    'Tulis bukti yang mendukung dan yang menentang pikiran itu.',
    'Tanyakan: "Apa yang akan saya katakan ke teman yang berpikir begini?"',
    'Tulis versi pikiran yang lebih seimbang dan realistis.',
  ],
);

const List<String> _thinkingTrapChoices = [
  'Catastrophizing',
  'Mind reading',
  'All-or-nothing',
  'Overgeneralization',
  'Should statements',
  'Fortune telling',
  'Emotional reasoning',
];

const _thinkingTrapDefinitions = {
  'Catastrophizing': 'Membayangkan hasil terburuk seolah pasti terjadi.',
  'Mind reading': 'Menganggap tahu pikiran orang lain tanpa bukti.',
  'All-or-nothing':
      'Melihat hanya dua pilihan ekstrem, misalnya sempurna atau gagal.',
  'Overgeneralization':
      'Menganggap satu pengalaman buruk akan selalu terulang.',
  'Should statements': 'Menekan diri atau orang lain dengan tuntutan “harus”.',
  'Fortune telling': 'Meramalkan masa depan secara negatif tanpa bukti cukup.',
  'Emotional reasoning':
      'Menganggap perasaan sebagai bukti bahwa sesuatu benar.',
};

/// Field worksheet Thinking Traps.
const thinkingTrapsWorksheetFields = <TherapyWorksheetField>[
  TherapyWorksheetField(
    id: 'thought',
    badge: '1',
    label: 'Pikiran negatif yang muncul',
    hint: 'Tulis persis seperti yang ada di kepalamu…',
  ),
  TherapyWorksheetField(
    id: 'trap_type',
    badge: '2',
    label: 'Jenis jebakan pikiran',
    hint: 'Pilih yang cocok (boleh lebih dari satu)',
    kind: TherapyFieldKind.choiceMulti,
    choices: _thinkingTrapChoices,
  ),
  TherapyWorksheetField(
    id: 'evidence',
    badge: '3',
    label: 'Bukti nyata',
    hint: 'Isi kedua poin di bawah ini',
    kind: TherapyFieldKind.points,
    pointCount: 2,
    pointLabels: ['Mendukung pikiran itu', 'Menentang pikiran itu'],
  ),
  TherapyWorksheetField(
    id: 'friend_advice',
    badge: '4',
    label: 'Nasihat untuk teman',
    hint: 'Apa yang akan kamu katakan ke teman yang berpikir begini?',
  ),
  TherapyWorksheetField(
    id: 'balanced_thought',
    badge: '5',
    label: 'Pikiran seimbang versi baru',
    hint: 'Kalimat yang lebih adil untuk dirimu sendiri…',
  ),
];

const behavioralActivationModule = TherapyModule(
  id: 'behavioral_activation',
  title: 'Aktivasi Perilaku',
  description:
      'Teknik CBT untuk mengatasi malaise: jangan menunggu "punya semangat dulu '
      'baru bergerak", tetapi bergerak dulu (aktivitas kecil bernilai) agar '
      'semangat mengikuti. Dikombinasikan dengan penetapan target kecil yang '
      'terukur untuk membangun momentum.',
  icon: Icons.directions_run_rounded,
  color: MalvaColors.seed,
  category: 'CBT',
  worksheetFields: behavioralActivationWorksheetFields,
  steps: [
    'Pilih SATU aktivitas kecil bernilai (mis. jalan 10 menit, '
        'menyapu satu ruangan).',
    'Pilih hari dan tulis jam spesifik di bawah ini.',
    'Lakukan tanpa menunggu mood membaik — mulai sekecil apa pun.',
    'Catat hasil dan bagaimana perasaanmu setelahnya.',
    'Naikkan tingkat kesulitan bertahap setiap beberapa hari.',
    'Rayakan capaian beruntun kecil untuk memperkuat kebiasaan.',
  ],
);

/// Field worksheet Behavioral Activation.
const behavioralActivationWorksheetFields = <TherapyWorksheetField>[
  TherapyWorksheetField(
    id: 'activity',
    badge: '1',
    label: 'Aktivitas kecil yang dipilih',
    hint: 'Mulai dari yang paling ringan dan spesifik…',
  ),
  TherapyWorksheetField(
    id: 'schedule_day',
    badge: '2',
    label: 'Hari pelaksanaan',
    kind: TherapyFieldKind.choice,
    choices: _weekdayChoices,
  ),
  TherapyWorksheetField(
    id: 'schedule_time',
    badge: '3',
    label: 'Jam & pemicu',
    hint: 'Mis. 07.00 setelah bangun tidur',
    multiline: false,
  ),
  TherapyWorksheetField(
    id: 'result',
    badge: '4',
    label: 'Hasil & perasaan setelah dilakukan',
    hint: 'Apa yang berubah pada mood atau energimu?',
  ),
  TherapyWorksheetField(
    id: 'next_step',
    badge: '5',
    label: 'Langkah berikutnya',
    kind: TherapyFieldKind.choice,
    choices: ['Ulangi dulu', 'Naikkan sedikit', 'Ganti aktivitas'],
  ),
];

const groundingModule = TherapyModule(
  id: 'grounding',
  title: 'Grounding 5-4-3-2-1',
  description:
      'Teknik grounding berbasis panca indera untuk menghentikan spiral '
      'kecemasan dan membawa pikiran kembali ke saat ini: 5 hal yang '
      'dilihat, 4 yang didengar, 3 yang diraba, 2 yang diendus, '
      'dan 1 yang dirasakan.',
  icon: Icons.self_improvement_rounded,
  color: MalvaColors.mint,
  category: 'Grounding',
  worksheetFields: groundingWorksheetFields,
  steps: [
    'Tarik napas dalam sekali dan perlahan keluarkan.',
    '5 — Sebutkan 5 benda yang bisa kamu LIHAT sekarang.',
    '4 — Identifikasi 4 SUARA yang bisa kamu dengar.',
    '3 — Raba 3 benda dan perhatikan teksturnya.',
    '2 — Cium 2 AROMA di sekitarmu (atau aroma favoritmu).',
    '1 — Sadari 1 hal yang bisa kamu RASA (napas, rasa minuman).',
  ],
);

/// Field worksheet Grounding 5-4-3-2-1 (poin tetap per indera).
const groundingWorksheetFields = <TherapyWorksheetField>[
  TherapyWorksheetField(
    id: 'see',
    badge: '5',
    label: 'Yang saya LIHAT',
    hint: 'Sebutkan 5 benda di sekitarmu…',
    kind: TherapyFieldKind.points,
    pointCount: 5,
  ),
  TherapyWorksheetField(
    id: 'hear',
    badge: '4',
    label: 'Yang saya DENGAR',
    hint: 'Suara apa saja yang terdengar sekarang?',
    kind: TherapyFieldKind.points,
    pointCount: 4,
  ),
  TherapyWorksheetField(
    id: 'touch',
    badge: '3',
    label: 'Yang saya RABA',
    hint: 'Tekstur benda yang kamu sentuh…',
    kind: TherapyFieldKind.points,
    pointCount: 3,
  ),
  TherapyWorksheetField(
    id: 'smell',
    badge: '2',
    label: 'Yang saya CIUM',
    hint: 'Aroma di sekitar atau aroma favoritmu…',
    kind: TherapyFieldKind.points,
    pointCount: 2,
  ),
  TherapyWorksheetField(
    id: 'taste_feel',
    badge: '1',
    label: 'Yang saya RASA',
    hint: 'Napas, rasa minuman, atau sensasi tubuh…',
    kind: TherapyFieldKind.points,
    pointCount: 1,
  ),
];

const tippModule = TherapyModule(
  id: 'tipp',
  title: 'Latihan TIPP',
  description:
      'TIPP = Temperature (air dingin di wajah), Intense exercise (olahraga '
      'singkat), Paced breathing (napas teratur), Paired muscle relaxation '
      '(relaksasi otot berpasangan). Teknik regulasi emosi cepat yang '
      'bekerja lewat respons fisiologis tubuh untuk menurunkan intensitas '
      'emosi dalam hitungan menit.',
  icon: Icons.ac_unit_rounded,
  color: MalvaColors.orchid,
  category: 'DBT',
  worksheetFields: tippWorksheetFields,
  steps: [
    'Temperature — Tempelkan kompres/wadah air dingin ke wajah 15-30 detik '
        '(menstimulasi refleks dive yang menenangkan).',
    'Intense exercise — Lakukan gerakan intens 1-2 menit (jumping jack, '
        'jalan cepat) untuk "membakar" hormon stres.',
    'Paced breathing — Napas perlahan: tarik 4 detik, tahan 2, hembus 6.',
    'Paired muscle relaxation — Ketegangkan otot saat menarik napas, '
        'lepaskan saat menghembuskan.',
    'Nilai intensitas emosi sebelum & sesudah latihan (0-10).',
    'Praktikkan saat tenang agar mudah dipanggil saat krisis.',
  ],
);

/// Field worksheet TIPP.
const tippWorksheetFields = <TherapyWorksheetField>[
  TherapyWorksheetField(
    id: 'temperature',
    badge: '1',
    label: 'Temperature — pengalaman air dingin',
    hint: 'Berapa lama dan bagaimana rasanya setelahnya?',
  ),
  TherapyWorksheetField(
    id: 'exercise',
    badge: '2',
    label: 'Intense exercise — gerakan yang dilakukan',
    hint: 'Mis. jumping jack 60 detik',
  ),
  TherapyWorksheetField(
    id: 'paced_breathing',
    badge: '3',
    label: 'Paced breathing — siklus napas',
    hint: 'Berapa siklus 4-2-6 yang kamu lakukan?',
  ),
  TherapyWorksheetField(
    id: 'muscle_relaxation',
    badge: '4',
    label: 'Paired muscle relaxation — otot yang ditegangkan',
    hint: 'Otot mana dan apa bedanya sebelum/sesudah?',
  ),
  TherapyWorksheetField(
    id: 'intensity',
    badge: '5',
    label: 'Intensitas emosi sebelum & sesudah (0-10)',
    kind: TherapyFieldKind.beforeAfter,
    minValue: 0,
    maxValue: 10,
  ),
];

const breathingModule = TherapyModule(
  id: 'breathing',
  title: 'Latihan Pernapasan Teratur',
  description:
      'Latihan napas dengan ritme 4–7–8. Latih dengan nyaman dan kembali '
      'bernapas seperti biasa jika terasa pusing atau sesak.',
  icon: Icons.air_rounded,
  color: MalvaColors.mint,
  category: 'Relaksasi',
  worksheetFields: breathingWorksheetFields,
  steps: [
    'Duduk nyaman, punggung tegak, bahu rileks.',
    'Tarik napas melalui hidung 4 detik (perut mengembang).',
    'Tahan napas selama 7 detik jika nyaman.',
    'Hembuskan perlahan lewat mulut selama 8 detik.',
    'Berhenti dan kembali bernapas biasa jika hitungan terasa berat.',
    'Catat jumlah siklus dan ketegangan sebelum/sesudah di bawah.',
  ],
);

/// Field worksheet Pernapasan Teratur.
const breathingWorksheetFields = <TherapyWorksheetField>[
  TherapyWorksheetField(
    id: 'cycles',
    badge: '1',
    label: 'Jumlah siklus pernapasan yang dilakukan',
    kind: TherapyFieldKind.number,
    minValue: 0,
    hint: 'Catat siklus yang selesai',
  ),
  TherapyWorksheetField(
    id: 'tension',
    badge: '2',
    label: 'Ketegangan sebelum & sesudah (0-10)',
    kind: TherapyFieldKind.beforeAfter,
    minValue: 0,
    maxValue: 10,
  ),
  TherapyWorksheetField(
    id: 'note',
    badge: '3',
    label: 'Catatan tambahan',
    hint: 'Kapan paling membantu? Sebelum tidur? Saat cemas?',
  ),
];

const pmrModule = TherapyModule(
  id: 'pmr',
  title: 'Relaksasi Otot Progresif',
  description:
      'Progressive Muscle Relaxation (PMR): menegangkan lalu melepaskan '
      'kelompok otot secara berurutan dari kaki ke kepala. Perbedaan '
      'ketegangan-rileks melatih tubuh mengenali dan melepaskan stres '
      'terkumpul, membantu insomnia dan ketegangan fisik.',
  icon: Icons.spa_rounded,
  color: MalvaColors.seed,
  category: 'Relaksasi',
  worksheetFields: pmrWorksheetFields,
  steps: [
    'Berbaring atau duduk nyaman; tarik napas tenang.',
    'Pilih kelompok otot yang dilalui di bawah ini.',
    'Mulai dari kaki: tegangkan otot 5 detik (jangan sampai kram).',
    'Lepaskan tiba-tiba; rasakan perbedaannya 10 detik.',
    'Naik bertahap: betis, paha, perut, tangan, bahu, wajah.',
    'Akhiri dengan 3 napas dalam dan rasakan seluruh tubuh rileks.',
    'Praktikkan 10-15 menit, idealnya sebelum tidur.',
  ],
);

const List<String> _pmrMuscleChoices = [
  'Kaki',
  'Betis',
  'Paha',
  'Perut',
  'Tangan',
  'Bahu',
  'Wajah',
];

/// Field worksheet PMR.
const pmrWorksheetFields = <TherapyWorksheetField>[
  TherapyWorksheetField(
    id: 'muscle_groups',
    badge: '1',
    label: 'Kelompok otot yang dilalui',
    hint: 'Pilih yang sudah dilatih',
    kind: TherapyFieldKind.choiceMulti,
    choices: _pmrMuscleChoices,
  ),
  TherapyWorksheetField(
    id: 'difference',
    badge: '2',
    label: 'Perbedaan tegang vs rileks yang dirasakan',
    hint: 'Bagian mana yang paling terasa lepas?',
  ),
  TherapyWorksheetField(
    id: 'note',
    badge: '3',
    label: 'Catatan & kondisi setelah latihan',
    hint: 'Lebih mudah tidur? Tubuh lebih ringan?',
  ),
];

const mindfulnessModule = TherapyModule(
  id: 'mindfulness',
  title: 'Mindfulness',
  description: 'Latihan singkat untuk memperhatikan apa yang terjadi saat ini '
      'dengan sikap terbuka dan tanpa menghakimi.',
  icon: Icons.spa_rounded,
  color: MalvaColors.seed,
  category: 'Relaksasi',
  worksheetFields: [
    TherapyWorksheetField(
      id: 'focus',
      badge: '1',
      label: 'Apa yang kamu perhatikan saat ini?',
      hint: 'Misalnya suara kipas atau kaki yang menyentuh lantai.',
    ),
    TherapyWorksheetField(
      id: 'note',
      badge: '2',
      label: 'Catatan setelah latihan',
      hint: 'Misalnya fokus kembali setelah perhatian berpindah.',
    ),
  ],
  steps: [
    'Duduk dalam posisi nyaman. Kamu boleh tetap membuka mata.',
    'Pilih satu hal di sekitarmu, misalnya suara ruangan atau sentuhan '
        'kaki di lantai. Perhatikan selama beberapa saat.',
    'Jika perhatian berpindah, sadari sebentar lalu kembali ke fokus awal.',
    'Akhiri saat kamu siap. Bila terasa tidak nyaman, berhenti dan '
        'perhatikan benda di sekelilingmu.',
  ],
);

const tptModule = TherapyModule(
  id: 'tpt',
  title: 'Trauma Processing Therapy® (TPT®)',
  description:
      'Pendekatan psikoterapi untuk masalah terkait pengalaman traumatis '
      'yang dilakukan bersama praktisi terlatih. Bukti yang dipublikasikan '
      'masih terbatas dan antara lain berasal dari laporan kasus. '
      'Praktisi dapat membantu menilai kesesuaian dan membahas pilihan '
      'terapi untuk kebutuhanmu.',
  icon: Icons.psychology_rounded,
  color: MalvaColors.orchid,
  category: 'Rujukan Profesional',
  steps: [],
);

class _TptReferralContent extends StatelessWidget {
  const _TptReferralContent();

  static const _links = [
    (
      'Cari praktisi TPT® di Indonesia',
      'https://traumaprocessingtherapy.com/cari-praktisi/'
    ),
    ('Tentang TPT® — dr. Jiemi Ardian', 'https://jiemiardian.com/tpt'),
    (
      'Publikasi pendekatan TPT® dan laporan kasus',
      'https://doi.org/10.55214/2576-8484.v9i8.9294'
    ),
    (
      'Laporan kasus TPT® pada kedukaan',
      'https://doi.org/10.21776/ub.jppbr.2025.006.01.4'
    ),
  ];

  @override
  Widget build(BuildContext context) => Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(tptModule.description),
          const SizedBox(height: 12),
          for (final (label, url) in _links)
            TextButton(
              onPressed: () async {
                if (await launchUrl(Uri.parse(url),
                    mode: LaunchMode.externalApplication)) return;
                if (!context.mounted) return;
                ScaffoldMessenger.of(context).showSnackBar(
                  const SnackBar(content: Text('Tautan belum dapat dibuka.')),
                );
              },
              child: Text(label),
            ),
        ],
      );
}

const psychoeducationModule = TherapyModule(
  id: 'psychoeducation',
  title: 'Panduan Kesehatan Mental',
  description:
      'Psikoedukasi memberi pemahaman terstruktur tentang kondisi kesehatan '
      'jiwa: apa itu depresi/kecemasan, bagaimana siklus gejala bekerja, '
      'peran obat dan terapi, serta tanda bahaya. Pemahaman yang baik '
      'terbukti meningkatkan kepatuhan pengobatan dan kemampuan '
      'mengelola diri (self-management).',
  icon: Icons.menu_book_rounded,
  color: MalvaColors.amber,
  category: 'Psikoedukasi',
  worksheetFields: psychoeducationWorksheetFields,
  steps: [
    'Pelajari satu topik per minggu (mis. minggu 1: siklus depresi).',
    'Catat 3 poin penting dan 1 hal yang masih membingungkan.',
    'Hubungkan dengan pengalamanmu: kapan siklus itu terjadi padamu?',
    'Bawa pertanyaan ke sesi konsultasi berikutnya.',
    'Bagikan pemahaman baru ke orang terdekat sebagai sistem dukungan.',
    'Gunakan hasil skrining sebagai titik awal diskusi dengan profesional.',
  ],
);

/// Field worksheet Psikoedukasi.
const psychoeducationWorksheetFields = <TherapyWorksheetField>[
  TherapyWorksheetField(
    id: 'topic',
    badge: '1',
    label: 'Topik pekan ini',
    hint: 'Mis. siklus depresi, peran obat, tanda bahaya',
  ),
  TherapyWorksheetField(
    id: 'key_points',
    badge: '2',
    label: '3 poin penting yang dipelajari',
    hint: 'Isi ketiga poin di bawah ini',
    kind: TherapyFieldKind.points,
    pointCount: 3,
  ),
  TherapyWorksheetField(
    id: 'question',
    badge: '3',
    label: 'Hal yang masih membingungkan',
    hint: 'Pertanyaan untuk dibawa ke sesi konsultasi…',
  ),
  TherapyWorksheetField(
    id: 'reflection',
    badge: '4',
    label: 'Refleksi: kapan ini terjadi padaku?',
    hint: 'Hubungkan dengan pengalaman pribadimu…',
  ),
];

/// Semua modul terapi (dipakai Psychological Therapy di Home).
// ignore: prefer_const_constructors
final List<TherapyModule> allTherapyModules = [
  abcdeModule,
  thinkingTrapsModule,
  behavioralActivationModule,
  groundingModule,
  tptModule,
  breathingModule,
  mindfulnessModule,
  psychoeducationModule,
];

const _therapyModuleAssets = {
  'abcde': 'cbt_abcde',
  'thinking_traps': 'cbt_distortion',
  'behavioral_activation': 'cbt_activation',
  'grounding': 'dbt_grounding',
  'tipp': 'dbt_tipp',
  'breathing': 'breathing',
  'pmr': 'pmr',
  'psychoeducation': 'psychoeducation',
  'who5': 'who5',
  'dass21': 'dass21',
};

const _therapyModuleLabels = {
  'abcde': 'TEKNIK INTI CBT',
  'thinking_traps': 'MODUL TERAPI KOGNITIF',
  'behavioral_activation': 'MODUL TERAPI KOGNITIF',
  'grounding': 'LATIHAN PANCAINDRA',
  'mindfulness': 'KESADARAN SAAT INI',
  'tipp': 'DBT & REGULASI SOMATIK',
  'breathing': 'RELAKSASI & PERNAPASAN',
  'pmr': 'PROGRESSIVE MUSCLE RELAXATION',
  'psychoeducation': 'STRUCTURED PSYCHOEDUCATION WORKSHEET',
};

class TherapyModuleIcon extends StatelessWidget {
  const TherapyModuleIcon({super.key, this.module, this.size = 44});
  final TherapyModule? module;
  final double size;

  @override
  Widget build(BuildContext context) {
    final asset = _therapyModuleAssets[module?.id];
    if (asset != null) {
      return Image.asset('assets/reference/$asset.png',
          width: size, height: size);
    }
    final color = module?.color ?? MalvaColors.mint;
    return CircleAvatar(
      radius: size / 2,
      backgroundColor: color.withValues(alpha: .12),
      child: Icon(module?.icon ?? Icons.folder_outlined, color: color),
    );
  }
}

const _therapyPurple = Color(0xff8b2db0);
const _therapyGradient = LinearGradient(
  colors: [_therapyPurple, Color(0xff9f39c4)],
);

Color _therapyPageColor(BuildContext context) =>
    Theme.of(context).brightness == Brightness.dark
        ? Theme.of(context).colorScheme.surface
        : const Color(0xfff7f7f9);

AppBar _therapyAppBar(String title,
        {String? subtitle, List<Widget>? actions}) =>
    AppBar(
      centerTitle: true,
      foregroundColor: Colors.white,
      backgroundColor: _therapyPurple,
      flexibleSpace: const DecoratedBox(
        decoration: BoxDecoration(gradient: _therapyGradient),
      ),
      title: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (subtitle != null)
            Text(subtitle,
                style: const TextStyle(fontSize: 10, letterSpacing: 1.1)),
          Text(title, style: const TextStyle(fontWeight: FontWeight.w800)),
        ],
      ),
      actions: actions,
    );

Widget _therapyPanel(
  BuildContext context, {
  required Widget child,
  EdgeInsetsGeometry padding = const EdgeInsets.all(14),
}) {
  final scheme = Theme.of(context).colorScheme;
  return Material(
    color: Theme.of(context).brightness == Brightness.dark
        ? scheme.surfaceContainer
        : Colors.white,
    shape: RoundedRectangleBorder(
      borderRadius: BorderRadius.circular(18),
      side: BorderSide(color: scheme.outlineVariant.withValues(alpha: .45)),
    ),
    clipBehavior: Clip.antiAlias,
    child: Padding(padding: padding, child: child),
  );
}

TextStyle? _therapyBodyStyle(BuildContext context) =>
    Theme.of(context).textTheme.bodyMedium?.copyWith(
          height: 1.5,
          color: Theme.of(context).colorScheme.onSurfaceVariant,
        );

Widget _therapySectionTitle(String title, IconData icon, Color color) => Row(
      children: [
        Icon(icon, color: color, size: 18),
        const SizedBox(width: 8),
        Flexible(
            child: Text(title,
                style: const TextStyle(
                    fontWeight: FontWeight.w800, fontSize: 15))),
      ],
    );

/// Cari definisi modul dari id (untuk viewer jawaban tersimpan).
TherapyModule? findTherapyModuleById(String id) {
  if (id == 'dass21') return dass21Module;
  if (id == 'who5') return who5Module;
  if (id == tippModule.id) return tippModule;
  if (id == pmrModule.id) return pmrModule;
  for (final m in allTherapyModules) {
    if (m.id == id) return m;
  }
  return null;
}

/// True bila sebuah submission adalah worksheet TERAPI (bukan hasil asesmen).
///
/// Aturan tunggal ini dipakai bersama oleh `TherapySubmissionsScreen` dan
/// `TherapyRecordPreview` supaya keduanya tidak pernah berbeda filter.
/// `!= true` sengaja dipakai (bukan `== false`) agar submission dengan modul
/// tak dikenal tetap dianggap terapi — data pasien tidak boleh hilang
/// diam-diam hanya karena definisi modul berubah/terhapus di versi aplikasi.
bool isTherapyRecordSubmission(BackendTherapySubmission item) =>
    findTherapyModuleById(item.moduleId)?.isAssessment != true;

/// Warna level keparahan (tetap dalam palet Malva).
Color severityColor(String level) {
  switch (level.toLowerCase()) {
    case 'normal':
      return MalvaColors.mint;
    case 'ringan':
      return MalvaColors.mint;
    case 'sedang':
      return MalvaColors.amber;
    case 'berat':
    case 'sangat berat':
      return MalvaColors.danger;
    default:
      return MalvaColors.seed;
  }
}

/// Warna fill kolom isian: paper Malva di terang, surface container di gelap.
/// Memakai token tema (bukan literal off-palette) agar tetap dalam palet Malva.
Color worksheetFieldFill(BuildContext context) {
  final scheme = Theme.of(context).colorScheme;
  return Theme.of(context).brightness == Brightness.dark
      ? scheme.surfaceContainerHighest
      : MalvaColors.paper;
}

// ============================================================
// DETAIL MODUL — deskripsi + langkah + worksheet + skor
// ============================================================

class TherapyBreathingGuide extends StatefulWidget {
  const TherapyBreathingGuide({super.key, required this.onCycleCompleted});

  final VoidCallback onCycleCompleted;

  @override
  State<TherapyBreathingGuide> createState() => _TherapyBreathingGuideState();
}

class _TherapyBreathingGuideState extends State<TherapyBreathingGuide> {
  Timer? _breathingTimer;
  int _breathingPhase = 0;
  int _breathingSeconds = 4;

  static const _breathingDurations = [4, 7, 8];
  static const _breathingLabels = [
    'Tarik Napas',
    'Tahan Napas',
    'Hembuskan Perlahan',
  ];

  void _toggleBreathing() {
    setState(() {
      if (_breathingTimer != null) {
        _breathingTimer?.cancel();
        _breathingTimer = null;
        return;
      }
      _breathingPhase = 0;
      _breathingSeconds = _breathingDurations.first;
      _breathingTimer = Timer.periodic(const Duration(seconds: 1), (_) {
        setState(() {
          if (--_breathingSeconds > 0) return;
          _breathingPhase = (_breathingPhase + 1) % _breathingDurations.length;
          _breathingSeconds = _breathingDurations[_breathingPhase];
          if (_breathingPhase == 0) {
            widget.onCycleCompleted();
          }
        });
      });
    });
  }

  @override
  void dispose() {
    _breathingTimer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    const color = MalvaColors.mint;
    final running = _breathingTimer != null;
    return SoftCard(
      color: Colors.white,
      child: Row(
        children: [
          AnimatedScale(
            scale: running ? (_breathingPhase == 2 ? .95 : 1.10) : 1,
            duration: Duration(
                seconds: running
                    ? (_breathingPhase == 1
                        ? 0
                        : _breathingDurations[_breathingPhase])
                    : 0),
            child: Container(
              width: 60,
              height: 60,
              alignment: Alignment.center,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: color.withValues(alpha: .13),
                border: Border.all(color: color, width: 1.5),
              ),
              child: Text(
                running ? '$_breathingSeconds' : '4–7–8\ndetik',
                textAlign: TextAlign.center,
                style:
                    const TextStyle(color: color, fontWeight: FontWeight.w800),
              ),
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
              child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                  running
                      ? _breathingLabels[_breathingPhase]
                      : 'Pemandu Ritme 4–7–8',
                  style: const TextStyle(fontWeight: FontWeight.w800)),
              Text(
                  running
                      ? '$_breathingSeconds detik'
                      : 'Tekan Mulai untuk panduan hitung mundur',
                  style: Theme.of(context).textTheme.bodySmall),
            ],
          )),
          const SizedBox(width: 8),
          FilledButton(
            onPressed: _toggleBreathing,
            style: FilledButton.styleFrom(
                backgroundColor: color, minimumSize: const Size(64, 44)),
            child: Text(running ? 'Berhenti' : 'Mulai'),
          ),
        ],
      ),
    );
  }
}

/// Halaman detail latihan, asesmen, atau rujukan terapi.
class TherapyDetailScreen extends ConsumerStatefulWidget {
  const TherapyDetailScreen({
    super.key,
    required this.module,
    this.submission,
    this.onAssessmentSaved,
  });

  final TherapyModule module;
  final BackendTherapySubmission? submission;
  final VoidCallback? onAssessmentSaved;

  @override
  ConsumerState<TherapyDetailScreen> createState() =>
      _TherapyDetailScreenState();
}

class _TherapyDetailScreenState extends ConsumerState<TherapyDetailScreen> {
  final _textControllers = <String, TextEditingController>{};
  final _scaleValues = <String, int>{};
  final _numberValues = <String, int>{};
  final _choiceValues = <String, String>{};
  final _choiceMultiValues = <String, Set<String>>{};
  final _beforeValues = <String, int>{};
  final _afterValues = <String, int>{};
  bool _isSaving = false;
  bool _saved = false;
  BackendTherapySubmission? _savedSubmission;
  String? _savedPayload;
  AuthSession? _savedOwner;
  int _submissionRevision = 0;
  BackendTherapySubmission? _editingSubmission;
  String? _error;
  int get _filledWorksheetFields {
    final answers = _answers();
    if (module.id == groundingModule.id) {
      return answers.values.whereType<List>().fold(
            0,
            (count, points) => count + points.where((p) => p != '').length,
          );
    }
    return answers.values.where((answer) => answer != '' && answer != 0).length;
  }

  TherapyModule get module => widget.module;

  @override
  void initState() {
    super.initState();
    ref.listenManual(currentSessionProvider, (previous, next) {
      if (previous?.backendUserId == next?.backendUserId &&
          previous?.identifier == next?.identifier &&
          previous?.role == next?.role) return;
      _submissionRevision++;
      setState(() {
        _isSaving = false;
        _saved = false;
        _savedSubmission = null;
        _editingSubmission = null;
        _savedPayload = null;
        _savedOwner = null;
        _error = null;
        for (final controller in _textControllers.values) {
          controller.clear();
        }
        _scaleValues.clear();
        _numberValues.clear();
        _choiceValues.clear();
        _choiceMultiValues.clear();
        _beforeValues.clear();
        _afterValues.clear();
      });
    });
    for (final field in module.worksheetFields) {
      switch (field.kind) {
        case TherapyFieldKind.text:
          _textControllers[field.id] = TextEditingController();
        case TherapyFieldKind.points:
          for (var i = 0; i < field.pointCount; i++) {
            _textControllers['${field.id}#$i'] = TextEditingController();
          }
        case TherapyFieldKind.choiceMulti:
          _choiceMultiValues[field.id] = <String>{};
        case TherapyFieldKind.scale:
        case TherapyFieldKind.number:
        case TherapyFieldKind.choice:
        case TherapyFieldKind.beforeAfter:
          break;
      }
    }
    final submission = widget.submission;
    if (submission != null && !module.isAssessment) {
      _editingSubmission = submission;
      _restoreSubmission(submission);
    }
  }

  void _restoreSubmission(BackendTherapySubmission submission) {
    final answers = submission.answers;
    for (final field in module.worksheetFields) {
      final id = field.id;
      final answer = answers[id];
      switch (field.kind) {
        case TherapyFieldKind.text:
          if (answer is String) _textControllers[id]?.text = answer;
        case TherapyFieldKind.points:
          if (answer is List) {
            for (var i = 0; i < answer.length && i < field.pointCount; i++) {
              final point = answer[i];
              if (point is String) _textControllers['$id#$i']?.text = point;
            }
          }
        case TherapyFieldKind.scale:
          if (answer is int) _scaleValues[id] = answer;
        case TherapyFieldKind.number:
          if (answer is int) _numberValues[id] = answer;
        case TherapyFieldKind.choice:
          if (answer is String) _choiceValues[id] = answer;
        case TherapyFieldKind.choiceMulti:
          if (answer is List) {
            _choiceMultiValues[id] = answer.whereType<String>().toSet();
          }
        case TherapyFieldKind.beforeAfter:
          if (answer is Map) {
            final before = answer['before'];
            final after = answer['after'];
            if (before is int) _beforeValues[id] = before;
            if (after is int) _afterValues[id] = after;
          }
      }
    }
  }

  @override
  void dispose() {
    for (final controller in _textControllers.values) {
      controller.dispose();
    }
    super.dispose();
  }

  Map<String, dynamic> _answers() {
    final out = <String, dynamic>{...?_editingSubmission?.answers};
    for (final field in module.worksheetFields) {
      out.remove(field.id);
      switch (field.kind) {
        case TherapyFieldKind.text:
          out[field.id] = _textControllers[field.id]?.text.trim() ?? '';
        case TherapyFieldKind.scale:
          final v = _scaleValues[field.id];
          if (v != null) out[field.id] = v;
        case TherapyFieldKind.number:
          final v = _numberValues[field.id];
          if (v != null) out[field.id] = v;
        case TherapyFieldKind.points:
          final pts = [
            for (var i = 0; i < field.pointCount; i++)
              _textControllers['${field.id}#$i']?.text.trim() ?? '',
          ];
          if (pts.any((p) => p.isNotEmpty)) out[field.id] = pts;
        case TherapyFieldKind.choice:
          final v = _choiceValues[field.id];
          if (v != null && v.isNotEmpty) out[field.id] = v;
        case TherapyFieldKind.choiceMulti:
          final vs = _choiceMultiValues[field.id];
          if (vs != null && vs.isNotEmpty) out[field.id] = vs.toList();
        case TherapyFieldKind.beforeAfter:
          final b = _beforeValues[field.id];
          final a = _afterValues[field.id];
          if (b != null || a != null) {
            out[field.id] = {
              if (b != null) 'before': b,
              if (a != null) 'after': a,
            };
          }
      }
    }
    // Penanda versi skala: submission baru memakai skala BAKU (DASS-21 0-3,
    // WHO-5 0-5). Tanpa penanda ini, data baru yang kebetulan bernilai 0 akan
    // salah dikira data lama oleh fungsi skoring. Penanda hanya disisipkan
    // pada modul assessment agar worksheet terapi lain tidak berubah bentuk.
    if (module.isAssessment) {
      out[scaleVersionKey] = standardizedScaleVersion;
      out[scaleMinKey] = 0;
      out[scaleMaxKey] = module.id == 'who5' ? 5 : 3;
    }
    return out;
  }

  bool get _hasAnyAnswer {
    if (_textControllers.values.any((c) => c.text.trim().isNotEmpty)) {
      return true;
    }
    return _scaleValues.isNotEmpty ||
        _numberValues.isNotEmpty ||
        _choiceValues.isNotEmpty ||
        _choiceMultiValues.values.any((s) => s.isNotEmpty) ||
        _beforeValues.isNotEmpty ||
        _afterValues.isNotEmpty;
  }

  int get _answeredScaleCount {
    var n = 0;
    for (final field in module.worksheetFields) {
      if (field.isScale && _scaleValues[field.id] != null) n++;
    }
    return n;
  }

  int get _totalScaleCount =>
      module.worksheetFields.where((f) => f.isScale).length;

  /// Jawaban skala + penanda versi skala, untuk pratinjau skor & interpretasi
  /// langsung di layar (sebelum disimpan).
  Map<String, dynamic> _liveAssessmentAnswers() => {
        for (final e in _scaleValues.entries) e.key: e.value,
        scaleVersionKey: standardizedScaleVersion,
      };

  String? _liveSummary() {
    if (!module.isAssessment) return null;
    if (_answeredScaleCount < _totalScaleCount) return null;
    return assessmentSummary(module.id, _liveAssessmentAnswers());
  }

  void _markDirty() {
    setState(() => _saved = false);
  }

  Future<void> _submit({bool share = false}) async {
    if (_isSaving) return;
    // Assessment wajib dijawab lengkap agar skor valid.
    if (module.isAssessment) {
      final missing = countUnansweredScale(module, _scaleValues);
      if (missing > 0) {
        setState(() => _error =
            'Masih ada $missing pertanyaan belum dijawab. Lengkapi dulu agar skor valid.');
        return;
      }
    } else if (!_hasAnyAnswer) {
      setState(() => _error = 'Isi minimal satu kolom lembar kerja dulu.');
      return;
    }
    final session = ref.read(currentSessionProvider);
    final token = session?.accessToken;
    if (token == null || token.isEmpty) {
      setState(() => _error = 'Login dulu untuk menyimpan lembar kerja.');
      return;
    }
    final revision = ++_submissionRevision;
    setState(() {
      _isSaving = true;
      _error = null;
    });
    try {
      final api = ref.read(apiClientProvider);
      final answers = _answers();
      final payload = jsonEncode(answers);
      final cached = _savedSubmission;
      final reuse = cached != null &&
          _savedPayload == payload &&
          _savedOwner?.backendUserId == session!.backendUserId &&
          _savedOwner?.identifier == session.identifier &&
          _savedOwner?.role == session.role;
      final editing = _editingSubmission;
      final submission = reuse
          ? cached
          : editing != null
              ? await api.updateTherapySubmission(
                  accessToken: token,
                  submissionId: editing.id,
                  moduleId: editing.moduleId,
                  answers: answers,
                )
              : await api.createTherapySubmission(
                  accessToken: token,
                  moduleId: module.id.isEmpty ? module.title : module.id,
                  title: module.title,
                  answers: answers,
                  summary: assessmentSummary(module.id, answers),
                );
      if (!_isCurrentSubmissionAccount(session!, revision)) return;
      if (submission.id.isEmpty) throw StateError('ID hasil belum tersedia.');
      // Cache immediately: cancelling or retrying the share must not create
      // another completed assessment for the same unchanged form.
      _savedSubmission = submission;
      _savedPayload = payload;
      _savedOwner = session;
      if (editing != null) _editingSubmission = submission;
      ref.read(_therapyHistoryRevision.notifier).state++;
      String? sharedTo;
      if (share) {
        sharedTo = await _pickProfessional(session, revision);
        if (!_isCurrentSubmissionAccount(session, revision)) return;
        if (sharedTo == null) {
          if (mounted) {
            setState(() {
              _isSaving = false;
              _saved = jsonEncode(_answers()) == payload;
            });
            _toast('Lembar Kerja tersimpan di Riwayat Terapi. '
                'Belum dibagikan ke profesional.');
          }
          return;
        }
        await api.shareTherapySubmission(
          accessToken: ref.read(currentSessionProvider)!.accessToken!,
          submissionId: submission.id,
          professionalId: sharedTo,
        );
      }
      if (!_isCurrentSubmissionAccount(session, revision)) return;
      setState(() {
        _isSaving = false;
        _saved = jsonEncode(_answers()) == payload;
      });
      if (share) ref.read(_therapyHistoryRevision.notifier).state++;
      if (editing != null && !share) {
        Navigator.pop(context, true);
        return;
      }
      _toast(share
          ? 'Lembar Kerja tersimpan & dibagikan ke profesional.'
          : 'Lembar Kerja tersimpan di Riwayat Terapi.');
      if (module.isAssessment && !reuse) widget.onAssessmentSaved?.call();
    } on Object catch (e) {
      if (!_isCurrentSubmissionAccount(session!, revision)) return;
      setState(() {
        _isSaving = false;
        _error = friendlyErrorMessage(e);
      });
    }
  }

  bool _isCurrentSubmissionAccount(AuthSession owner, int revision) {
    if (!mounted || revision != _submissionRevision) return false;
    final current = ref.read(currentSessionProvider);
    return current != null &&
        (current.accessToken?.isNotEmpty ?? false) &&
        current.backendUserId == owner.backendUserId &&
        current.identifier == owner.identifier &&
        current.role == owner.role;
  }

  Future<String?> _pickProfessional(AuthSession owner, int revision) async {
    final token = ref.read(currentSessionProvider)?.accessToken;
    if (token == null || token.isEmpty) return null;
    return pickShareProfessional(
      context: context,
      api: ref.read(apiClientProvider),
      token: token,
      isCurrent: () => _isCurrentSubmissionAccount(owner, revision),
    );
  }

  /// Unduh worksheet sebagai PDF melalui port ekspor yang sama.
  Future<void> _download() async {
    if (module.isAssessment) {
      final missing = countUnansweredScale(module, _scaleValues);
      if (missing > 0) {
        setState(() => _error = 'Masih ada $missing pertanyaan belum dijawab.');
        return;
      }
    } else if (!_hasAnyAnswer) {
      setState(() => _error = 'Isi minimal satu kolom lembar kerja dulu.');
      return;
    }
    final answers = _answers();
    final buffer = StringBuffer()
      ..writeln('MALVA — Lembar Kerja Terapi')
      ..writeln(module.title)
      ..writeln('Kategori: ${module.category ?? 'Terapi'}')
      ..writeln('Tanggal: ${wibIso(wibNow())}');
    final summary = assessmentSummary(module.id, answers);
    if (summary.isNotEmpty) {
      buffer.writeln('Hasil: $summary');
    }
    buffer.writeln('----------------------------------------');
    for (final field in module.worksheetFields) {
      buffer.writeln(_fieldHeadline(field));
      buffer.writeln(_answerText(field, answers[field.id]) ?? '(belum diisi)');
      buffer.writeln();
    }
    buffer
      ..writeln('----------------------------------------')
      ..writeln('Catatan: dokumen ini alat bantu latihan, '
          'bukan pengganti diagnosis profesional.');
    final text = buffer.toString();
    final owner = ref.read(currentSessionProvider);
    try {
      await ref.read(exportServiceProvider).sharePdf(
            title: 'Lembar Kerja ${module.title} — Malva',
            filename: 'malva-worksheet-'
                '${module.id.isEmpty ? 'terapi' : module.id}-'
                '${wibNow().millisecondsSinceEpoch}.pdf',
            lines: text.split('\n'),
            canShare: () =>
                mounted && ref.read(currentSessionProvider) == owner,
          );
    } on Object catch (error) {
      if (!mounted || ref.read(currentSessionProvider) != owner) return;
      _toast('Gagal mengunduh. ${friendlyErrorMessage(error)}');
    }
  }

  void _toast(String message) {
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
          content: Text(message),
          backgroundColor:
              message.contains('tersimpan') ? MalvaColors.mint : null),
    );
  }

  @override
  Widget build(BuildContext context) {
    if (module.id == tptModule.id) {
      return Scaffold(
        backgroundColor: _therapyPageColor(context),
        appBar: _therapyAppBar('Rujukan Profesional'),
        body: ListView(
          padding: const EdgeInsets.all(18),
          children: [
            Text(module.title, style: Theme.of(context).textTheme.titleLarge),
            const SizedBox(height: 12),
            const _TptReferralContent(),
          ],
        ),
      );
    }
    final color = module.color ?? MalvaColors.seed;
    final summary = _liveSummary();
    // Di web (canExportFiles == false) tombol unduh diganti catatan jujur —
    // bukan tombol yang melempar UnsupportedError saat diklik.
    final canExport = ref.watch(capabilitiesProvider).canExportFiles;
    return Scaffold(
      backgroundColor: _therapyPageColor(context),
      appBar: _therapyAppBar(
        module.category ?? 'Terapi',
        subtitle: module.isAssessment ? null : 'MODUL TERAPI',
      ),
      body: ListView(
        padding: const EdgeInsets.all(18),
        children: [
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 6),
            child: Row(
              children: [
                TherapyModuleIcon(module: module, size: 50),
                const SizedBox(width: 14),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      if (!module.isAssessment)
                        Text(
                          _therapyModuleLabels[module.id] ??
                              module.category ??
                              '',
                          style: TextStyle(
                            color: color,
                            fontWeight: FontWeight.w800,
                            fontSize: 10,
                            letterSpacing: .6,
                          ),
                        ),
                      const SizedBox(height: 4),
                      Text(module.title,
                          style: Theme.of(context)
                              .textTheme
                              .titleLarge
                              ?.copyWith(fontWeight: FontWeight.w800)),
                    ],
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 16),
          _therapyPanel(
            context,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                _therapySectionTitle('Apa itu?', Icons.info_outline, color),
                const SizedBox(height: 10),
                Text(module.description, style: _therapyBodyStyle(context)),
              ],
            ),
          ),
          if (!module.isAssessment && module.steps.isNotEmpty) ...[
            const SizedBox(height: 16),
            _therapyPanel(
              context,
              padding: EdgeInsets.zero,
              child: ExpansionTile(
                initiallyExpanded: true,
                shape: const Border(),
                collapsedShape: const Border(),
                title: _therapySectionTitle(
                  'Panduan Langkah-langkah',
                  Icons.format_list_numbered,
                  color,
                ),
                childrenPadding: const EdgeInsets.fromLTRB(14, 0, 14, 12),
                children: [
                  const Divider(height: 1),
                  const SizedBox(height: 8),
                  for (var i = 0; i < module.steps.length; i++)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 10),
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          CircleAvatar(
                            radius: 10,
                            backgroundColor: color.withValues(alpha: .12),
                            child: Text(
                              '${i + 1}',
                              style: TextStyle(
                                  color: color,
                                  fontWeight: FontWeight.w800,
                                  fontSize: 11),
                            ),
                          ),
                          const SizedBox(width: 10),
                          Expanded(
                              child: Text(module.steps[i],
                                  style: _therapyBodyStyle(context))),
                        ],
                      ),
                    ),
                ],
              ),
            ),
          ],
          if (module.id == breathingModule.id) ...[
            const SizedBox(height: 16),
            TherapyBreathingGuide(
              key: ValueKey(_submissionRevision),
              onCycleCompleted: () => setState(() {
                _numberValues['cycles'] = (_numberValues['cycles'] ?? 0) + 1;
                _saved = false;
              }),
            ),
          ],
          if (module.worksheetFields.isNotEmpty) ...[
            const SizedBox(height: 14),
            Row(
              children: [
                Expanded(
                  child: Row(children: [
                    Image.asset('assets/reference/worksheet.png',
                        width: 28, height: 28),
                    const SizedBox(width: 8),
                    const Flexible(
                        child: Text('Lembar Kerja',
                            style: TextStyle(
                                fontSize: 16, fontWeight: FontWeight.w800))),
                  ]),
                ),
                if (!module.isAssessment)
                  StatusPill(
                    label:
                        '$_filledWorksheetFields/${module.id == groundingModule.id ? 15 : module.worksheetFields.length} Terisi',
                    color: color,
                  ),
                if (module.isAssessment)
                  StatusPill(
                    label:
                        '${_answeredScaleCount}/${_totalScaleCount} terjawab',
                    color: _answeredScaleCount == _totalScaleCount
                        ? MalvaColors.mint
                        : MalvaColors.amber,
                    icon: Icons.fact_check_rounded,
                  ),
              ],
            ),
            if (module.isAssessment) ...[
              const SizedBox(height: 2),
              ProgressStrip(
                value: _totalScaleCount == 0
                    ? 0
                    : _answeredScaleCount / _totalScaleCount,
                color: MalvaColors.seed,
              ),
              const SizedBox(height: 10),
            ],
            if (summary != null) ...[
              AssessmentResultCard(
                  moduleId: module.id, answers: _liveAssessmentAnswers()),
              const SizedBox(height: 10),
            ],
            const SizedBox(height: 10),
            Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  module.isAssessment
                      ? 'Pilih jawaban yang paling sesuai untuk setiap '
                          'pernyataan. Semua wajib dijawab agar skor valid.'
                      : 'Isi lembar kerja ini sesuai kondisimu. Hasilnya bisa '
                          'disimpan ke Riwayat Terapi, diunduh, atau dikirim '
                          'langsung ke profesional.',
                  style: Theme.of(context).textTheme.bodySmall?.copyWith(
                      color: Theme.of(context).colorScheme.onSurfaceVariant),
                ),
                const SizedBox(height: 12),
                for (final field in module.worksheetFields) ...[
                  _WorksheetFieldBlock(
                    field: field,
                    moduleColor: color,
                    // Layar sisi pasien: semua baris poin dapat diisi.
                    readOnly: false,
                    textController: _textControllers[field.id],
                    pointControllers: [
                      for (var i = 0; i < field.pointCount; i++)
                        _textControllers['${field.id}#$i'],
                    ],
                    scaleValue: _scaleValues[field.id],
                    numberValue: _numberValues[field.id],
                    choiceValue: _choiceValues[field.id],
                    choiceMultiValues:
                        _choiceMultiValues[field.id] ?? const <String>{},
                    beforeValue: _beforeValues[field.id],
                    afterValue: _afterValues[field.id],
                    onTextChanged: (_) => _markDirty(),
                    onScaleSelect: (v) => setState(() {
                      _scaleValues[field.id] = v;
                      _saved = false;
                    }),
                    onNumberChanged: (v) => setState(() {
                      _numberValues[field.id] = v;
                      _saved = false;
                    }),
                    onChoiceSelect: (v) => setState(() {
                      _choiceValues[field.id] = v;
                      _saved = false;
                    }),
                    onChoiceMultiToggle: (v) => setState(() {
                      final set = _choiceMultiValues[field.id] ?? <String>{};
                      if (set.contains(v)) {
                        set.remove(v);
                      } else {
                        set.add(v);
                      }
                      _choiceMultiValues[field.id] = set;
                      _saved = false;
                    }),
                    onBeforeSelect: (v) => setState(() {
                      _beforeValues[field.id] = v;
                      _saved = false;
                    }),
                    onAfterSelect: (v) => setState(() {
                      _afterValues[field.id] = v;
                      _saved = false;
                    }),
                  ),
                  const SizedBox(height: 12),
                ],
              ],
            ),
          ],
          if (_error != null) ...[
            const SizedBox(height: 10),
            Text(_error!,
                style: const TextStyle(
                    color: MalvaColors.danger, fontWeight: FontWeight.w700)),
          ],
          if (_saved) ...[
            const SizedBox(height: 10),
            const Row(
              children: [
                Icon(Icons.check_circle_rounded, color: MalvaColors.mint),
                SizedBox(width: 6),
                Expanded(
                  child: Text(
                    'Lembar Kerja tersimpan di Riwayat Terapi.',
                    style: TextStyle(fontWeight: FontWeight.w700, fontSize: 12),
                  ),
                ),
              ],
            ),
          ],
          if (module.worksheetFields.isNotEmpty) ...[
            const SizedBox(height: 14),
            FilledButton.icon(
              onPressed: _isSaving ? null : () => _submit(),
              style: FilledButton.styleFrom(
                minimumSize: const Size.fromHeight(50),
              ),
              icon: _isSaving
                  ? const SizedBox.square(
                      dimension: 18,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : const Icon(Icons.save_rounded),
              label: Text(_editingSubmission == null
                  ? 'Simpan ke Riwayat Terapi'
                  : 'Simpan Perubahan'),
            ),
            const SizedBox(height: 8),
            FilledButton.tonalIcon(
              onPressed: _isSaving ? null : () => _submit(share: true),
              style: FilledButton.styleFrom(
                minimumSize: const Size.fromHeight(48),
              ),
              icon: const Icon(Icons.send_rounded),
              label: const Text('Simpan & Kirim ke Profesional'),
            ),
            const SizedBox(height: 8),
            if (canExport)
              OutlinedButton.icon(
                onPressed: _isSaving ? null : _download,
                style: OutlinedButton.styleFrom(
                  minimumSize: const Size.fromHeight(48),
                ),
                icon: const Icon(Icons.download_rounded),
                label: const Text('Unduh Lembar Kerja'),
              )
            else
              Container(
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: MalvaColors.amber.withValues(alpha: 0.10),
                  borderRadius: BorderRadius.circular(12),
                ),
                child: Row(
                  children: [
                    const Icon(Icons.info_outline_rounded,
                        color: MalvaColors.amber, size: 18),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        'Unduh lembar kerja tersedia di aplikasi Android Malva.',
                        style: Theme.of(context)
                            .textTheme
                            .bodySmall
                            ?.copyWith(color: Colors.black54),
                      ),
                    ),
                  ],
                ),
              ),
          ],
          const SizedBox(height: 16),
          Text(
            'Catatan: konten ini bersifat edukasi dan alat bantu latihan, '
            'bukan pengganti diagnosis atau terapi profesional.',
            style: TextStyle(
                color: Theme.of(context).colorScheme.onSurfaceVariant,
                fontSize: 12),
          ),
        ],
      ),
    );
  }
}

/// Headline jawaban untuk export teks.
String _fieldHeadline(TherapyWorksheetField field) {
  final badge = field.badge.isEmpty ? '' : '[${field.badge}] ';
  return '$badge${field.label}';
}

/// Format jawaban tersimpan menjadi teks satu baris (export & viewer).
String? _answerText(TherapyWorksheetField field, Object? answer) {
  if (answer == null) return null;
  if (answer is int) {
    if (field.isScale) {
      // Field skala menampilkan label angkanya (mis. DASS 1-3, WHO-5 1-5);
      // skala numerik tanpa label tetap memakai angka mentah.
      return field.scaleLabels.isNotEmpty
          ? field.scaleLabel(answer)
          : '$answer';
    }
    return '$answer';
  }
  if (answer is num) {
    if (!answer.isFinite || answer != answer.roundToDouble()) return '$answer';
    return _answerText(field, answer.toInt());
  }
  if (answer is String) return answer.isEmpty ? null : answer;
  if (answer is List) {
    final parts = answer.map((e) => e.toString()).toList();
    if (field.kind == TherapyFieldKind.points) {
      final labels = field.effectivePointLabels();
      final lines = <String>[];
      for (var i = 0; i < parts.length; i++) {
        final head = i < labels.length ? labels[i] : 'Poin ${i + 1}';
        final body = parts[i].trim();
        if (body.isEmpty) continue;
        lines.add('${i + 1}. $head: $body');
      }
      return lines.isEmpty ? null : lines.join('\n');
    }
    final nonEmpty = parts.where((p) => p.trim().isNotEmpty).toList();
    return nonEmpty.isEmpty ? null : nonEmpty.join(', ');
  }
  if (answer is Map) {
    final b = answer['before'];
    final a = answer['after'];
    if (b == null && a == null) return null;
    return 'Sebelum: ${b ?? '-'} • Sesudah: ${a ?? '-'}';
  }
  final s = answer.toString();
  return s.isEmpty ? null : s;
}

/// Satu baris jawaban worksheet yang siap dirender layar lain.
typedef TherapyAnswerEntry = ({String label, String answer});

/// Daftar label → jawaban untuk satu worksheet tersimpan.
///
/// Dipakai layar riwayat asesmen & Health Record agar format jawaban identik
/// dengan viewer profesional ([TherapySubmissionView]) tanpa menduplikasi
/// logika format (`_answerText`) di layar lain. Field tanpa jawaban dilewati.
List<TherapyAnswerEntry> therapyAnswerEntries({
  required String moduleId,
  required Map<String, dynamic> answers,
}) {
  final fields = findTherapyModuleById(moduleId)?.worksheetFields ??
      const <TherapyWorksheetField>[];
  final entries = <TherapyAnswerEntry>[];
  for (final field in fields) {
    final text = _answerText(field, answers[field.id]);
    entries
        .add((label: _fieldHeadline(field), answer: text ?? '(tidak dijawab)'));
  }
  final known = fields.map((field) => field.id).toSet();
  for (final entry in answers.entries) {
    if (known.contains(entry.key) ||
        entry.key == 'scale_version' ||
        entry.key == 'scale_min' ||
        entry.key == 'scale_max' ||
        entry.value == null) continue;
    final value = entry.value;
    entries.add((
      label: entry.key,
      answer: value is List
          ? value.join('\n')
          : value is Map
              ? const JsonEncoder.withIndent('  ').convert(value)
              : value.toString()
    ));
  }
  return entries;
}

/// Kartu hasil skor DASS-21 / WHO-5 (live saat mengisi & untuk viewer).
///
/// Publik karena dipakai ulang di layar riwayat asesmen
/// (`screens/assessment_history_screen.dart`) dan Health Record — isinya
/// murni presentasi dari [answers] sehingga aman dipakai di beberapa layar.
///
/// Skor di kartu ini DETERMINISTIK (lihat `ai/assessment_scoring.dart`).
/// Baris "Interpretasi triage" memakai lapisan pakar (forward chaining + CF,
/// lihat `ai/assessment_interpretation.dart`) yang HANYA menilai dukungan aturan
/// rujukan — tidak pernah mengubah skor maupun level subskala.
class AssessmentResultCard extends StatelessWidget {
  const AssessmentResultCard({
    super.key,
    required this.moduleId,
    required this.answers,
  });

  final String moduleId;
  final Map<String, dynamic> answers;

  @override
  Widget build(BuildContext context) {
    final complete = isCompleteAssessmentAnswers(moduleId, answers);
    if (!complete) {
      return const SoftCard(
        color: Colors.white,
        child: Text(
          'Skor belum tersedia. Jawaban asesmen tidak lengkap atau tidak '
          'valid; skor dan interpretasi tidak ditampilkan.',
        ),
      );
    }
    final interpretation =
        interpretDassWho5(answers: answers, moduleId: moduleId);
    if (moduleId == 'dass21') {
      return _buildDass21(context, interpretation);
    }
    return _buildWho5(context, interpretation);
  }

  Widget _buildDass21(
    BuildContext context,
    AssessmentInterpretation interpretation,
  ) {
    final s = scoreDass21(answers);
    return SoftCard(
      color: const Color(0xFFFAF6FD),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Row(
            children: [
              Icon(Icons.auto_graph_rounded, color: MalvaColors.seed),
              SizedBox(width: 8),
              Text('Hasil DASS-21',
                  style: TextStyle(fontWeight: FontWeight.w900, fontSize: 14)),
            ],
          ),
          const SizedBox(height: 10),
          _ScoreRow(
              label: 'Depresi', score: s.depression, level: s.depressionLevel),
          const SizedBox(height: 8),
          _ScoreRow(
              label: 'Kecemasan', score: s.anxiety, level: s.anxietyLevel),
          const SizedBox(height: 8),
          _ScoreRow(label: 'Stres', score: s.stress, level: s.stressLevel),
          const SizedBox(height: 12),
          AssessmentTriageSummary(interpretation: interpretation),
          const SizedBox(height: 8),
          ScoreMeaningExpansion(
            children: [
              ScoreRangeTable(
                title: 'Depresi',
                score: s.depression,
                maxScore: 42,
                color: severityColor(s.depressionLevel),
                ranges: dassDepressionRanges,
              ),
              const SizedBox(height: 10),
              ScoreRangeTable(
                title: 'Kecemasan',
                score: s.anxiety,
                maxScore: 42,
                color: severityColor(s.anxietyLevel),
                ranges: dassAnxietyRanges,
              ),
              const SizedBox(height: 10),
              ScoreRangeTable(
                title: 'Stres',
                score: s.stress,
                maxScore: 42,
                color: severityColor(s.stressLevel),
                ranges: dassStressRanges,
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildWho5(
    BuildContext context,
    AssessmentInterpretation interpretation,
  ) {
    final s = scoreWho5(answers);
    final color = s.possibleDepression
        ? MalvaColors.danger
        : s.lowWellbeing
            ? MalvaColors.amber
            : MalvaColors.mint;
    return SoftCard(
      color: const Color(0xFFF1FBF9),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Row(
            children: [
              Icon(Icons.favorite_rounded, color: MalvaColors.mint),
              SizedBox(width: 8),
              Text('Hasil WHO-5',
                  style: TextStyle(fontWeight: FontWeight.w900, fontSize: 14)),
            ],
          ),
          const SizedBox(height: 10),
          Row(
            children: [
              Expanded(
                child: Text('${s.raw}/25 (${s.percent}%)',
                    style: const TextStyle(
                        fontWeight: FontWeight.w900, fontSize: 18)),
              ),
              StatusPill(label: s.level, color: color),
            ],
          ),
          const SizedBox(height: 6),
          Text(
            s.possibleDepression
                ? 'Skor ≤ 7 menunjukkan kesejahteraan sangat rendah — disarankan skrining lanjutan dan konsultasi profesional.'
                : s.lowWellbeing
                    ? 'Skor ≤ 12 (<50%) menunjukkan kesejahteraan rendah — pertimbangkan konsultasi.'
                    : 'Kesejahteraan dalam rentang ${s.level.toLowerCase()}. Ulangi rutin untuk memantau tren.',
            style: const TextStyle(fontSize: 12.5),
          ),
          const SizedBox(height: 12),
          AssessmentTriageSummary(interpretation: interpretation),
          const SizedBox(height: 8),
          ScoreMeaningExpansion(
            children: [
              ScoreRangeTable(
                title: 'Kesejahteraan (WHO-5)',
                score: s.raw,
                maxScore: 25,
                color: severityColor(s.level),
                ranges: who5Ranges,
              ),
            ],
          ),
        ],
      ),
    );
  }
}

/// Baris "Interpretasi triage: Tinggi (CF 78%)" + alasan singkat.
///
/// Nada sengaja suportif: tujuannya mengarahkan pasien ke bantuan yang tepat,
/// bukan menakut-nakuti. CF ditampilkan sebagai dukungan aturan dalam model.
class AssessmentTriageSummary extends StatelessWidget {
  const AssessmentTriageSummary({super.key, required this.interpretation});

  final AssessmentInterpretation interpretation;

  Color get _color => switch (interpretation.triageLevel) {
        'krisis' || 'tinggi' || 'tindak_lanjut_segera' => MalvaColors.danger,
        'sedang' => const Color(0xFF8C4A10),
        _ => const Color(0xFF147D6C),
      };

  @override
  Widget build(BuildContext context) {
    final reasons = interpretation.reasons.take(2).toList(growable: false);
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
      decoration: BoxDecoration(
        color: _color.withValues(alpha: .05),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: _color.withValues(alpha: 0.28)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(Icons.support_agent_rounded, size: 16, color: _color),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  'Arahan tindak lanjut: ${interpretation.triageLabel}',
                  style: TextStyle(
                      fontWeight: FontWeight.w900,
                      fontSize: 12.5,
                      color: _color),
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          Text(
              'Dukungan aturan triage (CF): ${interpretation.certaintyFactor.toStringAsFixed(2)} (${interpretation.certaintyPercent}%)',
              style:
                  const TextStyle(fontWeight: FontWeight.w800, fontSize: 12)),
          const SizedBox(height: 4),
          const Text(
              'CF adalah dukungan aturan model, bukan probabilitas diagnosis atau tingkat keparahan.',
              style: TextStyle(fontSize: 11.5)),
          for (final reason in reasons) ...[
            const SizedBox(height: 4),
            Text('• $reason', style: const TextStyle(fontSize: 11.5)),
          ],
        ],
      ),
    );
  }
}

class _ScoreRow extends StatelessWidget {
  const _ScoreRow({
    required this.label,
    required this.score,
    required this.level,
  });

  final String label;
  final int score;
  final String level;

  @override
  Widget build(BuildContext context) {
    return SoftCard(
        color: Colors.white,
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
        child: Row(
          children: [
            Expanded(
              child: Text('$label: $score',
                  style: const TextStyle(fontWeight: FontWeight.w900)),
            ),
            StatusPill(
                label: level,
                color: level.toLowerCase() == 'sedang'
                    ? const Color(0xFF8C4A10)
                    : severityColor(level)),
          ],
        ));
  }
}

/// Satu blok kolom isian: badge nomor tetap + kontrol jawaban.
/// Penomoran (badge) dirender sebagai label — pasien tidak bisa
/// mengedit nomornya, hanya mengisi jawabannya.
class _WorksheetFieldBlock extends StatelessWidget {
  const _WorksheetFieldBlock({
    required this.field,
    required this.moduleColor,
    this.textController,
    this.pointControllers = const [],
    this.scaleValue,
    this.numberValue,
    this.choiceValue,
    this.choiceMultiValues = const {},
    this.beforeValue,
    this.afterValue,
    this.onTextChanged,
    this.onScaleSelect,
    this.onNumberChanged,
    this.onChoiceSelect,
    this.onChoiceMultiToggle,
    this.onBeforeSelect,
    this.onAfterSelect,
    this.readOnly = false,
  });

  final TherapyWorksheetField field;
  final Color moduleColor;
  final TextEditingController? textController;
  final List<TextEditingController?> pointControllers;
  final int? scaleValue;
  final int? numberValue;
  final String? choiceValue;
  final Set<String> choiceMultiValues;
  final int? beforeValue;
  final int? afterValue;
  final ValueChanged<String>? onTextChanged;
  final ValueChanged<int>? onScaleSelect;
  final ValueChanged<int>? onNumberChanged;
  final ValueChanged<String>? onChoiceSelect;
  final ValueChanged<String>? onChoiceMultiToggle;
  final ValueChanged<int>? onBeforeSelect;
  final ValueChanged<int>? onAfterSelect;

  /// Mode view-only (pasien): baris poin `1..N` dirender statis
  /// tanpa `TextField` — nilai tidak dapat diketik (Q-6).
  final bool readOnly;

  Widget _ratingLabel(String label, int? rating) => Row(
        children: [
          Expanded(
              child: Text(label,
                  style: const TextStyle(fontWeight: FontWeight.w800))),
          StatusPill(
              label: rating?.toString() ?? 'Belum dipilih', color: moduleColor),
        ],
      );

  static const _senseIcons = {
    'see': Icons.visibility_outlined,
    'hear': Icons.hearing_outlined,
    'touch': Icons.front_hand_outlined,
    'smell': Icons.air_rounded,
    'taste_feel': Icons.local_cafe_outlined,
  };

  @override
  Widget build(BuildContext context) {
    final fill = _therapyPageColor(context);
    final outline = Theme.of(context).colorScheme.outlineVariant;
    return _therapyPanel(
      context,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (field.badge.isNotEmpty) ...[
                CircleAvatar(
                  radius: 12,
                  backgroundColor: moduleColor.withValues(alpha: 0.14),
                  child: Text(
                    field.badge,
                    style: TextStyle(
                        color: moduleColor,
                        fontWeight: FontWeight.w900,
                        fontSize: 11.5),
                  ),
                ),
                const SizedBox(width: 8),
              ],
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(field.label,
                        style: const TextStyle(
                          fontWeight: FontWeight.w800,
                          fontSize: 14,
                        )),
                    if (field.hint.isNotEmpty &&
                        field.kind != TherapyFieldKind.scale)
                      Text(field.hint,
                          style: Theme.of(context).textTheme.bodySmall),
                  ],
                ),
              ),
              if (_senseIcons[field.id] case final icon?)
                Icon(icon, color: moduleColor, size: 19),
            ],
          ),
          const SizedBox(height: 8),
          if (field.id == 'trap_type')
            Material(
              color: Colors.transparent,
              child: ExpansionTile(
                initiallyExpanded: true,
                tilePadding: EdgeInsets.zero,
                title: const Text('Arti 7 jebakan pikiran',
                    style: TextStyle(fontSize: 13)),
                children: [
                  for (final trap in _thinkingTrapDefinitions.entries)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 8),
                      child: Align(
                          alignment: Alignment.centerLeft,
                          child: Text('${trap.key}: ${trap.value}',
                              style: const TextStyle(fontSize: 12))),
                    ),
                ],
              ),
            ),
          switch (field.kind) {
            TherapyFieldKind.scale => _ScaleOptions(
                field: field,
                moduleColor: moduleColor,
                value: scaleValue,
                onSelect: onScaleSelect,
              ),
            TherapyFieldKind.number => _NumberStepper(
                value: numberValue ?? field.minValue ?? 0,
                min: field.minValue ?? 0,
                max: field.maxValue ?? 999999,
                color: moduleColor,
                onChanged: onNumberChanged,
              ),
            TherapyFieldKind.points => readOnly
                ? _ReadOnlyPoints(
                    field: field,
                    moduleColor: moduleColor,
                    controllers: pointControllers,
                  )
                : Column(
                    children: [
                      for (var i = 0;
                          i <
                              (field.pointCount == 0
                                  ? pointControllers.length
                                  : field.pointCount);
                          i++)
                        Padding(
                          padding: EdgeInsets.only(
                              bottom: i ==
                                      (field.pointCount == 0
                                              ? pointControllers.length
                                              : field.pointCount) -
                                          1
                                  ? 0
                                  : 8),
                          child: Row(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Container(
                                width: 26,
                                height: 26,
                                alignment: Alignment.center,
                                decoration: BoxDecoration(
                                  color: moduleColor.withValues(alpha: 0.12),
                                  borderRadius: BorderRadius.circular(8),
                                ),
                                child: Text(
                                  '${i + 1}',
                                  style: TextStyle(
                                      color: moduleColor,
                                      fontWeight: FontWeight.w900,
                                      fontSize: 12),
                                ),
                              ),
                              const SizedBox(width: 8),
                              Expanded(
                                child: TextField(
                                  controller: i < pointControllers.length
                                      ? pointControllers[i]
                                      : null,
                                  minLines: 1,
                                  maxLines: 3,
                                  onChanged: onTextChanged,
                                  decoration: InputDecoration(
                                    hintText:
                                        i < field.effectivePointLabels().length
                                            ? field.effectivePointLabels()[i]
                                            : 'Poin ${i + 1}…',
                                    filled: true,
                                    fillColor: fill,
                                    contentPadding: const EdgeInsets.symmetric(
                                        horizontal: 12, vertical: 10),
                                    border: OutlineInputBorder(
                                      borderRadius: BorderRadius.circular(10),
                                      borderSide: BorderSide(
                                          color: moduleColor.withValues(
                                              alpha: 0.25)),
                                    ),
                                    enabledBorder: OutlineInputBorder(
                                      borderRadius: BorderRadius.circular(10),
                                      borderSide: BorderSide(
                                          color: moduleColor.withValues(
                                              alpha: 0.25)),
                                    ),
                                    focusedBorder: OutlineInputBorder(
                                      borderRadius: BorderRadius.circular(10),
                                      borderSide: BorderSide(
                                          color: moduleColor, width: 1.6),
                                    ),
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                    ],
                  ),
            TherapyFieldKind.choice => Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  for (final option in field.choices)
                    ChoiceChip(
                      label: Text(option,
                          style: const TextStyle(fontWeight: FontWeight.w700)),
                      selected: choiceValue == option,
                      onSelected: (_) => onChoiceSelect?.call(option),
                      selectedColor: moduleColor.withValues(alpha: 0.22),
                      side: BorderSide(
                          color: moduleColor.withValues(alpha: 0.35)),
                    ),
                ],
              ),
            TherapyFieldKind.choiceMulti => Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  for (final option in field.choices)
                    FilterChip(
                      label: Text(option,
                          style: const TextStyle(fontWeight: FontWeight.w700)),
                      selected: choiceMultiValues.contains(option),
                      onSelected: (_) => onChoiceMultiToggle?.call(option),
                      selectedColor: moduleColor.withValues(alpha: 0.22),
                      checkmarkColor: moduleColor,
                      side: BorderSide(
                          color: moduleColor.withValues(alpha: 0.35)),
                    ),
                ],
              ),
            TherapyFieldKind.beforeAfter => Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  _ratingLabel('Sebelum latihan', beforeValue),
                  const SizedBox(height: 6),
                  _MiniScale(
                    min: field.minValue ?? 0,
                    max: field.maxValue ?? 10,
                    color: moduleColor,
                    value: beforeValue,
                    onSelect: onBeforeSelect,
                  ),
                  const SizedBox(height: 10),
                  const Divider(height: 16),
                  _ratingLabel('Sesudah latihan', afterValue),
                  const SizedBox(height: 6),
                  _MiniScale(
                    min: field.minValue ?? 0,
                    max: field.maxValue ?? 10,
                    color: moduleColor,
                    value: afterValue,
                    onSelect: onAfterSelect,
                  ),
                ],
              ),
            TherapyFieldKind.text => TextField(
                controller: textController,
                minLines: field.multiline ? 2 : 1,
                maxLines: field.multiline ? 5 : 1,
                onChanged: onTextChanged,
                decoration: InputDecoration(
                  hintText: field.hint.isEmpty ? null : field.hint,
                  filled: true,
                  fillColor: fill,
                  contentPadding:
                      const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                  border: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(10),
                    borderSide: BorderSide(color: outline),
                  ),
                  enabledBorder: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(10),
                    borderSide: BorderSide(color: outline),
                  ),
                  focusedBorder: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(10),
                    borderSide: BorderSide(color: moduleColor, width: 1.6),
                  ),
                ),
              ),
          },
        ],
      ),
    );
  }
}

/// Pilihan skala berlabel (DASS-21 / WHO-5).
///
/// Penjelasan arti tiap angka cukup SATU tempat: legenda "0 = Tidak pernah",
/// "1 = Kadang-kadang", … di ATAS chip (sama seperti legenda PHQ-9/GAD-7 di
/// `assessment_screen.dart`).
///
/// Deretan pilihan memakai `ChoiceChip` di dalam `Wrap` — visualnya sama
/// dengan skala PHQ-9/GAD-7. Sebelumnya tiap opsi berupa kotak angka besar
/// (tinggi 56px, fontSize 20) yang jauh lebih menonjol dari instrumen lain;
/// kini chip ringkas yang muat rapi untuk 4 opsi (DASS-21) maupun 6 opsi
/// (WHO-5) tanpa memaksa satu baris.
class _ScaleOptions extends StatelessWidget {
  const _ScaleOptions({
    required this.field,
    required this.moduleColor,
    required this.value,
    required this.onSelect,
  });

  final TherapyWorksheetField field;
  final Color moduleColor;
  final int? value;
  final ValueChanged<int>? onSelect;

  @override
  Widget build(BuildContext context) {
    final values = field.scaleValues;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        // Legenda arti tiap angka — satu-satunya penjelasan yang ditampilkan.
        Wrap(
          spacing: 6,
          runSpacing: 4,
          children: [
            for (final v in values)
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                decoration: BoxDecoration(
                  color: moduleColor.withValues(alpha: 0.08),
                  borderRadius: BorderRadius.circular(6),
                ),
                child: Text(
                  '$v = ${field.scaleLabel(v)}',
                  style: TextStyle(
                    fontSize: 10.5,
                    fontWeight: FontWeight.w700,
                    color: moduleColor.withValues(alpha: 0.85),
                  ),
                ),
              ),
          ],
        ),
        const SizedBox(height: 8),
        // Deretan pilihan: ChoiceChip dalam Wrap, sama seperti skala
        // PHQ-9/GAD-7. `Semantics` membungkus tiap chip dengan label
        // "<angka> — <arti>" agar pembaca layar tetap mengumumkan artinya
        // (angka di dalam chip tidak diulang: excludeSemantics).
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            for (final v in values)
              Semantics(
                label: '$v — ${field.scaleLabel(v)}',
                button: true,
                selected: value == v,
                excludeSemantics: true,
                child: ChoiceChip(
                  // Chip menampilkan ANGKA skor (DASS-21 0-3, WHO-5 0-5).
                  label: Text('$v'),
                  tooltip: field.scaleLabel(v),
                  selected: value == v,
                  selectedColor: moduleColor.withValues(alpha: 0.2),
                  onSelected: onSelect == null ? null : (_) => onSelect!(v),
                ),
              ),
          ],
        ),
      ],
    );
  }
}

/// Stepper angka (mis. jumlah siklus napas): tombol - / +.
class _NumberStepper extends StatelessWidget {
  const _NumberStepper({
    required this.value,
    required this.min,
    required this.max,
    required this.color,
    required this.onChanged,
  });

  final int value;
  final int min;
  final int max;
  final Color color;
  final ValueChanged<int>? onChanged;

  @override
  Widget build(BuildContext context) {
    return Wrap(
      crossAxisAlignment: WrapCrossAlignment.center,
      spacing: 4,
      runSpacing: 4,
      children: [
        _StepButton(
          icon: Icons.remove_rounded,
          color: color,
          onTap: value > min ? () => onChanged?.call(value - 1) : null,
        ),
        Container(
          width: 64,
          height: 42,
          alignment: Alignment.center,
          margin: const EdgeInsets.symmetric(horizontal: 10),
          decoration: BoxDecoration(
            color: color.withValues(alpha: 0.10),
            borderRadius: BorderRadius.circular(12),
            border: Border.all(color: color.withValues(alpha: 0.35)),
          ),
          child: Text(
            '$value',
            style: TextStyle(
                fontWeight: FontWeight.w900, fontSize: 17, color: color),
          ),
        ),
        _StepButton(
          icon: Icons.add_rounded,
          color: color,
          onTap: value < max ? () => onChanged?.call(value + 1) : null,
        ),
        for (final preset in [5, 10])
          OutlinedButton(
            onPressed: onChanged == null ? null : () => onChanged?.call(preset),
            style: OutlinedButton.styleFrom(
              minimumSize: const Size(38, 38),
              padding: const EdgeInsets.symmetric(horizontal: 7),
            ),
            child: Text('$preset×'),
          ),
      ],
    );
  }
}

class _StepButton extends StatelessWidget {
  const _StepButton({required this.icon, required this.color, this.onTap});

  final IconData icon;
  final Color color;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(12),
      child: Container(
        width: 42,
        height: 42,
        alignment: Alignment.center,
        decoration: BoxDecoration(
          color: onTap == null ? Colors.black12 : color.withValues(alpha: 0.14),
          borderRadius: BorderRadius.circular(12),
          border: Border.all(
              color: onTap == null
                  ? Colors.black12
                  : color.withValues(alpha: 0.35)),
        ),
        child: Icon(icon, color: onTap == null ? Colors.black38 : color),
      ),
    );
  }
}

/// Baris poin `1..N` dalam mode view-only (pasien): badge nomor tetap
/// + teks jawaban tersimpan, TANPA `TextField` (Q-6).
class _ReadOnlyPoints extends StatelessWidget {
  const _ReadOnlyPoints({
    required this.field,
    required this.moduleColor,
    required this.controllers,
  });

  final TherapyWorksheetField field;
  final Color moduleColor;
  final List<TextEditingController?> controllers;

  @override
  Widget build(BuildContext context) {
    final labels = field.effectivePointLabels();
    final count = field.pointCount == 0 ? controllers.length : field.pointCount;
    return Column(
      children: [
        for (var i = 0; i < count; i++)
          Padding(
            padding: EdgeInsets.only(bottom: i == count - 1 ? 0 : 8),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Container(
                  width: 26,
                  height: 26,
                  alignment: Alignment.center,
                  decoration: BoxDecoration(
                    color: moduleColor.withValues(alpha: 0.12),
                    borderRadius: BorderRadius.circular(8),
                  ),
                  child: Text(
                    '${i + 1}',
                    style: TextStyle(
                        color: moduleColor,
                        fontWeight: FontWeight.w900,
                        fontSize: 12),
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Builder(builder: (context) {
                    final value = (i < controllers.length
                            ? controllers[i]?.text.trim()
                            : null) ??
                        '';
                    return Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        if (i < labels.length)
                          Text(
                            labels[i],
                            style: TextStyle(
                                fontWeight: FontWeight.w700,
                                fontSize: 12,
                                color: Theme.of(context)
                                    .colorScheme
                                    .onSurfaceVariant),
                          ),
                        const SizedBox(height: 2),
                        Text(
                          value.isEmpty ? '—' : value,
                          style: const TextStyle(fontSize: 13),
                        ),
                      ],
                    );
                  }),
                ),
              ],
            ),
          ),
      ],
    );
  }
}

/// Skala mini 0..max (untuk before/after).
class _MiniScale extends StatelessWidget {
  const _MiniScale({
    required this.min,
    required this.max,
    required this.color,
    required this.value,
    required this.onSelect,
  });

  final int min;
  final int max;
  final Color color;
  final int? value;
  final ValueChanged<int>? onSelect;

  @override
  Widget build(BuildContext context) {
    final fill = worksheetFieldFill(context);
    return Wrap(
      spacing: 6,
      runSpacing: 6,
      children: [
        for (var v = min; v <= max; v++)
          InkWell(
            onTap: () => onSelect?.call(v),
            borderRadius: BorderRadius.circular(10),
            child: Container(
              width: 34,
              height: 34,
              alignment: Alignment.center,
              decoration: BoxDecoration(
                color: value == v ? color : fill,
                borderRadius: BorderRadius.circular(10),
                border: Border.all(
                  color: value == v ? color : color.withValues(alpha: 0.35),
                ),
              ),
              child: Text(
                '$v',
                style: TextStyle(
                  fontWeight: FontWeight.w900,
                  fontSize: 13,
                  color: value == v ? Colors.white : color,
                ),
              ),
            ),
          ),
      ],
    );
  }
}

/// Halaman daftar hasil worksheet terapi yang sudah disimpan
/// (menu More → Therapy Record).
///
/// Assessment record (DASS-21 / WHO-5) TIDAK ditampilkan di sini: record
/// punya halamannya sendiri (Assessment → Assessment Record) agar worksheet
/// terapi tidak tercampur dengan hasil skrining.
final _therapyHistoryRevision = StateProvider<int>((ref) => 0);

Future<void> _editTherapyRecord(
  BuildContext context,
  BackendTherapySubmission item,
) async {
  final module = findTherapyModuleById(item.moduleId);
  if (module == null ||
      module.isAssessment ||
      module.id == 'tipp' ||
      module.id == 'pmr' ||
      module.id == 'tpt') return;
  await Navigator.push<bool>(
    context,
    MaterialPageRoute(
        builder: (_) => TherapyDetailScreen(module: module, submission: item)),
  );
}

Future<bool> _confirmTherapyDeletion(
  BuildContext context,
  BackendTherapySubmission submission,
) =>
    showDeleteConfirmation(
      context,
      title: 'Hapus lembar kerja?',
      description: '"${submission.title}" akan dihapus permanen.',
    );

class TherapySubmissionsScreen extends ConsumerStatefulWidget {
  const TherapySubmissionsScreen({super.key});

  @override
  ConsumerState<TherapySubmissionsScreen> createState() =>
      _TherapySubmissionsScreenState();
}

class _TherapySubmissionsScreenState
    extends ConsumerState<TherapySubmissionsScreen> {
  String _query = '';
  String _status = 'all';
  List<BackendTherapySubmission> _items = const [];
  bool _isLoading = true;
  String? _error;
  late final AuthSession? _owner;
  bool get _isOwner => ref.read(currentSessionProvider) == _owner;

  /// Submission yang benar-benar worksheet terapi.
  ///
  /// Memakai helper bersama [isTherapyRecordSubmission] agar filter di sini
  /// dan di [TherapyRecordPreview] tidak pernah berbeda.
  List<BackendTherapySubmission> get _therapyItems =>
      _items.where(isTherapyRecordSubmission).toList(growable: false);

  @override
  void initState() {
    super.initState();
    _owner = ref.read(currentSessionProvider);
    _load();
  }

  Future<void> _load() async {
    final token = ref.read(currentSessionProvider)?.accessToken;
    if (token == null || token.isEmpty) {
      setState(() {
        _isLoading = false;
        _error = 'Login dulu untuk melihat lembar kerja.';
      });
      return;
    }
    setState(() {
      _isLoading = true;
      _error = null;
    });
    try {
      final items = await ref
          .read(apiClientProvider)
          .listTherapySubmissions(accessToken: token);
      if (!mounted || ref.read(currentSessionProvider) != _owner) return;
      setState(() {
        _items = items;
        _isLoading = false;
      });
    } on Object catch (e) {
      if (!mounted || !_isOwner) return;
      setState(() {
        _isLoading = false;
        _error = friendlyErrorMessage(e);
      });
    }
  }

  Future<void> _delete(BackendTherapySubmission submission) async {
    final token = ref.read(currentSessionProvider)?.accessToken;
    if (token == null || token.isEmpty) return;
    final confirm = await _confirmTherapyDeletion(context, submission);
    if (confirm != true || !_isOwner) return;
    try {
      await ref.read(apiClientProvider).deleteTherapySubmission(
          accessToken: token, submissionId: submission.id);
      if (mounted && _isOwner)
        ref.read(_therapyHistoryRevision.notifier).state++;
    } on Object catch (e) {
      if (!mounted || !_isOwner) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
            content: Text(friendlyErrorMessage(e)),
            backgroundColor: MalvaColors.danger),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    ref.listen(_therapyHistoryRevision, (_, __) => _load());
    if (ref.watch(currentSessionProvider) != _owner) {
      return const Scaffold(
          body: Center(child: Text('Sesi akun telah berubah.')));
    }
    final all = _therapyItems;
    final items = all
        .where((item) =>
            (_status == 'all' || (_status == 'shared') == item.isShared) &&
            item.title.toLowerCase().contains(_query.toLowerCase().trim()))
        .toList();
    return Scaffold(
      backgroundColor: const Color(0xfff7f5fa),
      body: Column(children: [
        Container(
          decoration: const BoxDecoration(
              boxShadow: [
                BoxShadow(
                    color: Color(0x24542f7c),
                    blurRadius: 14,
                    offset: Offset(0, 6))
              ],
              gradient: LinearGradient(
                  colors: [Color(0xff9334ac), Color(0xff652078)],
                  begin: Alignment.topLeft,
                  end: Alignment.bottomRight),
              borderRadius: BorderRadius.vertical(bottom: Radius.circular(26))),
          child: SafeArea(
              bottom: false,
              child: Padding(
                padding: const EdgeInsets.fromLTRB(18, 8, 18, 19),
                child: Column(children: [
                  Row(children: [
                    IconButton(
                        style: IconButton.styleFrom(
                            backgroundColor:
                                Colors.white.withValues(alpha: .12)),
                        onPressed: () => Navigator.maybePop(context),
                        icon: const Icon(Icons.arrow_back_rounded,
                            color: Colors.white)),
                    const Expanded(
                        child: Center(
                            child: Text('Riwayat Terapi',
                                style: TextStyle(
                                    color: Colors.white,
                                    fontSize: 20,
                                    fontWeight: FontWeight.w800)))),
                    IconButton(
                        tooltip: 'Muat ulang',
                        onPressed: _isLoading ? null : _load,
                        style: IconButton.styleFrom(
                            backgroundColor:
                                Colors.white.withValues(alpha: .12)),
                        icon: const Icon(Icons.refresh_rounded,
                            color: Colors.white)),
                  ]),
                  const SizedBox(height: 12),
                  TextField(
                      onChanged: (value) => setState(() => _query = value),
                      style: const TextStyle(color: Colors.white),
                      decoration: InputDecoration(
                        hintText: 'Cari sesi terapi...',
                        hintStyle: TextStyle(
                            color: Colors.white.withValues(alpha: .55)),
                        filled: true,
                        fillColor: Colors.white.withValues(alpha: .17),
                        contentPadding: const EdgeInsets.symmetric(
                            horizontal: 34, vertical: 13),
                        enabledBorder: OutlineInputBorder(
                            borderRadius: BorderRadius.circular(16),
                            borderSide: BorderSide(
                                color: Colors.white.withValues(alpha: .2))),
                        focusedBorder: OutlineInputBorder(
                            borderRadius: BorderRadius.circular(16),
                            borderSide:
                                const BorderSide(color: Colors.white70)),
                      )),
                ]),
              )),
        ),
        Padding(
            padding: const EdgeInsets.fromLTRB(18, 16, 18, 19),
            child: Align(
                alignment: Alignment.centerLeft,
                child: Wrap(spacing: 8, runSpacing: 4, children: [
                  for (final filter in [
                    ('all', 'Semua (${all.length})'),
                    ('saved', 'Tersimpan'),
                    ('shared', 'Dibagikan')
                  ]) ...[
                    ChoiceChip(
                      label: Text(filter.$2),
                      labelPadding: const EdgeInsets.symmetric(horizontal: 7),
                      visualDensity: VisualDensity.compact,
                      selected: _status == filter.$1,
                      showCheckmark: false,
                      labelStyle: TextStyle(
                          color: _status == filter.$1
                              ? Colors.white
                              : const Color(0xff52606e),
                          fontWeight: FontWeight.w700),
                      selectedColor: const Color(0xff9234ad),
                      backgroundColor: Colors.white,
                      side: BorderSide(
                          color: _status == filter.$1
                              ? Colors.transparent
                              : const Color(0xffe9e7ed)),
                      shape: const StadiumBorder(),
                      onSelected: (_) => setState(() => _status = filter.$1),
                    ),
                  ],
                ]))),
        Expanded(
            child: _isLoading
                ? const Center(child: CircularProgressIndicator())
                : _error != null
                    ? Center(
                        child: Padding(
                            padding: const EdgeInsets.all(24),
                            child: Text(_error!, textAlign: TextAlign.center)))
                    : all.isEmpty
                        ? const EmptyState(
                            icon: Icons.self_improvement_rounded,
                            title: 'Belum ada riwayat Terapi',
                            subtitle:
                                'Buka menu Terapi Psikologis, pilih modul terapi, isi lembar kerja, lalu simpan.')
                        : items.isEmpty
                            ? const Center(
                                child: Text('Tidak ada riwayat yang cocok'))
                            : RefreshIndicator(
                                onRefresh: _load,
                                child: ListView.builder(
                                    padding: const EdgeInsets.fromLTRB(
                                        18, 2, 18, 20),
                                    itemCount: items.length,
                                    itemBuilder: (context, index) =>
                                        _historyCard(items[index])))),
      ]),
    );
  }

  Widget _historyCard(BackendTherapySubmission item) {
    final at = item.createdDateTime;
    final module = findTherapyModuleById(item.moduleId);
    final (icon, color, tint) = switch (item.moduleId) {
      'pmr' => (
          Icons.accessibility_new_rounded,
          const Color(0xff963bd0),
          const Color(0xfffaf4fe)
        ),
      'breathing' => (
          Icons.air_rounded,
          const Color(0xff098e75),
          const Color(0xffe9faf4)
        ),
      'tipp' => (
          Icons.monitor_heart_outlined,
          const Color(0xff963bd0),
          const Color(0xfffaf4fe)
        ),
      _ => (
          Icons.self_improvement_rounded,
          module?.color ?? MalvaColors.plum,
          const Color(0xfffaf4fe)
        ),
    };
    final radius = BorderRadius.circular(17);
    return Container(
      margin: const EdgeInsets.only(bottom: 14),
      decoration: BoxDecoration(borderRadius: radius, boxShadow: const [
        BoxShadow(
            color: Color(0x0c542f7c), blurRadius: 16, offset: Offset(0, 5)),
      ]),
      child: Material(
        color: Colors.white,
        shape: RoundedRectangleBorder(
          borderRadius: radius,
          side: const BorderSide(color: Color(0xfff1eaf6)),
        ),
        child: InkWell(
          borderRadius: radius,
          onTap: () =>
              showTherapyRecordDetail(context, item, patientActions: true),
          child: Padding(
            padding: const EdgeInsets.all(15),
            child: Row(children: [
              Expanded(
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    CircleAvatar(
                      radius: 18,
                      backgroundColor: tint,
                      foregroundColor: color,
                      child: Icon(icon, size: 20),
                    ),
                    const SizedBox(width: 11),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Text(item.title,
                              style: const TextStyle(
                                  color: Color(0xff202a38),
                                  fontSize: 15,
                                  height: 1.3,
                                  fontWeight: FontWeight.w800)),
                          if (at != null) ...[
                            const SizedBox(height: 6),
                            Row(children: [
                              const Icon(Icons.schedule_rounded,
                                  color: _recordMuted, size: 14),
                              const SizedBox(width: 4),
                              Flexible(
                                  child: Text(
                                '${formatWibDate(at)} • ${formatWibBubbleTime(at)}',
                                style: const TextStyle(
                                    color: Color(0xff768697), fontSize: 11),
                              )),
                            ]),
                          ],
                        ],
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 7),
              IconButton.outlined(
                tooltip: 'Edit',
                onPressed: module == null
                    ? null
                    : () => _editTherapyRecord(context, item),
                icon: const Icon(Icons.edit_outlined, size: 18),
                style: _historyActionStyle,
              ),
              const SizedBox(width: 5),
              IconButton.outlined(
                tooltip: 'Hapus',
                onPressed: () => _delete(item),
                icon: const Icon(Icons.delete_outline_rounded, size: 18),
                style: _historyActionStyle,
              ),
            ]),
          ),
        ),
      ),
    );
  }

  ButtonStyle get _historyActionStyle => IconButton.styleFrom(
        foregroundColor: const Color(0xff435261),
        backgroundColor: const Color(0xfffcfdfe),
        minimumSize: const Size.square(34),
        maximumSize: const Size.square(34),
        padding: EdgeInsets.zero,
        shape: const CircleBorder(),
        side: const BorderSide(color: Color(0xffe5e9ef)),
        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
      );
}

/// Ringkasan therapy record terbaru untuk halaman Psychological Therapy.
///
/// Memuat datanya sendiri (pola sama dengan `AssessmentHistoryPreview`):
/// sengaja TIDAK menampilkan spinner besar agar halaman katalog tidak
/// tertahan menunggu endpoint ini. Menampilkan maksimal tiga hasil.
/// Ketuk kartu untuk membuka detail atau gunakan tindakan Edit dan Hapus.
class TherapyRecordPreview extends ConsumerStatefulWidget {
  const TherapyRecordPreview({super.key});

  @override
  ConsumerState<TherapyRecordPreview> createState() =>
      _TherapyRecordPreviewState();
}

class _TherapyRecordPreviewState extends ConsumerState<TherapyRecordPreview> {
  List<BackendTherapySubmission> _items = const [];
  bool _isLoading = true;
  String? _error;
  int _loadGeneration = 0;

  /// Batas kartu yang ditampilkan di halaman induk.
  static const int _maxPreview = 3;
  final _deleting = <String>{};

  Future<void> _delete(BackendTherapySubmission item) async {
    final owner = ref.read(currentSessionProvider);
    final token = owner?.accessToken;
    if (token == null || token.isEmpty || !_deleting.add(item.id)) return;
    try {
      if (await _confirmTherapyDeletion(context, item) != true ||
          !mounted ||
          ref.read(currentSessionProvider) != owner) return;
      await ref.read(apiClientProvider).deleteTherapySubmission(
            accessToken: token,
            submissionId: item.id,
          );
      if (mounted && ref.read(currentSessionProvider) == owner) {
        ref.read(_therapyHistoryRevision.notifier).state++;
      }
    } on Object catch (error) {
      if (mounted && ref.read(currentSessionProvider) == owner) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(friendlyErrorMessage(error))),
        );
      }
    } finally {
      _deleting.remove(item.id);
    }
  }

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final generation = ++_loadGeneration;
    final session = ref.read(currentSessionProvider);
    final token = session?.accessToken;
    if (token == null || token.isEmpty) {
      if (!mounted) return;
      setState(() {
        _isLoading = false;
        _error = 'Login dulu untuk melihat riwayat Terapi.';
      });
      return;
    }
    try {
      final items = await ref
          .read(apiClientProvider)
          .listTherapySubmissions(accessToken: token);
      // Filter dengan aturan yang sama persis seperti TherapySubmissionsScreen,
      // lalu urutkan terbaru dulu (createdDateTime bisa null → taruh di akhir).
      final therapy = items.where(isTherapyRecordSubmission).toList();
      therapy.sort((a, b) {
        final ad = a.createdDateTime;
        final bd = b.createdDateTime;
        if (ad == null && bd == null) return 0;
        if (ad == null) return 1;
        if (bd == null) return -1;
        return bd.compareTo(ad);
      });
      if (!mounted ||
          generation != _loadGeneration ||
          ref.read(currentSessionProvider) != session) return;
      setState(() {
        _items = therapy;
        _isLoading = false;
        _error = null;
      });
    } on Object catch (e) {
      if (!mounted ||
          generation != _loadGeneration ||
          ref.read(currentSessionProvider) != session) return;
      setState(() {
        _isLoading = false;
        _error = friendlyErrorMessage(e);
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    ref.listen(currentSessionProvider, (previous, next) {
      if (previous == next) return;
      setState(() {
        _items = const [];
        _isLoading = true;
        _error = null;
      });
      _load();
    });
    ref.listen(_therapyHistoryRevision, (_, __) => _load());
    final onSurfaceVariant = Theme.of(context).colorScheme.onSurfaceVariant;
    // Placeholder ringkas: baris teks + indikator kecil, bukan spinner besar.
    if (_isLoading) {
      return SoftCard(
        child: Row(
          children: [
            const SizedBox.square(
              dimension: 18,
              child: CircularProgressIndicator(strokeWidth: 2),
            ),
            const SizedBox(width: 12),
            Text(
              'Memuat riwayat Terapi…',
              style: TextStyle(fontSize: 12.5, color: onSurfaceVariant),
            ),
          ],
        ),
      );
    }
    if (_error != null) {
      return SoftCard(
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Icon(Icons.cloud_off_rounded, color: MalvaColors.amber),
            const SizedBox(width: 10),
            Expanded(
              child: Text(
                'Riwayat Terapi belum bisa dimuat. $_error',
                style: const TextStyle(
                    fontSize: 12.5, fontWeight: FontWeight.w700),
              ),
            ),
            TextButton(onPressed: _load, child: const Text('Coba')),
          ],
        ),
      );
    }
    if (_items.isEmpty) {
      return const SoftCard(
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Icon(Icons.self_improvement_rounded, color: MalvaColors.orchid),
            SizedBox(width: 10),
            Expanded(
              child: Text(
                'Belum ada riwayat Terapi. Isi lembar kerja pada modul terapi lalu '
                'simpan — hasilnya muncul di sini.',
                style: TextStyle(fontWeight: FontWeight.w700, fontSize: 12.5),
              ),
            ),
          ],
        ),
      );
    }

    final preview = _items.take(_maxPreview).toList(growable: false);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (final item in preview) ...[
          _TherapyRecordPreviewCard(
            item: item,
            onTap: () =>
                showTherapyRecordDetail(context, item, patientActions: true),
            onEdit: findTherapyModuleById(item.moduleId) == null ||
                    item.moduleId == 'tipp' ||
                    item.moduleId == 'pmr' ||
                    item.moduleId == 'tpt'
                ? null
                : () => _editTherapyRecord(context, item),
            onDelete: () => _delete(item),
          ),
          const SizedBox(height: 10),
        ],
      ],
    );
  }
}

class _TherapyRecordPreviewCard extends StatelessWidget {
  const _TherapyRecordPreviewCard({
    required this.item,
    this.onTap,
    this.onEdit,
    this.onDelete,
  });

  final BackendTherapySubmission item;
  final VoidCallback? onTap;
  final VoidCallback? onEdit;
  final VoidCallback? onDelete;

  @override
  Widget build(BuildContext context) {
    final created = item.createdDateTime;
    return _therapyPanel(
      context,
      padding: EdgeInsets.zero,
      child: InkWell(
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
          child: Row(
            children: [
              TherapyModuleIcon(
                  module: findTherapyModuleById(item.moduleId), size: 42),
              const SizedBox(width: 10),
              Expanded(
                  child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(item.title,
                      style: const TextStyle(fontWeight: FontWeight.w800)),
                  const SizedBox(height: 5),
                  Wrap(
                    spacing: 6,
                    runSpacing: 4,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      if (created != null)
                        Text(formatTherapyRecordDate(created),
                            style: Theme.of(context).textTheme.bodySmall),
                    ],
                  ),
                ],
              )),
              IconButton(
                  tooltip: 'Edit',
                  onPressed: onEdit,
                  icon: const Icon(Icons.edit_outlined)),
              IconButton(
                  tooltip: 'Hapus',
                  onPressed: onDelete,
                  icon: const Icon(Icons.delete_outline_rounded)),
            ],
          ),
        ),
      ),
    );
  }
}

/// Halaman katalog terapi (dipakai dari Home > Psychological Therapy).
class TherapyCatalogScreen extends StatefulWidget {
  const TherapyCatalogScreen({super.key});

  @override
  State<TherapyCatalogScreen> createState() => _TherapyCatalogScreenState();
}

class _TherapyCatalogScreenState extends State<TherapyCatalogScreen> {
  String? _category;

  static const _descriptions = {
    'abcde': 'Ubah pola pikir negatif menjadi lebih realistis',
    'thinking_traps': 'Deteksi jebakan pikiran otomatis sehari-hari',
    'behavioral_activation': 'Susun langkah kecil untuk bangkitkan energi',
    'grounding': 'Teknik panca indera untuk tenangkan pikiran',
    'tpt': 'Kenali TPT® dan cari praktisi terlatih',
    'breathing': 'Atur ritme napas untuk menenangkan diri',
    'mindfulness': 'Berlatih memperhatikan saat ini',
    'psychoeducation': 'Pahami kondisi psikologis dengan panduan terstruktur',
  };

  @override
  Widget build(BuildContext context) {
    final categories =
        allTherapyModules.map((m) => m.category!).toSet().toList();
    final scheme = Theme.of(context).colorScheme;
    return Scaffold(
      backgroundColor: _therapyPageColor(context),
      appBar: _therapyAppBar('Terapi Psikologis'),
      body: ListView(
        padding: const EdgeInsets.all(18),
        children: [
          _therapyPanel(
            context,
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Image.asset('assets/reference/worksheet.png',
                    width: 44, height: 44),
                const SizedBox(width: 12),
                Expanded(
                    child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Text('Latihan dan Rujukan',
                        style: TextStyle(
                          color: _therapyPurple,
                          fontWeight: FontWeight.w800,
                        )),
                    const SizedBox(height: 4),
                    Text(
                        'Isi lembar kerja latihan dan simpan ke Riwayat Terapi. '
                        'Hasil dapat diunduh maupun dikirimkan langsung ke profesional.',
                        style: _therapyBodyStyle(context)),
                  ],
                )),
              ],
            ),
          ),
          const SizedBox(height: 18),
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: Row(
              children: [
                for (final category in <String?>[null, ...categories])
                  Padding(
                    padding: const EdgeInsets.only(right: 8),
                    child: ChoiceChip(
                      label: Text(category ?? 'Semua Modul'),
                      selected: _category == category,
                      labelStyle: TextStyle(
                        color: _category == category
                            ? Colors.white
                            : scheme.onSurface,
                      ),
                      showCheckmark: false,
                      backgroundColor: scheme.surface,
                      selectedColor: _therapyPurple,
                      shape: const StadiumBorder(),
                      onSelected: (_) => setState(() => _category = category),
                    ),
                  ),
              ],
            ),
          ),
          for (final category in categories
              .where((c) => _category == null || c == _category)) ...[
            const SizedBox(height: 16),
            Row(
              children: [
                Expanded(
                    child: Text(category,
                        style: const TextStyle(
                            fontSize: 17, fontWeight: FontWeight.w800))),
                Text(
                    '${allTherapyModules.where((m) => m.category == category).length} Modul',
                    style: Theme.of(context).textTheme.bodySmall),
              ],
            ),
            const SizedBox(height: 12),
            for (final module
                in allTherapyModules.where((m) => m.category == category))
              Padding(
                padding: const EdgeInsets.only(bottom: 10),
                child: _therapyPanel(
                  context,
                  padding: EdgeInsets.zero,
                  child: ListTile(
                    contentPadding:
                        const EdgeInsets.symmetric(horizontal: 12, vertical: 5),
                    leading: TherapyModuleIcon(module: module),
                    title: Text(module.title,
                        style: const TextStyle(fontWeight: FontWeight.w800)),
                    subtitle: Text(_descriptions[module.id] ?? '',
                        maxLines: 2, overflow: TextOverflow.ellipsis),
                    trailing: const Icon(Icons.chevron_right_rounded),
                    onTap: () => Navigator.push(
                        context,
                        MaterialPageRoute(
                          builder: (_) => TherapyDetailScreen(module: module),
                        )),
                  ),
                ),
              ),
          ],
          const SizedBox(height: 14),
          SectionLabel(
            'Riwayat Terapi',
            action: TextButton(
              onPressed: () => Navigator.push(
                  context,
                  MaterialPageRoute(
                    builder: (_) => const TherapySubmissionsScreen(),
                  )),
              child: const Text('Lihat semua'),
            ),
          ),
          const TherapyRecordPreview(),
        ],
      ),
    );
  }
}

/// Viewer jawaban tersimpan untuk profesional: label + skor + jawaban.
/// Dipakai di dashboard profesional untuk worksheet yang dibagikan pasien.
/// Header (judul + status + tanggal) selalu terlihat; daftar jawaban
/// per pertanyaan disembunyikan sampai kartu dibuka agar tidak menumpuk.
class TherapySubmissionView extends StatelessWidget {
  const TherapySubmissionView({
    super.key,
    required this.moduleId,
    required this.title,
    required this.answers,
    this.summary = '',
    this.sharedAt,
    this.initiallyExpanded = false,
    this.isShared = true,
    this.standalone = false,
    this.createdAt,
    this.patientSubmissionId,
  });

  final String moduleId;
  final String title;
  final Map<String, dynamic> answers;
  final String summary;
  final String? sharedAt;
  final bool initiallyExpanded;
  final bool isShared;
  final bool standalone;
  final DateTime? createdAt;
  final String? patientSubmissionId;

  @override
  Widget build(BuildContext context) {
    final module = findTherapyModuleById(moduleId);
    if (standalone && module?.isAssessment != true) {
      return _TherapySubmissionSheet(
          view: this, patientSubmissionId: patientSubmissionId);
    }
    final onSurfaceVariant = Theme.of(context).colorScheme.onSurfaceVariant;

    // Header ringkas: selalu terlihat & bisa di-tap untuk membuka detail.
    final header = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Expanded(
              child: Text(title,
                  style: const TextStyle(fontWeight: FontWeight.w900)),
            ),
          ],
        ),
        if (sharedAt != null && sharedAt!.isNotEmpty) ...[
          const SizedBox(height: 2),
          Text(sharedAt!,
              style: TextStyle(fontSize: 11.5, color: onSurfaceVariant)),
        ],
      ],
    );

    // Untuk modul assessment, kartu hasil skor tetap tampil di bagian atas.
    final Widget? resultCard = (module != null && module.isAssessment)
        ? AssessmentResultCard(
            moduleId: module.id,
            answers: answers,
          )
        : null;

    // Detail yang dilipat: kartu hasil (bila ada) + ringkasan + daftar jawaban
    // per pertanyaan. Kartu hasil diletakkan di sini (bukan `body`) agar header
    // saja yang terlihat saat kartu tertutup — sama seperti PHQ-9/GAD-7; skor
    // muncul setelah kartu di-tap.
    final detail = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (resultCard != null) ...[
          resultCard,
          const SizedBox(height: 10),
        ],
        if (resultCard == null && summary.isNotEmpty) ...[
          Text(summary, style: const TextStyle(fontStyle: FontStyle.italic)),
          const SizedBox(height: 10),
        ],
        const Padding(
            padding: EdgeInsets.symmetric(vertical: 12),
            child: Text('Detail jawaban',
                style: TextStyle(
                    fontWeight: FontWeight.w900, color: Colors.black54))),
        for (final item
            in therapyAnswerEntries(moduleId: moduleId, answers: answers))
          Padding(
              padding: const EdgeInsets.only(bottom: 12),
              child: SoftCard(
                  color: const Color(0xFFF7F8FA),
                  child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(item.label,
                            style:
                                const TextStyle(fontWeight: FontWeight.w800)),
                        const SizedBox(height: 6),
                        SelectableText(item.answer),
                      ]))),
      ],
    );

    return CollapsibleCard(
      initiallyExpanded: initiallyExpanded,
      color: module?.isAssessment == true ? Colors.white : null,
      header: header,
      semanticLabel: 'Jawaban $title',
      child: detail,
    );
  }
}

Future<void> showTherapyRecordDetail(
        BuildContext context, BackendTherapySubmission record,
        {bool patientActions = false}) =>
    showTherapySubmissionDetail(context,
        moduleId: record.moduleId,
        title: record.title,
        answers: record.answers,
        summary: record.summary,
        createdAt: record.createdDateTime,
        isShared: record.isShared,
        patientSubmissionId:
            patientActions && record.id.isNotEmpty ? record.id : null);

Future<void> showTherapySubmissionDetail(
  BuildContext context, {
  required String moduleId,
  required String title,
  required Map<String, dynamic> answers,
  String summary = '',
  DateTime? createdAt,
  bool isShared = true,
  String? patientSubmissionId,
}) {
  (UserRole?, String?) ownerKey(AuthSession? session) =>
      (session?.role, session?.backendUserId ?? session?.identifier);
  final owner = ownerKey(ProviderScope.containerOf(context, listen: false)
      .read(currentSessionProvider));
  var invalidated = false;
  return showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.white,
      shape: const RoundedRectangleBorder(
          borderRadius: BorderRadius.vertical(top: Radius.circular(26))),
      clipBehavior: Clip.antiAlias,
      builder: (sheetContext) => SafeArea(
            top: false,
            child: ConstrainedBox(
              constraints: BoxConstraints(
                  maxHeight: MediaQuery.sizeOf(sheetContext).height * .9),
              child: Consumer(builder: (context, ref, _) {
                ref.listen(authStateProvider, (_, next) {
                  if (ownerKey(next.session) != owner && !invalidated) {
                    invalidated = true;
                    (context as Element).markNeedsBuild();
                  }
                });
                if (invalidated ||
                    ownerKey(ref.watch(currentSessionProvider)) != owner) {
                  return const Center(child: Text('Sesi akun telah berubah.'));
                }
                final view = TherapySubmissionView(
                    moduleId: moduleId,
                    title: title,
                    answers: answers,
                    summary: summary,
                    createdAt: createdAt,
                    isShared: isShared,
                    standalone: true,
                    initiallyExpanded: true,
                    patientSubmissionId: owner.$1 == UserRole.patient
                        ? patientSubmissionId
                        : null);
                if (findTherapyModuleById(moduleId)?.isAssessment == true) {
                  return SingleChildScrollView(
                      padding: const EdgeInsets.all(20), child: view);
                }
                return view;
              }),
            ),
          ));
}
