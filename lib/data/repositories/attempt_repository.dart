part of 'study_repository.dart';

/// One local calendar day with the number of recorded study activities on it.
/// One local day of study activity.
///
/// [count] is every activity (reviews, practice questions, one per finished
/// mock): the streak and the consistency strip use it. [questionCount] is
/// the question-level work only (reviews + practice/attempt questions), the
/// unit the daily goal is set in - a 180-question mock used to count as one
/// against a "questions a day" goal (r104 panel).
typedef ActivityDay = ({DateTime day, int count, int questionCount});

/// One history row without its result payloads.
///
/// The list only shows these fields; `resultsJson`/`summaryJson` (tens of KB
/// for a full mock) are loaded by [AttemptRepository.attemptById] when a row
/// is opened.
typedef AttemptSummary = ({
  int id,
  String examConfig,
  String sourceLabel,
  String sittingLabel,
  String kind,
  DateTime createdAt,
  DateTime? finishedAt,
  double? rawScore,
  double maxScore,
});

/// Attempt logging.
class AttemptRepository {
  AttemptRepository(this._db);

  final AppDatabase _db;

  /// Records a finished attempt; [createdAt] defaults to now.
  Future<int> insertAttempt({
    required String examConfig,
    required String sourceLabel,
    required String sittingLabel,
    required String kind,
    required int durationMin,
    required DateTime startedAt,
    required double maxScore,
    int? windowMin,
    DateTime? finishedAt,
    double? rawScore,
    String? resultsJson,
    String? summaryJson,
    DateTime? createdAt,
    String? clearDraftKey,
    // Runs inside the same transaction as the insert (and the draft clear):
    // a failure rolls the attempt back and keeps the draft, instead of
    // leaving an attempt with no mastery fold and nothing to reconcile it
    // (r96 panel). Keep to writes against this database.
    Future<void> Function()? inTransaction,
  }) {
    return _db.transaction(() async {
      final id = await _db
          .into(_db.attempts)
          .insert(
            AttemptsCompanion.insert(
              examConfig: examConfig,
              sourceLabel: sourceLabel,
              sittingLabel: sittingLabel,
              kind: kind,
              durationMin: durationMin,
              windowMin: Value(windowMin),
              maxScore: maxScore,
              startedAt: startedAt,
              finishedAt: Value(finishedAt),
              rawScore: Value(rawScore),
              resultsJson: Value(resultsJson),
              summaryJson: Value(summaryJson),
              createdAt: createdAt ?? DateTime.now(),
            ),
          );
      // The resumable draft dies with the committed attempt, atomically: a
      // kill between two separate operations left a duplicate attempt the
      // student could resume and submit again (round 33 panel).
      if (clearDraftKey != null) {
        await (_db.delete(
          _db.settings,
        )..where((t) => t.key.equals(clearDraftKey))).go();
      }
      if (inTransaction != null) await inTransaction();
      return id;
    });
  }

  /// Saved attempts, newest first, for the history surface.
  ///
  /// Full rows: prefer [watchAttemptSummaries] for a list, and [attemptById]
  /// for one opened row. Kept for callers that need the whole row stream.
  Stream<List<AttemptRow>> watchAttempts() => (_db.select(
    _db.attempts,
  )..orderBy([(t) => OrderingTerm.desc(t.finishedAt)])).watch();

  /// Saved attempts, newest first, as lightweight summaries.
  ///
  /// [limit] bounds what the stream materialises. The history list used to
  /// re-read every row (a full mock's `resultsJson` is tens of KB) on every
  /// attempt write; it now reads only the columns it shows and fetches the
  /// payload with [attemptById] when a row is opened.
  Stream<List<AttemptSummary>> watchAttemptSummaries({int limit = 50}) {
    final a = _db.attempts;
    final query = _db.selectOnly(a)
      ..addColumns([
        a.id,
        a.examConfig,
        a.sourceLabel,
        a.sittingLabel,
        a.kind,
        a.createdAt,
        a.finishedAt,
        a.rawScore,
        a.maxScore,
      ])
      ..orderBy([OrderingTerm.desc(a.finishedAt), OrderingTerm.desc(a.id)])
      ..limit(limit < 1 ? 1 : limit);
    return query.watch().map(
      (rows) => <AttemptSummary>[
        for (final row in rows)
          (
            id: row.read(a.id)!,
            examConfig: row.read(a.examConfig)!,
            sourceLabel: row.read(a.sourceLabel)!,
            sittingLabel: row.read(a.sittingLabel)!,
            kind: row.read(a.kind)!,
            createdAt: row.read(a.createdAt)!,
            finishedAt: row.read(a.finishedAt),
            rawScore: row.read(a.rawScore),
            maxScore: row.read(a.maxScore)!,
          ),
      ],
    );
  }

