part of 'study_repository.dart';

/// Syllabus progress (app-internal stage labels only).
class ProgressRepository {
  ProgressRepository(this._db);

  final AppDatabase _db;

  Stream<List<ProgressRow>> watchProgress() => (_db.select(
    _db.progress,
  )..orderBy([(t) => OrderingTerm.asc(t.syllabusItemId)])).watch();

  /// Recorded study activity per local calendar day: a graded review, a
  /// practice question, or a finished mock, day-bucketed and counted in SQL.
  ///
  /// The dashboard streak used to count review rows only, so practice, quick
  /// tests and mocks earned nothing (r87 panel). It also read every raw
  /// timestamp: a year of study is tens of thousands of rows sent to the UI on
  /// each emission. One aggregate keeps the stream a single table-watching
  /// subscription and its payload one row per active day.
  Stream<List<ActivityDay>> watchActivityDates() {
    // Five years back is far beyond any real streak, and the cutoff lets
    // each branch walk its time index instead of the whole table every
    // time the dashboard re-runs on an answer (r93 panel: 446 ms at
    // 100k reviews + 200k attempts).
    // Each branch aggregates by day before the union: the old shape
    // materialised every row into the temp table first (1.8 s at 1M
    // reviews - r98 panel), while a grouped arm stays an index-only scan
    // and emits at most one row per day.
    final now = DateTime.now();
    final cutoffSeconds =
        now.subtract(const Duration(days: 366 * 5)).millisecondsSinceEpoch ~/
        Duration.millisecondsPerSecond;
    // The offset comes from Dart, not SQLite's 'localtime': on the wasm web
    // build SQLite's process timezone need not be the browser's, which
    // shifted the streak day around midnight (r94 panel).
    final offsetSeconds = now.timeZoneOffset.inSeconds;
    final offsetModifier =
        '${offsetSeconds < 0 ? '-' : '+'}${offsetSeconds.abs()} seconds';
    final query = _db.customSelect(
      '''
SELECT day, SUM(n) AS n, SUM(q) AS q FROM (
  SELECT date(reviewed_at, 'unixepoch', ?) AS day, COUNT(*) AS n, COUNT(*) AS q
    FROM reviews WHERE reviewed_at >= ? GROUP BY day
  UNION ALL
  SELECT date(created_at, 'unixepoch', ?) AS day, COUNT(*) AS n, COUNT(*) AS q
    FROM question_attempts WHERE created_at >= ? GROUP BY day
  UNION ALL
  SELECT date(finished_at, 'unixepoch', ?) AS day, COUNT(*) AS n,
    SUM(CASE
      -- OmrResult.toJson stores per_question, and a skipped question is
      -- not an answered one: count correct/wrong/partial, never the paper
      -- length. A NULL key used to cast to int and error the whole stream
      -- on a mock-only day (round-4 critic).
      WHEN results_json IS NOT NULL
        THEN COALESCE(json_extract(results_json, '\$.correct'), 0)
           + COALESCE(json_extract(results_json, '\$.wrong'), 0)
           + COALESCE(json_extract(results_json, '\$.partial'), 0)
      WHEN summary_json IS NOT NULL
        THEN COALESCE((SELECT SUM(json_extract(value, '\$.attempted'))
          FROM json_each(summary_json, '\$.rows')), 0)
      ELSE 0
    END) AS q
    FROM attempts WHERE finished_at IS NOT NULL AND finished_at >= ?
    GROUP BY day
) GROUP BY day ORDER BY day
''',
      variables: [
        Variable.withString(offsetModifier),
        Variable.withInt(cutoffSeconds),
        Variable.withString(offsetModifier),
        Variable.withInt(cutoffSeconds),
        Variable.withString(offsetModifier),
        Variable.withInt(cutoffSeconds),
      ],
      readsFrom: {_db.reviews, _db.questionAttempts, _db.attempts},
    );
    // Rows within two hours of candidate-local midnight: the only ones a
    // historical offset mismatch (DST) can move to another day. The column
    // names are internal constants, never user input.
    String boundaryOn(String column) =>
        '((($column + ?) % 86400) < 7200 OR (($column + ?) % 86400) >= 79200)';
    final boundaryQuery = _db.customSelect(
      '''
SELECT ts, q FROM (
  SELECT reviewed_at AS ts, 1 AS q FROM reviews
    WHERE reviewed_at >= ? AND ${boundaryOn('reviewed_at')}
  UNION ALL
  SELECT created_at AS ts, 1 AS q FROM question_attempts
    WHERE created_at >= ? AND ${boundaryOn('created_at')}
  UNION ALL
  SELECT finished_at AS ts,
    CASE
      WHEN results_json IS NOT NULL
        THEN COALESCE(json_extract(results_json, '\$.correct'), 0)
           + COALESCE(json_extract(results_json, '\$.wrong'), 0)
           + COALESCE(json_extract(results_json, '\$.partial'), 0)
      WHEN summary_json IS NOT NULL
        THEN COALESCE((SELECT SUM(json_extract(value, '\$.attempted'))
          FROM json_each(summary_json, '\$.rows')), 0)
      ELSE 0
    END AS q
    FROM attempts
    WHERE finished_at IS NOT NULL AND finished_at >= ?
      AND ${boundaryOn('finished_at')}
)
''',
      variables: [
        Variable.withInt(cutoffSeconds),
        Variable.withInt(offsetSeconds),
        Variable.withInt(offsetSeconds),
        Variable.withInt(cutoffSeconds),
        Variable.withInt(offsetSeconds),
        Variable.withInt(offsetSeconds),
        Variable.withInt(cutoffSeconds),
        Variable.withInt(offsetSeconds),
        Variable.withInt(offsetSeconds),
      ],
      readsFrom: {_db.reviews, _db.questionAttempts, _db.attempts},
    );
    return query
        .map(
          (row) => (
            day: DateTime.parse(row.read<String>('day')),
            count: row.read<int>('n'),
            questionCount: row.read<int>('q'),
          ),
        )
        .watch()
        .asyncMap((rows) async {
          // Correct rows the single current offset misbuckets: only rows
          // within two hours of candidate-local midnight can land on the
          // wrong day when the historical offset differs (DST), and Dart
          // knows each row's true offset. Other rows are untouched.
          final boundary = await boundaryQuery.get();
          if (boundary.isEmpty) return rows.toList(growable: false);
          final byDay = <DateTime, ({int n, int q})>{
            for (final row in rows)
              row.day: (n: row.count, q: row.questionCount),
          };
          for (final row in boundary) {
            final ts = row.read<int>('ts');
            final q = row.read<int>('q');
            final local = DateTime.fromMillisecondsSinceEpoch(ts * 1000);
            final trueDay = DateTime(local.year, local.month, local.day);
            final candidateSeconds = ts + offsetSeconds;
            final candidateDay = DateTime.utc(
              1970,
              1,
              1,
            ).add(Duration(days: (candidateSeconds / 86400).floor()));
            final candidateLocal = DateTime(
              candidateDay.year,
              candidateDay.month,
              candidateDay.day,
            );
            if (trueDay == candidateLocal) continue;
            final cand = byDay[candidateLocal];
            // Absent from the aggregate (arms/cutoff disagree): never invent
            // a row, only move one the aggregate counted.
            if (cand == null) continue;
            byDay[candidateLocal] = (n: cand.n - 1, q: cand.q - q);
            final moved = byDay[trueDay];
            byDay[trueDay] = (n: (moved?.n ?? 0) + 1, q: (moved?.q ?? 0) + q);
          }
          final corrected = <ActivityDay>[
            for (final entry in byDay.entries)
              if (entry.value.n > 0 || entry.value.q > 0)
                (
                  day: entry.key,
                  count: entry.value.n,
                  questionCount: entry.value.q,
                ),
          ]..sort((a, b) => a.day.compareTo(b.day));
          return corrected;
        });
  }

  /// Upserts the stage for [syllabusItemId].
  Future<void> setStage(String syllabusItemId, int stageIndex) async {
    await _db
        .into(_db.progress)
        .insertOnConflictUpdate(
          ProgressCompanion.insert(
            syllabusItemId: syllabusItemId,
            stageIndex: Value(stageIndex),
            updatedAt: DateTime.now().toUtc(),
          ),
        );
  }
}
