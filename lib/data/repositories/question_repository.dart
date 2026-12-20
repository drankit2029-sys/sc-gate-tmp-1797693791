import 'dart:convert';
import 'dart:math';

import 'package:drift/drift.dart';

import '../../core/question/mastery.dart';
import '../../core/question/question.dart';
import '../../core/report/history_rows.dart';
import '../db/app_database.dart';

/// One graded answer waiting to be recorded (see
/// [QuestionRepository.recordSubmittedAttempts]).
final class SubmittedAttempt {
  const SubmittedAttempt({
    required this.question,
    required this.submitted,
    required this.grade,
    required this.mode,
    this.timeSpentMs = 0,
    this.sessionId,
  });

  final Question question;
  final SubmittedAnswer submitted;
  final QuestionGrade grade;
  final String mode;
  final int timeSpentMs;
  final String? sessionId;
}

/// Read/write access to the question bank and question-attempt events.
///
/// This is additive (v3): it does not replace the OMR paper-import flow.
class QuestionRepository {
  QuestionRepository(this._db);

  final AppDatabase _db;

  Future<void> upsertQuestion(QuestionsCompanion entry) async {
    await _db.into(_db.questions).insertOnConflictUpdate(entry);
  }

  Future<void> upsertQuestions(List<QuestionsCompanion> entries) async {
    await _db.batch((b) {
      b.insertAllOnConflictUpdate(_db.questions, entries);
    });
  }

  /// Whether any pack has recorded its question ids yet.
  ///
  /// An upgraded install starts with the ledger empty while the bank is
  /// full: the loader must do one full reload before reconciliation can
  /// trust the ledger (r97 panel).
  Future<bool> hasPackQuestions() async {
    final row = await _db
        .select(_db.packQuestions)
        .getSingleOrNull();
    return row != null;
  }

  /// Adds [ids] to one pack's ledger without retiring anything.
  ///
  /// For a pack with parse errors: its unreadable entries must not count as
  /// removed (r97 panel).
  Future<void> recordPackQuestions(String packId, List<String> ids) async {
    const chunk = 2000;
    for (var start = 0; start < ids.length; start += chunk) {
      final end = start + chunk > ids.length ? ids.length : start + chunk;
      await _db.batch((b) {
        b.insertAll(
          _db.packQuestions,
          [
            for (final id in ids.sublist(start, end))
              PackQuestionsCompanion.insert(packId: packId, questionId: id),
          ],
          mode: InsertMode.insertOrIgnore,
        );
      });
    }
  }

  /// Replaces one pack's question-id ledger and retires what it dropped.
  ///
  /// [ids] is the pack as parsed NOW. An id that was in this pack before and
  /// is gone now is deleted from the bank only when NO pack references it
  /// any more - a question shared between packs must survive. One
  /// transaction: a kill cannot leave the ledger and the bank disagreeing.
  Future<void> reconcilePackQuestions(String packId, List<String> ids) async {
    await _db.transaction(() async {
      final previous = {
        for (final row in await (_db.select(
          _db.packQuestions,
        )..where((t) => t.packId.equals(packId))).get())
          row.questionId,
      };
      final current = ids.toSet();
      final removed = [
        for (final id in previous)
          if (!current.contains(id)) id,
      ];
      await (_db.delete(
        _db.packQuestions,
      )..where((t) => t.packId.equals(packId))).go();
      const chunk = 2000;
      final all = ids.toList(growable: false);
      for (var start = 0; start < all.length; start += chunk) {
        final end = start + chunk > all.length ? all.length : start + chunk;
        await _db.batch((b) {
          b.insertAll(
            _db.packQuestions,
            [
              for (final id in all.sublist(start, end))
                PackQuestionsCompanion.insert(
                  packId: packId,
                  questionId: id,
                ),
            ],
            mode: InsertMode.insertOrIgnore,
          );
        });
      }
      if (removed.isNotEmpty) {
        // An id another pack still lists is not gone: only true orphans are
        // deleted. The ledger was already replaced above, so this read sees
        // the current state.
        final stillReferenced = {
          for (final row in await (_db.select(_db.packQuestions)
                ..where((t) => t.questionId.isIn(removed)))
              .get())
            row.questionId,
        };
        final orphans = [
          for (final id in removed)
            if (!stillReferenced.contains(id)) id,
        ];
        for (var start = 0; start < orphans.length; start += chunk) {
          final end = start + chunk > orphans.length
              ? orphans.length
              : start + chunk;
          await (_db.delete(_db.questions)
                ..where((t) => t.id.isIn(orphans.sublist(start, end))))
              .go();
        }
      }
    });
  }

