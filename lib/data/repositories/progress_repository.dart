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
SELECT day, COUNT(*) AS n FROM (
  SELECT date(at, 'unixepoch', ?) AS day FROM (
    SELECT reviewed_at AS at FROM reviews WHERE reviewed_at >= ?
    UNION ALL
    SELECT created_at AS at FROM question_attempts WHERE created_at >= ?
    UNION ALL
    SELECT finished_at AS at FROM attempts
      WHERE finished_at IS NOT NULL AND finished_at >= ?
  )
) GROUP BY day ORDER BY day
''',
      variables: [
        Variable.withString(offsetModifier),
        Variable.withInt(cutoffSeconds),
        Variable.withInt(cutoffSeconds),
        Variable.withInt(cutoffSeconds),
      ],
      readsFrom: {_db.reviews, _db.questionAttempts, _db.attempts},
    );
    return query
        .map(
          (row) => (
            day: DateTime.parse(row.read<String>('day')),
            count: row.read<int>('n'),
          ),
        )
        .watch()
        .map((rows) => rows.toList(growable: false));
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
