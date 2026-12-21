// QuestionRepository sampling: the spread guarantee that a fixed-size
// window alone cannot give (a rare chapter must stay reachable).

import 'dart:convert';

import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:study_companion/data/db/app_database.dart';
import 'package:study_companion/data/repositories/question_repository.dart';
import 'package:study_companion/feature/practice/question_pack_loader.dart';

import '../feature/practice/practice_fixtures.dart';

Map<String, Object?> _q(
  String id,
  String subject,
  String chapter, {
  String exam = 'JEE_MAIN',
  int examMask = 3,
}) => {
  'id': id,
  'exam': exam,
  'examMask': examMask,
  'subject': subject,
  'chapterId': chapter,
  'topicId': 'topic-$chapter',
  'type': 'MCQ_SINGLE',
  'difficulty': 2,
  'stemJson': {'text': 'stem $id'},
  'optionsJson': [
    {'key': 'A', 'text': 'a'},
    {'key': 'B', 'text': 'b'},
    {'key': 'C', 'text': 'c'},
    {'key': 'D', 'text': 'd'},
  ],
  'answerJson': {'correct': 'A'},
  'solutionJson': {
    'steps': ['step'],
  },
  'explanation': 'Because of the stem.',
  'tagsJson': <String>[],
  'source': 'original',
};

/// 40 physics rows in one chapter, a single row in another, one maths row.
String _lopsidedPack() => jsonEncode({
  'pack_id': 'spread_v1',
  'version': 1,
  'questions': [
    for (var i = 0; i < 40; i++) _q('phy_big_$i', 'PHYSICS', 'P-11-02'),
    _q('phy_rare_1', 'PHYSICS', 'P-11-07'),
    _q('math_1', 'MATHEMATICS', 'M-12-04'),
  ],
});