  Future<QuestionRow?> getQuestion(String id) {
    return (_db.select(
      _db.questions,
    )..where((t) => t.id.equals(id))).getSingleOrNull();
  }

  Future<List<QuestionRow>> listQuestions({
    String? subject,
    String? chapterId,
    String? topicId,
    String? type,
    int? difficulty,
    String? exam,
    int? limit = 50,
    int offset = 0,
  }) {
    final q = _db.select(_db.questions);
    if (subject != null) q.where((t) => t.subject.equals(subject));
    if (chapterId != null) q.where((t) => t.chapterId.equals(chapterId));
    if (topicId != null) q.where((t) => t.topicId.equals(topicId));
    if (type != null) q.where((t) => t.type.equals(type));
    if (difficulty != null) q.where((t) => t.difficulty.equals(difficulty));
    if (exam != null) q.where((t) => t.exam.equals(exam));
    q.where((t) => t.status.equals('published'));
    q.orderBy([
      (t) => OrderingTerm.asc(t.chapterId),
      (t) => OrderingTerm.asc(t.difficulty),
      (t) => OrderingTerm.asc(t.id),
    ]);
    // Null = everything that matched. Callers that need a page pass a
    // limit; loading an unfiltered capped slice is what hid whole subjects.
    if (limit != null) q.limit(limit, offset: offset);
    return q.get();
  }

  /// A random sample of published questions, filtered in SQL.
  ///
  /// Samples by [Questions.randomKey] around a random pivot and wraps around,
  /// so the `random_key` index serves the query: `ORDER BY RANDOM()` had to
  /// build and sort the whole filtered set on every call, seconds at the
  /// million-question target. Only [limit] rows cross into Dart.
  Future<List<QuestionRow>> sampleQuestions({
    required int limit,
    int? seed,
    String? subject,
    Set<String>? chapterIds,
    Set<String>? topicIds,
    Set<String>? exams,
    Set<String>? types,
    Set<int>? difficulties,
  }) {
    if (limit <= 0) return Future.value(const <QuestionRow>[]);
    // One read transaction: the count and the slices must see the same bank,
    // or a concurrent write shifts the offsets and a row is duplicated or
    // skipped (r94 panel). Drift routes queries on this repository's
    // executor into the transaction.
    return _db.transaction(
      () => _sampleQuestions(
        limit: limit,
        seed: seed,
        subject: subject,
        chapterIds: chapterIds,
        topicIds: topicIds,
        exams: exams,
        types: types,
        difficulties: difficulties,
      ),
    );
  }

