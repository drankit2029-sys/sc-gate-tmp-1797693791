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

/// Question-attempt reads and writes.
///
/// The second aggregate split out of the repository: the attempt row keeps
/// its own query policy (history window, session dedupe) beside mastery,
/// which it feeds (r97 panel).
extension QuestionAttemptQueries on QuestionRepository {
  /// Question ids already stored for [sessionId].
  ///
  /// A quick-test submit can fail halfway (the session row is already
  /// submitted, some answers written). Resuming and submitting again used to
  /// re-insert the saved answers and fold them into mastery twice; the retry
  /// skips these (r95 panel).
  Future<Set<String>> attemptedQuestionIds(String sessionId) async {
    final q = _db.selectOnly(_db.questionAttempts)
      ..addColumns([_db.questionAttempts.questionId])
      ..where(_db.questionAttempts.sessionId.equals(sessionId));
    final rows = await q.get();
    return <String>{
      for (final row in rows)
        if (row.read(_db.questionAttempts.questionId) != null)
          row.read(_db.questionAttempts.questionId)!,
    };
  }

  Future<int> insertAttempt(QuestionAttemptsCompanion entry) {
    return _db.into(_db.questionAttempts).insert(entry);
  }

  Future<List<QuestionAttemptRow>> attemptsForQuestion(String questionId) {
    return (_db.select(_db.questionAttempts)
          ..where((t) => t.questionId.equals(questionId))
          ..orderBy([(t) => OrderingTerm.desc(t.createdAt)]))
        .get();
  }

  /// Every recorded question attempt, oldest first.
  ///
  /// One-shot snapshot for whole-history aggregates (the progress report):
  /// a paged or filtered read would understate them. Ordered by creation time
  /// then id so the report input is deterministic.
  ///
  /// Only the aggregated columns are read: the full rows carry the large
  /// per-question JSON blobs (r89 performance panel).
  Future<List<PracticeHistoryRow>> allAttempts() {
    final t = _db.questionAttempts;
    final query = _db.selectOnly(t)
      ..addColumns([
        t.exam,
        t.subject,
        t.chapterId,
        t.correct,
        t.score,
        t.partialCredit,
        t.timeSpentMs,
        t.createdAt,
      ])
      ..orderBy([OrderingTerm.asc(t.createdAt), OrderingTerm.asc(t.id)]);
    return query.get().then(
      (rows) => <PracticeHistoryRow>[
        for (final row in rows)
          (
            exam: row.read(t.exam),
            subject: row.read(t.subject)!,
            chapterId: row.read(t.chapterId)!,
            correct: row.read(t.correct)!,
            score: row.read(t.score)!,
            partialCredit: row.read(t.partialCredit)!,
            timeSpentMs: row.read(t.timeSpentMs)!,
            createdAt: row.read(t.createdAt)!,
          ),
      ],
    );
  }
}

/// Recording a whole sitting's attempts in one transaction.
extension SubmittedAttemptQueries on QuestionRepository {
  /// Records many graded answers in ONE transaction.
  ///
  /// The quick test submit used to run a transaction per question (insert +
  /// mastery read/upsert each); batching keeps a half-saved sitting from
  /// existing, since a failure rolls the whole set back and the draft stays
  /// the last copy (r96 panel). Order is preserved: mastery is folded in the
  /// same sequence as the per-question calls.
  Future<void> recordSubmittedAttempts(
    List<SubmittedAttempt> attempts, {
    DateTime? now,
  }) async {
    if (attempts.isEmpty) return;
    final at = (now ?? DateTime.now()).toUtc();
    await _db.transaction(() async {
      // One batch for the rows, then one mastery read and write per CHAPTER:
      // the per-question shape ran ~3 round trips each (about 540 for a
      // 180-question paper) and rewrote the same chapter row many times
      // (r98 panel). The fold is the same pure sequence within a chapter,
      // and chapters do not interact, so the result is identical.
      await _db.batch(
        (batch) => batch.insertAll(_db.questionAttempts, [
          for (final attempt in attempts)
            _attemptRow(
              question: attempt.question,
              submitted: attempt.submitted,
              grade: attempt.grade,
              mode: attempt.mode,
              at: at,
              timeSpentMs: attempt.timeSpentMs,
              sessionId: attempt.sessionId,
            ),
        ]),
      );
      final byChapter = <String, List<SubmittedAttempt>>{};
      for (final attempt in attempts) {
        (byChapter[attempt.question.chapterId] ??= []).add(attempt);
      }
      for (final entry in byChapter.entries) {
        final existing = await (_db.select(
          _db.topicStats,
        )..where((t) => t.topicId.equals(entry.key))).getSingleOrNull();
        var current = _currentMastery(existing, at);
        var lastCorrectAt = existing?.lastCorrectAt;
        for (final attempt in entry.value) {
          final grade = attempt.grade;
          current = applyAttempt(
            current,
            score: grade.score,
            difficulty: attempt.question.difficulty,
            correct: grade.correct
                ? true
                : (grade.partiallyCorrect ? null : false),
          );
          if (grade.correct) lastCorrectAt = at;
        }
        await _writeMastery(
          topicKey: entry.key,
          next: current,
          now: at,
          lastCorrectAt: lastCorrectAt,
        );
      }
    });
  }

  Future<List<QuestionAttemptRow>> wrongAttempts({int limit = 100}) {
    return (_db.select(_db.questionAttempts)
          ..where((t) => t.correct.equals(false))
          ..orderBy([(t) => OrderingTerm.desc(t.createdAt)])
          ..limit(limit))
        .get();
  }
}
