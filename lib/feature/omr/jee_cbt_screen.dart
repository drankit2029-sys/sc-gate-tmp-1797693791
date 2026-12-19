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
import 'dart:convert';

import 'package:material_ui/material_ui.dart';

import '../../core/import/paper_import.dart';
import '../../core/lifecycle/draft_lifecycle_flush.dart';
import '../../data/repositories/question_repository.dart';
import '../../data/repositories/study_repository.dart';
import '../common/attempt_nav_bar.dart';
import '../common/attempt_option_tile.dart';
import '../common/feature_metrics.dart';
import '../common/question_diagram.dart';
import '../common/motion.dart';
import '../common/omr_timer.dart';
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

  final Map<int, Answer> _answers = <int, Answer>{};
  final Map<int, NumericEntry> _numeric = <int, NumericEntry>{};
  final Set<int> _visited = <int>{};
  int _index = 0;
  bool _submitted = false;
  OmrResult? _result;
  String? _saveError;
  bool _draftSaved = true;
  int? _savedAttemptId;

  Timer? _ticker;

  /// Repaints only the timer header once per tick (r90 panel: the whole
  /// attempt body used to rebuild every second).
  final ValueNotifier<int> _tick = ValueNotifier<int>(0);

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
      _visited.add(0);
    }
    _attemptRunning = true;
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
  void restartAttemptTicker() => _startTicker();

  @override
  void pauseAttemptTicker() {
    _ticker?.cancel();
    _ticker = null;
  }

  @override
  Future<void> finishAttempt() => _finishAttempt();

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _ticker?.cancel();
    _tick.dispose();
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
    _ticker?.cancel();
    if (widget.tickInterval <= Duration.zero) return;
    _ticker = Timer.periodic(widget.tickInterval, (_) {
      if (!mounted || _result != null) return;
      if (_timer.isExpired) {
        unawaited(_finishAttempt());
        return;
      }
      _tick.value++;
    });
  }

  bool _isNumeric(int index) => _questions[index].type == QuestionType.numeric;

  @override
  bool get draftWritable => !_submitted && _result == null;

  @override
  Future<bool> writeDraft() async {
    final draft = AttemptDraft(
      paperId: widget.paper.paperId,
      index: _index,
      startedAt: _startedAt,
      savedAt: DateTime.now().toUtc(),
      // After a submit, this write is the rescue copy of a failed insert.
      // It keeps the clock: with no clock the next open rebuilt a FULL
      // timer and the failed submit became a free pause (r95 panel). An
      // expired copy is salvaged on reopen - graded again and re-inserted -
      // which retries exactly the insert that failed.
      remainingMs: _timer.remaining.inMilliseconds,
      windowMs: _submitted || _timer.windowDuration == null
          ? null
          : _timer.windowRemaining.inMilliseconds,
      answers: AttemptDraft.encodeAnswers(_answers),
      visited: _visited.toList()..sort(),
      numeric: <int, String>{
        for (final entry in _numeric.entries)
          if (entry.value.isNotEmpty) entry.key: entry.value.text,
      },
      timeSpentMs: _timeSpentMs(),
      paperFingerprint: paperContentFingerprint(widget.paper),
    );
    try {
      await _settings.setJson(_draftKey, jsonEncode(draft.toJson()));
      return true;
    } catch (_) {
      // A failed draft write must never interrupt the attempt, but the
      // student should hear once that a crash would lose the answers.
      showDraftSaveFailure();
      return false;
    }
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
      final rebuilt = NumericEntry.parse(
        entry.value,
        fractionDigits: _advanced ? 2 : 0,
      );
      if (rebuilt.isNotEmpty) numeric[entry.key] = rebuilt;
    }
    setState(() {
      _answers
        ..clear()
        ..addAll(restored.answers);
      _numeric
        ..clear()
        ..addAll(numeric);
      _visited
        ..clear()
        ..addAll(draft.visited)
        ..add(restored.index);
      _index = restored.index;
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
  Map<int, int> _timeSpentMs() => <int, int>{
    for (final entry in _timer.snapshotTimeSpent().entries)
      entry.key: entry.value.inMilliseconds,
  };

  void _goTo(int index) {
    if (index < 0 || index >= _questions.length) return;
    _timer.enterQuestion(index);
    setState(() {
      _index = index;
      _visited.add(index);
    });
    scheduleDraftSave();
  }

  void _selectOption(int option) {
    AttemptMutations.selectOption(
      _answers,
      _index,
      option,
      multi: _questions[_index].isMultiKey,
    );
    scheduleDraftSave();
    setState(() {});
  }

  /// JEE Advanced numericals accept up to two decimals (official 2026
  /// Paper 1 instructions); JEE Main stays integer.
  bool get _advanced => widget.paper.examConfig == ExamConfigs.jeeAdvanced;

  NumericEntry get _entry =>
      _numeric[_index] ??
      (_advanced ? NumericEntry.decimal() : NumericEntry.empty);

  void _enterDigit(int digit) {
    final entry = _entry.appendDigit(digit);
    _numeric[_index] = entry;
    _applyNumeric(entry);
  }

  void _enterDot() {
    final entry = _entry.appendDot();
    _numeric[_index] = entry;
    _applyNumeric(entry);
  }

  void _backspace() {
    final entry = _entry.backspace();
    _numeric[_index] = entry;
    _applyNumeric(entry);
  }

  void _toggleSign() {
    final entry = _entry.toggleSign();
    _numeric[_index] = entry;
    _applyNumeric(entry);
  }

  void _clearNumeric() {
    _numeric[_index] = _advanced ? NumericEntry.decimal() : NumericEntry.empty;
    _applyNumeric(_numeric[_index]!);
  }

  /// Mirrors the keypad text into the answer sheet. An empty entry keeps a
  /// review flag (NTA clears the value, not the mark) and otherwise removes
  /// the answer.
  void _applyNumeric(NumericEntry entry) {
    final value = entry.decimalValue;
    final current = _answers[_index];
    final marked = current?.isMarkedForReview ?? false;
    if (value == null) {
      if (marked) {
        _answers[_index] = const Answer.markedForReview();
      } else {
        _answers.remove(_index);
      }
    } else {
      // A decimal entry keeps its exact text; an integer stays the legacy
      // int answer so every stored payload and comparison is unchanged.
      final text = entry.canonicalText;
      final decimal = text.contains('.');
      _answers[_index] = marked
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
    if (_answers[_index] == null) return;
    if (_isNumeric(_index)) {
      _numeric[_index] = NumericEntry.empty;
    }
    AttemptMutations.clearAnswer(_answers, _index);
    scheduleDraftSave();
    setState(() {});
  }

  void _toggleMark() {
    final unmarking = _answers[_index]?.isMarkedForReview ?? false;
    AttemptMutations.toggleMark(_answers, _index);
    final option = _answers[_index]?.option;
    final text = _answers[_index]?.numericText;
    // Unmarking a numeric answer must restore its numeric type, which the
    // shared algebra cannot know about.
    if (unmarking && text != null && _isNumeric(_index)) {
      _answers[_index] = Answer.numericText(text);
    } else if (unmarking && option != null && _isNumeric(_index)) {
      _answers[_index] = Answer.numeric(option);
    }
    scheduleDraftSave();
    setState(() {});
  }

  Future<void> _confirmSubmit() async {
    if (_submitted) return;
    final answered = AnswerSheet(_answers).answeredCount;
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
    if (_submitted) return;
    _submitted = true;
    _attemptRunning = false;
    _ticker?.cancel();
    _ticker = null;
    _timer.finish();

    final result = grade(
      widget.paper,
      AnswerSheet(_answers),
      timeSpentMs: _timeSpentMs(),
    );
    final save = await archiveAttempt(
      attempts: widget.attempts,
      questions: widget.questions,
      paper: widget.paper,
      result: result,
      startedAt: _startedAt,
      now: DateTime.now().toUtc(),
      draftKey: _draftKey,
      commit: commitDraftAndSave,
    );

    if (!mounted) return;
    setState(() {
      _result = result;
      _saveError = save.error;
      _draftSaved = save.draftSaved;
      _savedAttemptId = save.attemptId;
    });
  }

  void _reattempt() {
    setState(() {
      _answers.clear();
      _numeric.clear();
      _visited.clear();
      _index = 0;
      _result = null;
      _saveError = null;
      _draftSaved = true;
      _savedAttemptId = null;
      _submitted = false;
      _startedAt = DateTime.now().toUtc();
      _timer = _buildTimer();
      _timer.start();
      if (_questions.isNotEmpty) {
        _timer.enterQuestion(0);
        _visited.add(0);
      }
    });
    discardPendingDraft();
    _attemptRunning = true;
    _startTicker();
  }

  @override
  Widget build(BuildContext context) {
    final result = _result;
    // Same leave guard as the OMR shell: a live sitting is not abandoned by
    // one stray back gesture (r92 panel).
    final attemptActive =
        result == null && !_submitted && _questions.isNotEmpty;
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
                    saveError: _saveError,
                    draftSaved: _draftSaved,
                    onReattempt: _reattempt,
                    onDone: () => Navigator.of(context).maybePop(),
                    onAddWrongAnswersToVault:
                        _savedAttemptId == null || widget.cards == null
                        ? null
                        : (wrong) => addWrongAnswersToVault(
                            context,
                            widget.cards!,
                            _savedAttemptId!,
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
                  key: ValueKey('jee-question-$_index'),
                  child: _questionCard(context, _index),
                ),
              ),
              const SizedBox(height: FeatureMetrics.omrSectionGap),
              JeePaletteCard(
                questions: _questions,
                answers: _answers,
                currentIndex: _index,
                visited: _visited,
                onGoTo: _goTo,
              ),
            ],
          ),
        ),
        _bottomBar(),
      ],
    );
  }

  Widget _questionCard(BuildContext context, int index) {
    final theme = Theme.of(context);
    final question = _questions[index];
    final answer = _answers[index];
    final options = question.options ?? const <String>[];
    final numeric = question.type == QuestionType.numeric;
    final marked = answer?.isMarkedForReview ?? false;
    final subject = jeeSubjectFor(question.syllabusItemId);
    final stem = question.stemText?.trim() ?? '';

    return Card(
      child: Padding(
        padding: const EdgeInsets.all(FeatureMetrics.cardPadding),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Text(
                  'Question ${index + 1} of ${_questions.length}',
                  style: theme.textTheme.labelLarge,
                ),
                const Spacer(),
                if (marked)
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 8,
                      vertical: 4,
                    ),
                    decoration: BoxDecoration(
                      color: theme.colorScheme.tertiaryContainer,
                      borderRadius: BorderRadius.circular(
                        FeatureMetrics.omrRadius,
                      ),
                    ),
                    child: Text(
                      'Marked for review',
                      style: theme.textTheme.labelSmall?.copyWith(
                        color: theme.colorScheme.onTertiaryContainer,
                      ),
                    ),
                  ),
              ],
            ),
            const SizedBox(height: FeatureMetrics.controlGap),
            Wrap(
              spacing: FeatureMetrics.omrOptionGap,
              runSpacing: 4,
              children: [
                Chip(
                  key: const ValueKey('jee-subject-chip'),
                  label: Text(subject.label),
                  visualDensity: VisualDensity.compact,
                ),
                Chip(
                  key: const ValueKey('jee-section-chip'),
                  label: Text(
                    numeric ? 'Section B · Integer' : 'Section A · MCQ',
                  ),
                  visualDensity: VisualDensity.compact,
                ),
              ],
            ),
            const SizedBox(height: FeatureMetrics.omrSectionGap),
            Text(
              stem.isEmpty
                  ? 'Question ${index + 1} (no stem text in this imported paper)'
                  : stem,
              key: const ValueKey('jee-stem'),
              // Same hierarchy rule as the NEET OMR card: 16 sp stem one
              // weight step above the 16 sp bodyLarge option labels, so the
              // question out-ranks its answers without a size change or a
              // reflow of the option rows.
              style: theme.textTheme.titleMedium?.copyWith(
                fontWeight: FontWeight.w600,
              ),
            ),
            if (question.imageAsset != null) ...[
              const SizedBox(height: FeatureMetrics.controlGap),
              QuestionDiagram(
                asset: question.imageAsset!,
                caption: question.imageCaption,
                alt: question.imageAlt,
                imageKey: const ValueKey('jee-diagram'),
                radius: FeatureMetrics.omrRadius,
              ),
            ],
            const SizedBox(height: FeatureMetrics.pageGap),
            if (numeric)
              _numericPanel(context, index)
            else
              ..._optionTiles(context, index, options, answer),
            const SizedBox(height: FeatureMetrics.controlGap),
            Wrap(
              spacing: FeatureMetrics.omrOptionGap,
              runSpacing: FeatureMetrics.omrOptionGap,
              children: [
                OutlinedButton.icon(
                  key: const ValueKey('jee-clear'),
                  onPressed: answer == null ? null : _clearAnswer,
                  style: OutlinedButton.styleFrom(
                    minimumSize: const Size(0, FeatureMetrics.controlHeight),
                  ),
                  icon: const Icon(Icons.backspace_outlined),
                  label: const Text('Clear'),
                ),
                OutlinedButton.icon(
                  key: const ValueKey('jee-mark'),
                  onPressed: _toggleMark,
                  style: OutlinedButton.styleFrom(
                    minimumSize: const Size(0, FeatureMetrics.controlHeight),
                  ),
                  icon: Icon(marked ? Icons.flag : Icons.flag_outlined),
                  label: Text(marked ? 'Unmark' : 'Mark for review'),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _timerHeader(BuildContext context) {
    // One shared header with the NEET OMR shell (r89 code-structure): only
    // the widget keys differ, and the shared layout is the scale-safe one.
    return ValueListenableBuilder<int>(
      valueListenable: _tick,
      builder: (context, value, child) => AttemptTimerHeader(
        timer: _timer,
        mode: OmrMode.full,
        headerKey: const ValueKey('jee-timer-header'),
        clockKey: const ValueKey('jee-timer'),
      ),
    );
  }

  List<Widget> _optionTiles(
    BuildContext context,
    int index,
    List<String> options,
    Answer? answer,
  ) {
    final tiles = <Widget>[];
    for (var option = 0; option < options.length; option++) {
      tiles.add(
        AttemptOptionTile(
          index: index,
          option: option,
          text: options[option],
          selected: answer?.selectedOptions.contains(option) ?? false,
          onTap: () => _selectOption(option),
          style: AttemptOptionStyle.jee,
        ),
      );
      // Gap BETWEEN rows only, matching the NEET screen: a trailing gap
      // stacked with the footer gap below.
      if (option < options.length - 1) {
        tiles.add(const SizedBox(height: FeatureMetrics.omrOptionGap));
      }
    }
    return tiles;
  }

  Widget _numericPanel(BuildContext context, int index) {
    final theme = Theme.of(context);
    final entry = _numeric[index] ?? NumericEntry.empty;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Container(
          padding: const EdgeInsets.symmetric(
            horizontal: FeatureMetrics.pageHorizontal,
            vertical: FeatureMetrics.omrSectionGap,
          ),
          decoration: BoxDecoration(
            border: Border.all(color: theme.colorScheme.outline),
            borderRadius: BorderRadius.circular(FeatureMetrics.omrRadius),
          ),
          child: Text(
            entry.isEmpty
                ? (_advanced
                      ? 'Enter a number with the keypad (up to two decimals)'
                      : 'Enter an integer with the keypad')
                : entry.text,
            key: const ValueKey('jee-numeric-value'),
            style: entry.isEmpty
                ? theme.textTheme.bodyMedium?.copyWith(
                    color: theme.colorScheme.onSurfaceVariant,
                  )
                : theme.textTheme.headlineSmall,
          ),
        ),
        const SizedBox(height: FeatureMetrics.omrSectionGap),
        _keypad(),
      ],
    );
  }

  Widget _keypad() {
    const rows = <List<int>>[
      <int>[1, 2, 3],
      <int>[4, 5, 6],
      <int>[7, 8, 9],
    ];
    return Column(
      children: [
        for (final row in rows)
          Row(
            children: [
              for (final digit in row)
                Expanded(
                  child: Padding(
                    padding: const EdgeInsets.all(4),
                    child: _keypadButton(
                      key: ValueKey('jee-key-$digit'),
                      label: '$digit',
                      onTap: () => _enterDigit(digit),
                    ),
                  ),
                ),
            ],
          ),
        Row(
          children: [
            Expanded(
              child: Padding(
                padding: const EdgeInsets.all(4),
                child: _keypadButton(
                  key: const ValueKey('jee-key-0'),
                  label: '0',
                  onTap: () => _enterDigit(0),
                ),
              ),
            ),
            if (_advanced)
              Expanded(
                child: Padding(
                  padding: const EdgeInsets.all(4),
                  child: _keypadButton(
                    key: const ValueKey('jee-key-dot'),
                    label: '.',
                    semanticsLabel: 'Decimal point',
                    onTap: _enterDot,
                  ),
                ),
              ),
            Expanded(
              child: Padding(
                padding: const EdgeInsets.all(4),
                child: _keypadButton(
                  key: const ValueKey('jee-key-sign'),
                  label: '±',
                  semanticsLabel: 'Toggle sign',
                  onTap: _toggleSign,
                ),
              ),
            ),
            Expanded(
              child: Padding(
                padding: const EdgeInsets.all(4),
                child: _keypadButton(
                  key: const ValueKey('jee-key-backspace'),
                  label: '⌫',
                  semanticsLabel: 'Backspace',
                  onTap: _backspace,
                ),
              ),
            ),
          ],
        ),
        Row(
          children: [
            Expanded(
              child: Padding(
                padding: const EdgeInsets.all(4),
                child: _keypadButton(
                  key: const ValueKey('jee-key-clear'),
                  label: 'Clear',
                  onTap: _clearNumeric,
                ),
              ),
            ),
          ],
        ),
      ],
    );
  }

  Widget _keypadButton({
    required Key key,
    required String label,
    String? semanticsLabel,
    required VoidCallback onTap,
  }) {
    return OutlinedButton(
      key: key,
      onPressed: onTap,
      style: OutlinedButton.styleFrom(
        minimumSize: const Size.fromHeight(FeatureMetrics.controlHeight),
      ),
      // A screen reader would otherwise read the glyph itself ("±", "⌫").
      child: Text(label, semanticsLabel: semanticsLabel),
    );
  }

  Widget _bottomBar() {
    return AttemptNavBar(
      keyPrefix: 'jee',
      isFirst: _index == 0,
      isLast: _index == _questions.length - 1,
      onPrevious: () => _goTo(_index - 1),
      onNext: () => _goTo(_index + 1),
    );
  }
}
