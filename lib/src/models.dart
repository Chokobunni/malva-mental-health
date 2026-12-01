import 'package:flutter/material.dart';
import 'models/goal_details.dart';
import './time/wib.dart';

enum UserRole { patient, professional, admin }

extension UserRoleLabel on UserRole {
  String get label => switch (this) {
        UserRole.patient => 'Pasien',
        UserRole.professional => 'Profesional',
        UserRole.admin => 'Admin',
      };
}

class AuthSession {
  const AuthSession({
    required this.role,
    required this.identifier,
    required this.displayName,
    this.backendUserId,
    this.accessToken,
    this.refreshToken,
    this.backendSynced = false,
  });

  final UserRole role;
  final String identifier;
  final String displayName;
  final String? backendUserId;
  final String? accessToken;
  final String? refreshToken;
  final bool backendSynced;
}

class AuthFailure implements Exception {
  const AuthFailure(this.message);

  final String message;

  @override
  String toString() => message;
}

/// Status tautan akun Google milik pengguna yang sedang login.
///
/// Dipakai oleh `GET /v1/auth/google-identity` dan `POST /v1/auth/bind-google`.
/// `fromJson` sengaja toleran terhadap field null/absen agar UI tidak crash
/// bila server mengirim payload minimal.
class BackendGoogleIdentity {
  const BackendGoogleIdentity({
    required this.linked,
    required this.email,
    this.linkedAt,
    this.emailIsPlaceholder = false,
  });

  factory BackendGoogleIdentity.fromJson(Map<String, dynamic> json) {
    final rawLinkedAt = json['linked_at']?.toString();
    return BackendGoogleIdentity(
      linked: json['linked'] == true,
      email: json['email']?.toString() ?? '',
      linkedAt: parseWibStored(rawLinkedAt),
      emailIsPlaceholder: json['email_is_placeholder'] == true,
    );
  }

  /// true bila akun sudah tertaut ke sebuah identitas Google.
  final bool linked;

  /// Email Google yang tertaut (kosong bila belum tertaut).
  final String email;

  /// Waktu penautan (null bila belum tertaut / tidak tersedia).
  final DateTime? linkedAt;

  /// true bila email akun masih placeholder profesional
  /// (`...@professional.malva.local`) — belum di-upgrade ke Gmail.
  final bool emailIsPlaceholder;
}

enum InitialScreeningStatus { pending, completed, skipped }

enum RiskLevel { minimal, mild, moderate, moderatelySevere, severe, crisis }

extension RiskLevelText on RiskLevel {
  String get label => switch (this) {
        RiskLevel.minimal => 'Minimal',
        RiskLevel.mild => 'Ringan',
        RiskLevel.moderate => 'Sedang',
        RiskLevel.moderatelySevere => 'Cukup Berat',
        RiskLevel.severe => 'Berat',
        RiskLevel.crisis => 'Krisis',
      };

  Color get color => switch (this) {
        RiskLevel.minimal => const Color(0xFF36C7A6),
        RiskLevel.mild => const Color(0xFF6CBF57),
        RiskLevel.moderate => const Color(0xFFFFBE55),
        RiskLevel.moderatelySevere => const Color(0xFFE8873C),
        RiskLevel.severe => const Color(0xFFE55B5B),
        RiskLevel.crisis => const Color(0xFFB00020),
      };
}

enum MoodValue { great, good, okay, sad, awful }

extension MoodValueText on MoodValue {
  String get label => switch (this) {
        MoodValue.great => 'Sangat baik',
        MoodValue.good => 'Baik',
        MoodValue.okay => 'Cukup',
        MoodValue.sad => 'Sedih',
        MoodValue.awful => 'Buruk',
      };

  /// Emoticon lucu untuk Daily Check-in di Home.
  String get emoji => switch (this) {
        MoodValue.great => '😄',
        MoodValue.good => '🙂',
        MoodValue.okay => '😐',
        MoodValue.sad => '😢',
        MoodValue.awful => '😫',
      };

  IconData get icon => switch (this) {
        MoodValue.great => Icons.sentiment_very_satisfied_rounded,
        MoodValue.good => Icons.sentiment_satisfied_alt_rounded,
        MoodValue.okay => Icons.sentiment_neutral_rounded,
        MoodValue.sad => Icons.sentiment_dissatisfied_rounded,
        MoodValue.awful => Icons.sentiment_very_dissatisfied_rounded,
      };

