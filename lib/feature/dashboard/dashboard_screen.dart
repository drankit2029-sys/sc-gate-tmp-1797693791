/// The home dashboard: read-only aggregates over the local database plus
/// quick actions into the review queue, the Vault, OMR practice and the
/// syllabus checklist.
///
/// Everything here is derived from existing tables (cards, reviews,
/// progress) and the syllabus seed; no new table or stored aggregate exists.
library;

import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../../core/coach/topic_priority.dart';
import '../../core/import/paper_import.dart';
import '../../core/lifecycle/tab_visibility.dart';
import '../../core/mock/exam_weights.dart';
import '../../core/question/mastery.dart';
import '../../core/syllabus/syllabus_seed.dart';
import '../../data/db/app_database.dart';
import '../../core/question/question.dart';
import '../../data/repositories/question_repository.dart';
import '../../data/repositories/study_repository.dart';
import '../blocker/blocker_service.dart';
import '../blocker/focus_screen.dart';
import '../coach/coach_plan.dart';
import '../coach/exam_profile.dart';
import '../common/due_label.dart';
import '../../core/revision/today_snapshot.dart';
import '../common/feature_metrics.dart';
import '../common/practice_mistake.dart';
import '../common/motion.dart';
import '../omr/attempt_insights.dart';
import '../omr/omr_screen.dart';
import '../practice/practice_screen.dart';
import '../report/progress_report_screen.dart';
import '../syllabus/syllabus_seed_loader.dart';
import '../syllabus/syllabus_stages.dart';
import '../vault/ui/vault_card_query.dart';
import '../common/semantics_text.dart';

/// Consecutive-day study streak.
///
/// Definition: take the distinct local calendar days that have at least one
/// recorded study activity (a graded review, a practice question or a
/// finished mock). The streak is the run of consecutive days ending **today**
/// when today has activity, otherwise ending **yesterday** (so the streak is
/// not shown as lost before the day is over). No activity today or yesterday
/// means a streak of 0. Dates are compared as local calendar days, not
/// instants, so 23:59 and 00:01 count on their own days.
///
/// Counting reviews only made practice, quick tests and mocks earn nothing
/// (r87 panel).
int studyStreakDays(Iterable<DateTime> activityAt, {required DateTime now}) {
  final days = <DateTime>{
    for (final stamp in activityAt) _dayOnly(stamp.toLocal()),
  };
  final today = _dayOnly(now.toLocal());
  var cursor = days.contains(today) ? today : _previousDay(today);
  if (!days.contains(cursor)) return 0;
  var streak = 0;
  while (days.contains(cursor)) {
    streak++;
    cursor = _previousDay(cursor);
  }
  return streak;
}

DateTime _dayOnly(DateTime value) =>
    DateTime(value.year, value.month, value.day);

DateTime _previousDay(DateTime day) =>
    DateTime(day.year, day.month, day.day - 1);

/// Home summary and quick actions.
class DashboardScreen extends StatefulWidget {
  const DashboardScreen({
    super.key,
    required this.cards,
    required this.progress,
    required this.reviews,
    required this.attempts,
    required this.settings,
    this.blocker,
    this.onStartReview,
    this.onAddMistake,
    this.onOpenSyllabus,
    this.questions,
    this.loadSeed,
  });

  final CardRepository cards;
  final ProgressRepository progress;
  final ReviewRepository reviews;
  final AttemptRepository attempts;
  final SettingsRepository settings;

  /// Blocker channel for the Focus block action; null hides it (tests).
  final BlockerApi? blocker;

  /// Shell navigation hooks; null hides the matching quick action (tests).
  final VoidCallback? onStartReview;
  final VoidCallback? onAddMistake;
  final VoidCallback? onOpenSyllabus;

  /// Question bank for the practice action; null hides it (tests).
  final QuestionRepository? questions;

  /// Asset loader; tests inject one that reads the real asset directly.
  final SyllabusSeedLoader? loadSeed;

  @override
  State<DashboardScreen> createState() => _DashboardScreenState();
}

