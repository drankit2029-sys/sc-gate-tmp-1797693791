/// The NEET bubbling sitting, split out of omr_screen.dart.
///
/// A part, not a library: the imports stay in the parent, exactly like
/// the data-layer part files (r96 panel: one file held the import screen
/// and the attempt UI).
part of 'omr_screen.dart';

/// The bubbling sitting for one imported paper.
///
/// [mode] switches between the full mock and the burst drill (10 preset
/// questions, 30 minutes, stall bail-out, post-set review).
///
/// [tickInterval] drives the one-second clock repaint; `Duration.zero`
/// disables the timers (widget tests use that so `pumpAndSettle` settles).
class OmrAttemptView extends StatefulWidget {
  const OmrAttemptView({
    super.key,
    required this.paper,
    required this.attempts,
    required this.settings,
    this.cards,
    this.mode = OmrMode.full,
    this.tickInterval = const Duration(seconds: 1),
    this.clock,
    this.questions,
    this.burstOffset = 0,
    this.seedLoader,
    this.onAttemptSubmitted,
  });

  final PaperImport paper;
  final AttemptRepository attempts;

  /// Syllabus loader for chapter titles in the result breakdown; null keeps
  /// the raw ids.
  final SyllabusSeedLoader? seedLoader;
  final SettingsRepository settings;

  /// Bank repository: when present, the graded attempt folds into chapter
  /// mastery (the mock is the strongest evidence the coach gets).
  final QuestionRepository? questions;

  /// Vault access for the result's bulk "add wrong answers" action; null
  /// hides it (tests that do not exercise the Vault).
  final CardRepository? cards;
  final OmrMode mode;
  final Duration tickInterval;

  /// Wall clock for the countdown; tests inject a fixed one so goldens do
  /// not depend on the second a run lands in.
  final DateTime Function()? clock;

  /// Where the burst drill starts in the paper (rotated across repeats).
  final int burstOffset;

  /// Called once per successful submit (R2-12): the burst offset advances
  /// on submit, not on drill start, so an abandoned drill repeats its slice.
  final void Function()? onAttemptSubmitted;

  @override
  State<OmrAttemptView> createState() => _OmrAttemptViewState();
}

