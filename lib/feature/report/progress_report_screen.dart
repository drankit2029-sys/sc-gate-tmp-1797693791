/// Exam-aware progress report: one card per exam track with real recorded
/// stats.
///
/// Opened from the dashboard. Every number comes from stored attempts through
/// [ExamProgress] - nothing is estimated, and a track with no evidence is not
/// shown at all. Design notes: colours are theme roles only, spacing uses
/// [FeatureMetrics], and the only action is Retry when the load failed.
library;

import 'dart:async';
import 'dart:convert';

import 'package:material_ui/material_ui.dart';

import '../../core/engagement/weekly_digest.dart';
import '../../core/question/mastery.dart';
import '../../core/report/history_rows.dart';
import '../syllabus/chapter_titles.dart';
import '../syllabus/syllabus_seed_loader.dart';
import './exam_progress.dart';
import './mastery_heatmap.dart';
import '../../data/repositories/question_repository.dart';
import '../../data/repositories/study_repository.dart';
import '../common/feature_metrics.dart';
import '../common/page_width.dart';
import '../common/semantics_text.dart';

/// Whole-history progress grouped by exam.
class ProgressReportScreen extends StatefulWidget {
  const ProgressReportScreen({
    super.key,
    required this.questions,
    required this.attempts,
    required this.reviews,
    this.onPractise,
  });

  /// Opens practice for a named chapter; null leaves the rows read-only.
  final void Function(String chapterId, String title)? onPractise;

  /// Practice-attempt source (question-level rows).
  final QuestionRepository questions;

  /// Mock/paper attempt source.
  final AttemptRepository attempts;

  /// Review history for the weekly digest.
  final ReviewRepository reviews;

  @override
  State<ProgressReportScreen> createState() => _ProgressReportScreenState();
}

class _ProgressReportScreenState extends State<ProgressReportScreen> {
  late Future<ExamProgressReport> _report;

  /// Chapter mastery from the same attempt history; its own future so a
  /// failure there never hides the exam cards.
  late Future<Map<String, MasteryState>> _mastery;

  /// The last seven days of activity; its own future so a failure only
  /// hides the digest card.
  ///
  /// The next-action chapter travels as an id and is named in `build`: the
  /// titles load in parallel, and resolving it inside the future froze a raw
  /// id forever when the database read won the race (round-4 critic).
  late Future<({WeeklyDigest digest, String? chapterId, int wrong})> _digest;

  /// Milestones reached for the first time; persisted only once the chip is
  /// actually built (a persisted-but-unshown milestone was lost forever -
  /// round-4 critic).
  late Future<List<Milestone>> _milestones;

  /// The milestone chip persisted this load already (it builds repeatedly).
  bool _milestonesPersisted = false;

  /// One read of each history per load cycle, shared by the report and the
  /// digest: each used to start its own full-table scan at the same moment
  /// (four queries in flight, r101 panel).
  late Future<List<PracticeHistoryRow>> _practiceHistory;
  late Future<List<MockHistoryRow>> _mockHistory;

  /// Syllabus id -> chapter title; empty until loaded (ids are the fallback).
  Map<String, String> _chapterTitles = const <String, String>{};

  @override
  void initState() {
    super.initState();
    _startLoads();
    unawaited(_loadChapterTitles());
  }

  void _startLoads() {
    _practiceHistory = widget.questions.allAttempts();
    _mockHistory = widget.attempts.allAttempts();
    _report = _load();
    _mastery = widget.questions.masteryByTopic();
    _digest = _loadDigest();
    _milestones = _loadMilestones();
  }

  /// Real thresholds over the whole history, each celebrated once.
  ///
  /// Returns the reached set not shown yet; [_persistMilestones] writes it
  /// only after the chip has actually been built, so a milestone hidden by an
  /// empty report or a failed digest is celebrated next time instead of
  /// being lost.
  Future<List<Milestone>> _loadMilestones() async {
    final settings = widget.reviews.settings;
    const key = 'engagement.milestonesShown';
    try {
      final practice = await _practiceHistory;
      final reviews = await widget.reviews.allReviews();
      final reached = reachedMilestones(
        totalReviews: reviews.length,
        fullMocks: await widget.attempts.countFullMocks(),
        chaptersPracticed: practice.map((row) => row.chapterId).toSet().length,
      );
      final raw = await settings.getJson(key);
      final decoded = raw == null ? null : jsonDecode(raw);
      final shown = decoded is List
          ? decoded.whereType<String>().toSet()
          : <String>{};
      return newMilestones(reached: reached, shown: shown);
    } catch (_) {
      // An unreadable store just means no celebration; the digest stands.
      return const <Milestone>[];
    }
  }

