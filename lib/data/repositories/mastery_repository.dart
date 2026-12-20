part of 'question_repository.dart';

/// Mastery reads and folds, grouped as their own aggregate.
///
/// An extension, not a separate class: the repository is the public entry
/// point every caller already holds, and a part keeps the private helpers
/// reachable. Splitting the aggregate out of the 700-line repository is the
/// first slice of the repository split the panel asks for (r97 panel).
extension MasteryQueries on QuestionRepository {
  /// Every topic's mastery snapshot, keyed by topic id.
  ///
  /// Mastery decays with the time since the last evidence (the documented
  /// contract: a topic not seen for weeks should stop looking mastered).
  /// Confidence is evidence volume, not freshness: decaying it made a
  /// genuinely weak topic stop being flagged after a few idle weeks
  /// ([MasteryState.isWeak] gates on it), so it is served as stored. Streaks
  /// are raw evidence and do not decay either.
  Future<Map<String, MasteryState>> masteryByTopic({DateTime? now}) async {
    final rows = await _db.select(_db.topicStats).get();
    final at = (now ?? DateTime.now()).toUtc();
    return {
      for (final row in rows)
        row.topicId: MasteryState(
          mastery: decayedMastery(row.mastery, row.lastSeenAt, at),
          confidence: row.confidence,
          attempts: row.attemptsCount,
          correct: row.correctCount,
          streakCorrect: row.streakCorrect,
          streakWrong: row.streakWrong,
        ),
    };
  }

  /// Folds one aggregate outcome (a mock's chapter row or a quick-log row:
  /// no single question) into the topic's mastery in one transaction, so the
  /// coach never sees a half-applied update. Evidence from a mock now reaches
  /// the weak-topic coach instead of dying in summaryJson (round 37 panel).
  Future<MasteryState> recordTopicOutcome({
    required String topicKey,
    required double score,
    required int difficulty,
    required bool? correct,
    required DateTime now,
  }) async {
    late MasteryState next;
    await _db.transaction(() async {
      next = await _upsertMastery(
        topicKey: topicKey,
        score: score,
        difficulty: difficulty,
        correct: correct,
        now: now,
      );
    });
    return next;
  }

  /// Folds several chapter outcomes in ONE transaction.
  ///
  /// A full mock spans dozens of chapters; one fsync'd transaction per
  /// chapter stalled the result screen behind the mastery fold. Either every
  /// outcome lands or none does.
  Future<void> recordTopicOutcomes(
    Iterable<({String topicKey, double score, int difficulty, bool correct})>
    outcomes, {
    required DateTime now,
  }) async {
    await _db.transaction(() async {
      for (final outcome in outcomes) {
        await _upsertMastery(
          topicKey: outcome.topicKey,
          score: outcome.score,
          difficulty: outcome.difficulty,
          correct: outcome.correct,
          now: now,
        );
      }
    });
  }
}
