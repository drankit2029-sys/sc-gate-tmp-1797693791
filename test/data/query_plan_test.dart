// Query-plan guards for the 1M-scale claims in app_database.dart.
//
// Those claims live in comments ("19.5-27.6 s -> 46-100 ms"). This test
// captures the SQL the repositories actually run and asks SQLite for its
// plan, so an index dropped or reordered by a future schema edit fails here
// instead of on a student's phone at a million rows (r94 panel).
library;

import 'package:drift/drift.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:study_companion/data/db/app_database.dart';
import 'package:study_companion/data/repositories/question_repository.dart';
import 'package:study_companion/data/repositories/study_repository.dart';
import 'package:study_companion/feature/practice/question_pack_loader.dart';

import '../feature/practice/practice_fixtures.dart';

/// One prepared statement, with the arguments it was run with.
class _Captured {
  const _Captured(this.sql, this.args);

  final String sql;
  final List<Object?> args;
}

/// Records every statement the database prepares.
class _Capture extends QueryInterceptor {
  final List<_Captured> selects = <_Captured>[];

  @override
  Future<List<Map<String, Object?>>> runSelect(
    QueryExecutor executor,
    String statement,
    List<Object?> args,
  ) {
    selects.add(_Captured(statement, args));
    return super.runSelect(executor, statement, args);
  }
}