  int get score => switch (this) {
        MoodValue.great => 5,
        MoodValue.good => 4,
        MoodValue.okay => 3,
        MoodValue.sad => 2,
        MoodValue.awful => 1,
      };
}

class PatientProfile {
  const PatientProfile({
    required this.id,
    required this.name,
    required this.age,
    required this.primaryProfessional,
    required this.diagnosisSummary,
  });

  final String id;
  final String name;
  final int age;
  final String primaryProfessional;
  final String diagnosisSummary;
}

class MedicationReminder {
  const MedicationReminder({
    required this.time,
    required this.relationToMeal,
    this.repeatDaily = true,
  });

  final TimeOfDay time;
  final String relationToMeal;
  final bool repeatDaily;

  String get label {
    final hour = time.hour.toString().padLeft(2, '0');
    final minute = time.minute.toString().padLeft(2, '0');
    return '$hour:$minute';
  }
}

/// Normalisasi nilai `source` obat mentah menjadi label yang ramah pengguna.
///
/// Backend menyimpan nilai mentah seperti 'Pasien', 'Profesional', atau
/// 'prescription' (huruf kecil, dari e-resep yang dibuat profesional).
/// Nilai dinormalisasi ke label manusia (tidak peka huruf besar/kecil);
/// nilai tak dikenal dikembalikan apa adanya (setelah di-trim) agar tidak
/// pernah kosong untuk input non-kosong dan tidak pernah crash. Nilai
/// `source` mentah tetap utuh untuk perbandingan logika di tempat lain.
String medicationSourceLabel(String source) {
  final raw = source.trim();
  switch (raw.toLowerCase()) {
    case 'prescription':
      return 'Resep';
    case 'pasien':
      return 'Pasien';
    case 'profesional':
      return 'Profesional';
    default:
      return raw;
  }
}

/// Clinical source for a medication shared in chat. An older message may
/// have no origin recorded.
String sharedMedicationSourceLabel(Object? value) {
  switch (value?.toString().trim().toLowerCase()) {
    case 'prescription':
    case 'professional':
    case 'profesional':
      return 'Profesional';
    case 'patient':
    case 'pasien':
      return 'Pasien';
    default:
      return '';
  }
}

String medicationDoseUnit(String form) => switch (form) {
      'Kapsul' => 'kapsul',
      'Sirup' => 'sendok',
      'Injeksi' => 'dosis',
      _ => 'pil',
    };

String medicationStockUnit(String form) =>
    form == 'Sirup' ? 'botol' : medicationDoseUnit(form);

String medicationAmountLabel(num amount) => amount % 1 == 0
    ? amount.toInt().toString()
    : amount.toString().replaceFirst('.', ',');

/// Persisted medication routine. Weekdays use Monday=1.
class MedicationSchedule {
  const MedicationSchedule(
      {required this.times,
      required this.weekdays,
      required this.startAt,
      this.intervalHours = 0,
      this.intervalDays = 0,
      this.intervalMonths = 0,
      this.unitsPerDose = 1,
      this.refillEnabled = true,
      this.relationToMeal = '',
      this.instructions = '',
      this.additional = const {}});
  factory MedicationSchedule.fromJson(Map<String, dynamic> json) =>
      MedicationSchedule(
        // Old clients receive no times for monthly routines to avoid daily alarms.
        times: ((((json['interval_months'] as num?)?.toInt() ?? 0) > 0
                    ? json['monthly_times'] ?? json['times']
                    : json['times']) as List? ??
                const [])
            .whereType<String>()
            .toList(),
        weekdays: (json['weekdays'] as List? ?? const [1, 2, 3, 4, 5, 6, 7])
            .whereType<num>()
            .map((v) => v.toInt())
            .toList(),
        startAt: parseWibStored(json['start_at']?.toString()) ?? wibNow(),
        intervalHours: (json['interval_hours'] as num?)?.toInt() ?? 0,
        intervalDays: (json['interval_days'] as num?)?.toInt() ?? 0,
        intervalMonths: (json['interval_months'] as num?)?.toInt() ?? 0,
        unitsPerDose:
            ((json['units_per_dose'] as num?)?.toInt() ?? 1).clamp(1, 1000),
        refillEnabled: json['refill_enabled'] != false,
        relationToMeal: json['relation_to_meal']?.toString() ?? '',
        instructions: json['instructions']?.toString() ?? '',
        additional: Map<String, dynamic>.from(json)..remove('monthly_times'),
      );
  final List<String> times;
  final List<int> weekdays;
  final DateTime startAt;
  final int intervalHours;
  final int intervalDays;
  final int intervalMonths;
  final int unitsPerDose;
  final bool refillEnabled;
  final String relationToMeal;
  final String instructions;
  final Map<String, dynamic> additional;

