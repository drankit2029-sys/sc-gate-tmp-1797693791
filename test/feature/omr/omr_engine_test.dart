// Exact-total tests for the NEET OMR grading engine (M5a gate):
// all-correct = 720, all-wrong = -180, mixed +4/-1/0, the dropped-question
// NEET rule, unattempted = 0 and chapter-breakdown reconciliation.

import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:study_companion/core/import/paper_import.dart';
import 'package:study_companion/feature/omr/attempt_draft.dart';
import 'package:study_companion/feature/omr/omr_engine.dart';

PaperQuestion _mcq({
  required int key,
  String chapter = 'phy-chapter-1',
  String? subject,
  bool dropped = false,
}) {
  return PaperQuestion(
    correctKey: key,
    syllabusItemId: chapter,
    subject: subject,
    options: const <String>['A', 'B', 'C', 'D'],
    droppedOrMultiCorrect: dropped,
  );
}

/// A numeric question whose key is decimal text (JEE Advanced).
PaperQuestion _decimal({required String key}) {
  return PaperQuestion(
    correctKey: -1,
    correctKeyText: key,
    syllabusItemId: 'phy-chapter-1',
  );
}

PaperQuestion _multiMcq({
  required int key,
  required List<int> extraKeys,
  String chapter = 'phy-chapter-1',
}) {
  return PaperQuestion(
    correctKey: key,
    extraCorrectKeys: extraKeys,
    syllabusItemId: chapter,
    options: const <String>['A', 'B', 'C', 'D'],
  );
}

PaperImport _paper(List<PaperQuestion> questions) {
  return PaperImport(
    paperId: 'paper-1',
    sourceLabel: 'Mock',
    examConfig: ExamConfigs.neet,
    sittingLabel: 'Sitting 1',
    durationMin: 180,
    questions: questions,
    marks: Marks.standard,
  );
}

PaperImport _advPaper(List<PaperQuestion> questions) {
  return PaperImport(
    paperId: 'paper-1',
    sourceLabel: 'Mock',
    examConfig: ExamConfigs.jeeAdvanced,
    sittingLabel: 'Sitting 1',
    durationMin: 180,
    questions: questions,
    marks: Marks.standard,
  );
}

AnswerSheet _sheet(Map<int, int> answers) {
  return AnswerSheet(<int, Answer>{
    for (final entry in answers.entries) entry.key: Answer.mcq(entry.value),
  });
}

