class PlanningRecord {
  const PlanningRecord({
    required this.id,
    required this.subjectId,
    required this.subjectName,
    required this.patientId,
    required this.patientName,
    required this.patientBirthDate,
    required this.patientPhone,
    required this.visitDate,
    required this.visitTime,
    required this.duration,
    required this.durationText,
    required this.reason,
    required this.comment,
    required this.referralId,
    required this.referralCount,
    required this.planningExamId,
    required this.selectedExamId,
    required this.selectedExamName,
    required this.patientArrived,
    required this.cancelled,
    required this.createdAt,
    required this.createdBy,
  });

  final int id;
  final int? subjectId;
  final String subjectName;
  final int? patientId;
  final String patientName;
  final Object? patientBirthDate;
  final String patientPhone;
  final Object? visitDate;
  final int? visitTime;
  final int? duration;
  final String durationText;
  final String reason;
  final String comment;
  final int? referralId;
  final int referralCount;
  final int? planningExamId;
  final int? selectedExamId;
  final String selectedExamName;
  final bool? patientArrived;
  final bool? cancelled;
  final Object? createdAt;
  final String createdBy;

  factory PlanningRecord.fromRow(Map<String, Object?> row) {
    int? integer(String key) {
      final value = row[key];
      if (value is num) return value.toInt();
      return int.tryParse(value?.toString() ?? '');
    }

    String string(String key) => row[key]?.toString().trim() ?? '';
    bool? boolean(String key) {
      final value = row[key];
      if (value is bool) return value;
      if (value is num) return value != 0;
      if (value is String) {
        if (value == '1' || value.toLowerCase() == 'true') return true;
        if (value == '0' || value.toLowerCase() == 'false') return false;
      }
      return null;
    }

    final patientName = [string('NOM'), string('PRENOM'), string('PATRONYME')]
        .where((part) => part.isNotEmpty).join(' ');
    final createdBy = [
      string('CREATOR_NOM'),
      string('CREATOR_PRENOM'),
      string('CREATOR_PATRONYME'),
    ].where((part) => part.isNotEmpty).join(' ');
    return PlanningRecord(
      id: integer('PLANNING_ID') ?? 0,
      subjectId: integer('PL_SUBJ_ID'),
      subjectName: string('SUBJECT_NAME'),
      patientId: integer('PATIENTS_ID'),
      patientName: patientName.isEmpty ? 'Пациент не указан' : patientName,
      patientBirthDate: row['PATIENT_BIRTH_DATE'],
      patientPhone: string('PATIENT_PHONE'),
      visitDate: row['DATE_CONS'],
      visitTime: integer('HEURE'),
      duration: integer('DUREE'),
      durationText: string('DUREE_TEXT'),
      reason: string('MOTIF'),
      comment: string('COMMENTAIRE'),
      referralId: integer('PATDIREC_ID'),
      referralCount: integer('REFERRAL_COUNT') ?? 0,
      planningExamId: integer('PLANNING_PL_EXAM_ID'),
      selectedExamId: integer('REFERRAL_PL_EXAM_ID'),
      selectedExamName: string('REFERRAL_EXAM_NAME'),
      patientArrived: boolean('PATIENT_ARRIVEE'),
      cancelled: boolean('CANCELLED'),
      createdAt: row['CREATE_DATE_TIME'],
      createdBy: createdBy.isEmpty ? 'Не указан' : createdBy,
    );
  }
}

class PlanningExamType {
  const PlanningExamType({
    required this.id,
    required this.name,
    required this.duration,
    required this.order,
  });

  final int id;
  final String name;
  final String duration;
  final int order;

  factory PlanningExamType.fromRow(Map<String, Object?> row) {
    int integer(String key) {
      final value = row[key];
      if (value is num) return value.toInt();
      return int.tryParse(value?.toString() ?? '') ?? 0;
    }

    return PlanningExamType(
      id: integer('PL_EXAM_ID'),
      name: row['NAME']?.toString().trim() ?? '',
      duration: row['DUREE']?.toString().trim() ?? '',
      order: integer('EXAM_ORDER'),
    );
  }
}

String formatPlanningDate(Object? value) {
  if (value == null || value.toString().isEmpty) return 'Не указана';
  final parsed = DateTime.tryParse(value.toString());
  if (parsed == null) return value.toString();
  final day = parsed.day.toString().padLeft(2, '0');
  final month = parsed.month.toString().padLeft(2, '0');
  return '$day.$month.${parsed.year}';
}

String formatPlanningDateTime(Object? value) {
  if (value == null || value.toString().trim().isEmpty) return 'Не указана';
  final raw = value.toString().trim();
  // SQL Server datetime2 may serialize seven fractional digits; Dart's
  // ISO parser accepts at most six, so discard only excess precision.
  final normalized = raw.replaceFirstMapped(
    RegExp(r'(\\.\\d{6})\\d+'),
    (match) => match[1]!,
  );
  final parsed = value is DateTime ? value : DateTime.tryParse(normalized);
  if (parsed == null) return value.toString();
  final day = parsed.day.toString().padLeft(2, '0');
  final month = parsed.month.toString().padLeft(2, '0');
  final hour = parsed.hour.toString().padLeft(2, '0');
  final minute = parsed.minute.toString().padLeft(2, '0');
  return '$hour:$minute $day.$month.${parsed.year}';
}

String formatPlanningTime(int? value) {
  if (value == null) return 'Не указано';
  final hours = value ~/ 100;
  final minutes = value % 100;
  if (hours < 0 || hours > 23 || minutes < 0 || minutes > 59) {
    return value.toString();
  }
  return '${hours.toString().padLeft(2, '0')}:${minutes.toString().padLeft(2, '0')}';
}