class _DashboardScreenState extends State<DashboardScreen>
    with TabVisibilityAware<DashboardScreen>, WidgetsBindingObserver {
  late final Future<SyllabusSeed> _seedFuture;

  /// The tab's streams while it is on screen; null while it is hidden, so no
  /// query or per-minute ticker keeps running for the app's lifetime after
  /// the first visit (r93 panel - Vault and Review already do this).
  Stream<List<ActivityDay>>? _activityDates;
  Stream<int>? _dueCount;

  /// The focus block's live state, re-read on tab focus and after the Focus
  /// screen closes: the persistent "Focus running" banner the UX spec
  /// requires once the student leaves Focus (r103 panel).
  bool? _focusRunning;
  DateTime? _focusStartedAt;
  Timer? _focusTicker;
  StreamSubscription<BlockerEvent>? _focusEvents;

  /// The stored exam profile; null until loaded.
  ExamProfile? _examProfile;

  /// Subscribes the tab's shared streams.
  ///
  /// One activity-dates stream is shared by the streak and today cards (both
  /// used to open their own identical query over the Reviews table), and one
  /// due-count subscription is shared by the due, today and coach cards:
  /// three identical ticking queries per minute was pure waste (r92 panel).
  void _subscribe() {
    _activityDates = widget.progress.watchActivityDates();
    _dueCount = widget.cards
        .watchDueCount(DateTime.now())
        // onCancel cancels the source when the last card goes away: a paused
        // subscription would keep its ticker timer alive after disposal
        // (pending-timer test failures, r92 panel follow-up).
        .asBroadcastStream(onCancel: (subscription) => subscription.cancel());
  }

  /// Bumped on every return to the tab: the coach card's weak-chapter
  /// suggestion is a one-shot future that used to keep naming the same
  /// chapter after the student had practised it (r106 critic).
  int _coachTick = 0;

  @override
  void onTabVisibilityChanged(bool visible) {
    // Coming back to the tab: the block may have started or stopped from the
    // Focus screen or the notification while we were away.
    if (visible) unawaited(_refreshFocus());
    setState(() {
      if (visible) {
        _subscribe();
        _coachTick++;
      } else {
        _activityDates = null;
        _dueCount = null;
      }
    });
  }

  Stream<List<ActivityDay>> get _activityStream =>
      _activityDates ?? Stream<List<ActivityDay>>.empty();
  Stream<int> get _dueStream => _dueCount ?? Stream<int>.empty();

  // The Focus action shows everywhere: on Android FocusScreen runs the app
  // blocker, elsewhere it is the in-app focus timer the spec promises for
  // every build (r95 panel). No platform check is needed here any more.

  @override
  void initState() {
    super.initState();
    _seedFuture = (widget.loadSeed ?? loadSyllabusSeed)();
    _subscribe();
    unawaited(_loadExamProfile());
    _listenToFocus();
    WidgetsBinding.instance.addObserver(this);
  }

  /// The shade stop or an OEM kill emits no blocker event: the banner would
  /// keep claiming a running block, so the state is re-read on resume
  /// (r106 critic).
  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) unawaited(_refreshFocus());
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _focusTicker?.cancel();
    unawaited(_focusEvents?.cancel());
    super.dispose();
  }

  void _listenToFocus() {
    final blocker = widget.blocker;
    if (blocker == null) return;
    // The native side pushes start/stop/permission events; any of them can
    // change what the banner must say.
    _focusEvents = blocker.events.listen((_) => unawaited(_refreshFocus()));
    unawaited(_refreshFocus());
  }

  Future<void> _refreshFocus() async {
    final blocker = widget.blocker;
    if (blocker == null) return;
    var running = false;
    DateTime? startedAt;
    try {
      running = await blocker.isBlockerRunning();
      if (running) startedAt = await blocker.sessionStartedAt();
    } catch (_) {
      // A failing channel must not take the dashboard down: the banner just
      // stays hidden.
    }
    if (!mounted) return;
    _focusTicker?.cancel();
    _focusTicker = null;
    setState(() {
      _focusRunning = running;
      _focusStartedAt = startedAt;
    });
    if (running) {
      // The label shows whole minutes: one rebuild a minute keeps it true
      // without a per-second timer.
      _focusTicker = Timer.periodic(const Duration(minutes: 1), (_) {
        if (mounted) setState(() {});
      });
    }
  }

  Future<void> _stopFocus() async {
    final blocker = widget.blocker;
    if (blocker == null) return;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Stop the focus block?'),
        content: const Text(
          'Blocking ends now and the selected apps become reachable again.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            key: const ValueKey('dashboard-focus-stop-confirm'),
            onPressed: () => Navigator.pop(dialogContext, true),
            child: const Text('Stop'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    try {
      await blocker.stopBlocker();
    } catch (_) {
      // The re-read below reports the real state either way.
    }
    await _refreshFocus();
  }

  Future<void> _loadExamProfile() async {
    final profile = await loadExamProfile(widget.settings);
    if (!mounted) return;
    setState(() => _examProfile = profile);
  }

  Future<void> _saveExamProfile(ExamProfile profile) async {
    await saveExamProfile(widget.settings, profile);
    if (!mounted) return;
    setState(() => _examProfile = profile);
  }

  void _openPractice() {
    final questions = widget.questions;
    if (questions == null) return;
    Navigator.of(context).push<void>(
      MaterialPageRoute<void>(
        builder: (context) => PracticeScreen(
          questions: questions,
          settings: widget.settings,
          onAddToVault: _filePracticeMistake,
        ),
      ),
    );
  }

  /// Opens Practice filtered to the chapter the coach named: the weak-topic
  /// action must land on that chapter, not on a generic session (r92 panel).
  ///
  /// Awaiting the route and bumping the coach tick re-reads the weak chapter:
  /// a push alone does not change tab visibility, so the card kept naming
  /// the chapter just practised (round-4 critic).
  Future<void> _openPracticeFor(String chapterId, String chapterTitle) async {
    final questions = widget.questions;
    if (questions == null) return;
    await Navigator.of(context).push<void>(
      MaterialPageRoute<void>(
        builder: (context) => PracticeScreen(
          questions: questions,
          settings: widget.settings,
          onAddToVault: _filePracticeMistake,
          initialChapter: chapterId,
          initialChapterTitle: chapterTitle,
        ),
      ),
    );
    if (!mounted) return;
    setState(() => _coachTick++);
  }

  /// A wrong practice answer becomes a Vault card, so the mistake enters the
  /// FSRS queue instead of dying with the practice session.
  Future<void> _filePracticeMistake(Question question) =>
      filePracticeMistake(widget.cards, question);

  void _openOmr() {
    Navigator.of(context).push<void>(
      MaterialPageRoute<void>(
        builder: (context) => OmrScreen(
          attempts: widget.attempts,
          settings: widget.settings,
          cards: widget.cards,
          questions: widget.questions,
        ),
      ),
    );
  }

  void _openProgressReport() {
    final questions = widget.questions;
    if (questions == null) return;
    Navigator.of(context).push<void>(
      MaterialPageRoute<void>(
        builder: (context) => ProgressReportScreen(
          questions: questions,
          attempts: widget.attempts,
          reviews: widget.reviews,
          onPractise: _openPracticeFor,
        ),
      ),
    );
  }

  Widget _focusBanner(ThemeData theme) {
    final startedAt = _focusStartedAt;
    final elapsed = startedAt == null
        ? null
        : DateTime.now().difference(startedAt);
    final safe = elapsed == null || elapsed.isNegative ? null : elapsed;
    final label = safe == null
        ? 'Focus running'
        : safe.inHours > 0
        ? 'Focus running · ${safe.inHours}h ${safe.inMinutes % 60}m'
        : 'Focus running · ${safe.inMinutes} min';
    return Card(
      key: const ValueKey('dashboard-focus-running'),
      margin: EdgeInsets.zero,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(FeatureMetrics.cardPadding, 4, 4, 4),
        child: Row(
          children: [
            Icon(
              Icons.timer_outlined,
              size: 20,
              color: theme.colorScheme.primary,
            ),
            const SizedBox(width: 8),
            Expanded(child: Text(label, style: theme.textTheme.bodyMedium)),
            TextButton(
              key: const ValueKey('dashboard-focus-stop'),
              onPressed: _stopFocus,
              child: const Text('Stop'),
            ),
          ],
        ),
      ),
    );
  }

  void _openFocus() {
    final blocker = widget.blocker;
    if (blocker == null) return;
    unawaited(
      Navigator.of(context)
          .push<void>(
            MaterialPageRoute<void>(
              builder: (context) => FocusScreen(
                client: blocker,
                // Focus picks its own apps (the in-screen picker), so the
                // initial selection is empty by design.
                blockedPackages: const <String>[],
                dueCards: () => widget.cards.dueCount(DateTime.now()),
                onOpenReview: () {
                  Navigator.of(context).pop();
                  widget.onStartReview?.call();
                },
              ),
            ),
          )
          // Back from Focus: a start or stop just became visible.
          .then((_) => _refreshFocus()),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Scaffold(
      appBar: AppBar(title: const Text('Dashboard')),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(
          FeatureMetrics.pageHorizontal,
          FeatureMetrics.controlGap,
          FeatureMetrics.pageHorizontal,
          FeatureMetrics.listBottom,
        ),
        children: [
          // The persistent running indicator: once the student leaves Focus
          // a running block used to be invisible (r103 panel).
          if (_focusRunning == true) ...[
            _focusBanner(theme),
            const SizedBox(height: FeatureMetrics.pageGap),
          ],
          // A new student has no exam target: the coach cannot order
          // anything without one, so the first-run prompt sits first and
          // disappears as soon as a date is set (r100 panel: onboarding).
          if (_examProfile != null && _examProfile!.examDate == null) ...[
            _ExamSetupCard(profile: _examProfile!, onSave: _saveExamProfile),
            const SizedBox(height: FeatureMetrics.pageGap),
          ],
          KeyedSubtree(
            key: const ValueKey('dashboard-due-card'),
            child: _DueTodayCard(
              cards: widget.cards,
              dueCount: _dueStream,
              active: tabVisible,
            ),
          ),
          const SizedBox(height: FeatureMetrics.pageGap),
          KeyedSubtree(
            key: const ValueKey('dashboard-today-card'),
            child: _TodayGoalCard(
              activityDates: _activityStream,
              settings: widget.settings,
              // The dashboard's copy is the single source of truth: the
              // coach card above edits the same profile (r105 panel).
              goal: _examProfile?.dailyQuestionGoal,
              onStartReview: widget.onStartReview,
            ),
          ),
          const SizedBox(height: FeatureMetrics.pageGap),
          KeyedSubtree(
            key: const ValueKey('dashboard-coach-card'),
            child: _CoachCard(
              // A saved target updates the coach card's own copy in place: a
              // new key would rebuild it and lose the broadcast due stream's
              // already-delivered first value (r100).
              externalProfile: _examProfile,
              settings: widget.settings,
              cards: widget.cards,
              attempts: widget.attempts,
              questions: widget.questions,
              seedFuture: _seedFuture,
              dueCount: _dueStream,
              activityDates: _activityStream,
              refreshTick: _coachTick,
              onStartReview: widget.onStartReview,
              onOpenMock: _openOmr,
              onOpenPractice: widget.questions == null
                  ? null
                  : _openPracticeFor,
              // Edits go through the dashboard's one profile copy: the
              // Today ring, the syllabus card and the setup card all read
              // it, and a card-local save left them stale (round-4 critic).
              onProfileChanged: _saveExamProfile,
            ),
          ),
          // Card rhythm is [FeatureMetrics.pageGap] (round-46 exact page bands
          // y138-153 / y244-259 / y440-455 between the 2 px card sides), the
          // same section gap every screen uses - not a dashboard-only 16.
          const SizedBox(height: FeatureMetrics.pageGap),
          KeyedSubtree(
            key: const ValueKey('dashboard-streak-card'),
            child: _StreakCard(activityDates: _activityStream),
          ),
          const SizedBox(height: FeatureMetrics.pageGap),
          KeyedSubtree(
            key: const ValueKey('dashboard-consistency-card'),
            child: _ConsistencyCard(activityDates: _activityStream),
          ),
          const SizedBox(height: FeatureMetrics.pageGap),
          KeyedSubtree(
            key: const ValueKey('dashboard-cause-card'),
            child: _CauseBreakdown(cards: widget.cards, active: tabVisible),
          ),
          const SizedBox(height: FeatureMetrics.pageGap),
          KeyedSubtree(
            key: const ValueKey('dashboard-syllabus-card'),
            child: _SyllabusCompletionCard(
              active: tabVisible,
              progress: widget.progress,
              seedFuture: _seedFuture,
              track: _examProfile?.track,
            ),
          ),
          const SizedBox(height: FeatureMetrics.sectionGap),
          Heading('Quick actions', style: theme.textTheme.titleMedium),
          const SizedBox(height: FeatureMetrics.controlGap),
          // Round-34 exact counts on the outlined rows: the theme's 2 px
          // control outline is #AEB0B8 (4.93:1 on the card, 8.85 on the page)
          // in dark and #5A5A65 (6.55 / 4.66) in light. Its top and bottom
          // exact rows are 341+351 vs 353+341 px - a 2 px corner-AA difference
          // on a symmetric 379x48 box (widest exact spans x30-380 vs x29-381),
          // not a 7 px inset. A rounded-20 corner cannot produce a straight
          // 379 px row; the box itself is exact.
          Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              // One primary action per screen: Start review keeps the filled
              // accent pair used by every other screen's CTA. Adding a mistake
              // is the secondary task (it is also the vault's FAB), so it uses
              // the outlined treatment with the onSurface label and outline
              // boundary - both AA - rather than a second equal primary.
              if (widget.onStartReview != null)
                FilledButton.icon(
                  key: const ValueKey('dashboard-action-review'),
                  onPressed: widget.onStartReview,
                  icon: const Icon(Icons.play_circle_outline),
                  label: const Text('Start review'),
                  style: FilledButton.styleFrom(
                    minimumSize: const Size.fromHeight(
                      FeatureMetrics.controlHeight,
                    ),
                  ),
                ),
              if (widget.onAddMistake != null) ...[
                if (widget.onStartReview != null)
                  const SizedBox(height: FeatureMetrics.controlGap),
                OutlinedButton.icon(
                  key: const ValueKey('dashboard-action-mistake'),
                  onPressed: widget.onAddMistake,
                  icon: const Icon(Icons.add_circle_outline),
                  label: const Text('Add mistake'),
                  style: OutlinedButton.styleFrom(
                    minimumSize: const Size.fromHeight(
                      FeatureMetrics.controlHeight,
                    ),
                  ),
                ),
              ],
              if (widget.onStartReview != null || widget.onAddMistake != null)
                const SizedBox(height: FeatureMetrics.controlGap),
              OutlinedButton.icon(
                key: const ValueKey('dashboard-action-omr'),
                onPressed: _openOmr,
                icon: const Icon(Icons.checklist_outlined),
                label: const Text('Practice OMR'),
                style: OutlinedButton.styleFrom(
                  minimumSize: const Size.fromHeight(
                    FeatureMetrics.controlHeight,
                  ),
                ),
              ),
              if (widget.questions != null) ...[
                const SizedBox(height: FeatureMetrics.controlGap),
                OutlinedButton.icon(
                  key: const ValueKey('dashboard-action-practice'),
                  onPressed: _openPractice,
                  icon: const Icon(Icons.quiz_outlined),
                  label: const Text('Practice questions'),
                  style: OutlinedButton.styleFrom(
                    minimumSize: const Size.fromHeight(
                      FeatureMetrics.controlHeight,
                    ),
                  ),
                ),
                const SizedBox(height: FeatureMetrics.controlGap),
                OutlinedButton.icon(
                  key: const ValueKey('dashboard-action-report'),
                  onPressed: _openProgressReport,
                  icon: const Icon(Icons.insights_outlined),
                  label: const Text('Progress report'),
                  style: OutlinedButton.styleFrom(
                    minimumSize: const Size.fromHeight(
                      FeatureMetrics.controlHeight,
                    ),
                  ),
                ),
              ],
              if (widget.blocker != null) ...[
                const SizedBox(height: FeatureMetrics.controlGap),
                OutlinedButton.icon(
                  key: const ValueKey('dashboard-action-focus'),
                  onPressed: _openFocus,
                  icon: const Icon(Icons.timer_outlined),
                  label: const Text('Focus block'),
                  style: OutlinedButton.styleFrom(
                    minimumSize: const Size.fromHeight(
                      FeatureMetrics.controlHeight,
                    ),
                  ),
                ),
              ],
              if (widget.onOpenSyllabus != null) ...[
                const SizedBox(height: FeatureMetrics.controlGap),
                OutlinedButton.icon(
                  key: const ValueKey('dashboard-action-syllabus'),
                  onPressed: widget.onOpenSyllabus,
                  icon: const Icon(Icons.menu_book_outlined),
                  label: const Text('Syllabus'),
                  style: OutlinedButton.styleFrom(
                    minimumSize: const Size.fromHeight(
                      FeatureMetrics.controlHeight,
                    ),
                  ),
                ),
              ],
            ],
          ),
        ],
      ),
    );
  }
}

