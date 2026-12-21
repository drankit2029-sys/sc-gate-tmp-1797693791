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
  });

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
  late Future<WeeklyDigest> _digest;

  /// Milestones reached for the first time (each is persisted as shown).
  late Future<List<Milestone>> _milestones;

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
  /// The reached set is persisted right away: the card shows only the new
  /// ones, so reopening the report never repeats a milestone.
  Future<List<Milestone>> _loadMilestones() async {
    final settings = widget.reviews.settings;
    const key = 'engagement.milestonesShown';
    try {
      final practice = await _practiceHistory;
      final mocks = await _mockHistory;
      final reviews = await widget.reviews.allReviews();
      final reached = reachedMilestones(
        totalReviews: reviews.length,
        fullMocks: mocks.where((mock) => mock.rawScore != null).length,
        chaptersPracticed: practice.map((row) => row.chapterId).toSet().length,
      );
      final raw = await settings.getJson(key);
      final decoded = raw == null ? null : jsonDecode(raw);
      final shown = decoded is List
          ? decoded.whereType<String>().toSet()
          : <String>{};
      final fresh = newMilestones(reached: reached, shown: shown);
      if (fresh.isNotEmpty) {
        await settings.setJson(
          key,
          jsonEncode(<String>[
            for (final m in [...shown, ...fresh.map((m) => m.name)]) m,
          ]),
        );
      }
      return fresh;
    } catch (_) {
      // An unreadable store just means no celebration; the digest stands.
      return const <Milestone>[];
    }
  }

  Future<void> _loadChapterTitles() async {
    final titles = await loadChapterTitles(loadSyllabusSeed);
    if (!mounted || titles.isEmpty) return;
    setState(() => _chapterTitles = titles);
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
  Future<WeeklyDigest> _loadDigest() async {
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
    final nextBestAction = misses.isEmpty
        ? null
        : 'Practise ${_chapterTitles[misses.first.key] ?? misses.first.key} '
              'next: ${misses.first.value} wrong this week.';
    return buildWeeklyDigest(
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
      nextBestAction: nextBestAction,
    );
  }

  void _retry() {
    setState(_startLoads);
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
            if (report.isEmpty) {
              return const _EmptyState();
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
                for (var index = 0; index < recorded.length; index++) ...[
                  if (index > 0) const SizedBox(height: FeatureMetrics.pageGap),
                  _ExamProgressCard(
                    progress: recorded[index],
                    chapterTitles: _chapterTitles,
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
                      child: MasteryHeatmap(cells: cells),
                    );
                  },
                ),
                FutureBuilder<WeeklyDigest>(
                  future: _digest,
                  builder: (context, digestSnapshot) {
                    final digest = digestSnapshot.data;
                    if (digest == null) return const SizedBox.shrink();
                    return Padding(
                      padding: const EdgeInsets.only(
                        top: FeatureMetrics.pageGap,
                      ),
                      child: FutureBuilder<List<Milestone>>(
                        future: _milestones,
                        builder: (context, milestoneSnapshot) =>
                            _WeeklyDigestCard(
                              digest: digest,
                              milestones:
                                  milestoneSnapshot.data ?? const <Milestone>[],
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
  const _WeeklyDigestCard({required this.digest, required this.milestones});

  final WeeklyDigest digest;

  /// Milestones reached for the first time; already persisted as shown.
  final List<Milestone> milestones;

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
            if (digest.nextBestAction case final action?)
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
            // (engagement brief §2). Persisted by the parent on load.
            if (milestones.isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(top: FeatureMetrics.controlGap),
                child: Wrap(
                  key: const ValueKey('progress-milestones'),
                  spacing: 8,
                  runSpacing: 4,
                  children: [
                    for (final milestone in milestones)
                      Chip(
                        avatar: const Icon(
                          Icons.emoji_events_outlined,
                          size: 16,
                        ),
                        label: Text(milestone.label),
                      ),
                  ],
                ),
              ),
          ],
        ),
      ),
    );
  }
}

/// One exam track's recorded stats.
class _ExamProgressCard extends StatelessWidget {
  const _ExamProgressCard({
    required this.progress,
    required this.chapterTitles,
  });

  final ExamProgress progress;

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
                Column(
                  key: ValueKey('progress-report-weakest-$_bucketId'),
                  children: [
                    for (final entry in progress.weakestChapters.entries.take(
                      3,
                    ))
                      Row(
                        children: [
                          Expanded(
                            child: Text(
                              // A title, not the raw syllabus id.
                              chapterTitles[entry.key] ?? entry.key,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                          const SizedBox(width: FeatureMetrics.controlGap),
                          Text(
                            '${entry.value} wrong',
                            style: theme.textTheme.labelMedium?.copyWith(
                              color: scheme.onSurfaceVariant,
                            ),
                          ),
                        ],
                      ),
                  ],
                ),
                if (progress.weakestChapters.length > 3)
                  Text(
                    'Top 3 of ${progress.weakestChapters.length} chapters '
                    'with wrong answers.',
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: scheme.onSurfaceVariant,
                    ),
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
              'No progress recorded yet',
              key: const ValueKey('progress-report-empty'),
              textAlign: TextAlign.center,
              style: theme.textTheme.titleMedium,
            ),
            const SizedBox(height: FeatureMetrics.controlGap),
            Text(
              'Stats appear here once you practise questions or finish a '
              'mock.',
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
