import 'package:flutter_test/flutter_test.dart';
import 'package:planning_type_switcher/src/database/sql_server_bridge_client.dart';
import 'package:planning_type_switcher/src/planning/planning_repository.dart';

class _FakeBridge implements SqlServerBridge {
  _FakeBridge({
    this.currentPlanningExamId = 10,
    this.currentReferralExamId = 10,
    this.eligibleExamIds = const [20],
    this.backupRows = 1,
    this.referralUpdatedRows = 1,
    this.planningUpdatedRows = 1,
    this.verifiedReferralExamId = 20,
    this.verifiedPlanningExamId = 20,
    this.verifiedReferralDescription = 'Exam 20',
    this.referralCount = 1,
    this.failBegin = false,
    this.failReferralBackup = false,
    this.failPlanningBackup = false,
  });

  final int? currentPlanningExamId;
  final int? currentReferralExamId;
  final List<int> eligibleExamIds;
  final int backupRows;
  final int referralUpdatedRows;
  final int planningUpdatedRows;
  final int? verifiedReferralExamId;
  final int? verifiedPlanningExamId;
  final String verifiedReferralDescription;
  final int referralCount;
  final bool failBegin;
  final bool failReferralBackup;
  final bool failPlanningBackup;
  final List<String> statements = [];
  bool transactionOpen = false;
  bool committed = false;
  bool rolledBack = false;

  @override
  Future<void> beginTransaction() async {
    if (failBegin) throw StateError('begin failed');
    transactionOpen = true;
    statements.add('BEGIN');
  }

  @override
  Future<void> commitTransaction() async {
    statements.add('COMMIT');
    committed = true;
    transactionOpen = false;
  }

  @override
  Future<void> rollbackTransaction() async {
    statements.add('ROLLBACK');
    rolledBack = true;
    transactionOpen = false;
  }

  @override
  Future<List<Map<String, Object?>>> query(
    String sql, {
    Map<String, Object?> parameters = const {},
  }) async {
    statements.add(sql);
    if (sql.contains('FROM PLANNING WITH (UPDLOCK, HOLDLOCK)')) {
      return [
        {
          'PLANNING_ID': 123,
          'PL_SUBJ_ID': 5,
          'PATIENTS_ID': 77,
          'PL_EXAM_ID': currentPlanningExamId,
        },
      ];
    }
    if (sql.contains('FROM PATDIREC WITH (UPDLOCK, HOLDLOCK)')) {
      return List.generate(referralCount, (index) => {
        'PATDIREC_ID': 456 + index,
        'PLANNING_ID': null,
        'PLANNING_CR_ID': 123,
        'PATIENTS_ID': 77,
        'PL_EXAM_ID': currentReferralExamId,
      });
    }
    // Handle the UPDATE and verification statements before the generic
    // PL_EXAM lookup: both now contain "FROM PL_EXAM E" subqueries/joins.
    if (sql.contains('FROM PL_EXAM E')) {
      return eligibleExamIds
          .map((id) => <String, Object?>{
                'PL_EXAM_ID': id,
                'NAME': 'Exam $id',
                'DUREE': 30,
                'EXAM_ORDER': id,
              })
          .toList(growable: false);
    }
    if (sql.contains('BACKUP_SCHEMA_OK')) {
      return [{'BACKUP_SCHEMA': 'dbo', 'BACKUP_SCHEMA_OK': 1}];
    }
    if (sql.contains('INSERT INTO') && sql.contains('MYMED_PATDIREC_BACKUP')) {
      if (failReferralBackup) throw StateError('referral backup failed');
      return [{'AFFECTED_ROWS': backupRows}];
    }
    if (sql.contains('INSERT INTO') && sql.contains('MYMED_PLANNING_BACKUP')) {
      if (failPlanningBackup) throw StateError('planning backup failed');
      return [{'AFFECTED_ROWS': backupRows}];
    }
    if (sql.contains('UPDATE PATDIREC')) {
      expect(parameters.containsKey('newExamName'), isFalse);
      expect(sql, contains('SELECT E.NAME'));
      return [{'AFFECTED_ROWS': referralUpdatedRows}];
    }
    if (sql.contains('UPDATE PLANNING')) {
      return [{'AFFECTED_ROWS': planningUpdatedRows}];
    }
    if (sql.contains('REFERRAL_EXAM_ID')) {
      const expectedDescription = 'Exam 20';
      return [{
        'REFERRAL_EXAM_ID': verifiedReferralExamId,
        'PLANNING_EXAM_ID': verifiedPlanningExamId,
        // SQL Server string equality ignores trailing spaces for these values.
        'REFERRAL_DESCRIPTION_MATCH':
            verifiedReferralDescription.trimRight() == expectedDescription.trimRight() ? 1 : 0,
      }];
    }
    throw StateError('Unexpected SQL in test: $sql');
  }
}