/// Cards due now, from the same ticking queue the Review screen uses.
class _DueTodayCard extends StatefulWidget {
  const _DueTodayCard({
    required this.cards,
    required this.dueCount,
    required this.active,
  });

  final CardRepository cards;

  /// Shared ticking due count (see [_DashboardScreenState._dueStream]).
  final Stream<int> dueCount;

  /// Whether the dashboard tab is on screen: a kept-alive card would
  /// otherwise query and tick for the whole app lifetime (r94 panel).
  final bool active;

  @override
  State<_DueTodayCard> createState() => _DueTodayCardState();
}

class _DueTodayCardState extends State<_DueTodayCard> {
  // Streams are live database subscriptions, not values: creating them in
  // build() resubscribes on every rebuild (round 30 panel). They are
  // aggregates: counting in SQL keeps a large vault out of Dart memory
  // (round 33 panel). The due window is fixed per subscription.
  //
  // Null while the tab is hidden: a kept-alive card stayed subscribed and
  // kept querying for the whole app lifetime (r94 panel). A fresh stream is
  // created on show - re-listening to an old one may not be allowed.
  Stream<int>? _newAllowance;
  Stream<int>? _newCount;
  Stream<DateTime?>? _nextDue;

  void _syncStreams() {
    if (widget.active) {
      _newAllowance ??= widget.cards.watchNewAllowance(DateTime.now());
      _newCount ??= widget.cards.watchNewCount();
      _nextDue ??= widget.cards.watchNextDue(DateTime.now());
    } else {
      _newAllowance = null;
      _newCount = null;
      _nextDue = null;
    }
  }

  @override
  void initState() {
    super.initState();
    _syncStreams();
  }