  Future<List<QuestionRow>> _sampleQuestions({
    required int limit,
    int? seed,
    String? subject,
    Set<String>? chapterIds,
    Set<String>? topicIds,
    Set<String>? exams,
    Set<String>? types,
    Set<int>? difficulties,
  }) async {
    // Exactly uniform: every row occupies exactly one position in the
    // random_key order, so a uniform offset picks every row with equal
    // probability. The old pivot-and-wrap sampler was gap-biased (a row's
    // chance was the gap before its key), which the sparse hashed keys made
    // 3-4x uneven (r89 panel).
    Expression<bool> filters(Questions t) {
      var clause = t.status.equals('published');
      if (subject != null) clause = clause & t.subject.equals(subject);
      if (chapterIds != null) clause = clause & t.chapterId.isIn(chapterIds);
      if (topicIds != null && topicIds.isNotEmpty) {
        clause = clause & t.topicId.isIn(topicIds);
      }
      final examClause = _examFilter(t, exams);
      if (examClause != null) clause = clause & examClause;
      if (types != null && types.isNotEmpty) {
        clause = clause & t.type.isIn(types);
      }
      if (difficulties != null && difficulties.isNotEmpty) {
        clause = clause & t.difficulty.isIn(difficulties);
      }
      return clause;
    }

    // selectOnly's where takes the predicate expression directly, while
    // the plain select below takes a callback. COUNT(*) instead of COUNT(id):
    // SQLite then reads only the index entries it must visit - measured
    // 349-432 ms -> 22-27 ms with filters at 1M rows (r93 panel).
    final totalCount = countAll();
    final count = _db.selectOnly(_db.questions)
      ..addColumns([totalCount])
      ..where(filters(_db.questions));
    final total = (await count.getSingle()).read(totalCount) ?? 0;
    if (total == 0) return const <QuestionRow>[];

    Future<List<QuestionRow>> slice(
      int take,
      int offset, {
      bool descending = false,
    }) {
      final q = _db.select(_db.questions)
        ..where((t) => filters(t))
        // (random_key, id) is a total order: with equal keys SQLite's tie
        // order flipped between the ascending head and the descending wrap,
        // so a boundary row could be served twice or skipped (r90 panel).
        ..orderBy([
          (t) => descending
              ? OrderingTerm.desc(t.randomKey)
              : OrderingTerm.asc(t.randomKey),
          (t) => descending ? OrderingTerm.desc(t.id) : OrderingTerm.asc(t.id),
        ])
        ..limit(take, offset: offset);
      return q.get();
    }

    // More rows wanted than exist: every row, once.
    if (limit >= total) return slice(total, 0);
    final start = Random(seed).nextInt(total);
    // One indexed range scan at most `total` rows deep; the wrap covers the
    // window crossing the end.
    final head = await slice(limit, start);
    if (head.length >= limit || start == 0) return head;
    // The window is [start, start + limit) modulo total, so the wrap
    // continues from the BOTTOM ascending: every row is included for
    // exactly `limit` of the `total` starts (exactly uniform). The old
    // descending wrap read the rows just below the pivot, which made the
    // LAST `limit` rows certain-ish while the first rows were nearly
    // starved (r92 panel).
    final tail = await slice(limit - head.length, 0);
    return <QuestionRow>[...head, ...tail];
  }

  /// The distinct chapter ids of the bank (optionally one subject), in SQL.
  Future<List<String>> bankChapterIds({String? subject}) async {
    final chapter = _db.questions.chapterId;
    final q = _db.selectOnly(_db.questions, distinct: true)
      ..addColumns([chapter])
      ..where(_db.questions.status.equals('published'))
      ..orderBy([OrderingTerm.asc(chapter)]);
    if (subject != null) {
      q.where(_db.questions.subject.equals(subject));
    }
    final rows = await q.get();
    return <String>[
      for (final row in rows)
        if (row.read(chapter) != null) row.read(chapter)!,
    ];
  }