  /// Records [milestones] as shown, merging with whatever is stored now.
  Future<void> _persistMilestones(List<Milestone> milestones) async {
    final settings = widget.reviews.settings;
    const key = 'engagement.milestonesShown';
    try {
      final raw = await settings.getJson(key);
      final decoded = raw == null ? null : jsonDecode(raw);
      final shown = decoded is List
          ? decoded.whereType<String>().toSet()
          : <String>{};
      await settings.setJson(
        key,
        jsonEncode(<String>[
          for (final name in {...shown, ...milestones.map((m) => m.name)}) name,
        ]),
      );
    } catch (_) {
      // The chip was shown; a failed write only means it may repeat once.
    }
  }

  /// The chip is on screen: now it may be marked as shown (once per load).
  void _onMilestonesShown(List<Milestone> milestones) {
    if (_milestonesPersisted || milestones.isEmpty) return;
    _milestonesPersisted = true;
    unawaited(_persistMilestones(milestones));
  }

  Future<void> _loadChapterTitles() async {
    try {
      final titles = await loadChapterTitles(loadSyllabusSeed);
      if (!mounted || titles.isEmpty) return;
      setState(() => _chapterTitles = titles);
    } catch (_) {
      // Ids stay the fallback.
    }
  }

  Future<ExamProgressReport> _load() async {
    return summarizeExamProgress(
      questionAttempts: await _practiceHistory,
      mockAttempts: await _mockHistory,
    );
  }

  /// The last seven days from the same stores the report reads.
  ///
  /// Reviews, practice and mocks count once each into the activity days;
  /// per-subject accuracy comes from the practice rows only (a mock's
  /// per-question rows are not in this store).
  Future<({WeeklyDigest digest, String? chapterId, int wrong})>
  _loadDigest() async {
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    final from = today.subtract(const Duration(days: 6));
    DateTime dayOf(DateTime at) => DateTime(at.year, at.month, at.day);
    final reviews = await widget.reviews.reviewsSince(from);
    final practice = await _practiceHistory;
    final mocks = await _mockHistory;
    final days = <DateTime>{
      for (final review in reviews) dayOf(review.reviewedAt),
      for (final attempt in practice)
        if (!attempt.createdAt.isBefore(from)) dayOf(attempt.createdAt),
      for (final mock in mocks)
        if (!mock.startedAt.isBefore(from)) dayOf(mock.startedAt),
    };
    // The next best action from this week's real misses: the chapter the
    // student got wrong most, named the way they know it.
    final wrongByChapter = <String, int>{};
    for (final row in practice) {
      // A partial answer is not a miss; only zero credit counts.
      if (row.score > 0 || row.createdAt.isBefore(from)) continue;
      wrongByChapter[row.chapterId] = (wrongByChapter[row.chapterId] ?? 0) + 1;
    }
    final misses = wrongByChapter.entries.toList()
      ..sort((a, b) {
        final byCount = b.value.compareTo(a.value);
        return byCount != 0 ? byCount : a.key.compareTo(b.key);
      });
    return (
      digest: buildWeeklyDigest(
        now: now,
        reviews: reviews.length,
        attemptRows: [
          for (final attempt in practice)
            if (!attempt.createdAt.isBefore(from))
              (
                subject: attempt.subject,
                correct: attempt.correct,
                partial: attempt.partialCredit,
              ),
        ],
        activeDays: days.length,
      ),
      // Named in build, where the titles are known.
      chapterId: misses.isEmpty ? null : misses.first.key,
      wrong: misses.isEmpty ? 0 : misses.first.value,
    );
  }

