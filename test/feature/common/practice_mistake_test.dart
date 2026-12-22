// Filing a wrong practice answer as a Vault card: the card must be
// re-attemptable as the student saw it, and its front and back must name the
// same option letters.

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:study_companion/core/question/option_order.dart';
import 'package:study_companion/core/question/question.dart';
import 'package:study_companion/data/db/app_database.dart';
import 'package:study_companion/data/repositories/study_repository.dart';
import 'package:study_companion/feature/common/practice_mistake.dart';

Question _question() => const Question(
  id: 'q1',
  exam: 'JEE_MAIN',
  examMask: 1,
  subject: 'PHYSICS',
  chapterId: 'phy-04-laws-of-motion',
  type: QuestionType.mcqSingle,
  difficulty: 2,
  stem: 'Which unit is force?',
  options: <QuestionOption>[
    QuestionOption(key: 'A', text: 'newton'),
    QuestionOption(key: 'B', text: 'joule'),
    QuestionOption(key: 'C', text: 'watt'),
    QuestionOption(key: 'D', text: 'pascal'),
  ],
  answer: OptionAnswer(<String>['A']),
  solutionSteps: <String>['Force is measured in newtons.'],
);

void main() {
  test(
    'the filed card lists the displayed order and names the same keys',
    () async {
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      final question = _question();
      await filePracticeMistake(CardRepository(db), question);

      final card = (await db.select(db.cards).get()).single;
      final display = displayOptions(question);
      // The front lists the options exactly as the attempt showed them (the
      // rotation can reorder), not the authored order (r97 panel).
      final frontOptions = card.front
          .split('\n')
          .where((line) => RegExp(r'^[A-D]\. ').hasMatch(line))
          .toList();
      expect(frontOptions, <String>[
        for (final entry in display) '${entry.label}. ${entry.option.text}',
      ]);
      // The back names the letter the student actually saw for the key.
      final keyed = display.firstWhere((entry) => entry.option.key == 'A');
      expect(card.back, contains('${keyed.label}: newton'));
      // And the card is re-attemptable: the stem and the options are on it.
      expect(card.front, contains('Which unit is force?'));
      expect(card.syllabusItemId, 'phy-04-laws-of-motion');

      // Filing the same mistake again (a later sitting) is a no-op.
      await filePracticeMistake(CardRepository(db), question);
      expect(await db.select(db.cards).get(), hasLength(1));
    },
  );

  test('a diagram question keeps its figure caption on the card', () async {
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    final question = Question(
      id: 'q2',
      exam: 'JEE_MAIN',
      examMask: 1,
      subject: 'PHYSICS',
      chapterId: 'phy-04-laws-of-motion',
      type: QuestionType.mcqSingle,
      difficulty: 2,
      stem: 'In the figure, which force acts upward?',
      imageAsset: 'assets/diagrams/phy-04-fbd.png',
      imageCaption: 'Free-body diagram of the block on the incline',
      imageAlt: 'A block on a slope with three arrows',
      options: _question().options,
      answer: OptionAnswer(<String>['A']),
    );
    await filePracticeMistake(CardRepository(db), question);

    final card = (await db.select(db.cards).get()).single;
    // The asset itself cannot live in a text card, so the caption and the
    // alt text stand in for it instead of silently vanishing.
    expect(card.front, contains('Free-body diagram of the block'));
    expect(card.front, contains('A block on a slope with three arrows'));
    expect(card.front, contains('which force acts upward?'));
  });
}
