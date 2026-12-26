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

import 'package:material_ui/material_ui.dart';

import '../../core/import/paper_import.dart';
import '../../data/repositories/question_repository.dart';
import '../../data/repositories/study_repository.dart';
import '../common/omr_timer.dart';
import 'attempt_draft.dart';
import 'attempt_mutations.dart';
import 'attempt_run.dart';
import 'attempt_submit.dart';
import 'attempt_ticker.dart';
import 'omr_engine.dart';

/// Builds a sitting timer from a paper's durations, shared by both shells.
///
/// The only difference between them was the burst drill: its fixed answering
/// length replaces the paper's, and the window is dropped (there is no
/// formalities window in a drill).
OmrTimer buildAttemptTimer({
  required int durationMin,
  required int? windowMin,
  required DateTime Function()? clock,
  Duration? burstDuration,
}) => OmrTimer(
  answeringDuration: burstDuration ?? Duration(minutes: durationMin),
  windowDuration: burstDuration != null || windowMin == null
      ? null
      : Duration(minutes: windowMin),
  clock: clock,
);

class AttemptController {
  AttemptController({
    required this.timerBuilder,
    required this.tickInterval,
    required this.canExpire,
    required this.onExpired,
  });

  /// Builds the sitting's clock; called on start, resume adopt and reattempt.
  final OmrTimer Function() timerBuilder;
  final Duration tickInterval;
  final bool Function() canExpire;
  final VoidCallback onExpired;

  /// The answer sheet and run flags.
  final AttemptRun run = AttemptRun();

  /// The sitting's clock; built by [start] and replaced on resume or
  /// reattempt, so the shells read it through here rather than owning it.
  late OmrTimer timer;

  /// Repaints the timer band once per tick; started by [start].
  late final AttemptTicker ticker = AttemptTicker(
    readTimer: () => timer,
    interval: tickInterval,
    canExpire: canExpire,
    onExpired: onExpired,
  );

  /// Whether an attempt is on screen (the clock exists only then).
  bool running = false;

  /// Shell hook after every answer mutation: note the interaction, schedule
  /// the draft save and rebuild. Set once by each shell.
  VoidCallback? onMutated;

  /// Selects [option] for the current question (a multi-correct question
  /// toggles it, a single-choice one replaces the answer).
  void selectOption(int option, {required bool multi}) {
    AttemptMutations.selectOption(run.answers, run.index, option, multi: multi);
    onMutated?.call();
  }

  /// Clears the current answer; returns whether there was one to clear.
  bool clearAnswer() {
    if (run.answers[run.index] == null) return false;
    AttemptMutations.clearAnswer(run.answers, run.index);
    onMutated?.call();
    return true;
  }

  /// Flips the marked-for-review flag of the current question.
  void toggleMark() {
    AttemptMutations.toggleMark(run.answers, run.index);
    onMutated?.call();
  }

  /// Starts the sitting: stamps the start, opens the exam window and the
  /// answering clock, marks the first question, and marks the attempt
  /// running.
  ///
  /// The exam window opens with the attempt (R2-5): there is no separate
  /// pre-exam formality step in this flow.
  void start({required bool hasQuestions}) {
    run.startedAt = DateTime.now().toUtc();
    timer = timerBuilder();
    timer.startWindow();
    timer.start();
    if (hasQuestions) {
      timer.enterQuestion(0);
      run.visited.add(0);
    }
    running = true;
  }

  /// Applies a stored draft's shared half: the answer sheet, the run flags,
  /// the start stamp and - when the draft carries one - its resumed clock.
  ///
  /// The shell keeps what is its own: numeric entries and palette reveal,
  /// then it restarts its timers.
  ({Map<int, Answer> answers, int index, OmrTimer? timer}) restoreDraft(
    AttemptDraft draft, {
    required int questionCount,
    DateTime Function()? clock,
  }) {
    final restored = restoreAttemptDraft(
      draft,
      questionCount: questionCount,
      clock: clock,
    );
    run.applyRestored(
      answers: restored.answers,
      index: restored.index,
      visited: draft.visited,
    );
    run.startedAt = draft.startedAt;
    final timer = restored.timer;
    if (timer != null) this.timer = timer;
    return restored;
  }

  /// Moves to [index]: enters that question's clock slice and marks it
  /// visited (the palette's "not answered" vs "not visited" legend).
  ///
  /// The caller bounds-checks against its own question list.
  void goTo(int index) {
    timer.enterQuestion(index);
    run.goTo(index);
  }

  /// Grades and archives the sitting, storing the result on [run].
  ///
  /// The shell supplies the paper-specific pieces, then refreshes its own
  /// view: this owns the once-only guard, the run bookkeeping and the clock.
  Future<OmrResult?> submit({
    required PaperImport paper,
    required String draftKey,
    required AttemptRepository attempts,
    required QuestionRepository? questions,
    required Future<({String? error, bool draftSaved})> Function(
      Future<void> Function() insert,
    )
    commit,
  }) async {
    if (run.submitted) return null;
    run.submitted = true;
    stop();
    timer.finish();
    final outcome = await gradeAndArchive(
      paper: paper,
      answers: run.answers,
      timer: timer,
      startedAt: run.startedAt,
      draftKey: draftKey,
      attempts: attempts,
      questions: questions,
      commit: commit,
    );
    run.recordSubmit(outcome.result, outcome.save);
    return outcome.result;
  }

  /// Clears the run and restarts the clock for a reattempt.
  void reattempt({required bool hasQuestions}) {
    run.reset();
    restart(hasQuestions: hasQuestions);
  }

  /// Rebuilds and restarts the clock for a reattempt.
  void restart({required bool hasQuestions}) {
    run.startedAt = DateTime.now().toUtc();
    timer = timerBuilder();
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
