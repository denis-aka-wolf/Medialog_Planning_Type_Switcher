import 'package:flutter_test/flutter_test.dart';
import 'package:planning_type_switcher/src/database/sql_server_bridge_client.dart';
import 'package:planning_type_switcher/src/planning/planning_repository.dart';

class _FakeBridge implements SqlServerBridge {
  _FakeBridge({
    this.currentExamId = 10,
    this.eligibleExamIds = const [20],
    this.backupRows = 1,
    this.updatedRows = 1,
    this.verifiedExamId = 20,
    this.failBegin = false,
  });

  final int? currentExamId;
  final List<int> eligibleExamIds;
  final int backupRows;
  final int updatedRows;
  final int? verifiedExamId;
  final bool failBegin;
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
          'PL_EXAM_ID': currentExamId,
        },
      ];
    }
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
    if (sql.contains('INSERT INTO') && sql.contains('MYMED_PLANNING_BACKUP')) {
      return [{'AFFECTED_ROWS': backupRows}];
    }
    if (sql.contains('UPDATE PLANNING')) {
      return [{'AFFECTED_ROWS': updatedRows}];
    }
    if (sql.contains('SELECT PL_EXAM_ID') && sql.contains('FROM PLANNING')) {
      return [{'PL_EXAM_ID': verifiedExamId}];
    }
    throw StateError('Unexpected SQL in test: $sql');
  }
}

void main() {
  group('PlanningRepository.saveExamType', () {
    test('attempts rollback if transaction startup reports an error', () async {
      final bridge = _FakeBridge(failBegin: true);

      await expectLater(
        PlanningRepository(bridge).saveExamType(
          planningId: 123,
          expectedOldExamId: 10,
          newExamId: 20,
        ),
        throwsStateError,
      );

      expect(bridge.rolledBack, isTrue);
      expect(bridge.committed, isFalse);
    });

    test('backs up, updates, verifies and commits in that order', () async {
      final bridge = _FakeBridge();

      await PlanningRepository(bridge).saveExamType(
        planningId: 123,
        expectedOldExamId: 10,
        newExamId: 20,
      );

      expect(bridge.committed, isTrue);
      expect(bridge.rolledBack, isFalse);
      expect(bridge.statements.first, 'BEGIN');
      expect(bridge.statements.last, 'COMMIT');
      final backupIndex = bridge.statements.indexWhere(
        (sql) => sql.contains('INSERT INTO') && sql.contains('MYMED_PLANNING_BACKUP'),
      );
      final updateIndex = bridge.statements.indexWhere(
        (sql) => sql.contains('UPDATE PLANNING'),
      );
      final verifyIndex = bridge.statements.indexWhere(
        (sql) => sql.contains('SELECT PL_EXAM_ID') && sql.contains('FROM PLANNING'),
      );
      expect(backupIndex, greaterThan(0));
      final eligibilitySql = bridge.statements.firstWhere(
        (sql) => sql.contains('FROM PL_EXAM E'),
      );
      expect(eligibilitySql, contains('E.REC_PLANNING = 1'));
      expect(eligibilitySql, contains('WITH (HOLDLOCK)'));
      expect(updateIndex, greaterThan(backupIndex));
      expect(verifyIndex, greaterThan(updateIndex));
      expect(
        bridge.statements.firstWhere((sql) => sql.contains('CROSS JOIN')),
        contains('TableHasIdentity'),
      );
    });

    test('does not update when the backup insert did not insert exactly one row', () async {
      final bridge = _FakeBridge(backupRows: 0);

      await expectLater(
        PlanningRepository(bridge).saveExamType(
          planningId: 123,
          expectedOldExamId: 10,
          newExamId: 20,
        ),
        throwsStateError,
      );

      expect(bridge.rolledBack, isTrue);
      expect(bridge.committed, isFalse);
      expect(bridge.statements.any((sql) => sql.contains('UPDATE PLANNING')), isFalse);
    });

    test('rolls back if the current value changed since the window was loaded', () async {
      final bridge = _FakeBridge(currentExamId: 11);

      await expectLater(
        PlanningRepository(bridge).saveExamType(
          planningId: 123,
          expectedOldExamId: 10,
          newExamId: 20,
        ),
        throwsStateError,
      );

      expect(bridge.rolledBack, isTrue);
      expect(bridge.statements.any((sql) => sql.contains('MYMED_PLANNING_BACKUP')), isFalse);
    });

    test('rolls back if the selected exam type is no longer eligible', () async {
      final bridge = _FakeBridge(eligibleExamIds: const [30]);

      await expectLater(
        PlanningRepository(bridge).saveExamType(
          planningId: 123,
          expectedOldExamId: 10,
          newExamId: 20,
        ),
        throwsStateError,
      );

      expect(bridge.rolledBack, isTrue);
      expect(bridge.statements.any((sql) => sql.contains('INSERT INTO') && sql.contains('MYMED_PLANNING_BACKUP')), isFalse);
    });

    test('rolls back if the update affects anything other than one row', () async {
      final bridge = _FakeBridge(updatedRows: 0);

      await expectLater(
        PlanningRepository(bridge).saveExamType(
          planningId: 123,
          expectedOldExamId: 10,
          newExamId: 20,
        ),
        throwsStateError,
      );

      expect(bridge.rolledBack, isTrue);
      expect(bridge.committed, isFalse);
    });

    test('rolls back if read-back does not confirm the requested exam type', () async {
      final bridge = _FakeBridge(verifiedExamId: 10);

      await expectLater(
        PlanningRepository(bridge).saveExamType(
          planningId: 123,
          expectedOldExamId: 10,
          newExamId: 20,
        ),
        throwsStateError,
      );

      expect(bridge.rolledBack, isTrue);
      expect(bridge.committed, isFalse);
    });
  });
}
