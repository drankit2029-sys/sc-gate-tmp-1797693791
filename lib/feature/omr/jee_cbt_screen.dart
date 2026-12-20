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
import '../common/motion.dart';
import '../common/omr_timer.dart';
import 'attempt_run.dart';
import 'attempt_ticker.dart';
import '../syllabus/chapter_titles.dart';
import '../syllabus/syllabus_seed_loader.dart';
import 'attempt_draft.dart';
import 'attempt_draft_autosave.dart';
import 'attempt_history_screen.dart';
import 'attempt_lifecycle.dart';
import 'attempt_mutations.dart';
import 'attempt_submit.dart';
import 'attempt_timer_header.dart';
import 'jee_palette_card.dart';
import 'leave_guard.dart';
import 'numeric_entry.dart';
import 'omr_engine.dart';
import 'omr_mode.dart';
import 'omr_result_view.dart';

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
  late OmrTimer _timer;
  late DateTime _startedAt;

  /// The answer sheet and run flags, shared with the OMR shell.
  final AttemptRun _run = AttemptRun();
  final Map<int, NumericEntry> _numeric = <int, NumericEntry>{};

  late final AttemptTicker _ticker;

  /// Repaints only the timer header once per tick (r90 panel: the whole
  /// attempt body used to rebuild every second).

  late final SettingsRepository _settings;

  /// Draft key is per paper: a different paper never resumes this one.
  String get _draftKey => 'jee.draft.${widget.paper.paperId}';

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _questions = widget.paper.questions;
    _startedAt = DateTime.now().toUtc();
    _timer = _buildTimer();
    // The exam window opens with the attempt (R2-5): no separate pre-exam
    // formality step exists in this flow.
    _timer.startWindow();
    _timer.start();
    if (_questions.isNotEmpty) {
      _timer.enterQuestion(0);
      _run.visited.add(0);
    }
    _attemptRunning = true;
    _ticker = AttemptTicker(
      readTimer: () => _timer,
      interval: widget.tickInterval,
      canExpire: () => mounted && _run.result == null && !resumePromptOpen,
      onExpired: () => unawaited(_finishAttempt()),
    );
    _startTicker();
    _settings = widget.settings;
    final seedLoader = widget.seedLoader;
    if (seedLoader != null) unawaited(_loadChapterTitles(seedLoader));
    unawaited(offerResume());
  }

  /// Whether an attempt is on screen (the timer exists only then).
  bool _attemptRunning = false;

  // The pause/resume rule is shared with the OMR shell (AttemptLifecycle).
  @override
  OmrTimer get attemptTimer => _timer;

  @override
  bool get attemptRunning => _attemptRunning;

  @override
  bool get attemptResumePending => resumePromptOpen;

  @override
  void restartAttemptTicker() => _startTicker();

  @override
  void pauseAttemptTicker() => _ticker.stop();

  @override
  Future<void> finishAttempt() => _finishAttempt();

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _ticker.dispose();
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
    _ticker.start();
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
      startedAt: _startedAt,
      timer: _timer,
      submitted: _run.submitted,
      answers: _run.answers,
      visited: _run.visited.toList()..sort(),
      numeric: <int, String>{
        for (final entry in _numeric.entries)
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
    final restored = restoreAttemptDraft(
      draft,
      questionCount: _questions.length,
      clock: widget.clock,
    );
    final numeric = <int, NumericEntry>{};
    for (final entry in draft.numeric.entries) {
      // parse keeps a leading '-' (the old char replay dropped it).
      // The question's own mode, not the exam's: a decimal answer on a
      // Main paper was reparsed as an integer (r99 panel).
      final rebuilt = NumericEntry.parse(
        entry.value,
        fractionDigits: _fractionDigitsFor(entry.key),
      );
      if (rebuilt.isNotEmpty) numeric[entry.key] = rebuilt;
    }
    setState(() {
      _run.answers
        ..clear()
        ..addAll(restored.answers);
      _numeric
        ..clear()
        ..addAll(numeric);
      _run.visited
        ..clear()
        ..addAll(draft.visited)
        ..add(restored.index);
      _run.index = restored.index;
      _startedAt = draft.startedAt;
    });
    final timer = restored.timer;
    if (timer == null) return;
    // Dead time is debited from both clocks: a kill is not a free pause.
    _timer = timer;
    _attemptRunning = true;
    _startTicker();
  }

  /// Per-question time in milliseconds, persisted with the draft and result.
  void _goTo(int index) {
    if (index < 0 || index >= _questions.length) return;
    _timer.enterQuestion(index);
    setState(() {
      _run.index = index;
      _run.visited.add(index);
    });
    scheduleDraftSave();
  }

  void _selectOption(int option) {
    AttemptMutations.selectOption(
      _run.answers,
      _run.index,
      option,
      multi: _questions[_run.index].isMultiKey,
    );
    scheduleDraftSave();
    setState(() {});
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

  /// The empty entry for question [index], in that question's mode.
  NumericEntry _emptyEntryFor(int index) {
    final digits = _fractionDigitsFor(index);
    return digits > 0
        ? NumericEntry.decimal(fractionDigits: digits)
        : NumericEntry.empty;
  }

  NumericEntry get _entry => _numeric[_run.index] ?? _emptyEntryFor(_run.index);

  void _enterDigit(int digit) {
    final entry = _entry.appendDigit(digit);
    _numeric[_run.index] = entry;
    _applyNumeric(entry);
  }

  void _enterDot() {
    final entry = _entry.appendDot();
    _numeric[_run.index] = entry;
    _applyNumeric(entry);
  }

  void _backspace() {
    final entry = _entry.backspace();
    _numeric[_run.index] = entry;
    _applyNumeric(entry);
  }

  void _toggleSign() {
    final entry = _entry.toggleSign();
    _numeric[_run.index] = entry;
    _applyNumeric(entry);
  }

  void _clearNumeric() {
    _numeric[_run.index] = _emptyEntryFor(_run.index);
    _applyNumeric(_numeric[_run.index]!);
  }

  /// Mirrors the keypad text into the answer sheet. An empty entry keeps a
  /// review flag (NTA clears the value, not the mark) and otherwise removes
  /// the answer.
  void _applyNumeric(NumericEntry entry) {
    final value = entry.decimalValue;
    final current = _run.answers[_run.index];
    final marked = current?.isMarkedForReview ?? false;
    if (value == null) {
      if (marked) {
        _run.answers[_run.index] = const Answer.markedForReview();
      } else {
        _run.answers.remove(_run.index);
      }
    } else {
      // A decimal entry keeps its exact text; an integer stays the legacy
      // int answer so every stored payload and comparison is unchanged.
      final text = entry.canonicalText;
      final decimal = text.contains('.');
      _run.answers[_run.index] = marked
          ? Answer.markedForReview(
              option: decimal ? null : value.toInt(),
              numericText: decimal ? text : null,
            )
          : decimal
          ? Answer.numericText(text)
          : Answer.numeric(value.toInt());
    }
    scheduleDraftSave();
    setState(() {});
  }

  void _clearAnswer() {
    if (_run.answers[_run.index] == null) return;
    if (_isNumeric(_run.index)) {
      // Keep the paper's numeric mode: an Advanced question accepts two
      // decimals, and an integer-mode entry silently disabled the dot key
      // after Clear (r97 panel).
      _numeric[_run.index] = _emptyEntryFor(_run.index);
    }
    AttemptMutations.clearAnswer(_run.answers, _run.index);
    scheduleDraftSave();
    setState(() {});
  }

  void _toggleMark() {
    final unmarking = _run.answers[_run.index]?.isMarkedForReview ?? false;
    AttemptMutations.toggleMark(_run.answers, _run.index);
    final option = _run.answers[_run.index]?.option;
    final text = _run.answers[_run.index]?.numericText;
    // Unmarking a numeric answer must restore its numeric type, which the
    // shared algebra cannot know about.
    if (unmarking && text != null && _isNumeric(_run.index)) {
      _run.answers[_run.index] = Answer.numericText(text);
    } else if (unmarking && option != null && _isNumeric(_run.index)) {
      _run.answers[_run.index] = Answer.numeric(option);
    }
    scheduleDraftSave();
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
    if (_run.submitted) return;
    _run.submitted = true;
    _attemptRunning = false;
    _ticker.stop();
    _timer.finish();

    final outcome = await gradeAndArchive(
      paper: widget.paper,
      answers: _run.answers,
      timer: _timer,
      startedAt: _startedAt,
      draftKey: _draftKey,
      attempts: widget.attempts,
      questions: widget.questions,
      commit: commitDraftAndSave,
    );
    final result = outcome.result;
    final save = outcome.save;

    if (!mounted) return;
    setState(() {
      _run.result = result;
      _run.saveError = save.error;
      _run.draftSaved = save.draftSaved;
      _run.savedAttemptId = save.attemptId;
    });
  }

  void _reattempt() {
    setState(() {
      _run.answers.clear();
      _numeric.clear();
      _run.visited.clear();
      _run.index = 0;
      _run.result = null;
      _run.saveError = null;
      _run.draftSaved = true;
      _run.savedAttemptId = null;
      _run.submitted = false;
      _startedAt = DateTime.now().toUtc();
      _timer = _buildTimer();
      _timer.start();
      if (_questions.isNotEmpty) {
        _timer.enterQuestion(0);
        _run.visited.add(0);
      }
    });
    discardPendingDraft();
    _attemptRunning = true;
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
                  child: OmrResultView(
                    result: result,
                    paper: widget.paper,
                    mode: OmrMode.full,
                    chapterTitles: _chapterTitles,
                    showPerQuestionReview: true,
                    timeSpent: _timer.snapshotTimeSpent(),
                    saveError: _run.saveError,
                    draftSaved: _run.draftSaved,
                    onReattempt: _reattempt,
                    onDone: () => Navigator.of(context).maybePop(),
                    onAddWrongAnswersToVault:
                        _run.savedAttemptId == null || widget.cards == null
                        ? null
                        : (wrong) => addWrongAnswersToVault(
                            context,
                            widget.cards!,
                            _run.savedAttemptId!,
                            wrong,
                          ),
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