  /// [sampleQuestions] plus a spread guarantee: with no chapter filter,
  /// every chapter of the subject contributes rows (up to two per chapter),
  /// so a rare chapter stays reachable when a popular one holds thousands.
  /// The old fixed window claimed that but could not deliver it.
  ///
  /// The exam filter shared by the sampler and the spread top-up.
  ///
  /// The mask is the canonical exam membership: a question authored for one
  /// exam but marked as fitting another (mask 3 = JEE Main and Advanced) is
  /// served under both chips. The tag alone hid those rows; an unknown tag
  /// keeps the tag filter. Null when no exam is chosen.
  static Expression<bool>? _examFilter(Questions t, Set<String>? exams) {
    if (exams == null || exams.isEmpty) return null;
    var mask = 0;
    final unknown = <String>{};
    for (final exam in exams) {
      final bit = examMaskFor(exam);
      if (bit == 0) {
        unknown.add(exam);
      } else {
        mask |= bit;
      }
    }
    Expression<bool>? byMask;
    if (mask != 0) {
      // An IN list over the defined mask values, not a bitwise AND: the AND
      // cannot use the (status, exam_mask, random_key, id) index and made
      // every exam filter a full bank scan at 1M rows (r97 panel). Stored
      // masks are 0..knownExamMask (parse normalizes stale bits).
      byMask = t.examMask.isIn(<int>[
        for (var value = 0; value <= knownExamMask; value++)
          if (value & mask != 0) value,
      ]);
    }
    Expression<bool>? byTag;
    if (unknown.isNotEmpty) byTag = t.exam.isIn(unknown);
    return byMask == null
        ? byTag
        : byTag == null
        ? byMask
        : byMask | byTag;
  }

  /// The result can exceed [limit] by up to two rows per chapter the window
  /// missed - that is the point of the guarantee, so callers must accept a
  /// little more than they asked for (r93 panel: the limit was undocumented).
  Future<List<QuestionRow>> sampleQuestionsSpread({
    required int limit,
    int? seed,
    String? subject,
    Set<String>? exams,
    Set<String>? types,
  }) async {
    final rows = await sampleQuestions(
      limit: limit,
      seed: seed,
      subject: subject,
      exams: exams,
      types: types,
    );
    if (rows.isEmpty) return rows;
    final chapters = await bankChapterIds(subject: subject);
    final present = {for (final row in rows) row.chapterId};
    final missing = [
      for (final chapter in chapters)
        if (!present.contains(chapter)) chapter,
    ];
    if (missing.isEmpty) return rows;
    // One pooled sample over every missing chapter first: a per-chapter call
    // is a COUNT plus ordered slices each, so ~119 chapters meant hundreds
    // of statements (r96 panel). Four rows per chapter gives the sample
    // room to reach each one, and only the chapters it still misses get
    // their own call.
    final extra = <QuestionRow>[];
    final pooled = await sampleQuestions(
      limit: missing.length * 4,
      seed: seed,
      subject: subject,
      chapterIds: missing.toSet(),
      exams: exams,
      types: types,
    );
    final perChapter = <String, int>{};
    for (final row in pooled) {
      final seen = perChapter[row.chapterId] ?? 0;
      if (seen >= 2) continue;
      perChapter[row.chapterId] = seen + 1;
      extra.add(row);
    }
    for (final chapter in missing) {
      if (perChapter.containsKey(chapter)) continue;
      // Reachability, not uniformity: a plain LIMIT over the chapter index
      // is one cheap statement, where a full sample was a COUNT plus ordered
      // slices (122-235 ms each at 1M) for every missed chapter (r97).
      extra.addAll(
        await (_db.select(_db.questions)
              ..where((t) => t.status.equals('published'))
              ..where((t) => t.chapterId.equals(chapter))
              ..where((t) => _examFilter(t, exams) ?? const Constant(true))
              ..where(
                (t) =>
                    types == null ? const Constant(true) : t.type.isIn(types),
              )
              ..limit(2))
            .get(),
      );
    }
    return <QuestionRow>[...rows, ...extra];
  }

  /// The distinct subjects the bank serves (for filter chips), in SQL.
  Future<List<String>> bankSubjects() async {
    final subject = _db.questions.subject;
    final q = _db.selectOnly(_db.questions, distinct: true)
      ..addColumns([subject])
      ..where(_db.questions.status.equals('published'))
      ..orderBy([OrderingTerm.asc(subject)]);
    final rows = await q.get();
    return <String>[
      for (final row in rows)
        if (row.read(subject) != null) row.read(subject)!,
    ];
  }

