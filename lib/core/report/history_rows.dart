/// The narrow history shapes the progress report aggregates.
///
/// A project of the stored attempt rows, not the rows themselves: the full
/// rows carry the large per-question JSON blobs, and materialising every
/// history row with them was tens of MB at scale (r89 performance panel).
/// Lives in core so the data layer can return them without importing a
/// feature.
library;

/// The practice-attempt columns the report aggregates.
typedef PracticeHistoryRow = ({
  String? exam,
  String subject,
  String chapterId,
  bool correct,

  /// 0..1 credit from the grader: a partial answer has 0 < score < 1.
  double score,

  /// Whether the row was a partially correct answer.
  bool partialCredit,
  int timeSpentMs,

  /// When it was answered (the weekly digest windows on it).
  DateTime createdAt,
});

/// The mock-attempt columns the report aggregates (no paper/results JSON).
typedef MockHistoryRow = ({
  int id,
  String examConfig,
  double? rawScore,
  double maxScore,

  /// When the sitting started (the weekly digest windows on it).
  DateTime startedAt,
});