  @override
  void didUpdateWidget(_DueTodayCard oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.active != widget.active) _syncStreams();
  }

  @override
  Widget build(BuildContext context) {
    final now = DateTime.now();
    return StreamBuilder<int>(
      stream: widget.dueCount,
      builder: (context, snapshot) {
        final count = snapshot.data;
        return StreamBuilder<int>(
          stream: _newCount,
          builder: (context, newSnapshot) {
            final newCount = newSnapshot.data ?? 0;
            return StreamBuilder<int>(
              stream: _newAllowance,
              builder: (context, allowanceSnapshot) {
                // The daily allowance caps how many new cards Review can
                // introduce today: naming 20 while 0 are left overpromised
                // (r91 panel).
                final allowance =
                    allowanceSnapshot.data ?? CardRepository.dailyNewCardLimit;
                return StreamBuilder<DateTime?>(
                  stream: _nextDue,
                  builder: (context, nextSnapshot) {
                    final next = nextSnapshot.data;
                    // Review shows never-reviewed cards in batches of
                    // [CardRepository.newCardLimit], so name the batch instead of
                    // promising every new card at once (round 27 panel: 25 "waiting"
                    // on the dashboard, 20 in Review).
                    final batch = newCount > CardRepository.newCardLimit
                        ? CardRepository.newCardLimit
                        : newCount;
                    final admit = batch > allowance ? allowance : batch;
                    final queued = newCount - admit;
                    final newNote = newCount == 0
                        ? ''
                        : queued > 0
                        ? ' $admit new cards in the next batch, $queued more queued.'
                        : newCount == 1
                        ? ' 1 new card waiting.'
                        : ' $newCount new cards waiting.';
                    return _MetricCard(
                      icon: Icons.schedule,
                      label: 'Due today',
                      value: count == null ? '…' : '$count',
                      valueKey: const ValueKey('dashboard-due-count'),
                      footnote: snapshot.hasError
                          ? 'Could not read the review queue.'
                          : next == null
                          ? 'Cards whose due time has passed.$newNote'
                          : 'Cards whose due time has passed. '
                                'Next review ${dueInLabel(next, now)}.$newNote',
                      footnoteKey: next == null
                          ? null
                          : const ValueKey('dashboard-next-due'),
                    );
                  },
                );
              },
            );
          },
        );
      },
    );
  }
}

/// Consecutive study days, derived from every recorded activity date.
class _StreakCard extends StatefulWidget {
  const _StreakCard({required this.activityDates});

  /// Shared with the today card; one query instead of two.
  final Stream<List<ActivityDay>> activityDates;

  @override
  State<_StreakCard> createState() => _StreakCardState();
}

class _StreakCardState extends State<_StreakCard> {
  @override
  Widget build(BuildContext context) {
    return StreamBuilder<List<ActivityDay>>(
      stream: widget.activityDates,
      builder: (context, snapshot) {
        final dates = snapshot.data;
        final streak = dates == null
            ? null
            : studyStreakDays(
                dates.map((entry) => entry.day),
                now: DateTime.now(),
              );
        return _MetricCard(
          icon: Icons.local_fire_department_outlined,
          label: 'Study streak',
          value: streak == null ? '…' : '$streak',
          valueKey: const ValueKey('dashboard-streak'),
          footnote:
              'Consecutive days with study activity (review, practice or '
              'mock), ending today or yesterday.',
        );
      },
    );
  }
}

/// Five weeks of study days as one square per day: the streak number says
/// how long the current run is, the strip shows the whole habit (a broken
/// streak still had study days around it). Fed by the streak's stream, so no
/// second query runs.
class _ConsistencyCard extends StatelessWidget {
  const _ConsistencyCard({required this.activityDates});

  final Stream<List<ActivityDay>> activityDates;

  static const int days = 35;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return StreamBuilder<List<ActivityDay>>(
      stream: activityDates,
      builder: (context, snapshot) {
        final counts = <DateTime, int>{};
        for (final entry in snapshot.data ?? const <ActivityDay>[]) {
          final day = DateTime(entry.day.year, entry.day.month, entry.day.day);
          counts[day] = (counts[day] ?? 0) + entry.count;
        }
        final today = DateTime.now();
        final start = DateTime(today.year, today.month, today.day - (days - 1));
        int countAt(int offset) =>
            counts[DateTime(start.year, start.month, start.day + offset)] ?? 0;
        final activeDays = [
          for (var i = 0; i < days; i++)
            if (countAt(i) > 0) i,
        ].length;
        var light = 0;
        var medium = 0;
        var heavy = 0;
        for (var i = 0; i < days; i++) {
          final count = countAt(i);
          if (count <= 0) continue;
          if (count < 3) {
            light++;
          } else if (count < 10) {
            medium++;
          } else {
            heavy++;
          }
        }
        Color fill(int count) {
          if (count <= 0) return scheme.surfaceContainerHighest;
          if (count < 3) return scheme.primary.withValues(alpha: 0.35);
          if (count < 10) return scheme.primary.withValues(alpha: 0.6);
          return scheme.primary;
        }

        return Card(
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Icon(
                      Icons.calendar_view_week_outlined,
                      color: scheme.onSurface,
                    ),
                    const SizedBox(width: 12),
                    // Expanded, not Spacer: at 411 px (or 2x text) the two
                    // texts overflowed the row.
                    Expanded(
                      child: Text(
                        'Last 5 weeks',
                        style: theme.textTheme.titleMedium,
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 12),
                Semantics(
                  key: const ValueKey('dashboard-consistency'),
                  // Bands spoken, not only the total: the squares differ by
                  // colour alone (r106 critic).
                  label:
                      // "Study activities", not "reviews": a day counts
                      // reviews, practice questions and finished mocks
                      // (r106 critic - the unit was wrong).
                      '$activeDays study days in the last five weeks: '
                      '$light with 1-2 activities, $medium with 3-9, '
                      '$heavy with 10 or more',
                  child: ExcludeSemantics(
                    child: Column(
                      children: [
                        for (var week = 0; week < days ~/ 7; week++)
                          Padding(
                            padding: EdgeInsets.only(top: week == 0 ? 0 : 4),
                            child: Row(
                              children: [
                                for (var weekday = 0; weekday < 7; weekday++)
                                  Padding(
                                    padding: EdgeInsets.only(
                                      left: weekday == 0 ? 0 : 4,
                                    ),
                                    child: Container(
                                      key: ValueKey(
                                        'consistency-day-'
                                        '${week * 7 + weekday}',
                                      ),
                                      width: 14,
                                      height: 14,
                                      decoration: BoxDecoration(
                                        color: fill(
                                          countAt(week * 7 + weekday),
                                        ),
                                        borderRadius: BorderRadius.circular(3),
                                      ),
                                    ),
                                  ),
                              ],
                            ),
                          ),
                      ],
                    ),
                  ),
                ),
                const SizedBox(height: 8),
                // A labelled scale: four fills that differ only by colour
                // needed a text carrier (r106 critic).
                Row(
                  mainAxisAlignment: MainAxisAlignment.end,
                  children: [
                    Text('Less', style: theme.textTheme.labelSmall),
                    const SizedBox(width: 4),
                    for (final count in <int>[0, 1, 5, 10]) ...[
                      Container(
                        width: 10,
                        height: 10,
                        decoration: BoxDecoration(
                          color: fill(count),
                          borderRadius: BorderRadius.circular(2),
                        ),
                      ),
                      const SizedBox(width: 4),
                    ],
                    Text('More', style: theme.textTheme.labelSmall),
                  ],
                ),
                const SizedBox(height: 8),
                Text(
                  '$activeDays study day${activeDays == 1 ? '' : 's'} '
                  'in the last five weeks',
                  key: const ValueKey('dashboard-consistency-count'),
                  style: theme.textTheme.bodyMedium,
                ),
              ],
            ),
          ),
        );
      },
    );
  }
}