  void _retry() {
    setState(() {
      _milestonesPersisted = false;
      _startLoads();
    });
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Progress report')),
      body: PageWidth(
        child: FutureBuilder<ExamProgressReport>(
          future: _report,
          builder: (context, snapshot) {
            if (snapshot.hasError) {
              return _ErrorState(onRetry: _retry);
            }
            final report = snapshot.data;
            if (report == null) {
              return const Center(child: CircularProgressIndicator());
            }
            final recorded = report.recorded.toList(growable: false);
            return ListView(
              padding: const EdgeInsets.fromLTRB(
                FeatureMetrics.pageHorizontal,
                FeatureMetrics.controlGap,
                FeatureMetrics.pageHorizontal,
                FeatureMetrics.listBottom,
              ),
              children: [
                // No practice or mock yet is not "nothing happened": the
                // digest below still shows a review-only student their week
                // (round-4 critic).
                if (recorded.isEmpty)
                  const _EmptyState()
                else
                  for (var index = 0; index < recorded.length; index++) ...[
                    if (index > 0)
                      const SizedBox(height: FeatureMetrics.pageGap),
                    _ExamProgressCard(
                      progress: recorded[index],
                      chapterTitles: _chapterTitles,
                      onPractise: widget.onPractise,
                    ),
                  ],
                FutureBuilder<Map<String, MasteryState>>(
                  future: _mastery,
                  builder: (context, snapshot) {
                    final mastery = snapshot.data;
                    if (mastery == null) return const SizedBox.shrink();
                    final cells = <MasteryCell>[
                      for (final entry in mastery.entries)
                        if (entry.value.attempts > 0)
                          (
                            chapterId: entry.key,
                            title: _chapterTitles[entry.key] ?? entry.key,
                            mastery: entry.value.mastery,
                            attempts: entry.value.attempts,
                          ),
                    ];
                    if (cells.isEmpty) return const SizedBox.shrink();
                    return Padding(
                      padding: const EdgeInsets.only(
                        top: FeatureMetrics.pageGap,
                      ),
                      child: MasteryHeatmap(
                        cells: cells,
                        onPractise: widget.onPractise,
                      ),
                    );
                  },
                ),
                FutureBuilder<
                  ({WeeklyDigest digest, String? chapterId, int wrong})
                >(
                  future: _digest,
                  builder: (context, digestSnapshot) {
                    final data = digestSnapshot.data;
                    if (data == null) return const SizedBox.shrink();
                    final chapterId = data.chapterId;
                    return Padding(
                      padding: const EdgeInsets.only(
                        top: FeatureMetrics.pageGap,
                      ),
                      child: FutureBuilder<List<Milestone>>(
                        future: _milestones,
                        builder: (context, milestoneSnapshot) => _WeeklyDigestCard(
                          digest: data.digest,
                          nextBestAction: chapterId == null
                              ? null
                              : 'Practise '
                                    '${_chapterTitles[chapterId] ?? chapterId} '
                                    'next: ${data.wrong} wrong this week.',
                          milestones:
                              milestoneSnapshot.data ?? const <Milestone>[],
                          onMilestonesShown: _onMilestonesShown,
                        ),
                      ),
                    );
                  },
                ),
              ],
            );
          },
        ),
      ),
    );
  }
}

/// The last seven days in one honest card: real counts, per-subject
/// accuracy and nothing that manufactures urgency (engagement brief §2).
class _WeeklyDigestCard extends StatelessWidget {
  const _WeeklyDigestCard({
    required this.digest,
    required this.milestones,
    required this.onMilestonesShown,
    this.nextBestAction,
  });

  final WeeklyDigest digest;

  /// Resolved chapter title for the next-action line; null hides it.
  final String? nextBestAction;

  /// Milestones reached for the first time; persisted once the chip builds.
  final List<Milestone> milestones;

  final void Function(List<Milestone> milestones) onMilestonesShown;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return Card(
      key: const ValueKey('progress-digest'),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Heading('Last 7 days', style: theme.textTheme.titleMedium),
            const SizedBox(height: FeatureMetrics.controlGap),
            if (digest.isEmpty)
              Text(
                'Nothing recorded this week yet.',
                key: const ValueKey('progress-digest-empty'),
                style: theme.textTheme.bodyMedium?.copyWith(
                  color: scheme.onSurfaceVariant,
                ),
              )
            else ...[
              Text(
                '${digest.reviews == 1 ? '1 review' : '${digest.reviews} reviews'}'
                ' · '
                '${digest.attempts == 1 ? '1 practice question' : '${digest.attempts} practice questions'}'
                ' · active on ${digest.activeDays} of 7 days',
                key: const ValueKey('progress-digest-counts'),
                style: theme.textTheme.bodyMedium,
              ),
              for (final subject in digest.subjects)
                Padding(
                  padding: const EdgeInsets.only(
                    top: FeatureMetrics.controlGap,
                  ),
                  child: Text(
                    subject.accuracy == null
                        ? '${subject.subject}: ${subject.attempted} attempted'
                        : '${subject.subject}: '
                              '${(subject.accuracy! * 100).round()}% of '
                              '${subject.attempted}',
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: scheme.onSurfaceVariant,
                    ),
                  ),
                ),
            ],
            if (nextBestAction case final action?)
              Padding(
                padding: const EdgeInsets.only(top: FeatureMetrics.controlGap),
                child: Text(
                  action,
                  key: const ValueKey('progress-next-action'),
                  style: theme.textTheme.bodyMedium?.copyWith(
                    color: scheme.primary,
                  ),
                ),
              ),
            // Real thresholds, celebrated once - no confetti economy
            // (engagement brief §2). The shown set is persisted only after
            // this widget actually builds the chips.
            if (milestones.isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(top: FeatureMetrics.controlGap),
                child: _MilestoneChips(
                  milestones: milestones,
                  onShown: onMilestonesShown,
                ),
              ),
          ],
        ),
      ),
    );
  }
}