String referralUpdateSql(List<String> statements) =>
    statements.firstWhere((sql) => sql.contains('UPDATE PATDIREC'));

void main() {
  group('PlanningRepository.saveExamType', () {
    Future<void> save(_FakeBridge bridge) => PlanningRepository(bridge).saveExamType(
      planningId: 123,
      referralId: 456,
      expectedOldExamId: 10,
      expectedOldPlanningExamId: 10,
      newExamId: 20,
    );

    test('backs up both rows, updates both IDs, verifies and commits', () async {
      final bridge = _FakeBridge();

      await save(bridge);

      expect(bridge.committed, isTrue);
      expect(bridge.rolledBack, isFalse);
      expect(bridge.statements.first, 'BEGIN');
      expect(bridge.statements.last, 'COMMIT');
      final referralBackup = bridge.statements.indexWhere(
        (sql) => sql.contains('INSERT INTO') && sql.contains('MYMED_PATDIREC_BACKUP'),
      );
      final planningBackup = bridge.statements.indexWhere(
        (sql) => sql.contains('INSERT INTO') && sql.contains('MYMED_PLANNING_BACKUP'),
      );
      final referralUpdate = bridge.statements.indexWhere((sql) => sql.contains('UPDATE PATDIREC'));
      final planningUpdate = bridge.statements.indexWhere((sql) => sql.contains('UPDATE PLANNING'));
      final verify = bridge.statements.indexWhere((sql) => sql.contains('REFERRAL_EXAM_ID'));
      expect(referralBackup, greaterThan(0));
      expect(planningBackup, greaterThan(referralBackup));
      expect(referralUpdate, greaterThan(planningBackup));
      expect(planningUpdate, greaterThan(referralUpdate));
      expect(verify, greaterThan(planningUpdate));
      expect(bridge.statements.where((sql) => sql.contains('CROSS JOIN')).length, 2);
      final referralLookup = bridge.statements.firstWhere(
        (sql) => sql.contains('FROM PATDIREC WITH (UPDLOCK, HOLDLOCK)'),
      );
      expect(referralLookup, contains('PLANNING_CR_ID = @planningId'));
      expect(referralUpdateSql(bridge.statements), contains('PLANNING_CR_ID = @planningId'));
      expect(referralUpdateSql(bridge.statements), contains('DESCRIPTION = CONVERT(VARCHAR(MAX)'));
      expect(referralUpdateSql(bridge.statements), contains('SELECT E.NAME'));
      expect(referralUpdateSql(bridge.statements), isNot(contains('@newExamName')));
      final verification = bridge.statements.firstWhere((sql) => sql.contains('REFERRAL_EXAM_ID'));
      expect(verification, contains('D.PLANNING_CR_ID = P.PLANNING_ID'));
      expect(verification, contains('CONVERT(nvarchar(max), E.NAME)'));
      expect(verification, contains('INNER JOIN PL_EXAM E'));
    });

    test('accepts a fixed-width referral description with trailing spaces', () async {
      final bridge = _FakeBridge(verifiedReferralDescription: 'Exam 20   ');

      await save(bridge);

      expect(bridge.committed, isTrue);
      expect(bridge.rolledBack, isFalse);
    });

    test('attempts rollback if transaction startup reports an error', () async {
      final bridge = _FakeBridge(failBegin: true);
      await expectLater(save(bridge), throwsStateError);
      expect(bridge.rolledBack, isTrue);
      expect(bridge.committed, isFalse);
    });

    test('does not proceed without exactly one linked referral document', () async {
      final bridge = _FakeBridge(referralCount: 0);
      await expectLater(save(bridge), throwsStateError);
      expect(bridge.rolledBack, isTrue);
      expect(bridge.statements.any((sql) => sql.contains('MYMED_PATDIREC_BACKUP')), isFalse);
    });

    test('does not proceed when more than one referral document is linked', () async {
      final bridge = _FakeBridge(referralCount: 2);
      await expectLater(save(bridge), throwsStateError);
      expect(bridge.rolledBack, isTrue);
      expect(bridge.statements.any((sql) => sql.contains('MYMED_PATDIREC_BACKUP')), isFalse);
    });

    test('rolls back if the referral backup cannot be created', () async {
      final bridge = _FakeBridge(failReferralBackup: true);
      await expectLater(save(bridge), throwsStateError);
      expect(bridge.rolledBack, isTrue);
      expect(bridge.statements.any((sql) => sql.contains('UPDATE PATDIREC')), isFalse);
      expect(bridge.statements.any((sql) => sql.contains('UPDATE PLANNING')), isFalse);
    });

    test('rolls back if a backup insert does not preserve exactly one row', () async {
      final bridge = _FakeBridge(backupRows: 0);
      await expectLater(save(bridge), throwsStateError);
      expect(bridge.rolledBack, isTrue);
      expect(bridge.statements.any((sql) => sql.contains('UPDATE PATDIREC')), isFalse);
      expect(bridge.statements.any((sql) => sql.contains('UPDATE PLANNING')), isFalse);
    });

    test('rolls back if the second backup cannot be created', () async {
      final bridge = _FakeBridge(failPlanningBackup: true);
      await expectLater(save(bridge), throwsStateError);
      expect(bridge.rolledBack, isTrue);
      expect(bridge.statements.any((sql) => sql.contains('UPDATE PATDIREC')), isFalse);
      expect(bridge.statements.any((sql) => sql.contains('UPDATE PLANNING')), isFalse);
    });

    test('rolls back if the planning row changed since the window was loaded', () async {
      final bridge = _FakeBridge(currentPlanningExamId: 11);
      await expectLater(save(bridge), throwsStateError);
      expect(bridge.rolledBack, isTrue);
      expect(bridge.statements.any((sql) => sql.contains('MYMED_PATDIREC_BACKUP')), isFalse);
    });

    test('rolls back if the referral document changed since the window was loaded', () async {
      final bridge = _FakeBridge(currentReferralExamId: 11);
      await expectLater(save(bridge), throwsStateError);
      expect(bridge.rolledBack, isTrue);
      expect(bridge.statements.any((sql) => sql.contains('MYMED_PATDIREC_BACKUP')), isFalse);
    });

    test('rolls back if the selected exam type is no longer eligible', () async {
      final bridge = _FakeBridge(eligibleExamIds: const [30]);
      await expectLater(save(bridge), throwsStateError);
      expect(bridge.rolledBack, isTrue);
      expect(bridge.statements.any((sql) => sql.contains('INSERT INTO')), isFalse);
    });

    test('rolls back if either update affects anything other than one row', () async {
      final bridge = _FakeBridge(referralUpdatedRows: 0);
      await expectLater(save(bridge), throwsStateError);
      expect(bridge.rolledBack, isTrue);
      expect(bridge.committed, isFalse);
    });

    test('rolls back if the planning update does not affect exactly one row', () async {
      final bridge = _FakeBridge(planningUpdatedRows: 0);
      await expectLater(save(bridge), throwsStateError);
      expect(bridge.rolledBack, isTrue);
      expect(bridge.committed, isFalse);
    });

    test('verification query compares description on SQL Server without binary conversion', () async {
      final bridge = _FakeBridge();
      await save(bridge);
      final verifySql = bridge.statements.firstWhere(
        (sql) => sql.contains('REFERRAL_EXAM_ID'),
      );
      expect(verifySql, contains('CONVERT(nvarchar(max), D.DESCRIPTION)'));
      expect(verifySql, contains('CONVERT(nvarchar(max), E.NAME)'));
      expect(verifySql, isNot(contains('@newExamName')));
      expect(verifySql, isNot(contains('varbinary')));
      expect(bridge.committed, isTrue);
    });

    test('rolls back if read-back does not confirm the referral description', () async {
      final bridge = _FakeBridge(verifiedReferralDescription: 'Old name');
      await expectLater(save(bridge), throwsStateError);
      expect(bridge.rolledBack, isTrue);
      expect(bridge.committed, isFalse);
    });

    test('rolls back if read-back does not confirm the referral ID', () async {
      final bridge = _FakeBridge(verifiedReferralExamId: 10);
      await expectLater(save(bridge), throwsStateError);
      expect(bridge.rolledBack, isTrue);
      expect(bridge.committed, isFalse);
    });

    test('rolls back if read-back does not confirm both new IDs', () async {
      final bridge = _FakeBridge(verifiedPlanningExamId: 10);
      await expectLater(save(bridge), throwsStateError);
      expect(bridge.rolledBack, isTrue);
      expect(bridge.committed, isFalse);
    });
  });
}
