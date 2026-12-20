// The shared run state: one reset rule for both attempt shells.

import 'package:flutter_test/flutter_test.dart';
import 'package:study_companion/feature/omr/attempt_run.dart';
import 'package:study_companion/feature/omr/omr_engine.dart';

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

  test('a submit is recorded in one place', () {
    final run = AttemptRun();
    const result = OmrResult(
      rawScore: 4,
      maxScore: 4,
      correct: 1,
      wrong: 0,
      unattempted: 0,
      droppedAwarded: 0,
      perQuestion: <QuestionResult>[],
      chapterBreakdown: <String, ChapterBreakdown>{},
    );

    run.recordSubmit(result, (attemptId: 3, error: null, draftSaved: false));

    expect(run.result, same(result));
    expect(run.savedAttemptId, 3);
    expect(run.saveError, isNull);
    expect(run.draftSaved, isFalse);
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