  bool get resetsHourlyAtMidnight => intervalHours > 0 && intervalHours <= 24;

  // Weekly routines need only their anchor weekday. Older schedules beyond
  // the daily limit stored the same recurrence as a multiple of seven days.
  int get intervalWeeks => intervalDays > 0 &&
          intervalDays <= 84 &&
          intervalDays % 7 == 0 &&
          (weekdays.length == 1 || intervalDays > 30)
      ? intervalDays ~/ 7
      : 0;
  Map<String, double> get doseAmounts {
    final raw = additional['dose_amounts'];
    if (raw is! Map) return const {};
    return {
      for (final entry in raw.entries)
        if (entry.key is String && entry.value is num)
          entry.key as String: (entry.value as num).toDouble(),
    };
  }

  double amountAt(String? time) => doseAmounts[time] ?? unitsPerDose.toDouble();

  bool get usesDoseAmounts => additional.containsKey('dose_amounts');
  bool get stockHalfUsed => additional['stock_half_used'] == true;

  Map<String, dynamic> toJson() => {
        ...additional,
        'relation_to_meal': relationToMeal,
        'instructions': instructions,
        'times': times,
        'weekdays': weekdays,
        'start_at': wibIso(startAt),
        'interval_hours': intervalHours,
        'interval_days': intervalDays,
        'interval_months': intervalMonths,
        'units_per_dose': unitsPerDose,
        'refill_enabled': refillEnabled
      };
  List<MedicationReminder> reminders(String instructions) => [
        for (final t in times)
          if (RegExp(r'^([01]\d|2[0-3]):[0-5]\d$').hasMatch(t))
            MedicationReminder(
                time: TimeOfDay(
                    hour: int.parse(t.substring(0, 2)),
                    minute: int.parse(t.substring(3))),
                relationToMeal: instructions)
      ];
  String get label {
    if (times.isEmpty) return 'Fleksibel • tanpa jam minum';
    final interval = intervalMonths > 0
        ? '$intervalMonths bulan'
        : intervalHours > 0
            ? '$intervalHours jam'
            : intervalDays > 0
                ? intervalWeeks > 0
                    ? '$intervalWeeks minggu'
                    : '$intervalDays hari'
                : null;
    if (interval != null) return 'Setiap $interval • ${times.join(', ')} WIB';
    final days = weekdays.length == 7
        ? 'Setiap hari'
        : weekdays
            .where((d) => d >= 1 && d <= 7)
            .map((d) =>
                const ['Sen', 'Sel', 'Rab', 'Kam', 'Jum', 'Sab', 'Min'][d - 1])
            .join(', ');
    return '${intervalDays > 1 ? 'Setiap $intervalDays hari • ' : ''}$days • ${times.join(', ')} WIB';
  }
}

List<TimeOfDay> dailyHourlyMedicationTimes(TimeOfDay start, int hours) {
  if (hours < 1) return const [];
  return [
    for (var minute = start.hour * 60 + start.minute;
        minute < 24 * 60;
        minute += hours * 60)
      TimeOfDay(hour: minute ~/ 60, minute: minute % 60),
  ];
}

class Medication {
  const Medication({
    required this.id,
    required this.name,
    required this.dosage,
    required this.form,
    required this.reminders,
    required this.currentStock,
    required this.alertBelow,
    required this.source,
    this.lastTakenAt,
    this.schedule,
    this.createdAt,
  });

  final String id;
  final String name;
  final String dosage;
  final String form;
  final List<MedicationReminder> reminders;
  final int currentStock;
  final int alertBelow;
  final String source;
  final DateTime? lastTakenAt;
  final DateTime? createdAt;
  final MedicationSchedule? schedule;
  int get unitsPerDose => schedule?.unitsPerDose ?? 1;
  double get availableStock =>
      currentStock > 0 && schedule?.stockHalfUsed == true
          ? currentStock - .5
          : currentStock.toDouble();