/// The milestone chips; reports the first build so the parent can persist
/// them as shown (a milestone marked shown without being seen is lost).
class _MilestoneChips extends StatefulWidget {
  const _MilestoneChips({required this.milestones, required this.onShown});

  final List<Milestone> milestones;
  final void Function(List<Milestone> milestones) onShown;

  @override
  State<_MilestoneChips> createState() => _MilestoneChipsState();
}

class _MilestoneChipsState extends State<_MilestoneChips> {
  @override
  void initState() {
    super.initState();
    widget.onShown(widget.milestones);
  }

  @override
  void didUpdateWidget(covariant _MilestoneChips oldWidget) {
    super.didUpdateWidget(oldWidget);
    // A Retry reloads the list in place: the new set must be persisted too.
    if (!identical(oldWidget.milestones, widget.milestones) &&
        widget.milestones.isNotEmpty) {
      widget.onShown(widget.milestones);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Wrap(
      key: const ValueKey('progress-milestones'),
      spacing: 8,
      runSpacing: 4,
      children: [
        for (final milestone in widget.milestones)
          Chip(
            avatar: const Icon(Icons.emoji_events_outlined, size: 16),
            label: Text(milestone.label),
          ),
      ],
    );
  }
}

/// One exam track's recorded stats.
class _ExamProgressCard extends StatelessWidget {
  const _ExamProgressCard({
    required this.progress,
    required this.chapterTitles,
    this.onPractise,
  });

  final ExamProgress progress;

  /// Opens practice for a weak chapter; null keeps the list read-only.
  final void Function(String chapterId, String title)? onPractise;

  /// Syllabus id -> chapter title (empty falls back to the id).
  final Map<String, String> chapterTitles;

