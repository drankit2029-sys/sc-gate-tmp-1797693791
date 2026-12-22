/// JEE CBT attempt shell (M5b).
///
/// 75 questions (60 MCQ Section A + 15 integer Section B) over the same
/// pure-Dart grading engine, timer and result view as the NEET OMR (M5a):
///
/// - Marking follows the paper's exam config (JEE Main: +4/-1 in both
///   sections, including numericals; JEE Advanced: per-paper scheme such as
///   multi-correct partial marks).
/// - Section B answers are typed on an on-screen numeric keypad, not bubbled
///   (research/02 §2.2 and §5 `[J25]`); no device keyboard is used.
/// - Dropped questions award +4 to every candidate whatever they entered
///   (FEATURE_SET §3-A6, 02§1.2; JEE Section-B dropped rule J27 §2.4.2).
///
/// Subject awareness is derived from the syllabus seed id prefix
/// (`phy-` / `chem-` / `math-`) because that is the only reliable subject
/// encoding in an imported paper. A paper without those prefixes shows
/// "General" instead of guessing; question/section is always derived from the
/// payload (options present = Section A MCQ, no options = Section B integer).
library;

import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../../core/import/paper_import.dart';
import '../../core/lifecycle/draft_lifecycle_flush.dart';
import '../../data/repositories/question_repository.dart';
import '../../data/repositories/study_repository.dart';
import '../common/attempt_nav_bar.dart';
import '../common/attempt_option_tile.dart';
import '../common/attempt_question_card.dart';
import '../common/feature_metrics.dart';
import '../common/matrix_input.dart';
import '../common/motion.dart';
import '../common/omr_timer.dart';
import 'attempt_controller.dart';
import 'attempt_run.dart';
import '../syllabus/chapter_titles.dart';
import '../syllabus/syllabus_seed_loader.dart';
import 'attempt_draft.dart';
import 'attempt_draft_autosave.dart';
import 'attempt_lifecycle.dart';
import 'attempt_submit.dart';
import 'attempt_timer_header.dart';
import 'jee_palette_card.dart';
import 'leave_guard.dart';
import 'numeric_answers.dart';
import 'numeric_entry.dart';
import 'numeric_keypad.dart';
import 'omr_engine.dart';
import 'omr_mode.dart';
import 'omr_result_wiring.dart';

part 'jee_cbt_parts.dart';

/// The JEE CBT sitting for one imported `jee-main` paper.
///
/// [tickInterval] drives the one-second clock repaint; `Duration.zero`
/// disables the timer so widget tests can use `pumpAndSettle`.
class JeeCbtScreen extends StatefulWidget {
  const JeeCbtScreen({
    super.key,
    required this.paper,
    required this.attempts,
    required this.settings,
    this.questions,
    this.cards,
    this.seedLoader,
    this.tickInterval = const Duration(seconds: 1),
    this.clock,
    this.resumeConfirmed = false,
  });

  final PaperImport paper;
  final AttemptRepository attempts;
  final SettingsRepository settings;

  /// Wrong answers can be sent to the Vault (same action as the NEET
  /// result); null hides it.
  final CardRepository? cards;

  /// Bank repository: when present, the graded attempt folds into chapter
  /// mastery (same rule as the OMR attempt).
  final QuestionRepository? questions;

  /// Syllabus loader for chapter titles in the result breakdown; null keeps
  /// the raw ids.
  final SyllabusSeedLoader? seedLoader;

  /// Injectable wall clock (expiry and resume maths), like the OMR shell's;
  /// tests advance it instead of waiting a real minute.
  final DateTime Function()? clock;

  /// The caller already confirmed the resume (the OMR resume card): the
  /// stored draft is applied without a second dialog (r103 panel).
  final bool resumeConfirmed;
  final Duration tickInterval;

  @override
  State<JeeCbtScreen> createState() => _JeeCbtScreenState();
}

