// One marking scheme per question, shared by the quick test and mocks.

import 'package:flutter_test/flutter_test.dart';
import 'package:study_companion/core/question/marking.dart';
import 'package:study_companion/core/question/question.dart';

Question _q(
  String exam, {
  QuestionAnswer answer = const OptionAnswer(['A']),
  QuestionType type = QuestionType.mcqSingle,
}) => Question(
  id: 'q',
  exam: exam,
  examMask: 0,
  subject: 'PHYSICS',
  chapterId: 'phy-01-units-and-measurements',
  type: type,
  difficulty: 2,
  stem: 's',
  options: const [
    QuestionOption(key: 'A', text: 'a'),
    QuestionOption(key: 'B', text: 'b'),
    QuestionOption(key: 'C', text: 'c'),
    QuestionOption(key: 'D', text: 'd'),
  ],
  answer: answer,
);

void main() {
  test('NEET and JEE Main mark every question +4/-1', () {
    for (final exam in ['NEET', 'JEE_MAIN']) {
      expect(baseMarksFor(_q(exam).answer, advanced: exam == 'JEE_ADV'), (
        correct: 4,
        wrong: -1,
      ));
      expect(
        baseMarksFor(
          _q(
            exam,
            answer: const NumericAnswer(2),
            type: QuestionType.numInt,
          ).answer,
          advanced: exam == 'JEE_ADV',
        ),
        (correct: 4, wrong: -1),
      );
    }
  });

  test('JEE Advanced follows the 2026 per-format scheme', () {
    // Single MCQ +3/-1.
    expect(baseMarksFor(_q('JEE_ADV').answer, advanced: true), (
      correct: 3,
      wrong: -1,
    ));
    // Multi-correct +4 with -1 for a wrong option.
    expect(
      baseMarksFor(
        _q(
          'JEE_ADV',
          answer: const OptionAnswer(['A', 'B']),
          type: QuestionType.mcqMulti,
        ).answer,
        advanced: true,
      ),
      (correct: 4, wrong: -1),
    );
    // Numerical +4/0.
    expect(
      baseMarksFor(
        _q(
          'JEE_ADV',
          answer: const NumericAnswer(1.25),
          type: QuestionType.numDecimal,
        ).answer,
        advanced: true,
      ),
      (correct: 4, wrong: 0),
    );
  });
}