/// The coach plan: exam countdown, due reviews and the next useful action.
///
/// The profile lives in Settings (see `exam_profile.dart`), so this card only
/// edits it in place: picking the exam or the date persists immediately and
/// the plan below recomputes from the same streams the other cards watch.
class _CoachCard extends StatefulWidget {
  const _CoachCard({
    required this.settings,
    this.externalProfile,
    this.questions,
    required this.cards,
    required this.attempts,
    required this.seedFuture,
    required this.dueCount,
    required this.activityDates,
    this.refreshTick = 0,
    this.onStartReview,
    this.onOpenMock,
    this.onOpenPractice,
    this.onProfileChanged,
  });

  final SettingsRepository settings;

  /// The dashboard's copy of the profile when it just changed (a saved
  /// first-run target); null otherwise.
  final ExamProfile? externalProfile;
  final CardRepository cards;
  final AttemptRepository attempts;

  /// Bank repository for mastery; null in hosts without one.
  final QuestionRepository? questions;
  final Future<SyllabusSeed> seedFuture;

  /// Shared ticking due count (see [_DashboardScreenState._dueStream]).
  final Stream<int> dueCount;

  /// Shared with the streak card; one query instead of two.
  final Stream<List<ActivityDay>> activityDates;

  /// Changes whenever the tab is shown again: re-reads the weak chapter.
  final int refreshTick;
  final VoidCallback? onStartReview;
  final VoidCallback? onOpenMock;
  final void Function(String chapterId, String chapterTitle)? onOpenPractice;

  /// Saves an edit through the dashboard so every card sees the new
  /// profile; null keeps the card self-contained (tests, other hosts).
  final Future<void> Function(ExamProfile profile)? onProfileChanged;

  @override
  State<_CoachCard> createState() => _CoachCardState();
}

class _CoachCardState extends State<_CoachCard> {
  /// The stored profile once loaded; edits update it synchronously, so the
  /// card never shows a stale track while a future resolves.
  ExamProfile? _profile;

  @override
  void didUpdateWidget(covariant _CoachCard oldWidget) {
    super.didUpdateWidget(oldWidget);
    final external = widget.externalProfile;
    // Identity: a saved profile is a new instance, a plain rebuild is not.
    if (external != null && !identical(external, oldWidget.externalProfile)) {
      setState(() => _profile = external);
    }
    if (oldWidget.refreshTick != widget.refreshTick) {
      unawaited(_refreshWeak());
    }
  }

  /// Last resolved weak chapter, refreshed on every return to the tab.
  ({String id, String title, String reason})? _weak;

  /// Drops an out-of-order result when two refreshes overlap.
  int _weakGeneration = 0;

  @override
  void initState() {
    super.initState();
    loadExamProfile(widget.settings).then((profile) {
      if (mounted) setState(() => _profile = profile);
    });
    unawaited(_refreshWeak());
  }

  Future<void> _refreshWeak() async {
    final generation = ++_weakGeneration;
    final weak = await _loadWeakChapter();
    if (!mounted || generation != _weakGeneration) return;
    if (weak == _weak) return;
    setState(() => _weak = weak);
  }

  Future<({String id, String title, String reason})?> _loadWeakChapter() async {
    try {
      final attempts = await widget.attempts.recentAttempts(limit: 50);
      if (attempts.isEmpty) return null;
      final causes = await widget.cards.chapterCauses();
      final seed = await widget.seedFuture;
      final stats = summarizeChapterCausesFrom(attempts, causes);
      if (stats.isEmpty) return null;
      // The researched priority score picks the topic, not just lost-marks
      // order (r97 panel; see core/coach/topic_priority). This surface
      // supplies error share, mastery, confidence, attempts, coverage, the
      // real exam weightage and the countdown; per-chapter due counts and
      // the revision model's forgetting risk are not read here yet, so those
      // inputs keep their neutral defaults (r101 panel).
      Map<String, MasteryState> mastery = const <String, MasteryState>{};
      try {
        mastery =
            await widget.questions?.masteryByTopic() ??
            const <String, MasteryState>{};
      } catch (_) {
        // Without mastery the score still ranks by error evidence.
      }
      // Read the profile here, not from the state field: this future starts
      // in the same frame as the profile load and would usually see null.
      final profile = await loadExamProfile(widget.settings);
      final daysToExam = profile.daysLeft(DateTime.now());
      // The real exam weightage, when official papers have been counted for
      // this exam (0.5 is the neutral default).
      var weights = ExamWeights.none;
      try {
        weights = await ExamWeights.load();
      } catch (_) {
        // No weights is a valid state: the score stays neutral there.
      }
      final examConfig = switch (profile.track) {
        ExamTrack.neet => ExamConfigs.neet,
        ExamTrack.jeeMain => ExamConfigs.jeeMain,
        ExamTrack.jeeAdvanced => ExamConfigs.jeeAdvanced,
      };
      final examReady = weights.hasDataFor(examConfig);
      double examWeightOf(String chapterId) {
        // weightOf is 1 + per-paper rate: (w - 1) / w is the 0..1 share.
        final weight = weights.weightOf(examConfig, chapterId);
        return weight <= 1 ? 0 : (weight - 1) / weight;
      }

      final ranked = rankTopics([
        for (final stat in stats)
          TopicPriorityInput(
            topicId: stat.syllabusItemId,
            // Wrong answers out of a damped count: an honest error share
            // without a per-chapter attempt total here.
            errorRate: stat.wrongCount / (stat.wrongCount + 3),
            mastery: mastery[stat.syllabusItemId]?.mastery ?? 0,
            confidence: mastery[stat.syllabusItemId]?.confidence ?? 0,
            attempts: mastery[stat.syllabusItemId]?.attempts ?? 0,
            mastered: (mastery[stat.syllabusItemId]?.mastery ?? 0) >= 0.9,
            examWeight: examReady ? examWeightOf(stat.syllabusItemId) : 0.5,
            daysToExam: daysToExam,
          ),
      ]);
      final weakest = ranked.first;
      final titles = <String, String>{
        for (final item in seed.items) item.id: item.title,
      };
      return (
        id: weakest.topicId,
        title: titles[weakest.topicId] ?? weakest.topicId,
        reason: weakest.reason,
      );
    } catch (_) {
      // A missing seed or unreadable attempts just drops the suggestion.
      return null;
    }
  }

  Future<void> _save(ExamProfile profile) async {
    final onChanged = widget.onProfileChanged;
    if (onChanged != null) {
      await onChanged(profile);
    } else {
      await saveExamProfile(widget.settings, profile);
    }
    if (!mounted) return;
    // The parent hands the saved profile back through externalProfile, but
    // the local copy keeps the menu responsive before that arrives.
    setState(() => _profile = profile);
  }

  Future<void> _pickDate(ExamProfile profile) async {
    final now = DateTime.now();
    final picked = await showDatePicker(
      context: context,
      initialDate: profile.examDate ?? now.add(const Duration(days: 120)),
      firstDate: DateTime(now.year - 1),
      lastDate: DateTime(now.year + 10),
      helpText: 'Exam date',
    );
    if (picked == null || !mounted) return;
    await _save(profile.copyWith(examDate: picked));
  }

