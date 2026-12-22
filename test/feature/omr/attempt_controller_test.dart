// The shared controller: one start/reattempt rule for both attempt shells.

import 'package:flutter_test/flutter_test.dart';
import 'package:study_companion/feature/common/omr_timer.dart';
import 'package:study_companion/feature/omr/attempt_controller.dart';
import 'package:study_companion/feature/omr/omr_engine.dart';

void main() {
  AttemptController build() => AttemptController(
    timerBuilder: () => OmrTimer(
      answeringDuration: const Duration(minutes: 30),
      clock: () => DateTime.utc(2026, 12, 21, 10),
    ),
    // No periodic ticker in a plain test (it would need a live timer zone).
    tickInterval: Duration.zero,
    canExpire: () => false,
    onExpired: () {},
  );

  test('start stamps the run and enters the first question', () {
    final controller = build();
    addTearDown(controller.dispose);

    controller.start(hasQuestions: true);

    expect(controller.running, isTrue);
    expect(controller.run.startedAt.isUtc, isTrue);
    expect(controller.run.index, 0);
    expect(controller.run.visited, <int>{0});
  });

  test('an empty paper starts without a cursor', () {
    final controller = build();
    addTearDown(controller.dispose);

    controller.start(hasQuestions: false);

    expect(controller.running, isTrue);
    expect(controller.run.visited, isEmpty);
  });

  test('goTo enters the question clock and marks it visited', () {
    final controller = build();
    addTearDown(controller.dispose);
    controller.start(hasQuestions: true);

    controller.goTo(3);

    expect(controller.run.index, 3);
    expect(controller.run.visited, containsAll(<int>[0, 3]));
  });

  test('the mutation trio goes through the run and fires the hook once', () {
    final controller = build();
    addTearDown(controller.dispose);
    controller.start(hasQuestions: true);
    var mutated = 0;
    controller.onMutated = () => mutated++;

    controller.selectOption(2, multi: false);
    expect(controller.run.answers[0]?.option, 2);
    expect(mutated, 1);

    expect(controller.clearAnswer(), isTrue);
    expect(controller.run.answers[0], isNull);
    expect(mutated, 2);

    // Clearing an empty answer is a no-op, not a mutation.
    expect(controller.clearAnswer(), isFalse);
    expect(mutated, 2);

    controller.toggleMark();
    expect(controller.run.answers[0]?.isMarkedForReview, isTrue);
    expect(mutated, 3);
  });

  test('stop ends the sitting and reattempt clears the run', () {
    final controller = build();
    addTearDown(controller.dispose);
    controller.start(hasQuestions: true);
    controller.run.answers[0] = const Answer.mcq(1);

    controller.stop();
    expect(controller.running, isFalse);

    controller.reattempt(hasQuestions: true);
    expect(controller.running, isTrue);
    expect(controller.run.answers, isEmpty);
    expect(controller.run.visited, <int>{0});
    expect(controller.run.startedAt.isUtc, isTrue);
  });
}