  /// One saved attempt with its full payload, for an opened history row.
  Future<AttemptRow?> attemptById(int id) => (_db.select(
    _db.attempts,
  )..where((t) => t.id.equals(id))).getSingleOrNull();

  /// The latest [limit] attempts with payloads, for the cross-attempt insight.
  ///
  /// Bounded on purpose: the insight decodes every `resultsJson`, so it must
  /// never read an unbounded history on each stream emission.
  Future<List<AttemptRow>> recentAttempts({int limit = 50}) =>
      (_db.select(_db.attempts)
            ..orderBy([
              (t) => OrderingTerm.desc(t.finishedAt),
              (t) => OrderingTerm.desc(t.id),
            ])
            ..limit(limit < 1 ? 1 : limit))
          .get();

  /// Every saved attempt, oldest first (one-shot snapshot).
  ///
  /// The progress report aggregates the whole history, so it reads once
  /// instead of watching: ordered by start time then id for deterministic
  /// input. Only the aggregated columns are read: a full attempt row
  /// carries the paper and results JSON (r89 performance panel).
  Future<List<MockHistoryRow>> allAttempts() {
    final t = _db.attempts;
    final query = _db.selectOnly(t)
      ..addColumns([t.id, t.examConfig, t.rawScore, t.maxScore, t.startedAt])
      ..orderBy([OrderingTerm.asc(t.startedAt), OrderingTerm.asc(t.id)]);
    return query.get().then(
      (rows) => <MockHistoryRow>[
        for (final row in rows)
          (
            id: row.read(t.id)!,
            examConfig: row.read(t.examConfig)!,
            rawScore: row.read(t.rawScore),
            maxScore: row.read(t.maxScore)!,
            startedAt: row.read(t.startedAt)!,
          ),
      ],
    );
  }

  /// Finished full mocks: in-app mock sittings with a real paper's worth of
  /// questions.
  ///
  /// A quick log and a short OMR drill also carry a raw score, so "has a
  /// score" counted them as a full mock (round-4 critic). In-app paper
  /// sittings are stored as `in-app` (not `mock`), so only the quick-log
  /// tally is excluded; the paper length is read in SQL (the JSON blob never
  /// reaches Dart) and 50 is the floor below every real paper (JEE Advanced
  /// is the shortest).
  Future<int> countFullMocks() {
    return _db
        .customSelect(
          "SELECT COUNT(*) AS n FROM attempts "
          "WHERE finished_at IS NOT NULL AND kind != 'quick-log' "
          "AND COALESCE(json_array_length(results_json, '\$.per_question'), 0) "
          '>= 50',
          readsFrom: {_db.attempts},
        )
        .getSingle()
        .then((row) => row.read<int>('n'));
  }

  /// Removes one saved attempt; the history is the student's to delete.
  ///
  /// Vault cards created from the attempt keep their content but lose the
  /// link: a dangling `sourceAttemptId` made a later backup restore reject the
  /// whole archive (round 22 panel: delete -> export -> restore broke).
  Future<int> deleteAttempt(int id) => _db.transaction(() async {
    await (_db.update(_db.cards)..where((t) => t.sourceAttemptId.equals(id)))
        .write(const CardsCompanion(sourceAttemptId: Value(null)));
    return (_db.delete(_db.attempts)..where((t) => t.id.equals(id))).go();
  });
}