  IconData _iconFor(CoachActionKind kind) => switch (kind) {
    CoachActionKind.countdown => Icons.event_outlined,
    CoachActionKind.review => Icons.style_outlined,
    CoachActionKind.practice => Icons.my_location_outlined,
    CoachActionKind.mock => Icons.timer_outlined,
    // Distinct from the streak metric card's flame: the icon test in
    // `dashboard_screen_test` requires one hit per icon across the page.
    CoachActionKind.streak => Icons.bolt_outlined,
  };

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final profile = _profile ?? const ExamProfile();
    return StreamBuilder<int>(
      stream: widget.dueCount,
      builder: (context, dueSnapshot) {
        return StreamBuilder<List<ActivityDay>>(
          stream: widget.activityDates,
          builder: (context, datesSnapshot) {
            final now = DateTime.now();
            final dates = datesSnapshot.data;
            final streak = dates == null
                ? null
                : studyStreakDays(dates.map((entry) => entry.day), now: now);
            final plan = buildCoachPlan(
              now: now,
              profile: profile,
              dueReviews: dueSnapshot.data ?? 0,
              // Unknown is not zero: an unloaded streak must not nag.
              streak: streak ?? 1,
              weakChapterTitle: _weak?.title,
              weakChapterReason: _weak?.reason,
            );
            final date = profile.examDate;
            return Card(
              key: const ValueKey('dashboard-coach'),
              child: Padding(
                padding: const EdgeInsets.all(16),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Icon(
                          Icons.flag_outlined,
                          size: 20,
                          color: scheme.primary,
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            'Coach plan',
                            style: theme.textTheme.titleMedium,
                          ),
                        ),
                        PopupMenuButton<ExamTrack>(
                          key: const ValueKey('coach-track'),
                          initialValue: profile.track,
                          tooltip: 'Exam',
                          onSelected: (track) =>
                              _save(profile.copyWith(track: track)),
                          itemBuilder: (context) => [
                            for (final track in ExamTrack.values)
                              PopupMenuItem<ExamTrack>(
                                key: ValueKey('coach-track-${track.name}'),
                                value: track,
                                child: Text(track.label),
                              ),
                          ],
                          // A 48 dp target: the bare label row measured 44
                          // (r105 panel).
                          child: Container(
                            constraints: const BoxConstraints(
                              minHeight: 48,
                              minWidth: 48,
                            ),
                            alignment: Alignment.center,
                            padding: const EdgeInsets.symmetric(horizontal: 4),
                            child: Text(
                              profile.track.label,
                              style: theme.textTheme.labelLarge?.copyWith(
                                color: scheme.primary,
                              ),
                            ),
                          ),
                        ),
                      ],
                    ),
                    InkWell(
                      key: const ValueKey('coach-exam-date'),
                      onTap: () => _pickDate(profile),
                      borderRadius: BorderRadius.circular(8),
                      child: Container(
                        // A whole 48 dp tap target, not the 32 the text
                        // padding left (r92 accessibility finding).
                        constraints: const BoxConstraints(minHeight: 48),
                        padding: const EdgeInsets.symmetric(vertical: 8),
                        child: Row(
                          children: [
                            Expanded(
                              child: Text(
                                date == null
                                    ? 'Set your exam date'
                                    : 'Exam on ${encodeExamDate(date)}',
                                style: theme.textTheme.bodyMedium,
                              ),
                            ),
                            Icon(
                              Icons.edit_calendar_outlined,
                              size: 18,
                              color: scheme.onSurfaceVariant,
                            ),
                          ],
                        ),
                      ),
                    ),
                    PopupMenuButton<int>(
                      // The goal was readable but never editable anywhere
                      // (r93 panel): presets keep it a one-tap choice.
                      key: const ValueKey('coach-goal'),
                      initialValue: profile.dailyQuestionGoal,
                      tooltip: 'Daily goal',
                      onSelected: (goal) =>
                          _save(profile.copyWith(dailyQuestionGoal: goal)),
                      itemBuilder: (context) => [
                        for (final goal in const <int>[10, 20, 30, 50, 100])
                          PopupMenuItem<int>(
                            key: ValueKey('coach-goal-$goal'),
                            value: goal,
                            child: Text('$goal questions a day'),
                          ),
                      ],
                      child: Container(
                        constraints: const BoxConstraints(minHeight: 48),
                        padding: const EdgeInsets.symmetric(vertical: 8),
                        child: Row(
                          children: [
                            Expanded(
                              child: Text(
                                'Daily goal: ${profile.dailyQuestionGoal} '
                                'questions',
                                style: theme.textTheme.bodyMedium,
                              ),
                            ),
                            Icon(
                              Icons.tune,
                              size: 18,
                              color: scheme.onSurfaceVariant,
                            ),
                          ],
                        ),
                      ),
                    ),
                    const SizedBox(height: 4),
                    for (final action in plan.take(3))
                      Padding(
                        padding: const EdgeInsets.only(top: 8),
                        child: Row(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Icon(
                              _iconFor(action.kind),
                              size: 20,
                              color: scheme.onSurfaceVariant,
                            ),
                            const SizedBox(width: 8),
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(
                                    action.title,
                                    style: theme.textTheme.bodyMedium,
                                  ),
                                  Text(
                                    action.detail,
                                    style: theme.textTheme.bodySmall?.copyWith(
                                      color: scheme.onSurfaceVariant,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                            if (action.kind == CoachActionKind.review &&
                                widget.onStartReview != null)
                              TextButton(
                                key: const ValueKey('coach-review'),
                                onPressed: widget.onStartReview,
                                child: const Text('Review'),
                              )
                            else if (action.kind == CoachActionKind.mock &&
                                widget.onOpenMock != null)
                              TextButton(
                                key: const ValueKey('coach-mock'),
                                onPressed: widget.onOpenMock,
                                child: const Text('Mock'),
                              )
                            else if (action.kind == CoachActionKind.practice &&
                                widget.onOpenPractice != null)
                              TextButton(
                                key: const ValueKey('coach-practice'),
                                onPressed: () {
                                  final weak = _weak;
                                  if (weak != null) {
                                    widget.onOpenPractice?.call(
                                      weak.id,
                                      weak.title,
                                    );
                                  }
                                },
                                child: const Text('Practice'),
                              ),
                          ],
                        ),
                      ),
                  ],
                ),
              ),
            );
          },
        );
      },
    );
  }
}

/// Today's honest goal ring: it fills only with completed reviews against
/// the student's own daily goal, so finishing early never shrinks it.
class _TodayGoalCard extends StatefulWidget {
  const _TodayGoalCard({
    required this.activityDates,
    required this.settings,
    this.goal,
    this.onStartReview,
  });

  /// Shared with the streak card; one query instead of two.
  final Stream<List<ActivityDay>> activityDates;

  /// Where the student's daily goal is stored.
  final SettingsRepository settings;

  /// The dashboard's current profile goal; null falls back to the stored
  /// one loaded once here.
  final int? goal;
  final VoidCallback? onStartReview;

  @override
  State<_TodayGoalCard> createState() => _TodayGoalCardState();
}

class _TodayGoalCardState extends State<_TodayGoalCard> {
  /// The student's own daily goal, not completed+due: the ring used to show
  /// the backlog share, so it never measured the goal it claims to (r99
  /// panel). Loaded once; the default covers the first frame.
  int _goal = ExamProfile.defaultDailyQuestionGoal;

  @override
  void didUpdateWidget(covariant _TodayGoalCard oldWidget) {
    super.didUpdateWidget(oldWidget);
    final goal = widget.goal;
    // A goal edited in the coach card above must move this ring too: the
    // tabs are keep-alive, so without this the denominator stayed stale
    // until a restart (r105 panel).
    if (goal != null) _goal = goal;
  }