  String get _bucketId => progress.bucket.name;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final accuracy = progress.accuracy;
    final averageTime = progress.averageTimePerQuestion;
    final bestMock = progress.bestMock;
    return Card(
      key: ValueKey('progress-report-exam-$_bucketId'),
      child: Padding(
        padding: const EdgeInsets.all(FeatureMetrics.cardPadding),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Expanded(
                  child: Text(
                    progress.bucket.label,
                    style: theme.textTheme.titleMedium,
                  ),
                ),
                if (accuracy != null)
                  Column(
                    crossAxisAlignment: CrossAxisAlignment.end,
                    children: [
                      Text(
                        _percent(accuracy),
                        key: ValueKey('progress-report-accuracy-$_bucketId'),
                        style: theme.textTheme.headlineSmall,
                      ),
                      Text(
                        'accuracy',
                        style: theme.textTheme.labelSmall?.copyWith(
                          color: scheme.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ),
              ],
            ),
            if (progress.bucket == ExamBucket.other) ...[
              const SizedBox(height: FeatureMetrics.controlGap),
              Text(
                'Attempts with a missing or unrecognised exam tag.',
                style: theme.textTheme.bodySmall?.copyWith(
                  color: scheme.onSurfaceVariant,
                ),
              ),
            ],
            if (progress.attempted > 0) ...[
              const SizedBox(height: FeatureMetrics.controlGap),
              Text(
                '${progress.attempted} attempted · '
                '${progress.correct} correct'
                '${progress.partial == 0 ? '' : ' · ${progress.partial} partial'}',
                key: ValueKey('progress-report-counts-$_bucketId'),
                style: theme.textTheme.bodySmall?.copyWith(
                  color: scheme.onSurfaceVariant,
                ),
              ),
              const SizedBox(height: FeatureMetrics.controlGap),
              Text(
                averageTime == null
                    ? 'No answer time recorded.'
                    : 'Average ${_durationLabel(averageTime)} per timed '
                          'question.',
                key: ValueKey('progress-report-time-$_bucketId'),
              ),
              if (progress.wrongBySubject.isNotEmpty) ...[
                const SizedBox(height: FeatureMetrics.controlGap),
                const _BlockHeading('Wrong by subject'),
                Text(
                  [
                    for (final entry in progress.wrongBySubject.entries)
                      '${entry.key} ${entry.value}',
                  ].join(' · '),
                  key: ValueKey('progress-report-subjects-$_bucketId'),
                ),
              ],
              if (progress.weakestChapters.isNotEmpty) ...[
                const SizedBox(height: FeatureMetrics.pageGap),
                const _BlockHeading('Weakest chapters'),
                _WeakestChapters(
                  key: ValueKey('progress-report-weakest-$_bucketId'),
                  bucketId: _bucketId,
                  chapters: progress.weakestChapters,
                  chapterTitles: chapterTitles,
                  onPractise: onPractise,
                ),
              ],
            ],
            if (progress.mockCount > 0) ...[
              const SizedBox(height: FeatureMetrics.pageGap),
              const _BlockHeading('Mocks'),
              Text(
                _mockCountLabel(progress.mockCount),
                key: ValueKey('progress-report-mocks-$_bucketId'),
              ),
              if (bestMock == null)
                Text(
                  'No scored mock yet.',
                  key: ValueKey('progress-report-mock-best-$_bucketId'),
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: scheme.onSurfaceVariant,
                  ),
                )
              else
                Text(
                  'Best ${_marks(bestMock.score)} / '
                  '${_marks(bestMock.maxScore)} '
                  '(${_percent(bestMock.fraction)})',
                  key: ValueKey('progress-report-mock-best-$_bucketId'),
                  style: theme.textTheme.bodyMedium?.copyWith(
                    color: scheme.onSurfaceVariant,
                  ),
                ),
              if (progress.recentMocks.length >= 2)
                Padding(
                  padding: const EdgeInsets.only(
                    top: FeatureMetrics.controlGap,
                  ),
                  child: _MockTrend(
                    key: ValueKey('progress-report-trend-$_bucketId'),
                    mocks: progress.recentMocks,
                  ),
                ),
            ],
          ],
        ),
      ),
    );
  }
}

/// The weakest chapters, three at a time; each row practises that chapter.
///
/// The list used to be static text, so the report named a problem it could
/// not act on (round-4 critic).
class _WeakestChapters extends StatefulWidget {
  const _WeakestChapters({
    super.key,
    required this.bucketId,
    required this.chapters,
    required this.chapterTitles,
    this.onPractise,
  });

  /// Exam bucket name, only to keep widget keys unique across cards.
  final String bucketId;

  /// Chapter id -> wrong answers, weakest first.
  final Map<String, int> chapters;

  /// Syllabus id -> chapter title (empty falls back to the id).
  final Map<String, String> chapterTitles;

  /// Opens practice for a chapter; null keeps the rows read-only.
  final void Function(String chapterId, String title)? onPractise;

  @override
  State<_WeakestChapters> createState() => _WeakestChaptersState();
}

class _WeakestChaptersState extends State<_WeakestChapters> {
  static const int _collapsed = 3;
  bool _expanded = false;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final entries = widget.chapters.entries.toList(growable: false);
    final visible = _expanded
        ? entries
        : entries.take(_collapsed).toList(growable: false);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        for (final entry in visible)
          _row(theme, scheme, entry.key, entry.value),
        if (entries.length > _collapsed)
          TextButton(
            key: const ValueKey('progress-weakest-more'),
            onPressed: () => setState(() => _expanded = !_expanded),
            child: Text(
              _expanded ? 'Show fewer' : 'Show all ${entries.length}',
            ),
          ),
      ],
    );
  }

  Widget _row(ThemeData theme, ColorScheme scheme, String id, int wrong) {
    final title = widget.chapterTitles[id] ?? id;
    final onPractise = widget.onPractise;
    final row = Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Row(
        children: [
          Expanded(
            child: Text(title, maxLines: 1, overflow: TextOverflow.ellipsis),
          ),
          const SizedBox(width: FeatureMetrics.controlGap),
          Text(
            '$wrong wrong',
            style: theme.textTheme.labelMedium?.copyWith(
              color: scheme.onSurfaceVariant,
            ),
          ),
          if (onPractise != null)
            Icon(Icons.chevron_right, size: 18, color: scheme.onSurfaceVariant),
        ],
      ),
    );
    if (onPractise == null) return row;
    return InkWell(
      key: ValueKey('progress-practise-${widget.bucketId}-$id'),
      onTap: () => onPractise(id, title),
      child: ConstrainedBox(
        constraints: const BoxConstraints(minHeight: 48),
        child: row,
      ),
    );
  }
}