class _OmrAttemptViewState extends State<OmrAttemptView>
    with
        DraftLifecycleFlush<OmrAttemptView>,
        AttemptDraftAutosave<OmrAttemptView>,
        WidgetsBindingObserver,
        AttemptLifecycle<OmrAttemptView> {
  late final PaperImport _paper;
  late final List<PaperQuestion> _questions;
  late OmrTimer _timer;
  late DateTime _startedAt;

  final Map<int, Answer> _answers = <int, Answer>{};
  int _index = 0;

  /// Questions the student has seen: the palette separates "not answered"
  /// (visited) from "not visited" with a dash, and its legend promises that
  /// distinction (r94 panel).
  final Set<int> _visited = <int>{};
  bool _submitted = false;
  bool _stallPromptOpen = false;
  DateTime _lastInteractionAt = DateTime.now();
  OmrResult? _result;
  String? _saveError;

  /// Id of the attempt saved for the shown result; the bulk Vault action
  /// needs it (null when the save failed).
  int? _savedAttemptId;
  bool _draftSaved = true;

  Timer? _ticker;

  /// Repaints only the timer header once per tick (r90 panel: the whole
  /// attempt body used to rebuild every second).
  final ValueNotifier<int> _tick = ValueNotifier<int>(0);
  Timer? _stallTimer;

  late final SettingsRepository _settings;

  /// Scrolls the palette when navigation moves the current bubble out of the
  /// 4-row viewport (180 questions = 30 rows, so most of them are off-screen).
  final ScrollController _paletteScroll = ScrollController();

  /// One stable key per palette bubble: [_revealPaletteBubble] needs the
  /// current bubble's render object, and a key created in build would move
  /// between siblings on every navigation.
  final Map<int, GlobalKey> _paletteKeys = <int, GlobalKey>{};

  /// Draft key is per paper and mode: a different paper never resumes this one.
  String get _draftKey => 'omr.draft.${_paper.paperId}.${widget.mode.name}';

  /// Syllabus id -> title for the result breakdown; empty keeps the ids.
  Map<String, String> _chapterTitles = const <String, String>{};

  Future<void> _loadChapterTitles(SyllabusSeedLoader loader) async {
    final titles = await loadChapterTitles(loader);
    if (!mounted) return;
    setState(() => _chapterTitles = titles);
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    final source = widget.paper;
    if (widget.mode == OmrMode.burstDrill) {
      _paper = PaperImport(
        paperId: source.paperId,
        sourceLabel: source.sourceLabel,
        examConfig: source.examConfig,
        sittingLabel: '${source.sittingLabel} · burst drill',
        durationMin: BurstDrill.duration.inMinutes,
        windowMin: null,
        questions: burstSlice(
          source.questions,
          widget.burstOffset,
          BurstDrill.questionCount,
        ),
        marks: source.marks,
      );
    } else {
      _paper = source;
    }
    _questions = _paper.questions;
    _startedAt = DateTime.now().toUtc();
    _timer = _buildTimer();
    // The exam window opens with the attempt (R2-5): there is no separate
    // pre-exam formality step in this flow, so the window and the answering
    // clock share one start. startWindow is called explicitly so the window
    // state is not an accident of startAnswering's `??=`.
    _timer.startWindow();
    _timer.start();
    if (_questions.isNotEmpty) {
      _timer.enterQuestion(0);
      _visited.add(0);
    }
    _attemptRunning = true;
    _startTimers();
    _settings = widget.settings;
    final seedLoader = widget.seedLoader;
    if (seedLoader != null) unawaited(_loadChapterTitles(seedLoader));
    unawaited(offerResume());
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _ticker?.cancel();
    _tick.dispose();
    _stallTimer?.cancel();
    cancelDraftSave();
    _paletteScroll.dispose();
    // Best effort: keep the last change made inside the debounce window.
    unawaited(flushDraft());
    super.dispose();
  }

  OmrTimer _buildTimer() {
    final duration = widget.mode == OmrMode.burstDrill
        ? BurstDrill.duration
        : Duration(minutes: widget.paper.durationMin);
    final windowMin = widget.paper.windowMin;
    final window = widget.mode == OmrMode.burstDrill || windowMin == null
        ? null
        : Duration(minutes: windowMin);
    return OmrTimer(
      answeringDuration: duration,
      windowDuration: window,
      clock: widget.clock,
    );
  }

  /// Whether an attempt is on screen (the timer exists only then).
  bool _attemptRunning = false;

  // The pause/resume rule is shared with the JEE shell; only the timers it
  // starts and stops are this screen's own.
  @override
  OmrTimer get attemptTimer => _timer;

  @override
  bool get attemptRunning => _attemptRunning;

  @override
  void restartAttemptTicker() => _startTimers();

  @override
  void pauseAttemptTicker() {
    _ticker?.cancel();
    _ticker = null;
    _stallTimer?.cancel();
    _stallTimer = null;
  }

  @override
  Future<void> finishAttempt() => _finishAttempt();

  void _startTimers() {
    _ticker?.cancel();
    _stallTimer?.cancel();
    if (widget.tickInterval <= Duration.zero) return;

    _ticker = Timer.periodic(widget.tickInterval, (_) {
      if (!mounted || _result != null) return;
      if (_timer.isExpired) {
        unawaited(_finishAttempt());
        return;
      }
      _tick.value++;
    });

    if (widget.mode == OmrMode.burstDrill) {
      _stallTimer = Timer.periodic(const Duration(seconds: 30), (_) {
        if (!mounted || _result != null || _stallPromptOpen) return;
        if (DateTime.now().difference(_lastInteractionAt) <
            BurstDrill.stallThreshold) {
          return;
        }
        _stallPromptOpen = true;
        unawaited(_showStallPrompt());
      });
    }
  }

  void _noteInteraction() {
    _lastInteractionAt = DateTime.now();
  }

  @override
  bool get draftWritable => !_submitted && _result == null;

  @override
  Future<bool> writeDraft() async {
    final draft = AttemptDraft(
      paperId: _paper.paperId,
      mode: widget.mode.name,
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
      // The palette's visited marks survive a resume like the JEE shell's.
      visited: _visited.toList()..sort(),
      timeSpentMs: _timeSpentMs(),
      paperFingerprint: paperContentFingerprint(_paper),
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
  // the JEE shell in AttemptDraftAutosave; only these hooks are this
  // screen's.
  @override
  SettingsRepository get draftSettings => _settings;

  @override
  String get draftKey => _draftKey;

  @override
  bool draftBelongsTo(AttemptDraft draft) =>
      // Content, not just the id: an edited paper under the same id must not
      // restore its old answers by index onto different questions.
      draft.belongsTo(_paper, mode: widget.mode.name);

  @override
  String get draftDialogPrefix => 'omr';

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
    setState(() {
      _answers
        ..clear()
        ..addAll(restored.answers);
      _index = restored.index;
      _visited
        ..addAll(draft.visited)
        ..add(_index);
      _startedAt = draft.startedAt;
    });
    // The resumed question may be far past the first palette rows.
    _revealPaletteBubble(_index);
    final timer = restored.timer;
    if (timer == null) return;
    // Resume from the stored remaining time minus the time spent dead -
    // never the wall clock alone, and never a free pause.
    _timer = timer;
    _startTimers();
  }

  /// Per-question time in milliseconds, persisted with the draft and result.
  Map<int, int> _timeSpentMs() => <int, int>{
    for (final entry in _timer.snapshotTimeSpent().entries)
      entry.key: entry.value.inMilliseconds,
  };

  Future<void> _showStallPrompt() async {
    final endSet = await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (context) => AlertDialog(
        title: const Text('Still there?'),
        content: const Text(
          'No answer change for over two minutes. End this burst set, or '
          'keep going?',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Keep going'),
          ),
          FilledButton(
            key: const ValueKey('omr-stall-end'),
            onPressed: () => Navigator.pop(context, true),
            child: const Text('End set'),
          ),
        ],
      ),
    );
    _stallPromptOpen = false;
    _noteInteraction();
    if (endSet == true) await _finishAttempt();
  }

  void _selectOption(int option) {
    AttemptMutations.selectOption(
      _answers,
      _index,
      option,
      multi: _questions[_index].isMultiKey,
    );
    _noteInteraction();
    scheduleDraftSave();
    setState(() {});
  }

  void _clearAnswer() {
    if (_answers[_index] == null) return;
    AttemptMutations.clearAnswer(_answers, _index);
    _noteInteraction();
    scheduleDraftSave();
    setState(() {});
  }

  void _toggleMark() {
    AttemptMutations.toggleMark(_answers, _index);
    _noteInteraction();
    scheduleDraftSave();
    setState(() {});
  }

  void _goTo(int index) {
    if (index < 0 || index >= _questions.length) return;
    _timer.enterQuestion(index);
    setState(() {
      _index = index;
      _visited.add(index);
    });
    _noteInteraction();
    scheduleDraftSave();
    _revealPaletteBubble(index);
  }

  /// Keeps the current question's palette bubble inside the palette viewport.
  ///
  /// The palette builds all 180 bubbles inside a 218 px (4-row) viewport, so
  /// Next/Previous (or resuming a draft at question 100) would otherwise move
  /// the current ring below the fold with no indication of where it went: the
  /// ring is the only "current" marker shared by every answer state. The
  /// outer page scrollable is deliberately untouched - only the palette's own
  /// position moves. With the golden's index 0 the palette is already at
  /// offset 0, so the render is unchanged.
  void _revealPaletteBubble(int index) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_paletteScroll.hasClients) return;
      final bubbleContext = _paletteKeys[index]?.currentContext;
      final renderObject = bubbleContext?.findRenderObject();
      if (renderObject is! RenderBox || !renderObject.attached) return;
      final viewport = RenderAbstractViewport.maybeOf(renderObject);
      if (viewport == null) return;
      final position = _paletteScroll.position;
      final revealStart = viewport.getOffsetToReveal(renderObject, 0).offset;
      final top = revealStart - position.pixels;
      final bottom = top + renderObject.size.height;
      const ringRoom =
          FeatureMetrics.omrPaletteRing + FeatureMetrics.omrPaletteRingGap;
      final viewportHeight = position.viewportDimension;
      final double target;
      if (bottom + ringRoom > viewportHeight) {
        target = position.pixels + bottom + ringRoom - viewportHeight;
      } else if (top - ringRoom < 0) {
        target = position.pixels + top - ringRoom;
      } else {
        return;
      }
      _paletteScroll.animateTo(
        target.clamp(position.minScrollExtent, position.maxScrollExtent),
        duration: MotionTokens.durationOf(context, MotionTokens.scrollEnd),
        curve: MotionTokens.scrollEndCurve,
      );
    });
  }

  Future<void> _confirmSubmit() async {
    if (_submitted) return;
    final answered = AnswerSheet(_answers).answeredCount;
    final total = _questions.length;
    final confirmed = await confirmAttemptSubmit(
      context,
      title: widget.mode == OmrMode.burstDrill
          ? 'End burst set?'
          : 'Submit attempt?',
      message:
          'You answered $answered of $total questions. Unanswered questions '
          'score 0; wrong answers score −1.',
      confirmKey: const ValueKey('omr-submit-confirm'),
    );
    if (confirmed) await _finishAttempt();
  }

  Future<void> _finishAttempt() async {
    if (_submitted) return;
    _submitted = true;
    _attemptRunning = false;
    _ticker?.cancel();
    _ticker = null;
    _stallTimer?.cancel();
    _stallTimer = null;
    _timer.finish();

    final result = grade(
      _paper,
      AnswerSheet(_answers),
      timeSpentMs: _timeSpentMs(),
    );
    final save = await archiveAttempt(
      attempts: widget.attempts,
      questions: widget.questions,
      paper: _paper,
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
    if (save.error == null) widget.onAttemptSubmitted?.call();
  }

  void _reattempt() {
    setState(() {
      _answers.clear();
      _index = 0;
      _visited
        ..clear()
        ..add(0);
      _result = null;
      _saveError = null;
      _draftSaved = true;
      _savedAttemptId = null;
      _submitted = false;
      _startedAt = DateTime.now().toUtc();
      _timer = _buildTimer();
      _timer.start();
      if (_questions.isNotEmpty) _timer.enterQuestion(0);
      _attemptRunning = true;
    });
    discardPendingDraft();
    _noteInteraction();
    _startTimers();
  }

  @override
  Widget build(BuildContext context) {
    final result = _result;
    // A live sitting is not abandoned by one stray back gesture: the draft
    // survives either way, but the clock keeps running, so leaving is worth
    // a confirmation (r92 panel).
    final attemptActive =
        result == null && !_submitted && _questions.isNotEmpty;
    return AttemptLeaveGuard(
      active: attemptActive,
      draftFlusher: flushDraft,
      prefix: 'omr',
      child: Scaffold(
        appBar: AppBar(
          title: Text(
            widget.mode == OmrMode.burstDrill
                ? 'Burst drill'
                : 'NEET OMR attempt',
          ),
          actions: [
            if (result == null)
              Padding(
                padding: const EdgeInsets.only(right: 8),
                child: TextButton(
                  key: const ValueKey('omr-submit'),
                  onPressed: _confirmSubmit,
                  child: const Text('Submit'),
                ),
              ),
          ],
        ),
        body: AnimatedSwitcher(
          key: const ValueKey('omr-attempt-result-switcher'),
          duration: MotionTokens.durationOf(context, MotionTokens.swapIn),
          switchInCurve: MotionTokens.swapInCurve,
          switchOutCurve: MotionTokens.swapOutCurve,
          child: result == null
              ? KeyedSubtree(
                  key: const ValueKey('omr-attempt'),
                  child: _attemptBody(context),
                )
              : KeyedSubtree(
                  key: const ValueKey('omr-result'),
                  child: OmrResultView(
                    result: result,
                    paper: _paper,
                    mode: widget.mode,
                    timeSpent: _timer.snapshotTimeSpent(),
                    saveError: _saveError,
                    draftSaved: _draftSaved,
                    chapterTitles: _chapterTitles,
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
        ValueListenableBuilder<int>(
          valueListenable: _tick,
          builder: (context, value, child) =>
              AttemptTimerHeader(timer: _timer, mode: widget.mode),
        ),
        Expanded(
          // The question card is taller than the viewport at rest, so the
          // footer pills are clipped mid-shape at first paint. The fade marks
          // the cut as "more below" (the same affordance as the palette)
          // instead of leaving an open-bottomed card. Depth-0 listener: the
          // palette's own notifications are depth>0 and do not reach it.
          child: ScrollEdgeFade(
            key: const ValueKey('omr-attempt-page-fade'),
            axis: Axis.vertical,
            child: ListView(
              padding: const EdgeInsets.fromLTRB(
                FeatureMetrics.pageHorizontal,
                FeatureMetrics.controlGap,
                FeatureMetrics.pageHorizontal,
                FeatureMetrics.pageHorizontal,
              ),
              children: [
                AttemptPaletteCard(
                  questions: _questions,
                  answers: _answers,
                  visited: _visited,
                  currentIndex: _index,
                  paletteScroll: _paletteScroll,
                  paletteKeys: _paletteKeys,
                  onGoTo: _goTo,
                ),
                const SizedBox(height: FeatureMetrics.omrSectionGap),
                AnimatedSwitcher(
                  key: const ValueKey('omr-question-switcher'),
                  duration: MotionTokens.durationOf(
                    context,
                    MotionTokens.swapIn,
                  ),
                  switchInCurve: MotionTokens.swapInCurve,
                  switchOutCurve: MotionTokens.swapOutCurve,
                  child: KeyedSubtree(
                    key: ValueKey('omr-question-$_index'),
                    // The current question is marked twice: the palette ring
                    // (where you are in the grid) and this rail (which answer
                    // panel is live). See _CurrentQuestionMarker.
                    child: CurrentQuestionMarker(
                      index: _index,
                      child: _questionCard(context, _questions[_index]),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
        _bottomBar(context),
      ],
    );
  }

  // Legend keys are miniatures of the states, not bare colour dots. Round-51
  // census (omr_attempt goldens, 411x891, PIL exact counts): the three 10 px
  // circles were the only unbounded marks in the palette card. Their exact
  // fills were 9x8 answered (#BCC4EF dark / #38345C light), 8x8 marked
  // (#C8A0BC / #8A5F86) and 9x8 unseen (#5E6068 / #C4BFD2), and two keys did
  // not clear 3:1 against the card: unseen is 1.53 dark / 1.72 light, and the
  // marker ink was 1.61 dark (#1B2340) / 1.04 light (#FFFFFF) because the
  // on-container ink was drawn OUTSIDE its container, on the card. Each swatch
  // now carries the same 2 px control side as the bubbles (scheme.outline:
  // 4.42 dark / 6.55 light on the card), so every key has a boundary even when
  // its fill is a calm step, and the marker takes onSurface (8.70 / 16.50 on
  // the card) - it is a label on the card, not ink on the container (the
  // on-container ink stays 5.17-11.58 only when it is ON its fill). The 10 px
  // box is unchanged on purpose: the legend line already ends at x381 of the
  // 382 px content edge, so growing the swatch wraps the last key onto a
  // second run and changes the palette card height.

  Widget _questionCard(BuildContext context, PaperQuestion question) {
    final theme = Theme.of(context);
    final answer = _answers[_index];
    final options = question.options ?? const <String>[];
    final marked = answer?.isMarkedForReview ?? false;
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
                  'Question ${_index + 1} of ${_questions.length}',
                  style: theme.textTheme.labelLarge,
                ),
                const Spacer(),
                if (marked)
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: FeatureMetrics.controlGap,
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
            const SizedBox(height: FeatureMetrics.omrSectionGap),
            Semantics(
              // The switcher swaps the question silently: a screen reader
              // stayed on the old node (r96 panel).
              liveRegion: true,
              child: Text(
                stem.isEmpty
                    ? 'Question ${_index + 1} (no stem text in this imported paper)'
                    : stem,
                key: const ValueKey('omr-stem'),
                // Hierarchy: the stem is the question, the rows below are its
                // answers. Both are 16 sp, and the option label sits on the
                // darker row fill (11.61:1) while the stem sits on the card
                // (8.70:1), so contrast alone ranks the answers above the
                // question (round-54 census: stem 536 exact #F5F3F9 px in a
                // 14-row band, each option label 91-101 px in an 11-12 row
                // band). One weight step (w600 over bodyLarge w400) restores
                // the reading order without changing size, line box or the
                // option rows' geometry.
                style: theme.textTheme.titleMedium?.copyWith(
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
            if (question.imageAsset != null) ...[
              const SizedBox(height: FeatureMetrics.controlGap),
              QuestionDiagram(
                asset: question.imageAsset!,
                caption: question.imageCaption,
                alt: question.imageAlt,
                imageKey: const ValueKey('omr-diagram'),
                radius: FeatureMetrics.omrRadius,
              ),
            ],
            const SizedBox(height: FeatureMetrics.pageGap),
            if (options.isEmpty)
              Text(
                'This question has no options (numeric). NEET bubbling expects '
                'four options, so it grades as unattempted here.',
                style: theme.textTheme.bodySmall,
              ),
            ..._optionTiles(context, options, answer),
            const SizedBox(height: FeatureMetrics.controlGap),
            Wrap(
              spacing: FeatureMetrics.omrOptionGap,
              runSpacing: FeatureMetrics.omrOptionGap,
              children: [
                // Round-58 re-check of the "disabled Clear icon keeps the M3
                // 38% wash" report (light omr_attempt/answered goldens): the
                // icon follows the button foreground in both states. Exact
                // counts in the 24 px icon box (x45-75, y795-818): disabled
                // core #55555F 21 px, AA fringe #8A8A92 30 px; enabled core
                // #444E7C 21 px, fringe #7F85A6 30 px. #8A8A92 is a ~67%
                // coverage blend of #55555F over the card, not the 38%
                // onSurface wash (#A6A5AB): the backspace stroke is thin, so
                // its fringe outnumbers its core. No IconTheme override is
                // needed; a regression test asserts the icon ink equals the
                // resolved foreground in both states.
                OutlinedButton.icon(
                  key: const ValueKey('omr-clear'),
                  onPressed: answer == null ? null : _clearAnswer,
                  style: attemptOutlinedActionStyle(
                    context,
                    overrideDisabledOutline: true,
                  ),
                  icon: const Icon(Icons.backspace_outlined),
                  label: const Text('Clear'),
                ),
                OutlinedButton.icon(
                  key: const ValueKey('omr-mark'),
                  onPressed: _toggleMark,
                  style: OutlinedButton.styleFrom(
                    minimumSize: const Size(0, FeatureMetrics.controlHeight),
                  ),
                  icon: Icon(marked ? Icons.flag : Icons.flag_outlined),
                  label: Text(marked ? 'Unmark' : 'Mark'),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  List<Widget> _optionTiles(
    BuildContext context,
    List<String> options,
    Answer? answer,
  ) {
    final tiles = <Widget>[];
    for (var option = 0; option < options.length; option++) {
      tiles.add(
        AttemptOptionTile(
          index: _index,
          option: option,
          text: options[option],
          selected: answer?.selectedOptions.contains(option) ?? false,
          onTap: () => _selectOption(option),
          style: AttemptOptionStyle.neet,
        ),
      );
      // Gap BETWEEN rows only: a trailing gap stacked with the footer's
      // controlGap and pushed the Clear/Mark pills 6 px past the viewport
      // cut at rest (round 63/64: the pills were sliced mid-shape).
      if (option < options.length - 1) {
        tiles.add(const SizedBox(height: FeatureMetrics.omrOptionGap));
      }
    }
    return tiles;
  }

  Widget _bottomBar(BuildContext context) {
    return AttemptNavBar(
      keyPrefix: 'omr',
      isFirst: _index == 0,
      isLast: _index == _questions.length - 1,
      onPrevious: () => _goTo(_index - 1),
      onNext: () => _goTo(_index + 1),
      // The OMR screen repaints the disabled side; the JEE shell has
      // always used the theme's own outline.
      overrideDisabledOutline: true,
    );
  }
}
