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
    this.stallCheckInterval = const Duration(seconds: 30),
    this.stallThreshold = BurstDrill.stallThreshold,
    this.seedLoader,
    this.onAttemptSubmitted,
    this.resumeConfirmed = false,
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

  /// How often the burst drill checks for a stall, and how long an idle
  /// stretch counts as one. Injectable so a widget test can prove the
  /// prompt without waiting minutes (r103 panel).
  final Duration stallCheckInterval;
  final Duration stallThreshold;

  /// Called once per successful submit (R2-12): the burst offset advances
  /// on submit, not on drill start, so an abandoned drill repeats its slice.
  final void Function()? onAttemptSubmitted;

  /// The caller already confirmed the resume (the OMR resume card): the
  /// stored draft is applied without a second dialog (r103 panel).
  final bool resumeConfirmed;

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

  /// The answer sheet, clock and repaint ticker, shared with the JEE shell.
  late final AttemptController _controller;
  AttemptRun get _run => _controller.run;
  OmrTimer get _timer => _controller.timer;
  bool _stallPromptOpen = false;

  /// Numeric entries for this paper (a NEET OMR paper with a numeric
  /// question used to be a dead end - r104 panel).
  late final NumericAnswers _numeric;

  /// The shell's wall clock: injected in tests, real otherwise.
  DateTime get _now => widget.clock?.call() ?? DateTime.now();
  late DateTime _lastInteractionAt;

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
    _lastInteractionAt = _now;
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
    _controller = AttemptController(
      timerBuilder: _buildTimer,
      tickInterval: widget.tickInterval,
      canExpire: () => mounted && _run.result == null && !resumePromptOpen,
      onExpired: () => unawaited(_finishAttempt()),
    );
    _controller.onMutated = () {
      _noteInteraction();
      scheduleDraftSave();
    };
    _numeric = NumericAnswers(run: _run, fractionDigitsFor: _fractionDigitsFor);
    _controller.start(hasQuestions: _questions.isNotEmpty);
    _startTimers();
    _settings = widget.settings;
    final seedLoader = widget.seedLoader;
    if (seedLoader != null) unawaited(_loadChapterTitles(seedLoader));
    unawaited(offerResume(confirmed: widget.resumeConfirmed));
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _controller.dispose();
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

  // The pause/resume rule is shared with the JEE shell; only the timers it
  // starts and stops are this screen's own.
  @override
  OmrTimer get attemptTimer => _timer;

  @override
  bool get attemptRunning => _controller.running;

  @override
  bool get attemptResumePending => resumePromptOpen;

  @override
  void restartAttemptTicker() => _startTimers();

  @override
  void pauseAttemptTicker() {
    _controller.ticker.stop();
    _stallTimer?.cancel();
    _stallTimer = null;
  }

  @override
  Future<void> finishAttempt() => _finishAttempt();

  void _startTimers() {
    _stallTimer?.cancel();
    _controller.ticker.start();
    if (widget.tickInterval <= Duration.zero) return;

    if (widget.mode == OmrMode.burstDrill) {
      _stallTimer = Timer.periodic(widget.stallCheckInterval, (_) {
        if (!mounted || _run.result != null || _stallPromptOpen) return;
        if (_now.difference(_lastInteractionAt) < widget.stallThreshold) {
          return;
        }
        _stallPromptOpen = true;
        unawaited(_showStallPrompt());
      });
    }
  }

  void _noteInteraction() {
    _lastInteractionAt = _now;
  }

  @override
  bool get draftWritable => !_run.submitted && _run.result == null;

  @override
  Future<bool> writeDraft() async {
    final draft = buildAttemptDraft(
      paperId: _paper.paperId,
      mode: widget.mode.name,
      index: _run.index,
      startedAt: _run.startedAt,
      timer: _timer,
      submitted: _run.submitted,
      answers: _run.answers,
      // The palette's visited marks survive a resume like the JEE shell's.
      visited: _run.visited.toList()..sort(),
      numeric: <int, String>{
        for (final entry in _numeric.entries.entries)
          if (entry.value.isNotEmpty) entry.key: entry.value.text,
      },
      paperFingerprint: paperDraftFingerprint(_paper),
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
    // The controller restores the answer sheet, start stamp and clock
    // (resume from the stored remaining time minus the time spent dead -
    // never the wall clock alone, and never a free pause).
    final restored = _controller.restoreDraft(
      draft,
      questionCount: _questions.length,
      clock: widget.clock,
    );
    setState(() => _numeric.restore(draft.numeric));
    // The resumed question may be far past the first palette rows.
    _revealPaletteBubble(_run.index);
    if (restored.timer == null) return;
    _startTimers();
  }

  /// Per-question time in milliseconds, persisted with the draft and result.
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

  /// Fraction digits for question [index]: a decimal key needs the dot.
  int _fractionDigitsFor(int index) {
    if (index < 0 || index >= _questions.length) return 0;
    final text = _questions[index].correctKeyText;
    return text != null && text.contains('.') ? 2 : 0;
  }

  bool _isNumeric(int index) =>
      index >= 0 &&
      index < _questions.length &&
      _questions[index].type == PaperQuestionType.numeric;

  /// Runs one keypad action and mirrors its consequences (draft save and a
  /// repaint), the same wrapper the JEE shell uses.
  void _numericAction(void Function() action) {
    action();
    scheduleDraftSave();
    setState(() {});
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

  void _clearAnswer() {
    if (_run.answers[_run.index] == null) return;
    if (_isNumeric(_run.index)) _numeric.resetEntry();
    if (!_controller.clearAnswer()) return;
    setState(() {});
  }

  void _toggleMark() {
    _controller.toggleMark();
    setState(() {});
  }

  void _goTo(int index) {
    if (index < 0 || index >= _questions.length) return;
    // One navigation rule for both shells: the controller enters the
    // question's clock slice and marks it visited (s11).
    setState(() => _controller.goTo(index));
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
    if (_run.submitted) return;
    final answered = AnswerSheet(_run.answers).answeredCount;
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
    if (_run.submitted) return;
    _stallTimer?.cancel();
    _stallTimer = null;

    final result = await _controller.submit(
      paper: _paper,
      draftKey: _draftKey,
      attempts: widget.attempts,
      questions: widget.questions,
      commit: commitDraftAndSave,
    );

    if (!mounted || result == null) return;
    setState(() {});
    if (_run.saveError == null) widget.onAttemptSubmitted?.call();
  }

  void _reattempt() {
    setState(() {
      // The previous attempt's numeric entry must not survive into the new
      // one (the JEE shell already reset it - r105 panel).
      _numeric.resetAll();
      // The controller clears the run, re-stamps the start and rebuilds the
      // clock.
      _controller.reattempt(hasQuestions: _questions.isNotEmpty);
    });
    discardPendingDraft();
    _noteInteraction();
    _startTimers();
  }

  @override
  Widget build(BuildContext context) {
    final result = _run.result;
    // A live sitting is not abandoned by one stray back gesture: the draft
    // survives either way, but the clock keeps running, so leaving is worth
    // a confirmation (r92 panel).
    final attemptActive =
        result == null && !_run.submitted && _questions.isNotEmpty;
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
                  child: omrResultView(
                    context,
                    result: result,
                    paper: _paper,
                    mode: widget.mode,
                    timer: _timer,
                    run: _run,
                    chapterTitles: _chapterTitles,
                    onReattempt: _reattempt,
                    cards: widget.cards,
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
          valueListenable: _controller.ticker.tick,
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
                // The palette is above the question visually, but its 180
                // focusable bubbles came first in reading order: a screen
                // reader or switch user had to cross all of them to reach
                // the stem. The sort keys keep the layout and fix traversal
                // (the JEE shell achieves the same by layout - r106 critic).
                Semantics(
                  key: const ValueKey('omr-palette-semantics'),
                  container: true,
                  sortKey: const OrdinalSortKey(1),
                  child: AttemptPaletteCard(
                    questions: _questions,
                    answers: _run.answers,
                    visited: _run.visited,
                    currentIndex: _run.index,
                    paletteScroll: _paletteScroll,
                    paletteKeys: _paletteKeys,
                    onGoTo: _goTo,
                  ),
                ),
                const SizedBox(height: FeatureMetrics.omrSectionGap),
                Semantics(
                  key: const ValueKey('omr-question-semantics'),
                  container: true,
                  sortKey: const OrdinalSortKey(0),
                  child: AnimatedSwitcher(
                    key: const ValueKey('omr-question-switcher'),
                    duration: MotionTokens.durationOf(
                      context,
                      MotionTokens.swapIn,
                    ),
                    switchInCurve: MotionTokens.swapInCurve,
                    switchOutCurve: MotionTokens.swapOutCurve,
                    child: KeyedSubtree(
                      key: ValueKey('omr-question-$_run.index'),
                      // The current question is marked twice: the palette ring
                      // (where you are in the grid) and this rail (which answer
                      // panel is live). See _CurrentQuestionMarker.
                      child: CurrentQuestionMarker(
                        index: _run.index,
                        child: _questionCard(context, _questions[_run.index]),
                      ),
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
}