void main() {
  test('spread sampling keeps a rare chapter reachable', () async {
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    final repo = QuestionRepository(db);
    await ensureBundledQuestionsLoaded(
      repo,
      loader: QuestionPackLoader(
        repository: repo,
        bundle: FakePackBundle(content: _lopsidedPack()),
      ),
    );

    // A window of 5 cannot show the 1-row chapter by chance reliably; the
    // spread sampler must add it anyway.
    final rows = await repo.sampleQuestionsSpread(
      limit: 5,
      seed: 3,
      subject: 'PHYSICS',
    );
    final chapters = rows.map((row) => row.chapterId).toSet();
    expect(chapters, containsAll(<String>['P-11-02', 'P-11-07']));
    // The top-up adds, it never replaces the window (the window itself may
    // already hold the rare row, so only a lower bound is guaranteed).
    expect(
      rows.where((row) => row.chapterId == 'P-11-02').length,
      greaterThanOrEqualTo(4),
    );

    // No filter: the maths chapter is topped up too.
    final all = await repo.sampleQuestionsSpread(limit: 5, seed: 3);
    expect(
      all.map((row) => row.chapterId).toSet(),
      containsAll(<String>['P-11-02', 'P-11-07', 'M-12-04']),
    );
  });

  test('the exam filter follows the mask, not only the tag', () async {
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    final repo = QuestionRepository(db);
    await ensureBundledQuestionsLoaded(
      repo,
      loader: QuestionPackLoader(
        repository: repo,
        bundle: FakePackBundle(
          content: jsonEncode({
            'pack_id': 'mask_v1',
            'version': 1,
            'questions': [
              // Tagged Main, valid for Main AND Advanced.
              _q('both', 'PHYSICS', 'P-1', exam: 'JEE_MAIN', examMask: 3),
              // Tagged NEET only.
              _q('neet_only', 'PHYSICS', 'P-1', exam: 'NEET', examMask: 4),
            ],
          }),
        ),
      ),
    );

    final advanced = await repo.sampleQuestions(
      limit: 10,
      exams: const <String>{'JEE_ADV'},
    );
    expect(advanced.map((row) => row.id), contains('both'));
    expect(advanced.map((row) => row.id), isNot(contains('neet_only')));

    final neet = await repo.sampleQuestions(
      limit: 10,
      exams: const <String>{'NEET'},
    );
    expect(neet.map((row) => row.id), <String>['neet_only']);

    // The list filter follows the same rule as sampling: the mask is
    // canonical, so a Main-tagged question valid for Advanced is listed
    // under Advanced (r101 panel).
    final listed = await repo.listQuestions(exam: 'JEE_ADV', limit: 10);
    expect(listed.map((row) => row.id), contains('both'));
    expect(listed.map((row) => row.id), isNot(contains('neet_only')));

    // An unknown tag keeps the plain tag filter.
    final byTag = await repo.sampleQuestions(
      limit: 10,
      exams: const <String>{'JEE_MAIN'},
    );
    expect(byTag.map((row) => row.id), contains('both'));
  });

  test('attemptsSince windows the digest rows by time', () async {
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    final repo = QuestionRepository(db);
    Future<void> row(
      String id,
      String subject,
      DateTime at, {
      bool correct = true,
      bool partial = false,
    }) async {
      await db
          .into(db.questionAttempts)
          .insert(
            QuestionAttemptsCompanion.insert(
              questionId: id,
              subject: subject,
              chapterId: 'phy-01',
              type: 'MCQ_SINGLE',
              difficulty: 2,
              correct: correct,
              score: Value(correct ? 1.0 : 0.5),
              partialCredit: Value(partial),
              timeSpentMs: const Value(1000),
              mode: const Value('practice'),
              createdAt: at,
            ),
          );
    }

    final since = DateTime.utc(2026, 12, 14);
    await row('old', 'PHYSICS', DateTime.utc(2026, 12, 1));
    await row('new', 'CHEMISTRY', DateTime.utc(2026, 12, 15));
    await row(
      'partial',
      'CHEMISTRY',
      DateTime.utc(2026, 12, 16),
      correct: false,
      partial: true,
    );

    final rows = await repo.attemptsSince(since);
    expect(rows, hasLength(2));
    expect(rows.map((row) => row.subject), everyElement('CHEMISTRY'));
    expect(rows.map((row) => row.correct), <bool>[true, false]);
    expect(rows.map((row) => row.partial), <bool>[false, true]);
  });

  test('the ledger probe survives a multi-row ledger', () async {
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    final repo = QuestionRepository(db);
    expect(await repo.hasPackQuestions(), isFalse);
    await repo.recordPackQuestions('pack_a', ['q1', 'q2']);
    // drift's getSingleOrNull throws on two rows; the caller swallowed the
    // error and the backfill guard stayed off (r98 panel).
    expect(await repo.hasPackQuestions(), isTrue);
  });

  test(
    'subject counts come back in one grouped query that honours the mask',
    () async {
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      final repo = QuestionRepository(db);
      await ensureBundledQuestionsLoaded(
        repo,
        loader: QuestionPackLoader(
          repository: repo,
          bundle: FakePackBundle(
            content: jsonEncode({
              'pack_id': 'count_v1',
              'version': 1,
              'questions': [
                // Main and Advanced.
                _q('p_both', 'PHYSICS', 'P-1', examMask: 3),
                // NEET only.
                _q('p_neet', 'PHYSICS', 'P-1', exam: 'NEET', examMask: 4),
                _q('m_main', 'MATHEMATICS', 'M-1', examMask: 1),
              ],
            }),
          ),
        ),
      );

      final all = await repo.countQuestionsBySubjectAndType();
      expect(all[('PHYSICS', 'MCQ_SINGLE')], 2);
      expect(all[('MATHEMATICS', 'MCQ_SINGLE')], 1);
      // Membership is the mask: the NEET-only row is not in a Main count.
      final main = await repo.countQuestionsBySubjectAndType(
        exams: {'JEE_MAIN'},
      );
      expect(main[('PHYSICS', 'MCQ_SINGLE')], 1);
      expect(main[('MATHEMATICS', 'MCQ_SINGLE')], 1);
      final neet = await repo.countQuestionsBySubjectAndType(exams: {'NEET'});
      expect(neet[('PHYSICS', 'MCQ_SINGLE')], 1);
      // A subject with no rows of a type is simply absent, never an error.
      expect(neet[('MATHEMATICS', 'MCQ_SINGLE')], isNull);

      // The same filter serves the same map from the session cache (r100
      // panel: the grouped scan took seconds on every sheet open)...
      expect(
        identical(await repo.countQuestionsBySubjectAndType(), all),
        isTrue,
      );
      // ...and a bank write clears it: the next count sees the new row.
      await QuestionPackLoader(
        repository: repo,
        bundle: FakePackBundle(
          content: jsonEncode({
            'pack_id': 'count_v1',
            'version': 1,
            'questions': [
              _q('p_both', 'PHYSICS', 'P-1', examMask: 3),
              _q('p_neet', 'PHYSICS', 'P-1', exam: 'NEET', examMask: 4),
              _q('m_main', 'MATHEMATICS', 'M-1', examMask: 1),
              _q('p_new', 'PHYSICS', 'P-1', examMask: 3),
            ],
          }),
        ),
      ).load();
      final after = await repo.countQuestionsBySubjectAndType();
      expect(after[('PHYSICS', 'MCQ_SINGLE')], 3);
    },
  );
}
