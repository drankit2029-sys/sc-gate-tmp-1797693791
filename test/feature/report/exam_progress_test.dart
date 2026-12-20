/// Exam progress aggregation: bucket mapping, real counts, honest gaps.
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:study_companion/core/report/history_rows.dart';
import 'package:study_companion/feature/report/exam_progress.dart';

PracticeHistoryRow _attempt({
  String? exam,
  String subject = 'PHYSICS',
  String chapterId = 'P-11-02',
  bool correct = true,
  double score = 1,
  bool partialCredit = false,
  int timeSpentMs = 0,
  DateTime? createdAt,
}) => (
  exam: exam,
  subject: subject,
  chapterId: chapterId,
  correct: correct,
  score: score,
  partialCredit: partialCredit,
  timeSpentMs: timeSpentMs,
  createdAt: createdAt ?? DateTime.utc(2026, 1, 1),
);

MockHistoryRow _mock({
  int id = 1,
  String examConfig = 'neet-2025/26',
  double? rawScore,
  double maxScore = 720,
  DateTime? startedAt,
}) => (
  id: id,
  examConfig: examConfig,
  rawScore: rawScore,
  maxScore: maxScore,
  startedAt: startedAt ?? DateTime.utc(2026, 1, 1),
);

ExamProgress _bucket(ExamProgressReport report, ExamBucket bucket) =>
    report.exams.firstWhere((exam) => exam.bucket == bucket);