  Medication withAvailableStock(double amount) {
    final rounded = amount.ceil();
    final routine = schedule;
    if (routine == null || routine.stockHalfUsed == (rounded != amount)) {
      return copyWith(currentStock: rounded);
    }
    final json = routine.toJson()..remove('stock_half_used');
    if (rounded != amount) json['stock_half_used'] = true;
    return copyWith(
        currentStock: rounded, schedule: MedicationSchedule.fromJson(json));
  }

  bool get needsRefill =>
      (schedule?.refillEnabled ?? true) && availableStock <= alertBelow;

  /// Label sumber obat yang ramah pengguna (lihat [medicationSourceLabel]).
  String get sourceLabel => medicationSourceLabel(source);

  String get lastTakenLabel {
    final taken = lastTakenAt;
    if (taken == null) return 'Belum pernah diminum';
    // Selalu bandingkan/format dalam WIB: `lastTakenAt` bisa berasal dari
    // server (instant), sehingga tanpa konversi ke WIB jamnya mundur 7 jam dan
    // "hari ini" bisa terbaca sebagai kemarin.
    final wib = toWib(taken);
    final sameDay = isSameLocalDay(taken, wibNow());
    final h = wib.hour.toString().padLeft(2, '0');
    final m = wib.minute.toString().padLeft(2, '0');
    return sameDay ? 'Diminum $h:$m' : 'Diminum ${wib.day}/${wib.month} $h:$m';
  }

  Medication copyWith({
    String? id,
    String? name,
    String? dosage,
    String? form,
    List<MedicationReminder>? reminders,
    int? currentStock,
    int? alertBelow,
    String? source,
    DateTime? lastTakenAt,
    MedicationSchedule? schedule,
  }) {
    return Medication(
      id: id ?? this.id,
      name: name ?? this.name,
      dosage: dosage ?? this.dosage,
      form: form ?? this.form,
      reminders: reminders ?? this.reminders,
      currentStock: currentStock ?? this.currentStock,
      alertBelow: alertBelow ?? this.alertBelow,
      source: source ?? this.source,
      lastTakenAt: lastTakenAt ?? this.lastTakenAt,
      createdAt: createdAt,
      schedule: schedule ?? this.schedule,
    );
  }
}

/// True bila [id] belum berupa id server: kosong atau id sementara
/// `med_<timestamp>` (obat yang dicatat sebelum sync ke server berhasil).
bool isTemporaryMedicationId(String id) {
  final value = id.trim();
  return value.isEmpty || value.startsWith('med_');
}

/// True bila dua waktu jatuh pada hari kalender WIB yang sama.
///
/// Waktu dari server bisa berupa instant (`...Z`); tanpa konversi ke WIB dosis
/// 03:20 WIB terbaca sebagai hari sebelumnya sehingga adherence jatuh ke 0%.
bool isSameLocalDay(DateTime a, DateTime b) {
  final la = toWib(a);
  final lb = toWib(b);
  return la.year == lb.year && la.month == lb.month && la.day == lb.day;
}

class MedicationLog {
  const MedicationLog({
    required this.medicationId,
    required this.medicationName,
    required this.takenAt,
    required this.status,
  });

  final String medicationId;
  final String medicationName;
  final DateTime takenAt;
  final String status;
}

class MoodEntry {
  const MoodEntry({
    this.id,
    required this.date,
    required this.mood,
    required this.sleepHours,
    required this.energy,
    required this.anxiety,
    required this.irritability,
    required this.note,
  });

  final String? id;
  final DateTime date;
  final MoodValue mood;
  final double sleepHours;
  final int energy;
  final int anxiety;
  final int irritability;
  final String note;
}

class DiaryAccessRecipient {
  const DiaryAccessRecipient({
    required this.professionalId,
    required this.displayName,
  });

  final String professionalId;
  final String displayName;
}

class DiaryEntry {
  const DiaryEntry({
    required this.id,
    required this.createdAt,
    required this.mood,
    required this.title,
    required this.note,
    this.professionalFeedback,
    this.accessRecipients = const [],
  });