class _JeeCbtScreenState extends State<JeeCbtScreen>
    with
        DraftLifecycleFlush<JeeCbtScreen>,
        AttemptDraftAutosave<JeeCbtScreen>,
        WidgetsBindingObserver,
        AttemptLifecycle<JeeCbtScreen> {
  late final List<PaperQuestion> _questions;

  /// The answer sheet, clock and repaint ticker, shared with the OMR shell.
  late final AttemptController _controller;
  AttemptRun get _run => _controller.run;
  OmrTimer get _timer => _controller.timer;
  late final NumericAnswers _numeric;

  late final SettingsRepository _settings;

  /// Draft key is per paper: a different paper never resumes this one.
  String get _draftKey => 'jee.draft.${widget.paper.paperId}';

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _questions = widget.paper.questions;
    _controller = AttemptController(
      timerBuilder: _buildTimer,
      tickInterval: widget.tickInterval,
      canExpire: () => mounted && _run.result == null && !resumePromptOpen,
      onExpired: () => unawaited(_finishAttempt()),
    );
    _controller.onMutated = scheduleDraftSave;
    _numeric = NumericAnswers(run: _run, fractionDigitsFor: _fractionDigitsFor);
    _controller.start(hasQuestions: _questions.isNotEmpty);
    _startTicker();
    _settings = widget.settings;
    final seedLoader = widget.seedLoader;
    if (seedLoader != null) unawaited(_loadChapterTitles(seedLoader));
    unawaited(offerResume(confirmed: widget.resumeConfirmed));
  }

  // The pause/resume rule is shared with the OMR shell (AttemptLifecycle).
  @override
  OmrTimer get attemptTimer => _timer;

  @override
  bool get attemptRunning => _controller.running;

  @override
  bool get attemptResumePending => resumePromptOpen;

  @override
  void restartAttemptTicker() => _startTicker();

  @override
  void pauseAttemptTicker() => _controller.ticker.stop();

  @override
  Future<void> finishAttempt() => _finishAttempt();

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _controller.dispose();
    cancelDraftSave();
    // Best effort: keep the last change made inside the debounce window.
    unawaited(flushDraft());
    super.dispose();
  }

  OmrTimer _buildTimer() {
    final windowMin = widget.paper.windowMin;
    return OmrTimer(
      answeringDuration: Duration(minutes: widget.paper.durationMin),
      windowDuration: windowMin == null ? null : Duration(minutes: windowMin),
      clock: widget.clock,
    );
  }

  /// Syllabus id -> title for the result breakdown; empty keeps the ids.
  Map<String, String> _chapterTitles = const <String, String>{};

  Future<void> _loadChapterTitles(SyllabusSeedLoader loader) async {
    final titles = await loadChapterTitles(loader);
    if (!mounted) return;
    setState(() => _chapterTitles = titles);
  }

  void _startTicker() {
    _controller.ticker.start();
  }

  bool _isNumeric(int index) =>
      _questions[index].type == PaperQuestionType.numeric;

  @override
  bool get draftWritable => !_run.submitted && _run.result == null;

  @override
  Future<bool> writeDraft() async {
    final draft = buildAttemptDraft(
      paperId: widget.paper.paperId,
      index: _run.index,
      startedAt: _run.startedAt,
      timer: _timer,
      submitted: _run.submitted,
      answers: _run.answers,
      visited: _run.visited.toList()..sort(),
      numeric: <int, String>{
        for (final entry in _numeric.entries.entries)
          if (entry.value.isNotEmpty) entry.key: entry.value.text,
      },
      paperFingerprint: paperContentFingerprint(widget.paper),
    );
    // A failed draft write must never interrupt the attempt, but the
    // student should hear once that a crash would lose the answers.
    return persistAttemptDraft(
      _settings,
      _draftKey,
      draft,
      onFailure: showDraftSaveFailure,
    );
  }

  // The draft wiring (clear, resume offer, expired salvage) is shared with
  // the OMR shell in AttemptDraftAutosave; only these hooks are this
  // screen's.
  @override
  SettingsRepository get draftSettings => _settings;

  @override
  String get draftKey => _draftKey;

  @override
  bool draftBelongsTo(AttemptDraft draft) =>
      // Content, not just the id: an edited paper under the same id must not
      // restore its old answers by index onto different questions.
      draft.belongsTo(widget.paper);

  @override
  String get draftDialogPrefix => 'jee';

  @override
  void applyDraft(AttemptDraft draft) => _applyDraft(draft);

  @override
  Future<bool> salvageExpiredDraft(AttemptDraft draft) async {
    if (!draftWritable) return false;
    _applyDraft(draft);
    await _finishAttempt();
    return true;
  }

  void _applyDraft(AttemptDraft draft) {
    // The controller restores the answer sheet, start stamp and clock;
    // dead time is debited from both clocks (a kill is not a free pause).
    final restored = _controller.restoreDraft(
      draft,
      questionCount: _questions.length,
      clock: widget.clock,
    );
    // parse keeps a leading '-' (the old char replay dropped it) and the
    // question's own mode decides the fraction digits (a decimal answer on
    // a Main paper was reparsed as an integer - r99 panel). Inside
    // setState: restoreDraft mutates the run, and the screen must rebuild
    // to show the restored question.
    setState(() => _numeric.restore(draft.numeric));
    if (restored.timer == null) return;
    _controller.running = true;
    _startTicker();
  }

  /// Per-question time in milliseconds, persisted with the draft and result.
  void _goTo(int index) {
    if (index < 0 || index >= _questions.length) return;
    // One navigation rule for both shells: the controller enters the
    // question's clock slice and marks it visited (s11).
    setState(() => _controller.goTo(index));
    scheduleDraftSave();
  }

  /// Toggles one matrix cell and mirrors the whole mapping into the sheet.
  void _toggleMatrix(int index, String row, String col) {
    final answer = _run.answers[index];
    // The answer sheet is the one owner: a resumed draft restores it, so
    // the grid derives from it. A side map stayed empty after resume and
    // the next tap overwrote the student's earlier selections (r105 panel).
    final rows = <String, Set<String>>{
      for (final entry
          in (answer?.matrixRows ?? const <String, List<String>>{}).entries)
        entry.key: entry.value.toSet(),
    };
    final columns = rows.putIfAbsent(row, () => <String>{});
    if (!columns.remove(col)) columns.add(col);
    if (columns.isEmpty) rows.remove(row);
    final marked = answer?.isMarkedForReview ?? false;
    if (rows.isEmpty) {
      if (marked) {
        _run.answers[index] = const Answer.markedForReview();
      } else {
        _run.answers.remove(index);
      }
    } else {
      _run.answers[index] = Answer.matrix(<String, List<String>>{
        for (final entry in rows.entries) entry.key: entry.value.toList(),
      }, markedForReview: marked);
    }
    scheduleDraftSave();
    setState(() {});
  }

  void _selectOption(int option) {
    setState(
      () => _controller.selectOption(
        option,
        multi: _questions[_run.index].isMultiKey,
      ),
    );
  }

  /// JEE Advanced numericals accept up to two decimals (official 2026
  /// Paper 1 instructions); JEE Main stays integer.
  bool get _advanced => widget.paper.examConfig == ExamConfigs.jeeAdvanced;

  /// Fraction digits for question [index].
  ///
  /// Advanced numericals allow two (official instructions). On any exam a
  /// question whose key carries a decimal needs the dot too: without it the
  /// question can never be answered correctly and a stored decimal is
  /// reparsed as an integer on resume ('0.25' -> '25') - r99 panel.
  int _fractionDigitsFor(int index) {
    if (_advanced) return 2;
    if (index < 0 || index >= _questions.length) return 0;
    final text = _questions[index].correctKeyText;
    return text != null && text.contains('.') ? 2 : 0;
  }

  NumericEntry get _entry => _numeric.entry;

  /// Runs one keypad action and mirrors its consequences (draft save and a
  /// repaint) - the same wrapper for every key.
  void _numericAction(void Function() action) {
    action();
    scheduleDraftSave();
    setState(() {});
  }

  void _clearAnswer() {
    if (_run.answers[_run.index] == null) return;
    if (_isNumeric(_run.index)) {
      // Keep the paper's numeric mode: an Advanced question accepts two
      // decimals, and an integer-mode entry silently disabled the dot key
      // after Clear (r97 panel).
      _numeric.resetEntry();
    }
    _controller.clearAnswer();
    setState(() {});
  }

  void _toggleMark() {
    final unmarking = _run.answers[_run.index]?.isMarkedForReview ?? false;
    _controller.toggleMark();
    final option = _run.answers[_run.index]?.option;
    final text = _run.answers[_run.index]?.numericText;
    // Unmarking a numeric answer must restore its numeric type, which the
    // shared algebra cannot know about.
    if (unmarking && text != null && _isNumeric(_run.index)) {
      _run.answers[_run.index] = Answer.numericText(text);
    } else if (unmarking && option != null && _isNumeric(_run.index)) {
      _run.answers[_run.index] = Answer.numeric(option);
    }
    setState(() {});
  }

  Future<void> _confirmSubmit() async {
    if (_run.submitted) return;
    final answered = AnswerSheet(_run.answers).answeredCount;
    final total = _questions.length;
    final advanced = widget.paper.examConfig == ExamConfigs.jeeAdvanced;
    final message = advanced
        ? 'You answered $answered of $total questions. Marking follows the JEE (Advanced) scheme (multi-correct questions earn partial marks); unanswered score 0.'
        : 'You answered $answered of $total questions. Section A and Section B both score +4 correct / −1 wrong; unanswered score 0.';
    final confirmed = await confirmAttemptSubmit(
      context,
      title: advanced
          ? 'Submit JEE (Advanced) CBT attempt?'
          : 'Submit JEE CBT attempt?',
      message: message,
      confirmKey: const ValueKey('jee-submit-confirm'),
    );
    if (confirmed) await _finishAttempt();
  }

  Future<void> _finishAttempt() async {
    final result = await _controller.submit(
      paper: widget.paper,
      draftKey: _draftKey,
      attempts: widget.attempts,
      questions: widget.questions,
      commit: commitDraftAndSave,
    );
    if (!mounted || result == null) return;
    setState(() {});
  }

  void _reattempt() {
    setState(() {
      _numeric.resetAll();
      // The controller clears the run, re-stamps the start and rebuilds the
      // clock.
      _controller.reattempt(hasQuestions: _questions.isNotEmpty);
    });
    discardPendingDraft();
    _startTicker();
  }

  @override
  Widget build(BuildContext context) {
    final result = _run.result;
    // Same leave guard as the OMR shell: a live sitting is not abandoned by
    // one stray back gesture (r92 panel).
    final attemptActive =
        result == null && !_run.submitted && _questions.isNotEmpty;
    return AttemptLeaveGuard(
      active: attemptActive,
      draftFlusher: flushDraft,
      prefix: 'jee',
      child: Scaffold(
        appBar: AppBar(
          title: Text(
            widget.paper.examConfig == ExamConfigs.jeeAdvanced
                ? 'JEE (Advanced) CBT'
                : 'JEE (Main) CBT',
          ),
          actions: [
            if (result == null)
              Padding(
                padding: const EdgeInsets.only(right: 8),
                child: TextButton(
                  key: const ValueKey('jee-submit'),
                  onPressed: _confirmSubmit,
                  child: const Text('Submit'),
                ),
              ),
          ],
        ),
        body: AnimatedSwitcher(
          key: const ValueKey('jee-attempt-result-switcher'),
          duration: MotionTokens.durationOf(context, MotionTokens.swapIn),
          switchInCurve: MotionTokens.swapInCurve,
          switchOutCurve: MotionTokens.swapOutCurve,
          child: result == null
              ? KeyedSubtree(
                  key: const ValueKey('jee-attempt'),
                  child: _attemptBody(context),
                )
              : KeyedSubtree(
                  key: const ValueKey('jee-result'),
                  child: omrResultView(
                    context,
                    result: result,
                    paper: widget.paper,
                    mode: OmrMode.full,
                    timer: _timer,
                    run: _run,
                    chapterTitles: _chapterTitles,
                    onReattempt: _reattempt,
                    cards: widget.cards,
                    showPerQuestionReview: true,
                  ),
                ),
        ),
      ),
    );
  }

  Widget _attemptBody(BuildContext context) {
    if (_questions.isEmpty) {
      return const Center(child: Text('This paper has no questions.'));
    }
    return Column(
      children: [
        _timerHeader(context),
        Expanded(
          child: ListView(
            padding: const EdgeInsets.fromLTRB(
              FeatureMetrics.pageHorizontal,
              FeatureMetrics.controlGap,
              FeatureMetrics.pageHorizontal,
              FeatureMetrics.pageHorizontal,
            ),
            children: [
              // Question first: on a phone the 75-button palette alone is
              // taller than the viewport, and the question must never be
              // below the fold.
              AnimatedSwitcher(
                key: const ValueKey('jee-question-switcher'),
                duration: MotionTokens.durationOf(context, MotionTokens.swapIn),
                switchInCurve: MotionTokens.swapInCurve,
                switchOutCurve: MotionTokens.swapOutCurve,
                child: KeyedSubtree(
                  key: ValueKey('jee-question-$_run.index'),
                  child: _questionCard(context, _run.index),
                ),
              ),
              const SizedBox(height: FeatureMetrics.omrSectionGap),
              JeePaletteCard(
                questions: _questions,
                answers: _run.answers,
                currentIndex: _run.index,
                visited: _run.visited,
                onGoTo: _goTo,
              ),
            ],
          ),
        ),
        _bottomBar(),
      ],
    );
  }
}