void main() {
  test('stored exam labels map across both vocabularies', () {
    expect(examBucketFor('NEET'), ExamBucket.neet);
    expect(examBucketFor('neet-2025/26'), ExamBucket.neet);
    expect(examBucketFor('JEE_MAIN'), ExamBucket.jeeMain);
    expect(examBucketFor('jee main'), ExamBucket.jeeMain);
    expect(examBucketFor('jee-main-2025/26'), ExamBucket.jeeMain);
    expect(examBucketFor('JEE_ADV'), ExamBucket.jeeAdvanced);
    expect(examBucketFor('JEE Advanced'), ExamBucket.jeeAdvanced);
    // No evidence or ambiguous evidence is never guessed into an exam.
    expect(examBucketFor(null), ExamBucket.other);
    expect(examBucketFor(''), ExamBucket.other);
    expect(examBucketFor('MIXED'), ExamBucket.other);
    expect(examBucketFor('JEE'), ExamBucket.other);
  });

  test('an empty history has four honest buckets and no invented values', () {
    final report = summarizeExamProgress(
      questionAttempts: const <PracticeHistoryRow>[],
      mockAttempts: const <MockHistoryRow>[],
    );
    expect(report.isEmpty, isTrue);
    expect(report.recorded, isEmpty);
    expect(report.exams.map((exam) => exam.bucket), ExamBucket.values);
    expect(() => report.exams.clear(), throwsUnsupportedError);
    for (final exam in report.exams) {
      expect(exam.attempted, 0);
      expect(exam.correct, 0);
      expect(exam.accuracy, isNull, reason: '0/0 is not 0%');
      expect(exam.averageTimePerQuestion, isNull);
      expect(exam.wrongBySubject, isEmpty);
      expect(exam.weakestChapters, isEmpty);
      expect(exam.mockCount, 0);
      expect(exam.bestMock, isNull);
      expect(exam.hasData, isFalse);
    }
  });

  test('practice rows count per exam; null and unknown tags go to Other', () {
    final report = summarizeExamProgress(
      questionAttempts: [
        _attempt(exam: 'NEET'),
        _attempt(exam: 'NEET', correct: false),
        _attempt(exam: 'JEE_MAIN'),
        _attempt(exam: 'JEE_ADV'),
        _attempt(exam: 'MIXED', correct: false),
        _attempt(exam: null),
      ],
      mockAttempts: const <MockHistoryRow>[],
    );

    final neet = _bucket(report, ExamBucket.neet);
    expect(neet.attempted, 2);
    expect(neet.correct, 1);
    expect(neet.accuracy, 0.5);
    expect(_bucket(report, ExamBucket.jeeMain).accuracy, 1);
    expect(_bucket(report, ExamBucket.jeeAdvanced).accuracy, 1);

    final other = _bucket(report, ExamBucket.other);
    expect(other.attempted, 2);
    expect(other.correct, 1);
    expect(other.accuracy, 0.5);
    expect(report.recorded, hasLength(4));
  });

  test('average time uses only rows that recorded a positive time', () {
    final report = summarizeExamProgress(
      questionAttempts: [
        _attempt(exam: 'NEET', timeSpentMs: 1000),
        _attempt(exam: 'NEET', timeSpentMs: 2001),
        // The column default: no timing captured, so it must not drag the
        // mean toward zero.
        _attempt(exam: 'NEET', timeSpentMs: 0),
        _attempt(exam: 'JEE_MAIN', timeSpentMs: 0),
      ],
      mockAttempts: const <MockHistoryRow>[],
    );

    expect(
      _bucket(report, ExamBucket.neet).averageTimePerQuestion,
      const Duration(milliseconds: 1501),
    );
    expect(_bucket(report, ExamBucket.jeeMain).averageTimePerQuestion, isNull);
  });

  test('wrong tallies are weakest-first and skip unidentifiable chapters', () {
    final report = summarizeExamProgress(
      questionAttempts: [
        _attempt(
          exam: 'NEET',
          subject: 'PHYSICS',
          chapterId: 'P-1',
          correct: false,
        ),
        _attempt(
          exam: 'NEET',
          subject: 'CHEMISTRY',
          chapterId: 'P-1',
          correct: false,
        ),
        _attempt(
          exam: 'NEET',
          subject: 'PHYSICS',
          chapterId: 'P-2',
          correct: false,
        ),
        // A wrong row with no chapter still counts as a wrong subject.
        _attempt(
          exam: 'NEET',
          subject: 'ZOOLOGY',
          chapterId: '',
          correct: false,
        ),
        _attempt(exam: 'NEET'),
      ],
      mockAttempts: const <MockHistoryRow>[],
    );

    final neet = _bucket(report, ExamBucket.neet);
    expect(neet.attempted, 5);
    expect(neet.correct, 1);
    // Count descending, then name.
    expect(neet.wrongBySubject.keys, <String>[
      'PHYSICS',
      'CHEMISTRY',
      'ZOOLOGY',
    ]);
    expect(neet.wrongBySubject['PHYSICS'], 2);
    // The two wrong in P-1 beat the one in P-2; '' is not a chapter.
    expect(neet.weakestChapters.keys, <String>['P-1', 'P-2']);
    expect(neet.weakestChapters['P-1'], 2);
    expect(() => neet.weakestChapters['X'] = 1, throwsUnsupportedError);
    expect(() => neet.wrongBySubject['X'] = 1, throwsUnsupportedError);
  });

  test('mocks are counted even unfinished; best compares fractions', () {
    final report = summarizeExamProgress(
      questionAttempts: const <PracticeHistoryRow>[],
      mockAttempts: [
        // Higher raw score, worse paper.
        _mock(id: 1, rawScore: 500, maxScore: 720),
        // Lower raw score, better paper: it must win.
        _mock(id: 2, rawScore: 30, maxScore: 40),
        // Unfinished: counted, never the best.
        _mock(id: 3),
        // Zero maximum is not a comparable result.
        _mock(id: 4, rawScore: 100, maxScore: 0),
      ],
    );

    final neet = _bucket(report, ExamBucket.neet);
    expect(neet.mockCount, 4);
    expect(neet.attempted, 0);
    expect(neet.bestMock?.score, 30);
    expect(neet.bestMock?.maxScore, 40);
    expect(neet.bestMock?.fraction, 0.75);
    expect(neet.hasData, isTrue);
  });

  test('the trend keeps the last scored mocks in id order', () {
    final report = summarizeExamProgress(
      questionAttempts: const <PracticeHistoryRow>[],
      mockAttempts: [
        for (var id = 10; id >= 1; id--)
          _mock(id: id, rawScore: id.toDouble(), maxScore: 10),
        // Unfinished: no trend point.
        _mock(id: 20),
      ],
    );

    final neet = _bucket(report, ExamBucket.neet);
    expect(neet.recentMocks, hasLength(recentMockWindow));
    // Oldest first, and only the last window of ids 1..10 survives.
    expect(
      <double>[for (final mock in neet.recentMocks) mock.score],
      <double>[3, 4, 5, 6, 7, 8, 9, 10],
    );
  });

  test('best mock tie-breaks on raw score, independent of input order', () {
    List<MockHistoryRow> rows() => [
      _mock(id: 1, examConfig: 'jee-main', rawScore: 100, maxScore: 200),
      // Same fraction, higher raw score: it must win.
      _mock(id: 2, examConfig: 'jee-main', rawScore: 150, maxScore: 300),
    ];

    for (final input in <List<MockHistoryRow>>[
      rows(),
      rows().reversed.toList(),
    ]) {
      final best = _bucket(
        summarizeExamProgress(
          questionAttempts: const <PracticeHistoryRow>[],
          mockAttempts: input,
        ),
        ExamBucket.jeeMain,
      ).bestMock;
      expect(best?.score, 150);
      expect(best?.maxScore, 300);
    }
  });

  test('mock configs map by prefix; unknown configs stay Other', () {
    final report = summarizeExamProgress(
      questionAttempts: const <PracticeHistoryRow>[],
      mockAttempts: [
        _mock(
          id: 1,
          examConfig: 'jee-main-2025/26',
          rawScore: 120,
          maxScore: 300,
        ),
        _mock(id: 2, examConfig: 'mystery-paper', rawScore: 10, maxScore: 20),
      ],
    );

    expect(_bucket(report, ExamBucket.jeeMain).mockCount, 1);
    expect(_bucket(report, ExamBucket.jeeMain).bestMock?.score, 120);
    expect(_bucket(report, ExamBucket.other).mockCount, 1);
    expect(_bucket(report, ExamBucket.neet).hasData, isFalse);
    expect(_bucket(report, ExamBucket.jeeAdvanced).hasData, isFalse);
    expect(report.recorded.map((exam) => exam.bucket), <ExamBucket>[
      ExamBucket.jeeMain,
      ExamBucket.other,
    ]);
    // A zero maximum has no comparable fraction.
    expect(const MockScore(score: 10, maxScore: 0).fraction, isNull);
  });

  test('a partially correct answer is neither correct nor wrong', () {
    final report = summarizeExamProgress(
      questionAttempts: [
        _attempt(
          exam: 'NEET',
          correct: false,
          score: 0.75,
          partialCredit: true,
        ),
        _attempt(exam: 'NEET', correct: false),
      ],
      mockAttempts: const <MockHistoryRow>[],
    );
    final neet = _bucket(report, ExamBucket.neet);
    // A 3-of-4 grid answer used to land in wrongBySubject and drag its
    // chapter into weakestChapters (r95 panel).
    expect(neet.attempted, 2);
    expect(neet.correct, 0);
    expect(neet.partial, 1);
    expect(neet.wrongBySubject, {'PHYSICS': 1});
    expect(neet.weakestChapters, hasLength(1));
  });
}