  final String id;
  final DateTime createdAt;
  final MoodValue mood;
  final String title;
  final String note;
  final String? professionalFeedback;
  final List<DiaryAccessRecipient> accessRecipients;

  DiaryEntry copyWith({
    String? id,
    DateTime? createdAt,
    MoodValue? mood,
    String? title,
    String? note,
    String? professionalFeedback,
    List<DiaryAccessRecipient>? accessRecipients,
  }) {
    return DiaryEntry(
      id: id ?? this.id,
      createdAt: createdAt ?? this.createdAt,
      mood: mood ?? this.mood,
      title: title ?? this.title,
      note: note ?? this.note,
      professionalFeedback: professionalFeedback ?? this.professionalFeedback,
      accessRecipients: accessRecipients ?? this.accessRecipients,
    );
  }
}

class GoalItem {
  const GoalItem({
    required this.id,
    required this.title,
    required this.frequency,
    required this.streakDays,
    required this.completedToday,
    required this.reminder,
    required this.note,
    this.details,
    this.value = 0,
    this.completedStepIds = const [],
    this.sessionCounts = const {},
    this.progressOn,
  });

  final String id;
  final String title;
  final String frequency;
  final int streakDays;
  final bool completedToday;
  final TimeOfDay reminder;
  final String note;

  final GoalDetails? details;
  final int value;
  final List<String> completedStepIds;
  final Map<String, int> sessionCounts;
  final String? progressOn;

  GoalItem copyWith({
    String? id,
    String? title,
    String? frequency,
    int? streakDays,
    bool? completedToday,
    TimeOfDay? reminder,
    String? note,
    GoalDetails? details,
    int? value,
    List<String>? completedStepIds,
    Map<String, int>? sessionCounts,
    String? progressOn,
  }) {
    return GoalItem(
      id: id ?? this.id,
      title: title ?? this.title,
      frequency: frequency ?? this.frequency,
      streakDays: streakDays ?? this.streakDays,
      completedToday: completedToday ?? this.completedToday,
      reminder: reminder ?? this.reminder,
      note: note ?? this.note,
      details: details ?? this.details,
      value: value ?? this.value,
      completedStepIds: completedStepIds ?? this.completedStepIds,
      sessionCounts: sessionCounts ?? this.sessionCounts,
      progressOn: progressOn ?? this.progressOn,
    );
  }
}

class HealthRecord {
  const HealthRecord({
    required this.id,
    required this.date,
    required this.title,
    required this.type,
    required this.lockedByProfessional,
  });

  final String id;
  final DateTime date;
  final String title;
  final String type;
  final bool lockedByProfessional;
}

enum ChatState { connecting, connected, disconnected }

class ChatMessage {
  const ChatMessage({
    required this.id,
    required this.senderId,
    required this.senderName,
    required this.text,
    required this.timestamp,
    required this.isMine,
    this.kind = 'text',
    this.metadata,
  });

  final String id;
  final String senderId;
  final String senderName;
  final String text;
  final DateTime timestamp;
  final bool isMine;
  final String kind;

  /// Data terstruktur untuk pesan share (summary/assessment/resep/goals/dll).
  final Map<String, dynamic>? metadata;

  factory ChatMessage.fromJson(Map<String, dynamic> json,
      {required String currentUserId}) {
    return ChatMessage(
      id: json['id']?.toString() ?? '',
      senderId: json['sender_id']?.toString() ?? '',
      senderName: json['sender_name']?.toString() ?? '',
      text: json['text']?.toString() ?? '',
      timestamp: parseWibStored(json['timestamp']?.toString()) ?? wibNow(),
      isMine: json['sender_id']?.toString() == currentUserId,
      kind: json['kind']?.toString() ?? 'text',
      metadata: (json['metadata'] as Map?)?.cast<String, dynamic>() ??
          (json['attachment_meta'] as Map?)?.cast<String, dynamic>(),
    );
  }

  Map<String, dynamic> toJson() => {
        'id': id,
        'sender_id': senderId,
        'sender_name': senderName,
        'text': text,
        'kind': kind,
        if (metadata != null) 'metadata': metadata,
        'timestamp': wibIso(timestamp),
      };
}

class ChatPresence {
  const ChatPresence({
    required this.userId,
    required this.isOnline,
  });

  final String userId;
  final bool isOnline;
}
