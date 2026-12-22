// The shared numeric-entry model: the entry algebra mirrors into the
// attempt answer sheet the same way for the OMR and JEE shells.

import 'package:flutter_test/flutter_test.dart';
import 'package:study_companion/core/attempt/answer.dart';
import 'package:study_companion/feature/omr/attempt_run.dart';
import 'package:study_companion/feature/omr/numeric_answers.dart';

NumericAnswers _sheet({int digits = 0}) {
  final run = AttemptRun()..goTo(0);
  return NumericAnswers(run: run, fractionDigitsFor: (_) => digits);
}

void main() {
  test('an integer entry mirrors into the answer sheet', () {
    final sheet = _sheet();
    sheet.enterDigit(5);
    expect(sheet.run.answers[0], const Answer.numeric(5));
    expect(sheet.entry.text, '5');
    sheet.toggleSign();
    expect(sheet.run.answers[0], const Answer.numeric(-5));
  });

  test('a decimal entry keeps its exact text', () {
    final sheet = _sheet(digits: 2);
    sheet.enterDigit(0);
    sheet.enterDot();
    sheet.enterDigit(2);
    sheet.enterDigit(5);
    expect(sheet.run.answers[0], const Answer.numericText('0.25'));
  });

  test('a marked question keeps its mark while typing', () {
    final sheet = _sheet();
    sheet.run.answers[0] = const Answer.markedForReview();
    sheet.enterDigit(7);
    expect(sheet.run.answers[0], const Answer.markedForReview(option: 7));
  });

  test('clearing a marked entry keeps the mark, an unmarked one goes', () {
    final sheet = _sheet();
    sheet.enterDigit(3);
    sheet.clearEntry();
    expect(sheet.run.answers, isEmpty);

    sheet.run.answers[0] = const Answer.markedForReview();
    sheet.clearEntry();
    expect(sheet.run.answers[0], const Answer.markedForReview());
  });

  test('restore keeps a leading minus and the question mode', () {
    final sheet = _sheet(digits: 2);
    sheet.restore(<int, String>{0: '-1.50', 2: ''});
    expect(sheet.entryFor(0).text, '-1.50');
    // An empty stored entry is not kept.
    expect(sheet.entryFor(2).isEmpty, isTrue);
  });

  test('resetAll forgets every entry but not the sheet', () {
    final sheet = _sheet();
    sheet.enterDigit(9);
    sheet.resetAll();
    expect(sheet.entries, isEmpty);
    expect(sheet.run.answers[0], const Answer.numeric(9));
  });
}