/// Bar strip of the recent mock score fractions, oldest first.
class _MockTrend extends StatelessWidget {
  const _MockTrend({super.key, required this.mocks});

  final List<MockScore> mocks;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final first = mocks.first.fraction ?? 0;
    final last = mocks.last.fraction ?? 0;
    final delta = ((last - first) * 100).round();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          'Last ${mocks.length} mocks '
          '(${delta >= 0 ? '+' : ''}$delta pts)',
          style: theme.textTheme.labelMedium?.copyWith(
            color: scheme.onSurfaceVariant,
          ),
        ),
        const SizedBox(height: 6),
        SizedBox(
          height: 48,
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              for (final (position, mock) in mocks.indexed)
                Expanded(
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 4),
                    child: Align(
                      alignment: Alignment.bottomCenter,
                      // The bar encodes its value only as height: without a
                      // label a screen reader gets nothing (r96 panel).
                      child: Semantics(
                        label:
                            'Mock ${position + 1}: '
                            '${mock.score} of ${mock.maxScore}',
                        child: Container(
                          height:
                              6 +
                              42 *
                                  (mock.fraction ?? 0)
                                      .clamp(0.0, 1.0)
                                      .toDouble(),
                          decoration: BoxDecoration(
                            color: scheme.primary,
                            borderRadius: BorderRadius.circular(4),
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
            ],
          ),
        ),
      ],
    );
  }
}

/// Small secondary heading above a block of stats.
class _BlockHeading extends StatelessWidget {
  const _BlockHeading(this.label);

  final String label;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.only(bottom: FeatureMetrics.controlGap),
      child: Heading(
        label,
        style: theme.textTheme.labelMedium?.copyWith(
          color: theme.colorScheme.onSurfaceVariant,
        ),
      ),
    );
  }
}

/// Nothing recorded anywhere: say what will appear instead of showing zeroes.
class _EmptyState extends StatelessWidget {
  const _EmptyState();

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(FeatureMetrics.sectionGap),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.insights_outlined, color: scheme.onSurfaceVariant),
            const SizedBox(height: FeatureMetrics.controlGap),
            Text(
              'No exam stats yet',
              key: const ValueKey('progress-report-empty'),
              textAlign: TextAlign.center,
              style: theme.textTheme.titleMedium,
            ),
            const SizedBox(height: FeatureMetrics.controlGap),
            Text(
              'Practise questions or finish a mock and the exam cards appear '
              'here; this week of reviews is below.',
              textAlign: TextAlign.center,
              style: theme.textTheme.bodySmall?.copyWith(
                color: scheme.onSurfaceVariant,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Load failed: one honest line and the one action that can fix it.
class _ErrorState extends StatelessWidget {
  const _ErrorState({required this.onRetry});

  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(FeatureMetrics.sectionGap),
        child: Column(
          key: const ValueKey('progress-report-error'),
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              'Could not load the progress report.',
              textAlign: TextAlign.center,
              style: theme.textTheme.titleMedium,
            ),
            const SizedBox(height: FeatureMetrics.controlGap),
            FilledButton(
              key: const ValueKey('progress-report-retry'),
              onPressed: onRetry,
              child: const Text('Retry'),
            ),
          ],
        ),
      ),
    );
  }
}

/// `75%` for a 0..1 share; `not recorded` when there is none.
String _percent(double? value) =>
    value == null ? 'not recorded' : '${(value * 100).round()}%';

/// Compact duration for a per-question average, e.g. `48s`, `1m 5s`, `2h 3m`.
String _durationLabel(Duration value) {
  final totalSeconds = value.inSeconds;
  if (totalSeconds < 60) return '${totalSeconds}s';
  final minutes = totalSeconds ~/ 60;
  final seconds = totalSeconds % 60;
  if (minutes < 60) {
    return seconds == 0 ? '${minutes}m' : '${minutes}m ${seconds}s';
  }
  final hours = minutes ~/ 60;
  final rest = minutes % 60;
  return rest == 0 ? '${hours}h' : '${hours}h ${rest}m';
}

/// Trims a whole double (`720.0` -> `720`) but keeps a real fraction.
String _marks(double value) => value == value.roundToDouble()
    ? value.round().toString()
    : value.toStringAsFixed(1);

String _mockCountLabel(int count) =>
    count == 1 ? '1 mock recorded' : '$count mocks recorded';
