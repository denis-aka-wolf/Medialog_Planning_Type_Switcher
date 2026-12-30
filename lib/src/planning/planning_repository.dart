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
        P.PL_EXAM_ID AS PLANNING_PL_EXAM_ID,
        PD.PATDIREC_ID,
        (SELECT COUNT(*) FROM PATDIREC DCOUNT
         WHERE DCOUNT.PLANNING_ID = P.PLANNING_ID
            OR DCOUNT.PLANNING_CR_ID = P.PLANNING_ID) AS REFERRAL_COUNT,
        PD.PL_EXAM_ID AS REFERRAL_PL_EXAM_ID,
        E.NAME AS REFERRAL_EXAM_NAME,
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
      LEFT OUTER JOIN PATDIREC PD
        ON PD.PLANNING_ID = P.PLANNING_ID
        OR PD.PLANNING_CR_ID = P.PLANNING_ID
      LEFT OUTER JOIN PL_EXAM E ON E.PL_EXAM_ID = PD.PL_EXAM_ID
      LEFT OUTER JOIN MEDECINS MC ON MC.MEDECINS_ID = P.MEDECINS_CREATOR_ID
      WHERE P.PLANNING_ID = @planningId$patientPredicate
    ''', parameters: {
      'planningId': planningId,
      if (expectedPatientId != null) 'patientId': expectedPatientId,
    });

    if (rows.isEmpty) return null;
    return PlanningRecord.fromRow(rows.first);
  }

  Future<String> _ensureBackupTable(String sourceTable) async {
    const allowedTables = {'PLANNING', 'PATDIREC'};
    if (!allowedTables.contains(sourceTable)) {
      throw ArgumentError.value(sourceTable, 'sourceTable');
    }

    final backupTableName = 'MYMED_${sourceTable}_BACKUP';
    final rows = await _bridge.query('''
      DECLARE @SourceSchema sysname;
      SELECT TOP 1 @SourceSchema = TABLE_SCHEMA
      FROM INFORMATION_SCHEMA.TABLES
      WHERE TABLE_NAME = '$sourceTable'
        AND TABLE_TYPE = 'BASE TABLE'
      ORDER BY CASE
        WHEN TABLE_SCHEMA = SCHEMA_NAME() THEN 0
        WHEN TABLE_SCHEMA = 'dbo' THEN 1
        ELSE 2
      END;

      IF @SourceSchema IS NULL
      BEGIN
        RAISERROR('Could not resolve source table schema.', 16, 1);
        RETURN;
      END;

      DECLARE @BackupObject nvarchar(300);
      DECLARE @BackupTable sysname = '$backupTableName';
      SET @BackupObject = QUOTENAME(@SourceSchema) + N'.' + QUOTENAME(@BackupTable);

      IF OBJECT_ID(@BackupObject, N'U') IS NULL
      BEGIN
        DECLARE @CreateBackupSql nvarchar(4000);
        SET @CreateBackupSql =
          N'SELECT TOP 0 S.*, ' +
          N'CAST(NULL AS datetime) AS BACKUP_DATE_UTC, ' +
          N'CAST(NULL AS int) AS BACKUP_OLD_PL_EXAM_ID, ' +
          N'CAST(NULL AS int) AS BACKUP_NEW_PL_EXAM_ID, ' +
          N'CAST(NULL AS nvarchar(128)) AS BACKUP_SQL_LOGIN ' +
          N'INTO ' + @BackupObject +
          N' FROM ' + QUOTENAME(@SourceSchema) + N'.' + QUOTENAME('$sourceTable') + N' S ' +
          N'CROSS JOIN (SELECT 1 AS SINGLE_ROW) AS BACKUP_SOURCE';
        EXEC (@CreateBackupSql);
      END;

      IF OBJECTPROPERTY(OBJECT_ID(@BackupObject), 'TableHasIdentity') = 1
      BEGIN
        RAISERROR('The backup table has an identity column and is unsafe.', 16, 1);
        RETURN;
      END;

      IF (
        SELECT COUNT(*)
        FROM INFORMATION_SCHEMA.COLUMNS
        WHERE TABLE_SCHEMA = @SourceSchema AND TABLE_NAME = @BackupTable
      ) <> (
        SELECT COUNT(*) + 4
        FROM INFORMATION_SCHEMA.COLUMNS
        WHERE TABLE_SCHEMA = @SourceSchema AND TABLE_NAME = '$sourceTable'
      )
      OR NOT EXISTS (
        SELECT 1 FROM INFORMATION_SCHEMA.COLUMNS
        WHERE TABLE_SCHEMA = @SourceSchema AND TABLE_NAME = @BackupTable
          AND COLUMN_NAME = 'BACKUP_DATE_UTC'
      )
      OR NOT EXISTS (
        SELECT 1 FROM INFORMATION_SCHEMA.COLUMNS
        WHERE TABLE_SCHEMA = @SourceSchema AND TABLE_NAME = @BackupTable
          AND COLUMN_NAME = 'BACKUP_OLD_PL_EXAM_ID'
      )
      OR NOT EXISTS (
        SELECT 1 FROM INFORMATION_SCHEMA.COLUMNS
        WHERE TABLE_SCHEMA = @SourceSchema AND TABLE_NAME = @BackupTable
          AND COLUMN_NAME = 'BACKUP_NEW_PL_EXAM_ID'
      )
      OR NOT EXISTS (
        SELECT 1 FROM INFORMATION_SCHEMA.COLUMNS
        WHERE TABLE_SCHEMA = @SourceSchema AND TABLE_NAME = @BackupTable
          AND COLUMN_NAME = 'BACKUP_SQL_LOGIN'
      )
      OR EXISTS (
        SELECT 1
        FROM INFORMATION_SCHEMA.COLUMNS SOURCE_COLUMN
        WHERE SOURCE_COLUMN.TABLE_SCHEMA = @SourceSchema
          AND SOURCE_COLUMN.TABLE_NAME = '$sourceTable'
          AND NOT EXISTS (
            SELECT 1
            FROM INFORMATION_SCHEMA.COLUMNS BACKUP_COLUMN
            WHERE BACKUP_COLUMN.TABLE_SCHEMA = SOURCE_COLUMN.TABLE_SCHEMA
              AND BACKUP_COLUMN.TABLE_NAME = @BackupTable
              AND BACKUP_COLUMN.COLUMN_NAME = SOURCE_COLUMN.COLUMN_NAME
              AND BACKUP_COLUMN.ORDINAL_POSITION = SOURCE_COLUMN.ORDINAL_POSITION
          )
      )
      BEGIN
        RAISERROR('The backup table structure does not match the source table.', 16, 1);
        RETURN;
      END;

      SELECT @SourceSchema AS BACKUP_SCHEMA, CAST(1 AS int) AS BACKUP_SCHEMA_OK;
    ''');

    int? asInt(Object? value) {
      if (value is num) return value.toInt();
      return int.tryParse(value?.toString() ?? '');
    }

    if (rows.length != 1 ||
        rows.single['BACKUP_SCHEMA'] == null ||
        asInt(rows.single['BACKUP_SCHEMA_OK']) != 1) {
      throw StateError('Не удалось проверить структуру $backupTableName.');
    }
    return rows.single['BACKUP_SCHEMA'].toString();
  }

  Future<void> _backupRow({
    required String sourceTable,
    required String keyColumn,
    required int keyValue,
    required int newExamId,
  }) async {
    final rawSchema = await _ensureBackupTable(sourceTable);
    final schema = rawSchema.replaceAll(']', ']]');
    final source = '[$schema].[$sourceTable]';
    final table = '[$schema].[MYMED_${sourceTable}_BACKUP]';
    final rows = await _bridge.query('''
      INSERT INTO $table
      SELECT
        SOURCE_ROW.*,
        GETUTCDATE(),
        SOURCE_ROW.PL_EXAM_ID,
        @newExamId,
        SUSER_SNAME()
      FROM $source SOURCE_ROW WITH (UPDLOCK, HOLDLOCK)
      WHERE SOURCE_ROW.$keyColumn = @keyValue;

      SELECT CAST(@@ROWCOUNT AS int) AS AFFECTED_ROWS;
    ''', parameters: {
      'keyValue': keyValue,
      'newExamId': newExamId,
    });
    final affected = rows
        .where((row) => row.containsKey('AFFECTED_ROWS'))
        .toList(growable: false);
    int? asInt(Object? value) {
      if (value is num) return value.toInt();
      return int.tryParse(value?.toString() ?? '');
    }
    if (affected.length != 1 || asInt(affected.single['AFFECTED_ROWS']) != 1) {
      throw StateError('Не удалось создать резервную копию $sourceTable. Изменения отменены.');
    }
  }

  /// Changes the type on the referral document and its linked planning row.
  /// Both complete source rows are backed up and both updates share one transaction.
  Future<void> saveExamType({
    required int planningId,
    required int referralId,
    required int? expectedOldExamId,
    required int? expectedOldPlanningExamId,
    required int newExamId,
  }) async {
    if (expectedOldExamId == newExamId &&
        expectedOldPlanningExamId == newExamId) {
      return;
    }

    var transactionAttempted = false;
    try {
      transactionAttempted = true;
      await _bridge.beginTransaction();

      int? asInt(Object? value) {
        if (value is num) return value.toInt();
        return int.tryParse(value?.toString() ?? '');
      }

      final planningRows = await _bridge.query('''
        SELECT PLANNING_ID, PL_SUBJ_ID, PATIENTS_ID, PL_EXAM_ID
        FROM PLANNING WITH (UPDLOCK, HOLDLOCK)
        WHERE PLANNING_ID = @planningId
      ''', parameters: {'planningId': planningId});
      if (planningRows.length != 1) {
        throw StateError('Запись расписания не найдена или неоднозначна. Изменения не внесены.');
      }
      final planning = planningRows.single;
      final subjectId = asInt(planning['PL_SUBJ_ID']);
      final planningPatientId = asInt(planning['PATIENTS_ID']);
      final actualPlanningExamId = asInt(planning['PL_EXAM_ID']);
      if (actualPlanningExamId != expectedOldPlanningExamId) {
        throw StateError(
          'Вид направления записи расписания изменён в Медиалоге. Обнови окно и проверь запись заново.',
        );
      }
      if (subjectId == null) {
        throw StateError('У записи не определён участник расписания. Изменение невозможно.');
      }

      final referralRows = await _bridge.query('''
        SELECT PATDIREC_ID, PLANNING_ID, PLANNING_CR_ID, PATIENTS_ID, PL_EXAM_ID
        FROM PATDIREC WITH (UPDLOCK, HOLDLOCK)
        WHERE PLANNING_ID = @planningId
           OR PLANNING_CR_ID = @planningId
      ''', parameters: {'planningId': planningId});
      if (referralRows.length != 1) {
        throw StateError(
          'Для записи найдено ${referralRows.length} документов направления. '
          'Операция допускает только один связанный документ и ничего не изменила.',
        );
      }
      final referral = referralRows.single;
      final actualReferralId = asInt(referral['PATDIREC_ID']);
      final actualReferralExamId = asInt(referral['PL_EXAM_ID']);
      final referralPatientId = asInt(referral['PATIENTS_ID']);
      if (actualReferralId != referralId) {
        throw StateError('Связанный документ направления изменился. Обнови окно и повтори проверку.');
      }
      if (actualReferralExamId != expectedOldExamId) {
        throw StateError(
          'Вид направления в документе уже изменён в Медиалоге. Обнови окно и проверь документ заново.',
        );
      }
      if (planningPatientId != null &&
          referralPatientId != null &&
          planningPatientId != referralPatientId) {
        throw StateError('Пациент в документе направления не совпадает с пациентом записи.');
      }

      final eligibleTypes = await loadAvailableExamTypes(subjectId, lockForSave: true);
      final selectedExam = eligibleTypes.where((item) => item.id == newExamId);
      if (selectedExam.length != 1) {
        throw StateError(
          'Выбранный вид направления больше не доступен для этого участника расписания.',
        );
      }
      // Automedi displays PATDIREC.DESCRIPTION as the document's visible
      // description. It does not derive this text dynamically from PL_EXAM.
      // Keep it synchronized with the selected PL_EXAM.NAME explicitly.
      final newExamName = selectedExam.single.name;

      await _backupRow(
        sourceTable: 'PATDIREC',
        keyColumn: 'PATDIREC_ID',
        keyValue: referralId,
        newExamId: newExamId,
      );
      await _backupRow(
        sourceTable: 'PLANNING',
        keyColumn: 'PLANNING_ID',
        keyValue: planningId,
        newExamId: newExamId,
      );

      final referralUpdate = await _bridge.query('''
        UPDATE PATDIREC
        SET PL_EXAM_ID = @newExamId,
            DESCRIPTION = @newExamName
        WHERE PATDIREC_ID = @referralId
          AND (PLANNING_ID = @planningId OR PLANNING_CR_ID = @planningId)
          AND (
            PL_EXAM_ID = @oldExamId
            OR (PL_EXAM_ID IS NULL AND @oldExamId IS NULL)
          );

        SELECT CAST(@@ROWCOUNT AS int) AS AFFECTED_ROWS;
      ''', parameters: {
        'referralId': referralId,
        'planningId': planningId,
        'oldExamId': expectedOldExamId,
        'newExamId': newExamId,
        'newExamName': newExamName,
      });
      final referralAffected = referralUpdate
          .where((row) => row.containsKey('AFFECTED_ROWS'))
          .toList(growable: false);
      if (referralAffected.length != 1 ||
          asInt(referralAffected.single['AFFECTED_ROWS']) != 1) {
        throw StateError('Документ направления не был изменён. Транзакция отменена.');
      }

      final planningUpdate = await _bridge.query('''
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
        'oldExamId': expectedOldPlanningExamId,
        'newExamId': newExamId,
      });
      final planningAffected = planningUpdate
          .where((row) => row.containsKey('AFFECTED_ROWS'))
          .toList(growable: false);
      if (planningAffected.length != 1 ||
          asInt(planningAffected.single['AFFECTED_ROWS']) != 1) {
        throw StateError('Запись расписания не была синхронизирована. Транзакция отменена.');
      }

      final verificationRows = await _bridge.query('''
        SELECT
          P.PL_EXAM_ID AS PLANNING_EXAM_ID,
          D.PL_EXAM_ID AS REFERRAL_EXAM_ID,
          CASE
            WHEN CONVERT(nvarchar(max), D.DESCRIPTION) =
                 CONVERT(nvarchar(max), @newExamName)
            THEN 1 ELSE 0
          END
            AS REFERRAL_DESCRIPTION_MATCH,
          CONVERT(varchar(max), CONVERT(varbinary(max), D.DESCRIPTION), 2)
            AS REFERRAL_DESCRIPTION_HEX
        FROM PLANNING P
        INNER JOIN PATDIREC D
          ON D.PLANNING_ID = P.PLANNING_ID
          OR D.PLANNING_CR_ID = P.PLANNING_ID
        WHERE P.PLANNING_ID = @planningId
          AND D.PATDIREC_ID = @referralId
      ''', parameters: {
        'planningId': planningId,
        'referralId': referralId,
        'newExamName': newExamName,
      });
      final verified = verificationRows.length == 1
          ? verificationRows.single
          : <String, Object?>{};
      final verifiedPlanningExamId = asInt(verified['PLANNING_EXAM_ID']);
      final verifiedReferralExamId = asInt(verified['REFERRAL_EXAM_ID']);
      final descriptionMatches =
          asInt(verified['REFERRAL_DESCRIPTION_MATCH']) == 1;
      final descriptionHex =
          verified['REFERRAL_DESCRIPTION_HEX']?.toString() ?? 'NULL';
      if (verificationRows.length != 1 ||
          verifiedPlanningExamId != newExamId ||
          verifiedReferralExamId != newExamId ||
          !descriptionMatches) {
        throw StateError(
          'Проверка после UPDATE не совпала. '
          'Ожидалось: PLANNING.PL_EXAM_ID=$newExamId, '
          'PATDIREC.PL_EXAM_ID=$newExamId, '
          'PATDIREC.DESCRIPTION="$newExamName". '
          'Получено: строк проверки=${verificationRows.length}, '
          'PLANNING.PL_EXAM_ID=$verifiedPlanningExamId, '
          'PATDIREC.PL_EXAM_ID=$verifiedReferralExamId, '
          'PATDIREC.DESCRIPTION совпадает на стороне SQL Server=$descriptionMatches, '
          'PATDIREC.DESCRIPTION HEX=$descriptionHex. '
          'Транзакция отменена.',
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