  @override
  void initState() {
    super.initState();
    loadExamProfile(widget.settings)
        .then((profile) {
          if (mounted) setState(() => _goal = profile.dailyQuestionGoal);
        })
        .catchError((Object _) {
          // The default stands; the ring never blocks on settings.
        });
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return StreamBuilder<List<ActivityDay>>(
      stream: widget.activityDates,
      builder: (context, datesSnapshot) {
        final now = DateTime.now();
        final todayStart = DateTime(now.year, now.month, now.day);
        // The day rows carry their own counts: today's completed work is
        // the sum of the counts on days from today on.
        // Questions, not raw activity: a finished mock adds one activity
        // row but its questions are already counted one by one, and the
        // goal is set in questions a day (r104 panel).
        final completed = (datesSnapshot.data ?? const <ActivityDay>[])
            .where((entry) => !entry.day.isBefore(todayStart))
            .fold<int>(0, (sum, entry) => sum + entry.questionCount);
        final today = TodaySnapshot(goalTotal: _goal, completed: completed);
        return Card(
          key: const ValueKey('dashboard-today'),
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Row(
              children: [
                SizedBox(
                  width: 56,
                  height: 56,
                  child: Stack(
                    alignment: Alignment.center,
                    children: [
                      // No semanticsValue: a progress bar's value
                      // must be numeric, and the counts line below
                      // already reads the exact numbers out loud.
                      CircularProgressIndicator(
                        value: today.goalFraction,
                        semanticsLabel: 'Today goal',
                      ),
                      // Scale down, never clip (r104 panel): at 2x the
                      // label wrapped and the Stack cut it.
                      FittedBox(
                        fit: BoxFit.scaleDown,
                        child: Text(
                          '${(today.goalFraction * 100).round()}%',
                          key: const ValueKey('dashboard-today-percent'),
                          style: theme.textTheme.labelSmall,
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: 16),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text('Today', style: theme.textTheme.titleMedium),
                      const SizedBox(height: 4),
                      Text(today.headline),
                      Text(
                        '${today.progressLabel} questions',
                        key: const ValueKey('dashboard-today-counts'),
                        style: theme.textTheme.labelSmall?.copyWith(
                          color: scheme.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ),
                ),
                if (widget.onStartReview != null)
                  IconButton.filledTonal(
                    key: const ValueKey('dashboard-today-start'),
                    tooltip: 'Start review',
                    onPressed: widget.onStartReview,
                    icon: const Icon(Icons.play_arrow),
                  ),
              ],
            ),
          ),
        );
      },
    );
  }
}

/// First-run exam target: track chips save at once, the date picker saves
/// the rest, and with a date set the card is not shown at all.
class _ExamSetupCard extends StatelessWidget {
  const _ExamSetupCard({required this.profile, required this.onSave});

  final ExamProfile profile;
  final ValueChanged<ExamProfile> onSave;

  Future<void> _pickDate(BuildContext context) async {
    final now = DateTime.now();
    final picked = await showDatePicker(
      context: context,
      initialDate: now.add(const Duration(days: 120)),
      firstDate: DateTime(now.year - 1),
      lastDate: DateTime(now.year + 10),
      helpText: 'Exam date',
    );
    if (picked == null) return;
    onSave(profile.copyWith(examDate: picked));
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return Card(
      key: const ValueKey('dashboard-exam-setup'),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(Icons.flag_outlined, size: 20, color: scheme.primary),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    'Set your exam target',
                    style: theme.textTheme.titleMedium,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 4),
            Text(
              'Your coach orders chapters and mocks by the exam and date you '
              'set.',
              style: theme.textTheme.bodySmall?.copyWith(
                color: scheme.onSurfaceVariant,
              ),
            ),
            const SizedBox(height: 8),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                for (final track in ExamTrack.values)
                  ChoiceChip(
                    key: ValueKey('exam-setup-${track.name}'),
                    label: Text(track.label),
                    selected: profile.track == track,
                    onSelected: (_) => onSave(profile.copyWith(track: track)),
                  ),
              ],
            ),
            const SizedBox(height: 8),
            FilledButton.tonalIcon(
              key: const ValueKey('exam-setup-date'),
              onPressed: () => _pickDate(context),
              icon: const Icon(Icons.edit_calendar_outlined, size: 18),
              label: const Text('Pick exam date'),
            ),
          ],
        ),
      ),
    );
  }
}

/// A/R/W/S/T cause chips with counts over every Vault card.
class _CauseBreakdown extends StatefulWidget {
  const _CauseBreakdown({required this.cards, required this.active});

  final CardRepository cards;

  /// See [_DueTodayCard.active].
  final bool active;

  @override
  State<_CauseBreakdown> createState() => _CauseBreakdownState();
}

class _CauseBreakdownState extends State<_CauseBreakdown> {
  // Null while the tab is hidden; see [_DueTodayCardState._syncStreams].
  Stream<Map<String, int>>? _causeCounts;
  Stream<int>? _cardCount;

  void _syncStreams() {
    if (widget.active) {
      _causeCounts ??= widget.cards.watchCauseCounts();
      _cardCount ??= widget.cards.watchCardCount();
    } else {
      _causeCounts = null;
      _cardCount = null;
    }
  }

  @override
  void initState() {
    super.initState();
    _syncStreams();
  }

  @override
  void didUpdateWidget(_CauseBreakdown oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.active != widget.active) _syncStreams();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return StreamBuilder<Map<String, int>>(
      stream: _causeCounts,
      builder: (context, snapshot) {
        final stored = snapshot.data ?? const <String, int>{};
        final counts = <String, int>{
          for (final code in vaultCauseCodes) code: stored[code] ?? 0,
        };
        // The header and the chips must describe the same set: a card with a
        // null (or unknown) cause is counted by neither. Showing the raw row
        // total next to the chips read as a mismatch ("3 cards" beside chips
        // summing to 2 on first run), so the header states both numbers.
        final tagged = counts.values.fold(0, (sum, count) => sum + count);
        return StreamBuilder<int>(
          stream: _cardCount,
          builder: (context, totalSnapshot) {
            final total = totalSnapshot.data ?? tagged;
            return Card(
              child: Padding(
                padding: const EdgeInsets.all(16),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Icon(
                          Icons.category_outlined,
                          color: theme.colorScheme.onSurface,
                        ),
                        const SizedBox(width: 8),
                        // Round-59 census (dashboard goldens, both themes): the
                        // old Flexible(title) + Expanded(Align(count)) split the
                        // 315 px after the icon 157.5/157.5. The loose title used
                        // only 110, so the tight Expanded began at x174 and ended
                        // at x331.5 - its count ink at x331, 47 px short of the
                        // card's x378 content rail (card box x394 - 16). Swapping
                        // the fits puts the count's slot on the rail.
                        //
                        // Both stay flex children (1:1) so each gets a bounded
                        // width and ellipsises rather than overflowing when text
                        // scales grow; the count is right-aligned inside its slot,
                        // so its box ends exactly on the rail at every width.
                        Expanded(
                          child: Text(
                            'Cards by cause',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: theme.textTheme.titleMedium,
                          ),
                        ),
                        const SizedBox(width: 8),
                        Flexible(
                          child: Align(
                            alignment: Alignment.centerRight,
                            child: Text(
                              '$tagged of $total with a cause',
                              key: const ValueKey('dashboard-card-total'),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: theme.textTheme.labelMedium?.copyWith(
                                color: theme.colorScheme.onSurfaceVariant,
                              ),
                            ),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 12),
                    // Round-50 census at 411x891 (both themes): each chip is a
                    // 64 px outer box (60 px fill + 2 px theme side each side),
                    // so with the old 8 px spacing five equal cells needed
                    // 5*64 + 4*8 = 352 against the card's 347 px content
                    // (379 - 2*16). The fifth wrapped; row 1 ended at x309,
                    // leaving 67 px. The "348 vs 343" a report quotes is the same
                    // 5 px over counted fill-to-fill (5*60 + 4*12). Cells stay
                    // equal (r34): the box spacing drops to 4 (on the 4 dp
                    // scale), so 5*64 + 4*4 = 336 fits on one row and the
                    // visible fill-to-fill gap is 4 + 2 + 2 = 8 = controlGap.
                    Wrap(
                      spacing: 4,
                      runSpacing: 8,
                      children: [
                        for (final code in vaultCauseCodes)
                          Tooltip(
                            message: vaultCauseLabels[code]!,
                            child: Chip(
                              key: ValueKey('dashboard-cause-$code'),
                              // Display-only count tile, not a filter: plain Chip
                              // (no onSelected) with one fill for all five codes
                              // (#30323A dark, card tone light), so there is no
                              // selected state to invent here.
                              //
                              // The five chips are one set, so their labels share
                              // a 28 px box: text-hugging widths made the row
                              // jitter (outer boxes 57/55/59/55/55, pitch
                              // 66/64/68/64 in both themes). FittedBox keeps a
                              // two-digit count inside the same box instead of
                              // clipping it.
                              label: SizedBox(
                                width: 28,
                                child: FittedBox(
                                  fit: BoxFit.scaleDown,
                                  child: Text('$code ${counts[code]}'),
                                ),
                              ),
                              // The chip sits inside the cause card, so it must
                              // use the card plane: RawChip's Material otherwise
                              // falls back to canvasColor, which is the lavender
                              // page, and the five tiles read as holes punched
                              // through the white card (measured 51/51/55/51/51 px
                              // of #D9D3E4 inside the card in the light golden).
                              // surfaceContainerLow is the card tone in both
                              // themes, so the 2px theme side carries the
                              // boundary (5.54:1 on the light card, 4.93 on the
                              // dark card / 5.91 on the dark fill) and the label
                              // keeps onSurfaceVariant (8.99 light, 10.53 dark on
                              // the nested tone).
                              backgroundColor:
                                  theme.colorScheme.surfaceContainerLow,
                              labelStyle: theme.textTheme.labelLarge?.copyWith(
                                color: theme.colorScheme.onSurfaceVariant,
                              ),
                              // Default M3 chip is ~42dp and compact density
                              // shaves it to ~34dp; pad to a 48dp+ tile so the
                              // count chips are not undersized targets.
                              padding: const EdgeInsets.symmetric(
                                horizontal: 8,
                                vertical: 14,
                              ),
                            ),
                          ),
                      ],
                    ),
                  ],
                ),
              ),
            );
          },
        );
      },
    );
  }
}

