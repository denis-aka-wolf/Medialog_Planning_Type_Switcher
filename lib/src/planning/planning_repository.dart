import '../database/sql_server_bridge_client.dart';
import 'planning_models.dart';

class PlanningRepository {
  const PlanningRepository(this._bridge);

  final SqlServerBridgeClient _bridge;

  Future<PlanningRecord?> loadRecord({
    required int planningId,
    int? expectedPatientId,
  }) async {
    final patientPredicate = expectedPatientId == null
        ? ''
        : ' AND P.PATIENTS_ID = @patientId';

    // Automedi reads the patient's birth date from NE_LE. Column names for
    // contact details vary between Medialog database versions, so discover
    // available columns before composing the patient projection.
    final patientColumns = await _bridge.query('''
      SELECT COLUMN_NAME
      FROM INFORMATION_SCHEMA.COLUMNS
      WHERE TABLE_NAME = 'PATIENTS'
    ''');
    final availableColumns = patientColumns
        .map((row) => row['COLUMN_NAME']?.toString().toUpperCase() ?? '')
        .toSet();
    String? chooseColumn(List<String> candidates) {
      for (final candidate in candidates) {
        if (availableColumns.contains(candidate)) return candidate;
      }
      return null;
    }

    final birthColumn = chooseColumn(['NE_LE', 'DATE_NAISSANCE_LUNAIRE']);
    final phoneColumn = chooseColumn([
      'TEL',
      'TELEPHONE',
      'PHONE',
      'MOBILE',
      'PORTABLE',
      'TEL1',
    ]);
    final birthProjection = birthColumn == null
        ? 'CAST(NULL AS date) AS PATIENT_BIRTH_DATE'
        : 'PT.[$birthColumn] AS PATIENT_BIRTH_DATE';
    final phoneProjection = phoneColumn == null
        ? 'CAST(NULL AS nvarchar(100)) AS PATIENT_PHONE'
        : 'PT.[$phoneColumn] AS PATIENT_PHONE';

    final rows = await _bridge.query('''
      SELECT
        P.PLANNING_ID,
        P.PL_SUBJ_ID,
        S.NAME AS SUBJECT_NAME,
        P.PATIENTS_ID,
        $birthProjection,
        $phoneProjection,
        P.NOM,
        P.PRENOM,
        P.PATRONYME,
        P.DATE_CONS,
        P.HEURE,
        P.DUREE,
        P.DUREE_TEXT,
        P.MOTIF,
        P.COMMENTAIRE,
        P.PL_EXAM_ID,
        E.NAME AS EXAM_NAME,
        P.PATIENT_ARRIVEE,
        P.CANCELLED,
        P.CREATE_DATE_TIME
      FROM PLANNING P
      LEFT OUTER JOIN PATIENTS PT ON PT.PATIENTS_ID = P.PATIENTS_ID
      LEFT OUTER JOIN PL_SUBJ S ON S.PL_SUBJ_ID = P.PL_SUBJ_ID
      LEFT OUTER JOIN PL_EXAM E ON E.PL_EXAM_ID = P.PL_EXAM_ID
      WHERE P.PLANNING_ID = @planningId$patientPredicate
    ''', parameters: {
      'planningId': planningId,
      if (expectedPatientId != null) 'patientId': expectedPatientId,
    });

    if (rows.isEmpty) return null;
    return PlanningRecord.fromRow(rows.first);
  }

  /// Mirrors Automedi's fMedExam eligibility query: only exam types assigned
  /// to this planning subject are offered, with role restrictions applied.
  Future<List<PlanningExamType>> loadAvailableExamTypes(int subjectId) async {
    final rows = await _bridge.query('''
      SELECT DISTINCT
        E.PL_EXAM_ID,
        E.NAME,
        E.DUREE,
        SE.EXAM_ORDER
      FROM PL_EXAM E
      INNER JOIN PL_SUBJ_EXAM SE ON SE.PL_EXAM_ID = E.PL_EXAM_ID
      INNER JOIN PL_SUBJ S ON S.PL_SUBJ_ID = SE.PL_SUBJ_ID
      LEFT OUTER JOIN PL_SUROL SR ON SR.PL_SUBJ_ID = S.PL_SUBJ_ID
      LEFT OUTER JOIN PL_EXROL ER ON ER.PL_EXAM_ID = E.PL_EXAM_ID
      WHERE SE.PL_SUBJ_ID = @subjectId
        AND (SR.PL_ROLE_ID = ER.PL_ROLE_ID OR ER.PL_ROLE_ID IS NULL)
      ORDER BY SE.EXAM_ORDER
    ''', parameters: {'subjectId': subjectId});

    return rows
        .map(PlanningExamType.fromRow)
        .where((item) => item.id > 0 && item.name.isNotEmpty)
        .toList(growable: false);
  }
}
