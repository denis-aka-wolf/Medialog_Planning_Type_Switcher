import 'package:flutter_test/flutter_test.dart';
import 'package:planning_type_switcher/src/planning/planning_models.dart';

void main() {
  group('PlanningRecord', () {
    test('maps the appointment, patient, creator and selected referral type', () {
      final record = PlanningRecord.fromRow({
        'PLANNING_ID': 1381930,
        'PL_SUBJ_ID': 1266,
        'SUBJECT_NAME': 'Dr Example',
        'PATIENTS_ID': 70255,
        'PATIENT_BIRTH_DATE': '1985-04-23T00:00:00',
        'PATIENT_PHONE': '+7 900 123-45-67',
        'NOM': 'Иванов',
        'PRENOM': 'Иван',
        'PATRONYME': 'Иванович',
        'DATE_CONS': '2027-01-12T00:00:00',
        'HEURE': 930,
        'DUREE': 30,
        'DUREE_TEXT': '30 минут',
        'MOTIF': 'Контрольный осмотр',
        'COMMENTAIRE': 'Комментарий',
        'PATDIREC_ID': 456,
        'REFERRAL_COUNT': 1,
        'PLANNING_PL_EXAM_ID': 43,
        'REFERRAL_PL_EXAM_ID': 44,
        'REFERRAL_EXAM_NAME': 'Консультация',
        'PATIENT_ARRIVEE': true,
        'CANCELLED': false,
        'CREATE_DATE_TIME': '2027-01-01T11:13:31.0000000',
        'CREATOR_NOM': 'Создатель',
        'CREATOR_PRENOM': 'Ирина',
        'CREATOR_PATRONYME': 'Петровна',
      });

      expect(record.id, 1381930);
      expect(record.subjectId, 1266);
      expect(record.subjectName, 'Dr Example');
      expect(record.patientId, 70255);
      expect(record.patientName, 'Иванов Иван Иванович');
      expect(formatPlanningDate(record.patientBirthDate), '23.04.1985');
      expect(record.patientPhone, '+7 900 123-45-67');
      expect(record.visitTime, 930);
      expect(record.referralId, 456);
      expect(record.referralCount, 1);
      expect(record.planningExamId, 43);
      expect(record.selectedExamId, 44);
      expect(record.selectedExamName, 'Консультация');
      expect(record.patientArrived, isTrue);
      expect(record.cancelled, isFalse);
      expect(record.createdBy, 'Создатель Ирина Петровна');
      expect(formatPlanningDateTime(record.createdAt), '11:13 01.01.2027');
    });

    test('handles missing optional patient and referral values', () {
      final record = PlanningRecord.fromRow({
        'PLANNING_ID': '15',
        'NOM': 'Петров',
        'PRENOM': null,
        'PATRONYME': '',
        'REFERRAL_COUNT': 0,
      });

      expect(record.patientName, 'Петров');
      expect(record.patientBirthDate, isNull);
      expect(record.patientPhone, isEmpty);
      expect(record.selectedExamId, isNull);
      expect(record.selectedExamName, isEmpty);
      expect(record.createdBy, 'Не указан');
    });
  });

  group('planning display formatters', () {
    test('formats date, date-time and HHMM time', () {
      expect(formatPlanningDate('2027-01-12T00:00:00'), '12.01.2027');
      expect(formatPlanningDateTime('2027-01-01T11:13:31.0000000'), '11:13 01.01.2027');
      expect(formatPlanningTime(930), '09:30');
      expect(formatPlanningTime(1545), '15:45');
    });

    test('keeps invalid or missing values safe', () {
      expect(formatPlanningDate(null), 'Не указана');
      expect(formatPlanningDate('unknown-date'), 'unknown-date');
      expect(formatPlanningDateTime(null), 'Не указана');
      expect(formatPlanningTime(null), 'Не указано');
      expect(formatPlanningTime(2560), '2560');
    });
  });

  test('maps available referral types', () {
    final type = PlanningExamType.fromRow({
      'PL_EXAM_ID': 44,
      'NAME': 'Консультация',
      'DUREE': '30',
      'EXAM_ORDER': 2,
    });

    expect(type.id, 44);
    expect(type.name, 'Консультация');
    expect(type.duration, '30');
    expect(type.order, 2);
  });
}
