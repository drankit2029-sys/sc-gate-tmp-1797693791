/// The attempt's run state, clock and repaint ticker, shared by the two
/// shells.
///
/// The third slice of the attempt controller (r100 panel: the NEET and JEE
/// shells carried the same fields and the same start-up block). The shells
/// keep what differs - the JEE numeric keypad, the OMR palette and burst
/// drill's stall prompt - and delegate the shared half here: the answer
/// sheet and run flags ([AttemptRun]), the sitting's clock, and the ticker
/// that repaints it.
library;

import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../common/omr_timer.dart';
import 'attempt_run.dart';
import 'attempt_ticker.dart';

class AttemptController {
  AttemptController({
    required OmrTimer Function() timerBuilder,
    required Duration tickInterval,
    required bool Function() canExpire,
    required VoidCallback onExpired,
  }) : _timerBuilder = timerBuilder,
       _tickInterval = tickInterval,
       _canExpire = canExpire,
       _onExpired = onExpired;

  final OmrTimer Function() _timerBuilder;
  final Duration _tickInterval;
  final bool Function() _canExpire;
  final VoidCallback _onExpired;

  /// The answer sheet and run flags.
  final AttemptRun run = AttemptRun();

  /// The sitting's clock; built by [start] and replaced on resume or
  /// reattempt, so the shells read it through here rather than owning it.
  late OmrTimer timer;

  /// Repaints the timer band once per tick; started by [start].
  late final AttemptTicker ticker = AttemptTicker(
    readTimer: () => timer,
    interval: _tickInterval,
    canExpire: _canExpire,
    onExpired: _onExpired,
  );

  /// Whether an attempt is on screen (the clock exists only then).
  bool running = false;

  /// Starts the sitting: stamps the start, opens the exam window and the
  /// answering clock, marks the first question, and marks the attempt
  /// running.
  ///
  /// The exam window opens with the attempt (R2-5): there is no separate
  /// pre-exam formality step in this flow.
  void start({required bool hasQuestions}) {
    run.startedAt = DateTime.now().toUtc();
    timer = _timerBuilder();
    timer.startWindow();
    timer.start();
    if (hasQuestions) {
      timer.enterQuestion(0);
      run.visited.add(0);
    }
    running = true;
  }

  /// Moves to [index]: enters that question's clock slice and marks it
  /// visited (the palette's "not answered" vs "not visited" legend).
  ///
  /// The caller bounds-checks against its own question list.
  void goTo(int index) {
    timer.enterQuestion(index);
    run.goTo(index);
  }

  /// Rebuilds and restarts the clock for a reattempt.
  void restart({required bool hasQuestions}) {
    run.startedAt = DateTime.now().toUtc();
    timer = _timerBuilder();
    timer.start();
    if (hasQuestions) timer.enterQuestion(0);
    running = true;
  }

  /// Stops the sitting: the clock is graded by the shell, the ticker stops.
  void stop() {
    running = false;
    ticker.stop();
  }

  void dispose() => ticker.dispose();
}