  /// The distinct topics a chapter serves, sorted.
  ///
  /// The topic chips used to be derived from the bounded random sample, so a
  /// chapter's rarer topics were often not selectable at all (r95 panel).
  Future<List<String>> bankTopics(String chapterId) async {
    final topic = _db.questions.topicId;
    final q = _db.selectOnly(_db.questions, distinct: true)
      ..addColumns([topic])
      ..where(_db.questions.status.equals('published'))
      ..where(_db.questions.chapterId.equals(chapterId))
      ..where(topic.isNotNull())
      ..orderBy([OrderingTerm.asc(topic)]);
    final rows = await q.get();
    return <String>[
      for (final row in rows)
        if (row.read(topic) != null) row.read(topic)!,
    ];
  }

  /// Whether the bank holds at least one published question.
  ///
  /// EXISTS stops at the first row; [countQuestions] walks the whole index,
  /// and the pack loader only needs an existence answer on every mount
  /// (r94 panel).
  Future<bool> hasQuestions() async {
    final q = _db.selectOnly(_db.questions)
      ..addColumns([_db.questions.id])
      ..limit(1);
    q.where(_db.questions.status.equals('published'));
    return await q.getSingleOrNull() != null;
  }

  Future<int> countQuestions({String? subject, String? exam}) async {
    final q = _db.selectOnly(_db.questions)
      ..addColumns([_db.questions.id.count()]);
    if (subject != null) q.where(_db.questions.subject.equals(subject));
    if (exam != null) q.where(_db.questions.exam.equals(exam));
    q.where(_db.questions.status.equals('published'));
    final row = await q.getSingle();
    return row.read(_db.questions.id.count()) ?? 0;
  }