void main() {
  late AppDatabase db;
  late _Capture capture;

  setUp(() {
    capture = _Capture();
    db = AppDatabase(NativeDatabase.memory().interceptWith(capture));
  });

  tearDown(() => db.close());

  Future<String> plan(_Captured statement) async {
    // Through the executor: the captured args are already in the shape
    // SQLite binds, so the plan is for exactly the statement the app ran.
    final rows = await db.executor.runSelect(
      'EXPLAIN QUERY PLAN ${statement.sql}',
      statement.args,
    );
    return rows.map((row) => row['detail']).join('\n');
  }

  _Captured lastWhere(List<_Captured> sql, String fragment) => sql.lastWhere(
    // The plan() calls themselves run EXPLAIN statements through the same
    // capture: never match those.
    (statement) =>
        statement.sql.contains(fragment) &&
        !statement.sql.trimLeft().startsWith('EXPLAIN'),
  );

  test('the sampler walks the covering random-key index', () async {
    final questions = QuestionRepository(db);
    // A few rows so the slice query runs (an empty bank returns early).
    await QuestionPackLoader(
      repository: questions,
      assetPaths: const ['assets/question_bank/seed_questions.json'],
      bundle: FakePackBundle(),
    ).load();

    await questions.sampleQuestions(limit: 1);

    final planText = await plan(lastWhere(capture.selects, 'random_key'));
    expect(planText, contains('idx_questions_status_random_key_id'));
  });

  test('every filter chip stays inside its covering index', () async {
    final questions = QuestionRepository(db);
    await QuestionPackLoader(
      repository: questions,
      assetPaths: const ['assets/question_bank/seed_questions.json'],
      bundle: FakePackBundle(),
    ).load();

    Future<String> planFor(Future<void> Function() query) async {
      await query();
      return plan(lastWhere(capture.selects, 'random_key'));
    }

    // Each chip must lead its own covering index: a filter column outside
    // the chosen index was a full bank scan at 1M rows (r97 panel).
    expect(
      await planFor(
        () => questions.sampleQuestions(limit: 1, types: {'MCQ_SINGLE'}),
      ),
      contains('idx_questions_status_type'),
    );
    expect(
      await planFor(
        () => questions.sampleQuestions(limit: 1, difficulties: {2}),
      ),
      contains('idx_questions_status_difficulty'),
    );
    expect(
      await planFor(
        () => questions.sampleQuestions(limit: 1, topicIds: {'kinematics'}),
      ),
      contains('idx_questions_status_topic'),
    );
    // The exam filter is an IN list over mask values, so the mask index can
    // serve it (a bitwise AND could not). Asserted on the COUNT: the ordered
    // slice may legitimately keep the order-by index on a small table.
    await questions.sampleQuestions(limit: 1, exams: {'JEE_MAIN'});
    final examPlan = await plan(
      capture.selects.lastWhere(
        (statement) =>
            statement.sql.contains('exam_mask') &&
            statement.sql.contains('COUNT'),
      ),
    );
    // Either mask-leading covering index serves it; what matters is that
    // the filter never falls back to a full bank scan (r98 panel: the new
    // combined index is chosen first on some planners). Parsed from the
    // plan, not substring-matched: contains('idx_questions_status_exam')
    // also passed for idx_questions_status_exam_type (r106 critic).
    final examIndex = RegExp(r'USING (?:COVERING )?INDEX (\w+)')
        .firstMatch(examPlan)
        ?.group(1);
    expect(examIndex, startsWith('idx_questions_status_exam'));
    expect(examPlan, isNot(contains('SCAN questions')));
  });

  test('the subject/type tally stays inside its covering index', () async {
    final questions = QuestionRepository(db);
    await QuestionPackLoader(
      repository: questions,
      assetPaths: const ['assets/question_bank/seed_questions.json'],
      bundle: FakePackBundle(),
    ).load();

    await questions.countQuestionsBySubjectAndType();

    final planText = await plan(lastWhere(capture.selects, 'GROUP BY'));
    // Without the covering index the planner used
    // idx_questions_status_subject_exam and did a table lookup per row for
    // `type` (r100 panel: 7.8 s at 1M rows, 1.3 s with this index).
    expect(
      planText,
      contains('idx_questions_status_subject_type'),
      reason: planText,
    );
  });

  test(
    'the new-card allowance probes instead of scanning every review',
    () async {
      await CardRepository(db).introducedSince(DateTime.utc(2026, 1, 1));

      final planText = await plan(lastWhere(capture.selects, 'earlier'));
      // The outer slice reads only recent reviews; the inner probe is a point
      // lookup on the covering index.
      expect(planText, contains('idx_reviews_reviewed_at'), reason: planText);
      expect(planText, contains('idx_reviews_card_reviewed'), reason: planText);
    },
  );

  test('the new-card queue and cause tally use their v19 indexes', () async {
    final cards = CardRepository(db);
    // A realistic table: mostly scheduled cards. The queue must read the
    // due_at IS NULL group in created_at order from the index instead of
    // walking every older scheduled card and sorting what it finds.
    await db.batch((batch) {
      batch.insertAll(db.cards, [
        for (var i = 0; i < 300; i++)
          CardsCompanion.insert(
            front: 'scheduled $i',
            back: 'b',
            cardType: 'mistake',
            cause: const Value('R'),
            dueAt: Value(DateTime(2026, 1, 1).add(Duration(days: i))),
            createdAt: DateTime(2025, 1, 1).add(Duration(hours: i)),
            updatedAt: DateTime(2025, 1, 1),
          ),
      ]);
    });
    for (var i = 0; i < 3; i++) {
      await cards.insertCard(front: 'f$i', back: 'b', cause: 'R');
    }

    await cards.watchReviewQueue(DateTime.now()).first;
    // Matched by shape: drift quotes the column, so 'due_at IS NULL' is
    // '"due_at" IS NULL' in the emitted SQL.
    final newCardStatement = capture.selects.lastWhere(
      (statement) =>
          !statement.sql.trimLeft().startsWith('EXPLAIN') &&
          statement.sql.contains('due_at') &&
          statement.sql.contains('IS NULL') &&
          statement.sql.contains('created_at'),
    );
    final newCardPlan = await plan(newCardStatement);
    expect(newCardPlan, contains('idx_cards_new_queue'), reason: newCardPlan);
    // The index exists to drop the sort: due_at IS NULL is an equality on the
    // leading column and created_at follows in order.
    expect(
      newCardPlan,
      isNot(contains('TEMP B-TREE FOR ORDER BY')),
      reason: newCardPlan,
    );

    await cards.watchCauseCounts().first;
    final causeStatement = capture.selects.lastWhere(
      (statement) =>
          !statement.sql.trimLeft().startsWith('EXPLAIN') &&
          statement.sql.contains('GROUP BY') &&
          statement.sql.contains('cause'),
    );
    final causePlan = await plan(causeStatement);
    // A covering scan of the cause index is the point: no table walk.
    expect(causePlan, contains('idx_cards_cause'));
  });
}
