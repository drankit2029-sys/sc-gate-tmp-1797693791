// Mock -> attempt engine: only exactly gradeable questions are accepted.

import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:study_companion/core/import/paper_import.dart'
    hide PaperQuestionType;
import 'package:study_companion/core/mock/mock_paper_builder.dart';
import 'package:study_companion/core/mock/mock_paper_import.dart';
import 'package:study_companion/core/question/question.dart';

Question _q(
  String id, {
  QuestionType type = QuestionType.mcqSingle,
  QuestionAnswer? answer,
}) => Question(
  id: id,
  exam: 'NEET',
  examMask: 4,
  subject: 'PHYSICS',
  chapterId: 'phy-04-laws-of-motion',
  type: type,
  difficulty: 2,
  stem: 'stem $id',
  options: const [
    QuestionOption(key: 'A', text: 'a'),
    QuestionOption(key: 'B', text: 'b'),
    QuestionOption(key: 'C', text: 'c'),
    QuestionOption(key: 'D', text: 'd'),
  ],
  answer: answer ?? const OptionAnswer(['B']),
);

MockPaper _single(MockPattern pattern, Question question) => MockPaper(
  pattern: pattern,
  seed: 1,
  sections: [
    MockSection(spec: pattern.sections.first, questions: [question]),
  ],
);