  Stream<int> watchQuestionCount() {
    final q = _db.selectOnly(_db.questions)
      ..addColumns([_db.questions.id.count()]);
    q.where(_db.questions.status.equals('published'));
    return q.watchSingle().map(
      (row) => row.read(_db.questions.id.count()) ?? 0,
    );
  }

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
          ),
      ],
    );
  }

  Future<void> insertSession(TestSessionsCompanion entry) async {
    await _db.into(_db.testSessions).insert(entry);
  }

  Future<void> markSessionSubmitted(
    String id, {
    required double scoreRaw,
    required double scoreMax,
    required DateTime submittedAt,
  }) async {
    await (_db.update(_db.testSessions)..where((t) => t.id.equals(id))).write(
      TestSessionsCompanion(
        state: const Value('submitted'),
        scoreRaw: Value(scoreRaw),
        scoreMax: Value(scoreMax),
        submittedAt: Value(submittedAt),
      ),
    );
  }

  Future<TestSessionRow?> getSession(String id) {
    return (_db.select(
      _db.testSessions,
    )..where((t) => t.id.equals(id))).getSingleOrNull();
  }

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

  /// Shared mastery upsert: reads the topic row, folds the attempt and
  /// writes the snapshot back.
  ///
  /// [topicKey] is the mastery key. Practice and mocks feed a CHAPTER id,
  /// so the value lands in `topic_stats.topic_id` although it names a
  /// chapter: the column predates chapter-level mastery, and renaming it
  /// would be a schema migration with no behaviour change (r93 panel).
  Future<MasteryState> _upsertMastery({
    required String topicKey,
    required double score,
    required int difficulty,
    required bool? correct,
    required DateTime now,
  }) async {
    final existing = await (_db.select(
      _db.topicStats,
    )..where((t) => t.topicId.equals(topicKey))).getSingleOrNull();
    final current = existing == null
        ? const MasteryState()
        : MasteryState(
            // Fold into today's mastery, not the raw value a months-old
            // row still holds: every read decays, so the fold must too.
            mastery: decayedMastery(existing.mastery, existing.lastSeenAt, now),
            confidence: existing.confidence,
            attempts: existing.attemptsCount,
            correct: existing.correctCount,
            streakCorrect: existing.streakCorrect,
            streakWrong: existing.streakWrong,
          );
    final next = applyAttempt(
      current,
      score: score,
      difficulty: difficulty,
      correct: correct,
    );
    await _db
        .into(_db.topicStats)
        .insertOnConflictUpdate(
          TopicStatsCompanion.insert(
            topicId: topicKey,
            mastery: Value(next.mastery),
            confidence: Value(next.confidence),
            attemptsCount: Value(next.attempts),
            correctCount: Value(next.correct),
            streakCorrect: Value(next.streakCorrect),
            streakWrong: Value(next.streakWrong),
            lastSeenAt: Value(now),
            lastCorrectAt: Value(
              correct == true ? now : existing?.lastCorrectAt,
            ),
            updatedAt: now,
          ),
        );
    return next;
  }

  Future<MasteryState> recordAttempt({
    required QuestionAttemptsCompanion attempt,
    required String topicKey,
    required double score,
    required int difficulty,
    required bool? correct,
    required DateTime now,
  }) async {
    late MasteryState next;
    await _db.transaction(() async {
      await _db.into(_db.questionAttempts).insert(attempt);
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

  /// Records one graded answer and folds it into topic mastery.
  ///
  /// The attempt row shape lives here rather than in each screen that
  /// submits answers (Practice, Quick test, Concept clearing): the three
  /// copies had already drifted - only Practice stored the measured time
  /// (r89 code-structure panel). [timeSpentMs] is the measured solve time
  /// when the screen has one; [sessionId] links a timed-test sitting.
  Future<MasteryState> recordSubmittedAttempt({
    required Question question,
    required SubmittedAnswer submitted,
    required QuestionGrade grade,
    required String mode,
    int timeSpentMs = 0,
    String? sessionId,
    DateTime? now,
  }) {
    final at = (now ?? DateTime.now()).toUtc();
    return recordAttempt(
      topicKey: question.chapterId,
      score: grade.score,
      difficulty: question.difficulty,
      // A partially credited answer is not a wrong one: neutral for the
      // streaks, while [score] still moves mastery (r94 panel).
      correct: grade.correct ? true : (grade.partiallyCorrect ? null : false),
      now: at,
      attempt: QuestionAttemptsCompanion.insert(
        sessionId: sessionId == null ? const Value.absent() : Value(sessionId),
        questionId: question.id,
        subject: question.subject,
        chapterId: question.chapterId,
        topicId: Value(question.topicId),
        type: question.type.code,
        difficulty: question.difficulty,
        userAnswerJson: Value(jsonEncode(submitted.toJson())),
        correct: grade.correct,
        score: Value(grade.score),
        partialCredit: Value(grade.partiallyCorrect),
        timeSpentMs: Value(timeSpentMs),
        mode: Value(mode),
        exam: Value(question.exam),
        createdAt: at,
      ),
    );
  }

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
      for (final attempt in attempts) {
        final grade = attempt.grade;
        await _db
            .into(_db.questionAttempts)
            .insert(
              QuestionAttemptsCompanion.insert(
                sessionId: attempt.sessionId == null
                    ? const Value.absent()
                    : Value(attempt.sessionId!),
                questionId: attempt.question.id,
                subject: attempt.question.subject,
                chapterId: attempt.question.chapterId,
                topicId: Value(attempt.question.topicId),
                type: attempt.question.type.code,
                difficulty: attempt.question.difficulty,
                userAnswerJson: Value(jsonEncode(attempt.submitted.toJson())),
                correct: grade.correct,
                score: Value(grade.score),
                partialCredit: Value(grade.partiallyCorrect),
                timeSpentMs: Value(attempt.timeSpentMs),
                mode: Value(attempt.mode),
                exam: Value(attempt.question.exam),
                createdAt: at,
              ),
            );
        await _upsertMastery(
          topicKey: attempt.question.chapterId,
          score: grade.score,
          difficulty: attempt.question.difficulty,
          correct: grade.correct
              ? true
              : (grade.partiallyCorrect ? null : false),
          now: at,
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
