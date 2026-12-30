import '../database/sql_server_bridge_client.dart';
import 'planning_models.dart';

class PlanningRepository {
  const PlanningRepository(this._bridge);

  final SqlServerBridge _bridge;

  Future<PlanningRecord?> loadRecord({
    required int planningId,
    int? expectedPatientId,
  }) async {
    final patientPredicate = expectedPatientId == null
        ? ''
        : ' AND P.PATIENTS_ID = @patientId';

    // Medialog stores the birth date in PATIENTS.NE_LE. Phone fields can
    // differ by database version, and new patients may only have a phone
    // on their PLANNING row. Discover the real columns before querying.
    final metadata = await _bridge.query('''
      SELECT TABLE_NAME, COLUMN_NAME
      FROM INFORMATION_SCHEMA.COLUMNS
      WHERE TABLE_NAME IN ('PATIENTS', 'PLANNING')
    ''');
    final columnsByTable = <String, Set<String>>{
      'PATIENTS': <String>{},
      'PLANNING': <String>{},
    };
    for (final row in metadata) {
      final table = row['TABLE_NAME']?.toString().toUpperCase() ?? '';
      final column = row['COLUMN_NAME']?.toString().toUpperCase() ?? '';
      columnsByTable[table]?.add(column);
    }

    String? chooseColumn(Set<String>? available, List<String> candidates) {
      if (available == null) return null;
      for (final candidate in candidates) {
        if (available.contains(candidate)) return candidate;
      }
      return null;
    }

    final patientColumns = columnsByTable['PATIENTS'];
    final planningColumns = columnsByTable['PLANNING'];
    final birthColumn = chooseColumn(
      patientColumns,
      ['NE_LE', 'DATE_NAISSANCE_LUNAIRE'],
    );

    String phoneExpression(String alias, Set<String>? available) {
      final candidates = alias == 'P'
          ? ['PHONE', 'TEL', 'MOBIL_TELEFON', 'TELEPHONE', 'MOBILE', 'PORTABLE']
          : ['TEL', 'MOBIL_TELEFON', 'PHONE', 'TELEPHONE', 'MOBILE', 'PORTABLE'];
      final projections = candidates
          .where((column) => available?.contains(column) == true)
          .map((column) =>
              "NULLIF(LTRIM(RTRIM(CONVERT(nvarchar(100), $alias.[$column]))), '')")
          .toList(growable: false);
      if (projections.isEmpty) return 'CAST(NULL AS nvarchar(100))';
      if (projections.length == 1) return projections.single;
      return 'COALESCE(${projections.join(', ')})';
    }

    final birthProjection = birthColumn == null
        ? 'CAST(NULL AS date) AS PATIENT_BIRTH_DATE'
        : 'PT.[$birthColumn] AS PATIENT_BIRTH_DATE';
    final phoneProjection = '''
      COALESCE(
        ${phoneExpression('P', planningColumns)},
        ${phoneExpression('PT', patientColumns)}
      ) AS PATIENT_PHONE
    ''';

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
        P.CREATE_DATE_TIME,
        P.MEDECINS_CREATOR_ID,
        MC.NOM AS CREATOR_NOM,
        MC.PRENOM AS CREATOR_PRENOM,
        MC.PATRONYME AS CREATOR_PATRONYME
      FROM PLANNING P
      LEFT OUTER JOIN PATIENTS PT ON PT.PATIENTS_ID = P.PATIENTS_ID
      LEFT OUTER JOIN PL_SUBJ S ON S.PL_SUBJ_ID = P.PL_SUBJ_ID
      LEFT OUTER JOIN PL_EXAM E ON E.PL_EXAM_ID = P.PL_EXAM_ID
      LEFT OUTER JOIN MEDECINS MC ON MC.MEDECINS_ID = P.MEDECINS_CREATOR_ID
      WHERE P.PLANNING_ID = @planningId$patientPredicate
    ''', parameters: {
      'planningId': planningId,
      if (expectedPatientId != null) 'patientId': expectedPatientId,
    });

    if (rows.isEmpty) return null;
    return PlanningRecord.fromRow(rows.first);
  }

  /// Saves only PLANNING.PL_EXAM_ID. Before the update, the complete
  /// original PLANNING row is copied into a dedicated typed backup table.
  /// Backup and update share one transaction.
  Future<void> saveExamType({
    required int planningId,
    required int? expectedOldExamId,
    required int newExamId,
  }) async {
    if (expectedOldExamId == newExamId) return;

    var transactionAttempted = false;
    try {
      // If the bridge loses the response after SQL Server has opened the
      // transaction, still attempt a rollback in the catch path.
      transactionAttempted = true;
      await _bridge.beginTransaction();

      final currentRows = await _bridge.query('''
        SELECT PLANNING_ID, PL_SUBJ_ID, PL_EXAM_ID
        FROM PLANNING WITH (UPDLOCK, HOLDLOCK)
        WHERE PLANNING_ID = @planningId
      ''', parameters: {'planningId': planningId});
      if (currentRows.length != 1) {
        throw StateError('Запись расписания не найдена или неоднозначна. Изменения не внесены.');
      }

      int? asInt(Object? value) {
        if (value is num) return value.toInt();
        return int.tryParse(value?.toString() ?? '');
      }

      final current = currentRows.single;
      final actualOldExamId = asInt(current['PL_EXAM_ID']);
      final subjectId = asInt(current['PL_SUBJ_ID']);
      if (actualOldExamId != expectedOldExamId) {
        throw StateError(
          'Вид направления записи уже изменён в Медиалоге. Обнови окно и проверь запись заново.',
        );
      }
      if (subjectId == null) {
        throw StateError('У записи не определён участник расписания. Изменение невозможно.');
      }

      final eligibleTypes = await loadAvailableExamTypes(subjectId, lockForSave: true);
      if (!eligibleTypes.any((item) => item.id == newExamId)) {
        throw StateError(
          'Выбранный вид направления больше не доступен для этого участника расписания.',
        );
      }

      // The one-row join is intentional: SQL Server otherwise may carry
      // the PLANNING identity property into SELECT INTO. A backup must store
      // the original PLANNING_ID as data, not demand IDENTITY_INSERT on every
      // subsequent append.
      final backupSchemaResult = await _bridge.query('''
        DECLARE @PlanningSchema sysname;
        SELECT TOP 1 @PlanningSchema = TABLE_SCHEMA
        FROM INFORMATION_SCHEMA.TABLES
        WHERE TABLE_NAME = 'PLANNING'
          AND TABLE_TYPE = 'BASE TABLE'
        ORDER BY CASE
          WHEN TABLE_SCHEMA = SCHEMA_NAME() THEN 0
          WHEN TABLE_SCHEMA = 'dbo' THEN 1
          ELSE 2
        END;

        IF @PlanningSchema IS NULL
        BEGIN
          RAISERROR('Could not resolve the PLANNING table schema.', 16, 1);
          RETURN;
        END;

        DECLARE @BackupObject nvarchar(300);
        SET @BackupObject = QUOTENAME(@PlanningSchema) + N'.[MYMED_PLANNING_BACKUP]';

        IF OBJECT_ID(@BackupObject, N'U') IS NULL
        BEGIN
          DECLARE @CreateBackupSql nvarchar(4000);
          SET @CreateBackupSql =
            N'SELECT TOP 0 P.*, ' +
            N'CAST(NULL AS datetime) AS BACKUP_DATE_UTC, ' +
            N'CAST(NULL AS int) AS BACKUP_OLD_PL_EXAM_ID, ' +
            N'CAST(NULL AS int) AS BACKUP_NEW_PL_EXAM_ID, ' +
            N'CAST(NULL AS nvarchar(128)) AS BACKUP_SQL_LOGIN ' +
            N'INTO ' + @BackupObject +
            N' FROM ' + QUOTENAME(@PlanningSchema) + N'.[PLANNING] P ' +
            N'CROSS JOIN (SELECT 1 AS SINGLE_ROW) AS BACKUP_SOURCE';
          EXEC (@CreateBackupSql);
        END;

        IF OBJECTPROPERTY(OBJECT_ID(@BackupObject), 'TableHasIdentity') = 1
        BEGIN
          RAISERROR(
            'MYMED_PLANNING_BACKUP has an identity column. The backup table is unsafe; do not write to PLANNING.',
            16,
            1
          );
          RETURN;
        END;

        IF NOT EXISTS (
          SELECT 1 FROM INFORMATION_SCHEMA.COLUMNS
          WHERE TABLE_SCHEMA = @PlanningSchema
            AND TABLE_NAME = 'MYMED_PLANNING_BACKUP'
            AND COLUMN_NAME = 'BACKUP_DATE_UTC'
        )
        OR NOT EXISTS (
          SELECT 1 FROM INFORMATION_SCHEMA.COLUMNS
          WHERE TABLE_SCHEMA = @PlanningSchema
            AND TABLE_NAME = 'MYMED_PLANNING_BACKUP'
            AND COLUMN_NAME = 'BACKUP_OLD_PL_EXAM_ID'
        )
        OR NOT EXISTS (
          SELECT 1 FROM INFORMATION_SCHEMA.COLUMNS
          WHERE TABLE_SCHEMA = @PlanningSchema
            AND TABLE_NAME = 'MYMED_PLANNING_BACKUP'
            AND COLUMN_NAME = 'BACKUP_NEW_PL_EXAM_ID'
        )
        OR NOT EXISTS (
          SELECT 1 FROM INFORMATION_SCHEMA.COLUMNS
          WHERE TABLE_SCHEMA = @PlanningSchema
            AND TABLE_NAME = 'MYMED_PLANNING_BACKUP'
            AND COLUMN_NAME = 'BACKUP_SQL_LOGIN'
        )
        OR (
          SELECT COUNT(*)
          FROM INFORMATION_SCHEMA.COLUMNS
          WHERE TABLE_SCHEMA = @PlanningSchema
            AND TABLE_NAME = 'MYMED_PLANNING_BACKUP'
        ) <> (
          SELECT COUNT(*) + 4
          FROM INFORMATION_SCHEMA.COLUMNS
          WHERE TABLE_SCHEMA = @PlanningSchema
            AND TABLE_NAME = 'PLANNING'
        )
        OR EXISTS (
          SELECT 1
          FROM INFORMATION_SCHEMA.COLUMNS SOURCE_COLUMN
          WHERE SOURCE_COLUMN.TABLE_SCHEMA = @PlanningSchema
            AND SOURCE_COLUMN.TABLE_NAME = 'PLANNING'
            AND NOT EXISTS (
              SELECT 1
              FROM INFORMATION_SCHEMA.COLUMNS BACKUP_COLUMN
              WHERE BACKUP_COLUMN.TABLE_SCHEMA = SOURCE_COLUMN.TABLE_SCHEMA
                AND BACKUP_COLUMN.TABLE_NAME = 'MYMED_PLANNING_BACKUP'
                AND BACKUP_COLUMN.COLUMN_NAME = SOURCE_COLUMN.COLUMN_NAME
                AND BACKUP_COLUMN.ORDINAL_POSITION = SOURCE_COLUMN.ORDINAL_POSITION
            )
        )
        BEGIN
          RAISERROR(
            'MYMED_PLANNING_BACKUP has an incompatible structure. PLANNING was not changed.',
            16,
            1
          );
          RETURN;
        END;

        SELECT @PlanningSchema AS BACKUP_SCHEMA, CAST(1 AS int) AS BACKUP_SCHEMA_OK;
      ''');
      final backupSchema = backupSchemaResult.length == 1
          ? backupSchemaResult.single['BACKUP_SCHEMA']?.toString()
          : null;
      if (backupSchema == null ||
          backupSchema.isEmpty ||
          asInt(backupSchemaResult.single['BACKUP_SCHEMA_OK']) != 1) {
        throw StateError(
          'Не удалось проверить структуру MYMED_PLANNING_BACKUP. Изменение PLANNING отменено.',
        );
      }
      final quotedBackupSchema = backupSchema.replaceAll(']', ']]');
      final quotedBackupTable =
          '[$quotedBackupSchema].[MYMED_PLANNING_BACKUP]';

      final backupResult = await _bridge.query('''
        INSERT INTO $quotedBackupTable
        SELECT
          P.*,
          GETUTCDATE(),
          P.PL_EXAM_ID,
          @newExamId,
          SUSER_SNAME()
        FROM PLANNING P WITH (UPDLOCK, HOLDLOCK)
        WHERE P.PLANNING_ID = @planningId;

        SELECT CAST(@@ROWCOUNT AS int) AS AFFECTED_ROWS;
      ''', parameters: {
        'planningId': planningId,
        'newExamId': newExamId,
      });
      final backupAffectedRows = backupResult
          .where((row) => row.containsKey('AFFECTED_ROWS'))
          .toList(growable: false);
      if (backupAffectedRows.length != 1 ||
          asInt(backupAffectedRows.single['AFFECTED_ROWS']) != 1) {
        throw StateError('Не удалось создать резервную копию записи. Изменение отменено.');
      }

      final updateResult = await _bridge.query('''
        UPDATE PLANNING
        SET PL_EXAM_ID = @newExamId
        WHERE PLANNING_ID = @planningId
          AND (
            PL_EXAM_ID = @oldExamId
            OR (PL_EXAM_ID IS NULL AND @oldExamId IS NULL)
          );

        SELECT CAST(@@ROWCOUNT AS int) AS AFFECTED_ROWS;
      ''', parameters: {
        'planningId': planningId,
        'oldExamId': expectedOldExamId,
        'newExamId': newExamId,
      });
      final updateAffectedRows = updateResult
          .where((row) => row.containsKey('AFFECTED_ROWS'))
          .toList(growable: false);
      if (updateAffectedRows.length != 1 ||
          asInt(updateAffectedRows.single['AFFECTED_ROWS']) != 1) {
        throw StateError('Запись не была изменена. Резервная копия и изменение отменены.');
      }

      // Read the value back inside the same transaction. This catches
      // unexpected trigger behavior or provider/result handling problems
      // before the transaction is committed.
      final verificationRows = await _bridge.query('''
        SELECT PL_EXAM_ID
        FROM PLANNING
        WHERE PLANNING_ID = @planningId
      ''', parameters: {'planningId': planningId});
      if (verificationRows.length != 1 ||
          asInt(verificationRows.single['PL_EXAM_ID']) != newExamId) {
        throw StateError(
          'Проверка после обновления не подтвердила новый вид направления. Изменения отменены.',
        );
      }

      await _bridge.commitTransaction();
      transactionAttempted = false;
    } catch (_) {
      if (transactionAttempted) {
        try {
          await _bridge.rollbackTransaction();
        } catch (_) {
          // Keep the original SQL or validation error.
        }
      }
      rethrow;
    }
  }

  /// Mirrors Automedi's fMedExam eligibility query: only exam types assigned
  /// to this planning subject are offered, with role restrictions applied.
  Future<List<PlanningExamType>> loadAvailableExamTypes(
    int subjectId, {
    bool lockForSave = false,
  }) async {
    final lockHint = lockForSave ? ' WITH (HOLDLOCK)' : '';
    final rows = await _bridge.query('''
      SELECT DISTINCT
        E.PL_EXAM_ID,
        E.NAME,
        E.DUREE,
        SE.EXAM_ORDER
      FROM PL_EXAM E$lockHint
      INNER JOIN PL_SUBJ_EXAM SE$lockHint ON SE.PL_EXAM_ID = E.PL_EXAM_ID
      INNER JOIN PL_SUBJ S$lockHint ON S.PL_SUBJ_ID = SE.PL_SUBJ_ID
      LEFT OUTER JOIN PL_SUROL SR$lockHint ON SR.PL_SUBJ_ID = S.PL_SUBJ_ID
      LEFT OUTER JOIN PL_EXROL ER$lockHint ON ER.PL_EXAM_ID = E.PL_EXAM_ID
      WHERE SE.PL_SUBJ_ID = @subjectId
        AND E.REC_PLANNING = 1
        AND (SR.PL_ROLE_ID = ER.PL_ROLE_ID OR ER.PL_ROLE_ID IS NULL)
      ORDER BY SE.EXAM_ORDER
    ''', parameters: {'subjectId': subjectId});

    return rows
        .map(PlanningExamType.fromRow)
        .where((item) => item.id > 0 && item.name.isNotEmpty)
        .toList(growable: false);
  }
}