void main() {
  test('a multi-correct question is admitted with all its keys', () {
    final question = _q(
      'q_multi',
      type: QuestionType.mcqMulti,
      answer: const OptionAnswer(['A', 'C']),
    );
    expect(isMockGradeable(question), isTrue);
    final imported = mockPaperToImport(_single(neetPattern, question));
    final row = imported.questions.single;
    expect(row.answerKeys, hasLength(2));
    expect(row.extraCorrectKeys, hasLength(1));
    // The primary key is the first of the displayed positions.
    expect(row.correctKey, lessThan(row.extraCorrectKeys.single));
  });

  test('JEE Advanced carries the official per-question marking', () {
    // Official 2026 Paper 1: single MCQ +3/-1, multi-correct +4 with the
    // partial table, numerical +4 with NO negative mark.
    final single = _q('q_single');
    final multi = _q(
      'q_multi',
      type: QuestionType.mcqMulti,
      answer: const OptionAnswer(['A', 'C']),
    );
    final numeric = Question(
      id: 'q_num',
      exam: 'JEE_ADV',
      examMask: 2,
      subject: 'MATHS',
      chapterId: 'math-01-sets-and-relations',
      type: QuestionType.numInt,
      difficulty: 3,
      stem: 'n',
      options: const [],
      answer: const NumericAnswer(5),
    );
    final paper = MockPaper(
      pattern: jeeAdvancedPattern,
      seed: 1,
      sections: [
        MockSection(
          spec: jeeAdvancedPattern.sections.first,
          questions: [single, multi, numeric],
        ),
      ],
    );
    final rows = mockPaperToImport(paper).questions;
    expect(rows[0].marks, const Marks(correct: 3, wrong: -1, unattempted: 0));
    expect(rows[1].marks, const Marks(correct: 4, wrong: -1, unattempted: 0));
    expect(rows[2].marks, const Marks(correct: 4, wrong: 0, unattempted: 0));
  });

  test('a decimal numeric key travels as exact text', () {
    final question = Question(
      id: 'q_dec',
      exam: 'JEE_ADV',
      examMask: 2,
      subject: 'PHYSICS',
      chapterId: 'phy-01-units-and-measurements',
      type: QuestionType.numDecimal,
      difficulty: 3,
      stem: 'charge?',
      options: const [],
      answer: const NumericAnswer(0.25),
    );
    final paper = MockPaper(
      pattern: jeeAdvancedPattern,
      seed: 1,
      sections: [
        MockSection(
          spec: jeeAdvancedPattern.sections.first,
          questions: [question],
        ),
      ],
    );
    final row = mockPaperToImport(paper).questions.single;
    // The engine compares hundredths of the entered and expected text, so
    // 0.25 stays exact instead of being refused or rounded to 0.
    expect(row.correctKeyText, '0.25');
    expect(row.correctKey, -1);
    expect(row.hasCorrectKey, isTrue);
  });

  test('a bank diagram survives the import', () {
    final question = Question(
      id: 'q_img',
      exam: 'NEET',
      examMask: 4,
      subject: 'PHYSICS',
      chapterId: 'phy-04-laws-of-motion',
      type: QuestionType.mcqSingle,
      difficulty: 2,
      stem: 'stem',
      imageAsset: 'assets/question_bank/diagrams/x.png',
      imageCaption: 'A caption',
      imageAlt: 'Alt text',
      options: const [
        QuestionOption(key: 'A', text: 'a'),
        QuestionOption(key: 'B', text: 'b'),
      ],
      answer: const OptionAnswer(['A']),
    );
    final imported = mockPaperToImport(_single(neetPattern, question));
    final row = imported.questions.single;
    // Bank mocks used to drop the figure, leaving image questions
    // unanswerable once sampled (r89 product-completeness panel).
    expect(row.imageAsset, 'assets/question_bank/diagrams/x.png');
    expect(row.imageCaption, 'A caption');
    expect(row.imageAlt, 'Alt text');
  });

  test('the bank explanation and steps travel with the paper', () {
    final question = Question(
      id: 'q1',
      exam: 'NEET',
      examMask: 4,
      subject: 'PHYSICS',
      chapterId: 'phy-04-laws-of-motion',
      type: QuestionType.mcqSingle,
      difficulty: 2,
      stem: 'stem',
      options: const [
        QuestionOption(key: 'A', text: 'a'),
        QuestionOption(key: 'B', text: 'b'),
      ],
      answer: const OptionAnswer(['B']),
      explanation: 'Because B.',
      solutionSteps: const ['Step one.', 'Step two.'],
    );

    final imported = mockPaperToImport(_single(neetPattern, question));
    expect(imported.questions.single.explanation, 'Because B.');
    expect(imported.questions.single.solutionSteps, ['Step one.', 'Step two.']);
    // The stored form (resume) keeps them too.
    final restored = PaperImportParser.parse(
      jsonEncode(imported.toJson()),
      knownSyllabusIds: const <String>{'phy-04-laws-of-motion'},
    );
    expect(restored.paper!.questions.single.explanation, 'Because B.');
    expect(restored.paper!.questions.single.solutionSteps, hasLength(2));
  });

  test('options rotate like practice and the key follows its option', () {
    final positions = <int>{};
    for (var i = 0; i < 12; i++) {
      final paper = mockPaperToImport(_single(neetPattern, _q('rotate$i')));
      final question = paper.questions.single;
      // The default answer is B: whatever the rotation, the key must point
      // at that option's text.
      expect(question.options![question.correctKey], 'b', reason: 'i=$i');
      positions.add(question.correctKey);
    }
    // Stored order would always put B at index 1.
    expect(positions.length, greaterThan(1));
  });

  test('gradeable: single key with options and integral numerics', () {
    expect(isMockGradeable(_q('q1')), isTrue);
    expect(isMockGradeable(_q('q2', answer: const NumericAnswer(42))), isTrue);
    // A meaningful tolerance cannot survive into the attempt engine's integer
    // key, so such a question is refused rather than marked wrong.
    expect(
      isMockGradeable(
        _q('q2t', answer: const NumericAnswer(42, tolerance: 0.5)),
      ),
      isFalse,
    );
    // Not exactly gradeable by the OMR engine:
    expect(
      isMockGradeable(_q('q3', answer: const OptionAnswer(['A', 'B']))),
      isTrue,
      reason: 'multi-correct is graded by the official partial scheme',
    );
    expect(
      isMockGradeable(_q('q4', answer: const NumericAnswer(2.5))),
      isTrue,
      reason: 'the keypad takes two decimals and the key travels as text',
    );
    expect(
      isMockGradeable(_q('q4b', answer: const NumericAnswer(-2))),
      isTrue,
      reason: 'the JEE keypad has a sign key',
    );
    expect(
      isMockGradeable(_q('q4c', answer: const NumericAnswer(1.234))),
      isFalse,
      reason: 'more than two decimals cannot be entered exactly on the keypad',
    );
    expect(
      isMockGradeable(_q('q4d', answer: const NumericAnswer(-0.05))),
      isTrue,
      reason: 'a negative hundredths value is exactly representable',
    );
    expect(
      isMockGradeable(
        _q(
          'q5',
          type: QuestionType.matrixMatch,
          answer: const MatrixAnswer({
            'R': ['A'],
          }),
        ),
      ),
      isTrue,
      reason:
          'the attempt shell renders the rows and the engine grades the '
          'mapping',
    );
  });

  test(
    'conversion maps keys to option indexes and keeps the syllabus item',
    () {
      final paper = MockPaper(
        pattern: neetPattern,
        seed: 7,
        sections: [
          MockSection(
            spec: neetPattern.sections.first,
            questions: [
              _q('q1'), // key B -> index 1
              _q('q2', answer: const NumericAnswer(42)),
            ],
          ),
        ],
      );
      final imported = mockPaperToImport(paper);
      expect(imported.paperId, 'mock-neet-2025-7');
      expect(imported.examConfig, 'neet-2025/26');
      expect(imported.durationMin, 180);
      expect(imported.questions, hasLength(2));
      // Options are rotated, so the key is a position, not a stored index:
      // it must point at B's text and the full set stays present.
      final first = imported.questions.first;
      expect(first.options![first.correctKey], 'b');
      expect(first.options!.toSet(), {'a', 'b', 'c', 'd'});
      expect(imported.questions.first.syllabusItemId, 'phy-04-laws-of-motion');
      expect(imported.questions.last.correctKey, 42);
    },
  );

  test('an ungradeable question is refused loudly, never mis-graded', () {
    // A statement grid: the attempt shells still have no input for it, so
    // it stays ungradeable (matrix moved out of this set - r104 panel).
    final paper = _single(
      neetPattern,
      _q(
        'bad',
        type: QuestionType.statementGrid,
        answer: const StatementGridAnswer({'A': true}),
      ),
    );
    expect(
      () => mockPaperToImport(paper),
      throwsA(
        isA<ArgumentError>().having((e) => e.invalidValue, 'value', 'bad'),
      ),
    );
  });
}
