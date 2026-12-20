// The shared run state: one reset rule for both attempt shells.

import 'package:flutter_test/flutter_test.dart';
import 'package:study_companion/core/attempt/answer.dart';
import 'package:study_companion/feature/omr/attempt_run.dart';

void main() {
  test('reset clears the sheet, the index and the result flags', () {
    final run = AttemptRun()
      ..answers[1] = const Answer.mcq(2)
      ..visited.addAll(<int>[2, 3])
      ..index = 3
      ..submitted = true
      ..saveError = 'boom'
      ..savedAttemptId = 7
      ..draftSaved = false;

    run.reset();

    expect(run.answers, isEmpty);
    expect(run.visited, <int>{0});
    expect(run.index, 0);
    expect(run.submitted, isFalse);
    expect(run.result, isNull);
    expect(run.saveError, isNull);
    expect(run.savedAttemptId, isNull);
    expect(run.draftSaved, isTrue);
  });

  test('a restored draft re-adds its index to the visited marks', () {
    final run = AttemptRun();

    run.applyRestored(
      answers: <int, Answer>{2: const Answer.mcq(1)},
      index: 2,
      visited: <int>[0, 1],
    );

    expect(run.answers.keys, <int>[2]);
    expect(run.visited, <int>{0, 1, 2});
    expect(run.index, 2);
  });
}