void main() {
  group('exact totals', () {
    test('all correct on a 180-question NEET paper = 720', () {
      final questions = <PaperQuestion>[
        for (var i = 0; i < 180; i++) _mcq(key: i % 4),
      ];
      final answers = <int, int>{for (var i = 0; i < 180; i++) i: i % 4};

      final result = grade(_paper(questions), _sheet(answers));

      expect(result.rawScore, 720);
      expect(result.maxScore, 720);
      expect(result.correct, 180);
      expect(result.wrong, 0);
      expect(result.unattempted, 0);
      expect(result.droppedAwarded, 0);
      expect(result.perQuestion.every((q) => q.correct == true), isTrue);
    });

    test('all wrong on a 180-question NEET paper = -180', () {
      final questions = <PaperQuestion>[
        for (var i = 0; i < 180; i++) _mcq(key: i % 4),
      ];
      final answers = <int, int>{for (var i = 0; i < 180; i++) i: (i + 1) % 4};

      final result = grade(_paper(questions), _sheet(answers));

      expect(result.rawScore, -180);
      expect(result.maxScore, 720);
      expect(result.correct, 0);
      expect(result.wrong, 180);
      expect(result.unattempted, 0);
    });

    test('mixed correct / wrong / unattempted is exact', () {
      final paper = _paper([_mcq(key: 0), _mcq(key: 1), _mcq(key: 2)]);

      // q0 correct (+4), q1 wrong (-1), q2 unattempted (0).
      final result = grade(paper, _sheet(<int, int>{0: 0, 1: 3}));

      expect(result.rawScore, 3);
      expect(result.correct, 1);
      expect(result.wrong, 1);
      expect(result.unattempted, 1);
      expect(result.perQuestion[2].given, isNull);
      expect(result.perQuestion[2].correct, isNull);
      expect(result.perQuestion[2].marks, 0);
    });

    test('a blank sheet scores 0 with every question unattempted', () {
      final questions = <PaperQuestion>[
        for (var i = 0; i < 180; i++) _mcq(key: i % 4),
      ];

      final result = grade(_paper(questions), AnswerSheet());

      expect(result.rawScore, 0);
      expect(result.correct, 0);
      expect(result.wrong, 0);
      expect(result.unattempted, 180);
    });
  });

  group('multi-key answers', () {
    test('a single key grades exactly as before', () {
      final paper = _advPaper([_mcq(key: 1)]);

      expect(grade(paper, _sheet(<int, int>{0: 1})).rawScore, 4);
      expect(grade(paper, _sheet(<int, int>{0: 2})).rawScore, -1);
    });

    test('an exact multi-key set earns full marks', () {
      final paper = _advPaper([
        _multiMcq(key: 0, extraKeys: const <int>[2]),
      ]);
      final result = grade(
        paper,
        AnswerSheet(<int, Answer>{
          0: Answer.multi(<int>[2, 0]),
        }),
      );

      expect(result.rawScore, 4);
      expect(result.correct, 1);
      expect(result.wrong, 0);
      expect(result.perQuestion.single.correct, isTrue);
      expect(result.perQuestion.single.partial, 0);
      expect(result.chapterBreakdown.values.single.correct, 1);
    });

    test('an extra option is wrong', () {
      final paper = _advPaper([
        _multiMcq(key: 0, extraKeys: const <int>[2]),
      ]);
      final result = grade(
        paper,
        AnswerSheet(<int, Answer>{
          0: Answer.multi(<int>[0, 1, 2]),
        }),
      );

      expect(result.rawScore, -1);
      expect(result.correct, 0);
      expect(result.wrong, 1);
      expect(result.perQuestion.single.correct, isFalse);
    });

    test('missing one key earns the +1 partial award', () {
      final paper = _advPaper([
        _multiMcq(key: 0, extraKeys: const <int>[2]),
      ]);
      final result = grade(
        paper,
        AnswerSheet(<int, Answer>{
          0: Answer.multi(<int>[0]),
        }),
      );

      expect(result.rawScore, 1);
      expect(result.correct, 0);
      // A positive partial award is not a wrong answer (r94 panel).
      expect(result.wrong, 0);
      expect(result.partial, 1);
      expect(result.perQuestion.single.correct, isFalse);
      expect(result.perQuestion.single.partial, 1);
      // The buckets still reconcile: a partial is in none of the first
      // three, so the old three-term identity is false here (r96 panel).
      expect(
        result.correct + result.wrong + result.unattempted + result.partial,
        result.totalQuestions,
      );
    });

    test('the dropped flag never overrides a real multi-key set', () {
      // The import format has one flag for "dropped OR multi-correct":
      // when the paper actually carries several keys the multi-key reading
      // wins (r89 panel) - a dropped reading would award full marks to
      // everyone.
      final paper = _advPaper([
        PaperQuestion(
          correctKey: 0,
          extraCorrectKeys: const <int>[2],
          droppedOrMultiCorrect: true,
          syllabusItemId: 'phy-chapter-1',
          options: const <String>['A', 'B', 'C', 'D'],
        ),
      ]);

      final right = grade(
        paper,
        AnswerSheet(<int, Answer>{
          0: Answer.multi(<int>[0, 2]),
        }),
      );
      final wrong = grade(paper, AnswerSheet(<int, Answer>{0: Answer.mcq(1)}));

      expect(right.correct, 1);
      expect(wrong.correct, 0);
      expect(wrong.droppedAwarded, 0);
    });

    test('a multi-key question left blank is unattempted', () {
      final paper = _advPaper([
        _multiMcq(key: 0, extraKeys: const <int>[2]),
      ]);
      final result = grade(paper, AnswerSheet());

      expect(result.rawScore, 0);
      expect(result.unattempted, 1);
      expect(result.perQuestion.single.correct, isNull);
    });

    test('a multi selection is answered and keeps its full set', () {
      final answer = Answer.multi(<int>[2, 0]);

      expect(answer.isAnswered, isTrue);
      expect(answer.option, 0);
      expect(answer.selectedOptions, <int>{0, 2});
    });

    test('a partial multi-key answer earns the scheme marks and fills '
        'partial', () {
      // Three keys, two chosen: +2 (not +3; +3 is only three of four).
      final paper = _advPaper([
        _multiMcq(key: 0, extraKeys: const <int>[1, 2]),
      ]);
      final result = grade(
        paper,
        AnswerSheet(<int, Answer>{
          0: Answer.multi(<int>[0, 2]),
        }),
      );

      expect(result.rawScore, 2);
      expect(result.correct, 0);
      // A positive partial award is not a wrong answer (r94 panel).
      expect(result.wrong, 0);
      expect(result.partial, 1);
      final question = result.perQuestion.single;
      expect(question.marks, 2);
      expect(question.partial, 2);
      expect(question.correct, isFalse);
    });

    test('a wrong option in a multi-key answer earns no partial marks', () {
      final paper = _advPaper([
        _multiMcq(key: 0, extraKeys: const <int>[1]),
      ]);
      final result = grade(
        paper,
        AnswerSheet(<int, Answer>{
          0: Answer.multi(<int>[0, 2]),
        }),
      );

      expect(result.rawScore, -1);
      expect(result.perQuestion.single.marks, -1);
      expect(result.perQuestion.single.partial, 0);
    });

    test('three of four keys earns +3', () {
      final paper = _advPaper([
        _multiMcq(key: 0, extraKeys: const <int>[1, 2, 3]),
      ]);
      final result = grade(
        paper,
        AnswerSheet(<int, Answer>{
          0: Answer.multi(<int>[0, 1, 2]),
        }),
      );

      expect(result.rawScore, 3);
      expect(result.perQuestion.single.marks, 3);
      expect(result.perQuestion.single.partial, 3);
    });

    test('a partial award survives resultsJson', () {
      final paper = _advPaper([
        _multiMcq(key: 0, extraKeys: const <int>[1, 2]),
      ]);
      final result = grade(
        paper,
        AnswerSheet(<int, Answer>{
          0: Answer.multi(<int>[0]),
        }),
      );
      final restored = OmrResult.fromJson(result.toJson());

      expect(restored.rawScore, 1);
      expect(restored.perQuestion.single.marks, 1);
      expect(restored.perQuestion.single.partial, 1);
      // The option texts travel too, so a Vault card made from the stored
      // result can show the choices (r92 panel).
      expect(
        restored.perQuestion.single.optionTexts,
        result.perQuestion.single.optionTexts,
      );
      expect(restored.perQuestion.single.optionTexts, isNotEmpty);
    });
  });

  group('NEET multi-key rule', () {
    test('any correct selection earns the full +4 (not a JEE partial)', () {
      final paper = _paper([
        _multiMcq(key: 0, extraKeys: const <int>[2]),
      ]);
      final result = grade(
        paper,
        AnswerSheet(<int, Answer>{
          0: Answer.multi(<int>[0]),
        }),
      );

      expect(result.rawScore, 4);
      expect(result.correct, 1);
      expect(result.perQuestion.single.partial, 0);
    });

    test('a wrong option in a NEET multi-key answer is -1', () {
      final paper = _paper([
        _multiMcq(key: 0, extraKeys: const <int>[2]),
      ]);
      final result = grade(
        paper,
        AnswerSheet(<int, Answer>{
          0: Answer.multi(<int>[0, 1]),
        }),
      );

      expect(result.rawScore, -1);
      expect(result.wrong, 1);
    });

    test('an all-options-correct question gives +4 only when attempted', () {
      final paper = _paper([
        _multiMcq(key: 0, extraKeys: const <int>[1, 2, 3]),
      ]);

      final blank = grade(paper, AnswerSheet());
      expect(blank.rawScore, 0);
      expect(blank.unattempted, 1);

      final attempted = grade(
        paper,
        AnswerSheet(<int, Answer>{
          0: Answer.multi(<int>[1]),
        }),
      );
      expect(attempted.rawScore, 4);
      expect(attempted.correct, 1);
    });
  });

  group('dropped-question NEET rule', () {
    test(
      'a paper-flagged dropped question awards +4 to an unattempted one',
      () {
        final paper = _paper([
          _mcq(key: 0),
          _mcq(key: 1),
          _mcq(key: 2),
          _mcq(key: 3, dropped: true),
        ]);

        // q0 correct, q1 wrong, q2 correct, q3 dropped and unattempted.
        final result = grade(paper, _sheet(<int, int>{0: 0, 1: 0, 2: 2}));

        expect(result.rawScore, 4 - 1 + 4 + 4);
        expect(result.correct, 3);
        expect(result.wrong, 1);
        expect(result.unattempted, 0);
        expect(result.droppedAwarded, 1);
        expect(result.perQuestion[3].dropped, isTrue);
        expect(result.perQuestion[3].correct, isTrue);
        expect(result.perQuestion[3].given, isNull);
        expect(result.perQuestion[3].marks, 4);
      },
    );

    test('droppedIndexes from the caller behaves like the paper flag', () {
      final paper = _paper([
        _mcq(key: 0),
        _mcq(key: 1),
        _mcq(key: 2),
        _mcq(key: 3),
      ]);

      final result = grade(
        paper,
        _sheet(<int, int>{0: 0, 1: 0, 2: 2}),
        droppedIndexes: <int>{3},
      );

      expect(result.rawScore, 11);
      expect(result.correct, 3);
      expect(result.wrong, 1);
      expect(result.droppedAwarded, 1);
      expect(result.perQuestion[3].dropped, isTrue);
    });

    test('dropped +4 survives an otherwise all-wrong sheet', () {
      final paper = _paper([
        _mcq(key: 0),
        _mcq(key: 1),
        _mcq(key: 2),
        _mcq(key: 3, dropped: true),
      ]);

      // Three wrong answers (-3) plus the dropped award (+4).
      final result = grade(paper, _sheet(<int, int>{0: 1, 1: 2, 2: 3, 3: 0}));

      expect(result.rawScore, 1);
      expect(result.wrong, 3);
      expect(result.droppedAwarded, 1);
      expect(result.correct, 1);
    });

    test('max stays 720 with one dropped question and a perfect sheet', () {
      final questions = <PaperQuestion>[
        _mcq(key: 0, dropped: true),
        for (var i = 1; i < 180; i++) _mcq(key: i % 4),
      ];
      final answers = <int, int>{for (var i = 0; i < 180; i++) i: i % 4};

      final result = grade(_paper(questions), _sheet(answers));

      expect(result.rawScore, 720);
      expect(result.maxScore, 720);
      expect(result.correct, 180);
      expect(result.droppedAwarded, 1);
    });
  });

  test('marked-for-review keeps a bubbled answer and hides an empty one', () {
    final paper = _paper([_mcq(key: 1), _mcq(key: 1)]);
    final sheet = AnswerSheet(<int, Answer>{
      0: const Answer.markedForReview(option: 1),
      1: const Answer.markedForReview(),
    });

    final result = grade(paper, sheet);

    expect(result.rawScore, 4);
    expect(result.correct, 1);
    expect(result.unattempted, 1);
    expect(sheet.answeredCount, 1);
    expect(sheet.markedForReviewIndexes, unorderedEquals(<int>[0, 1]));
  });

  test('chapter breakdown reconciles with the overall result', () {
    final paper = _paper([
      _mcq(key: 0, chapter: 'a'),
      _mcq(key: 1, chapter: 'a'),
      _mcq(key: 2, chapter: 'b'),
      _mcq(key: 3, chapter: 'c', dropped: true),
    ]);

    final result = grade(paper, _sheet(<int, int>{0: 0, 1: 3, 2: 2}));

    int sum(int Function(ChapterBreakdown) pick) => result
        .chapterBreakdown
        .values
        .fold<int>(0, (total, c) => total + pick(c));

    expect(sum((c) => c.marks), result.rawScore);
    expect(sum((c) => c.correct), result.correct);
    expect(sum((c) => c.wrong), result.wrong);
    expect(sum((c) => c.unattempted), result.unattempted);
    expect(sum((c) => c.dropped), result.droppedAwarded);
    expect(sum((c) => c.questions), result.totalQuestions);

    final chapterA = result.chapterBreakdown['a']!;
    expect(chapterA.questions, 2);
    expect(chapterA.correct, 1);
    expect(chapterA.wrong, 1);
    expect(result.chapterBreakdown['c']!.dropped, 1);
    expect(result.chapterBreakdown['c']!.marks, 4);
  });

  test('subject breakdown groups the same counts per subject', () {
    final paper = _paper([
      _mcq(key: 0, chapter: 'a', subject: 'PHYSICS'),
      _mcq(key: 1, chapter: 'a', subject: 'PHYSICS'),
      _mcq(key: 2, chapter: 'b', subject: 'CHEMISTRY'),
      // No subject: counted in the chapters only, never under an empty key.
      _mcq(key: 3, chapter: 'c'),
    ]);

    final result = grade(paper, _sheet(<int, int>{0: 0, 1: 3, 2: 2}));

    expect(
      result.subjectBreakdown.keys,
      unorderedEquals(<String>['PHYSICS', 'CHEMISTRY']),
    );
    final physics = result.subjectBreakdown['PHYSICS']!;
    expect(physics.questions, 2);
    expect(physics.correct, 1);
    expect(physics.wrong, 1);
    // +4 for the right one, -1 for the wrong one.
    expect(physics.marks, 3);
    expect(result.subjectBreakdown['CHEMISTRY']!.correct, 1);
    // Per-question rows carry their subject for the review list.
    expect(result.perQuestion.first.subject, 'PHYSICS');
    expect(result.perQuestion.last.subject, '');

    final restored = OmrResult.fromJson(
      Map<String, Object?>.from(
        jsonDecode(jsonEncode(result.toJson())) as Map<String, dynamic>,
      ),
    );
    expect(restored.subjectBreakdown['PHYSICS']!.marks, 3);
    expect(restored.perQuestion.first.subject, 'PHYSICS');
  });

  test('OmrResult JSON round-trips through the Attempts resultsJson shape', () {
    final paper = _paper([
      _mcq(key: 0, chapter: 'a'),
      _mcq(key: 1, chapter: 'b', dropped: true),
    ]);
    final result = grade(paper, _sheet(<int, int>{0: 0, 1: 3}));

    final decoded =
        jsonDecode(jsonEncode(result.toJson())) as Map<String, dynamic>;
    final restored = OmrResult.fromJson(Map<String, Object?>.from(decoded));

    expect(restored.rawScore, result.rawScore);
    expect(restored.maxScore, result.maxScore);
    expect(restored.correct, result.correct);
    expect(restored.wrong, result.wrong);
    expect(restored.droppedAwarded, result.droppedAwarded);
    expect(restored.perQuestion.length, 2);
    expect(restored.perQuestion[1].dropped, isTrue);
    expect(restored.chapterBreakdown['a']!.marks, 4);
    expect(restored.chapterBreakdown['b']!.dropped, 1);
  });

  test('QuestionResult JSON round-trips the partial slot', () {
    const result = QuestionResult(
      index: 3,
      correct: true,
      given: 2,
      expected: 1,
      dropped: false,
      marks: 4,
      partial: 2,
      syllabusItemId: 'phy-chapter-1',
    );

    final restored = QuestionResult.fromJson(result.toJson());

    expect(restored.index, 3);
    expect(restored.correct, isTrue);
    expect(restored.given, 2);
    expect(restored.expected, 1);
    expect(restored.marks, 4);
    expect(restored.partial, 2);
    expect(restored.syllabusItemId, 'phy-chapter-1');
  });

  test('a multi-key result round-trips given and expected sets', () {
    const result = QuestionResult(
      index: 0,
      correct: true,
      given: 0,
      expected: 0,
      givenKeys: <int>[0, 2],
      expectedKeys: <int>[0, 2],
      dropped: false,
      marks: 4,
      syllabusItemId: 'phy-chapter-1',
    );

    final restored = QuestionResult.fromJson(result.toJson());

    expect(restored.givenKeys, <int>[0, 2]);
    expect(restored.expectedKeys, <int>[0, 2]);
  });

  test('a stored result without key sets reads the legacy singles', () {
    final restored = QuestionResult.fromJson(<String, Object?>{
      'index': 0,
      'given': 2,
      'expected': 1,
      'marks': 4,
    });

    expect(restored.givenKeys, <int>[2]);
    expect(restored.expectedKeys, <int>[1]);
  });

  test('a decimal-key result round-trips without a fabricated -1 key', () {
    // expected_keys is omitted for the empty set; fromJson must not
    // reconstruct [-1] from the legacy single field (r102 panel).
    const result = QuestionResult(
      index: 0,
      correct: true,
      given: 1,
      expected: -1,
      expectedText: '0.25',
      dropped: false,
      marks: 4,
      syllabusItemId: 'math-2',
      numeric: true,
    );
    final restored = QuestionResult.fromJson(result.toJson());
    expect(restored.expectedKeys, isEmpty);
    expect(restored.expectedText, '0.25');
  });

  test('a stored result without partial reads it as zero', () {
    final restored = QuestionResult.fromJson(<String, Object?>{
      'index': 0,
      'marks': 4,
    });
    expect(restored.partial, 0);
  });

  test('a graded multi-key result round-trips through resultsJson', () {
    final paper = _paper([
      _multiMcq(key: 0, extraKeys: const <int>[2]),
    ]);
    final result = grade(
      paper,
      AnswerSheet(<int, Answer>{
        0: Answer.multi(<int>[0, 2]),
      }),
    );

    final restored = OmrResult.fromJson(result.toJson());

    expect(restored.rawScore, 4);
    expect(restored.perQuestion.single.correct, isTrue);
    expect(restored.perQuestion.single.partial, 0);
  });

  test('per-question time is stored and round-trips through JSON', () {
    final paper = _paper([_mcq(key: 0), _mcq(key: 1)]);
    final result = grade(
      paper,
      _sheet(<int, int>{0: 0}),
      timeSpentMs: const <int, int>{0: 42000, 1: 7000},
    );

    expect(result.perQuestion[0].timeSpentMs, 42000);
    expect(result.perQuestion[1].timeSpentMs, 7000);

    final restored = OmrResult.fromJson(result.toJson());
    expect(restored.perQuestion[0].timeSpentMs, 42000);
    expect(restored.perQuestion[1].timeSpentMs, 7000);
  });

  test('a result stored without per-question time reads as zero', () {
    // Results saved by older builds predate the field: zero, not a guess.
    final restored = OmrResult.fromJson(<String, Object?>{
      'per_question': <Map<String, Object?>>[
        <String, Object?>{'index': 0, 'marks': 4},
      ],
    });
    expect(restored.perQuestion.single.timeSpentMs, 0);
  });

  test('AnswerSheet with/without answer helpers', () {
    final sheet = AnswerSheet()
        .withAnswer(0, const Answer.mcq(2))
        .withAnswer(1, const Answer.markedForReview(option: 3));

    expect(sheet.answeredCount, 2);
    expect(sheet.selectedOption(0), 2);
    expect(sheet.isMarkedForReview(1), isTrue);

    final cleared = sheet.withoutAnswer(0);
    expect(cleared.answerFor(0), isNull);
    expect(sheet.answerFor(0), isNotNull);
  });
  group('per-question marking schemes', () {
    OmrResult gradeOne(PaperQuestion question, Answer answer) => grade(
      _paper(<PaperQuestion>[question]),
      AnswerSheet(<int, Answer>{0: answer}),
    );

    test('a numerical override with no negative mark scores 0 when wrong', () {
      final result = gradeOne(
        PaperQuestion(
          correctKey: 5,
          marks: const Marks(correct: 4, wrong: 0, unattempted: 0),
          syllabusItemId: 'x',
        ),
        const Answer.numeric(3),
      );
      expect(result.rawScore, 0);
      expect(result.wrong, 1);
      expect(result.maxScore, 4);
    });

    test('a +3/-1 single MCQ override', () {
      final question = PaperQuestion(
        correctKey: 0,
        options: const <String>['A', 'B', 'C', 'D'],
        marks: const Marks(correct: 3, wrong: -1, unattempted: 0),
        syllabusItemId: 'x',
      );
      expect(gradeOne(question, const Answer.mcq(0)).rawScore, 3);
      expect(gradeOne(question, const Answer.mcq(1)).rawScore, -1);
    });

    test('maxScore sums the effective correct marks', () {
      final result = grade(
        _paper(<PaperQuestion>[
          PaperQuestion(
            correctKey: 0,
            options: const <String>['A', 'B', 'C', 'D'],
            marks: const Marks(correct: 3, wrong: -1, unattempted: 0),
            syllabusItemId: 'x',
          ),
          PaperQuestion(
            correctKey: 5,
            marks: const Marks(correct: 4, wrong: 0, unattempted: 0),
            syllabusItemId: 'y',
          ),
        ]),
        AnswerSheet(const <int, Answer>{}),
      );
      expect(result.maxScore, 7);
    });

    test('the scheme round-trips through the paper JSON', () {
      final paper = _paper(<PaperQuestion>[
        PaperQuestion(
          correctKey: 5,
          correctKeyText: null,
          marks: const Marks(correct: 4, wrong: 0, unattempted: 0),
          syllabusItemId: 'x',
        ),
      ]);
      final reparsed = PaperImportParser.parse(
        jsonEncode(paper.toJson()),
        knownSyllabusIds: const <String>{},
      );
      expect(
        reparsed.paper!.questions.single.marks,
        const Marks(correct: 4, wrong: 0, unattempted: 0),
      );
    });
  });

  group('decimal numerical answers', () {
    OmrResult gradeOne(PaperQuestion question, Answer answer) => grade(
      _paper(<PaperQuestion>[question]),
      AnswerSheet(<int, Answer>{0: answer}),
    );

    test('the exact decimal key earns full marks', () {
      final result = gradeOne(
        _decimal(key: '0.25'),
        const Answer.numericText('0.25'),
      );
      expect(result.rawScore, 4);
      expect(result.correct, 1);
      expect(result.perQuestion.single.correct, isTrue);
      expect(result.perQuestion.single.givenText, '0.25');
      expect(result.perQuestion.single.expectedText, '0.25');
    });

    test('trailing zeros compare equal', () {
      final result = gradeOne(
        _decimal(key: '0.50'),
        const Answer.numericText('0.5'),
      );
      expect(result.rawScore, 4);
    });

    test('a different value is wrong, never unattempted', () {
      final result = gradeOne(
        _decimal(key: '0.25'),
        const Answer.numericText('0.2'),
      );
      expect(result.rawScore, -1);
      expect(result.wrong, 1);
      expect(result.unattempted, 0);
    });

    test('an integer entry on a decimal key is graded, not skipped', () {
      final result = gradeOne(_decimal(key: '0.25'), const Answer.numeric(0));
      expect(result.rawScore, -1);
      expect(result.wrong, 1);
    });

    test('a decimal entry on an integer key matches by value', () {
      final result = gradeOne(_mcq(key: 5), const Answer.numericText('5'));
      expect(result.rawScore, 4);
    });

    test('the text answer round-trips through the results JSON', () {
      final result = gradeOne(
        _decimal(key: '0.25'),
        const Answer.numericText('0.25'),
      );
      final restored = OmrResult.fromJson(
        jsonDecode(jsonEncode(result.toJson())) as Map<String, dynamic>,
      );
      expect(restored.perQuestion.single.givenText, '0.25');
      expect(restored.perQuestion.single.expectedText, '0.25');
    });

    test('the draft keeps a decimal answer', () {
      final encoded = AttemptDraft.encodeAnswers(<int, Answer>{
        0: const Answer.numericText('0.25'),
      });
      expect(encoded.single['o'], '0.25');
      final draft = AttemptDraft(
        paperId: 'p',
        paperFingerprint: 'f',
        answers: encoded,
        index: 0,
        startedAt: DateTime.utc(2026, 1, 2),
        savedAt: DateTime.utc(2026, 1, 2),
        remainingMs: 60000,
      );
      expect(draft.decodeAnswers(1)[0], const Answer.numericText('0.25'));
    });
  });
  test('a matrix answer grades by its mapping, all or nothing', () {
    const question = PaperQuestion(
      correctKey: -1,
      correctKeyIsSet: false,
      syllabusItemId: 'phy-x',
      matrixRows: ['A', 'B'],
      matrixColumns: ['A', 'B'],
      matrixMapping: {
        'A': ['B'],
        'B': ['A'],
      },
    );
    final paper = _paper(<PaperQuestion>[question]);
    final right = grade(
      paper,
      AnswerSheet(<int, Answer>{
        0: Answer.matrix(<String, List<String>>{
          'A': ['B'],
          'B': ['A'],
        }),
      }),
    );
    expect(right.rawScore, 4);
    // The result view names both sides.
    expect(right.perQuestion.single.expectedText, 'A-B; B-A');

    final wrong = grade(
      paper,
      AnswerSheet(<int, Answer>{
        0: Answer.matrix(<String, List<String>>{
          'A': ['B'],
          'B': ['B'],
        }),
      }),
    );
    expect(wrong.rawScore, -1);
    // A wrong matrix is WRONG in the chapter line too, never unattempted
    // (r105 panel).
    final wrongChapter = wrong.chapterBreakdown.values.single;
    expect(wrongChapter.wrong, 1);
    expect(wrongChapter.unattempted, 0);
    expect(right.chapterBreakdown.values.single.correct, 1);

    final empty = grade(paper, AnswerSheet(const <int, Answer>{}));
    expect(empty.perQuestion.single.correct, isNull);
    expect(empty.rawScore, 0);
  });
}