/// Syllabus completion percentage over the locked seed.
class _SyllabusCompletionCard extends StatefulWidget {
  const _SyllabusCompletionCard({
    required this.progress,
    required this.seedFuture,
    required this.active,
    this.track,
  });

  final ProgressRepository progress;
  final Future<SyllabusSeed> seedFuture;

  /// The student's exam target: completion counts only what it studies, so
  /// a NEET student can reach 100% (r104 panel). Null counts everything.
  final ExamTrack? track;

  /// See [_DueTodayCard.active].
  final bool active;

  @override
  State<_SyllabusCompletionCard> createState() =>
      _SyllabusCompletionCardState();
}

class _SyllabusCompletionCardState extends State<_SyllabusCompletionCard> {
  // Null while the tab is hidden; see [_DueTodayCardState._syncStreams].
  Stream<List<ProgressRow>>? _progress;

  void _syncStreams() {
    if (widget.active) {
      _progress ??= widget.progress.watchProgress();
    } else {
      _progress = null;
    }
  }

  @override
  void initState() {
    super.initState();
    _syncStreams();
  }

  @override
  void didUpdateWidget(_SyllabusCompletionCard oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.active != widget.active) _syncStreams();
  }

  @override
  Widget build(BuildContext context) {
    return StreamBuilder<List<ProgressRow>>(
      stream: _progress,
      builder: (context, progressSnapshot) {
        final rows = progressSnapshot.data ?? const <ProgressRow>[];
        final stages = <String, int>{
          for (final row in rows) row.syllabusItemId: row.stageIndex,
        };
        return FutureBuilder<SyllabusSeed>(
          future: widget.seedFuture,
          builder: (context, seedSnapshot) {
            final seed = seedSnapshot.data;
            if (seed == null) {
              return const _MetricCard(
                icon: Icons.menu_book_outlined,
                label: 'Syllabus completion',
                value: '…',
              );
            }
            final trackTag = widget.track?.syllabusExam;
            final scoped = trackTag == null
                ? seed.items
                : seed.itemsForExam(trackTag);
            final total = scoped.length;
            final done = scoped
                .where((item) => (stages[item.id] ?? 0) >= syllabusStageCount)
                .length;
            final percent = total == 0 ? 0 : (done / total * 100).round();
            return _MetricCard(
              icon: Icons.menu_book_outlined,
              label: 'Syllabus completion',
              value: '$percent%',
              valueKey: const ValueKey('dashboard-syllabus-percent'),
              footnote: '$done/$total chapters at all six stages.',
            );
          },
        );
      },
    );
  }
}

/// Icon + label + big value card shared by the dashboard metrics.
class _MetricCard extends StatelessWidget {
  const _MetricCard({
    required this.icon,
    required this.label,
    required this.value,
    this.valueKey,
    this.footnote,
    this.footnoteKey,
  });

  final IconData icon;
  final String label;
  final String value;
  final Key? valueKey;
  final String? footnote;
  final Key? footnoteKey;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final footnote = this.footnote;
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Row(
          children: [
            // Round-59: an explicit ink token. Bare Icon inherited
            // material_ui's package default (kDefaultIconLightColor:
            // #212122 light / #FFFFFF dark), which is neither onSurface
            // #1B1B21 nor onSurfaceVariant #46464F in light - a one-off grey
            // (399 exact px across the four metric icons: 52/54/80/213).
            // onSurface is the closest role and keeps the icon's measured
            // weight: light 15.49 -> 16.50 on the card, dark #FFFFFF
            // (404 exact px) -> #F5F3F9 at 7.90 on the card.
            Icon(icon, color: theme.colorScheme.onSurface),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(label, style: theme.textTheme.titleMedium),
                  if (footnote != null) ...[
                    const SizedBox(height: 2),
                    Text(
                      footnote,
                      key: footnoteKey,
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: theme.colorScheme.onSurfaceVariant,
                      ),
                    ),
                  ],
                ],
              ),
            ),
            const SizedBox(width: 12),
            _AnimatedMetricValue(
              value: value,
              valueKey: valueKey,
              style: theme.textTheme.headlineSmall,
            ),
          ],
        ),
      ),
    );
  }
}

/// Animates the numeric part of a metric value (counts and percentages) so
/// the dashboard numbers move to their new value instead of jumping.
class _AnimatedMetricValue extends StatelessWidget {
  const _AnimatedMetricValue({required this.value, this.valueKey, this.style});

  final String value;
  final Key? valueKey;
  final TextStyle? style;

  static final RegExp _number = RegExp(r'\d+(?:\.\d+)?');

  @override
  Widget build(BuildContext context) {
    final match = _number.firstMatch(value);
    if (match == null) return Text(value, key: valueKey, style: style);
    final text = match.group(0)!;
    final target = double.parse(text);
    final decimals = text.contains('.') ? text.split('.')[1].length : 0;
    final prefix = value.substring(0, match.start);
    final suffix = value.substring(match.end);
    return TweenAnimationBuilder<double>(
      tween: Tween<double>(begin: 0, end: target),
      duration: MotionTokens.durationOf(context, MotionTokens.progress),
      curve: MotionTokens.progressCurve,
      builder: (context, animated, _) => Text(
        '$prefix${animated.toStringAsFixed(decimals)}$suffix',
        key: valueKey,
        style: style,
      ),
    );
  }
}
