import 'dart:convert';
import 'dart:math';

import 'package:drift/drift.dart';

import '../../core/question/mastery.dart';
import '../../core/question/question.dart';
import '../../core/report/history_rows.dart';
import '../db/app_database.dart';

part 'mastery_repository.dart';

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

  /// Session cache of [countQuestionsBySubjectAndType] per exam filter.
  ///
  /// The bank only changes through the methods below (upsert and the pack
  /// ledger reconciliation), which clear it. Grouping a million rows took
  /// seconds on every sheet open (r100 panel).
  final Map<String, Map<(String, String), int>> _subjectTypeCounts =
      <String, Map<(String, String), int>>{};

  Future<void> upsertQuestion(QuestionsCompanion entry) async {
    _subjectTypeCounts.clear();
    await _db.into(_db.questions).insertOnConflictUpdate(entry);
  }

  Future<void> upsertQuestions(List<QuestionsCompanion> entries) async {
    _subjectTypeCounts.clear();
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
    // EXISTS, not getSingleOrNull: drift's single-or-null throws once the
    // ledger holds more than one row - i.e. exactly after the first pack
    // load - and the caller swallowed that, leaving the backfill guard
    // dead when a partial ledger needed it (r98 panel).
    final query = _db.selectOnly(_db.packQuestions)
      ..addColumns([_db.packQuestions.packId]);
    query.limit(1);
    return await query.getSingleOrNull() != null;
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
        b.insertAll(_db.packQuestions, [
          for (final id in ids.sublist(start, end))
            PackQuestionsCompanion.insert(packId: packId, questionId: id),
        ], mode: InsertMode.insertOrIgnore);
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
    // The bank may change below (orphaned questions are deleted).
    _subjectTypeCounts.clear();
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
          b.insertAll(_db.packQuestions, [
            for (final id in all.sublist(start, end))
              PackQuestionsCompanion.insert(packId: packId, questionId: id),
          ], mode: InsertMode.insertOrIgnore);
        });
      }
      if (removed.isNotEmpty) {
        // An id another pack still lists is not gone: only true orphans are
        // deleted. The ledger was already replaced above, so this read sees
        // the current state. Chunked: a pack near SQLite's variable limit
        // (generated_v2 is already at 31,601 ids) would otherwise fail the
        // whole reconcile (r104 panel).
        final stillReferenced = <String>{};
        for (var start = 0; start < removed.length; start += chunk) {
          final end = start + chunk > removed.length
              ? removed.length
              : start + chunk;
          for (final row
              in await (_db.select(_db.packQuestions)..where(
                    (t) => t.questionId.isIn(removed.sublist(start, end)),
                  ))
                  .get()) {
            stillReferenced.add(row.questionId);
          }
        }
        final orphans = [
          for (final id in removed)
            if (!stillReferenced.contains(id)) id,
        ];
        for (var start = 0; start < orphans.length; start += chunk) {
          final end = start + chunk > orphans.length
              ? orphans.length
              : start + chunk;
          await (_db.delete(
            _db.questions,
          )..where((t) => t.id.isIn(orphans.sublist(start, end)))).go();
        }
      }
    });
  }

  /// Whether the ledger still lists [packId].
  ///
  /// The loader's stamp alone is not proof the pack is in the bank: an
  /// interrupted v12 backfill or a removed-then-readded pack can leave a
  /// stamp with no ledger rows, and skipping would keep its questions out of
  /// the bank forever (r100 panel).
  Future<bool> isPackRecorded(String packId) async {
    final row =
        await (_db.select(_db.packQuestions)
              ..where((t) => t.packId.equals(packId))
              ..limit(1))
            .getSingleOrNull();
    return row != null;
  }

  /// Retires every ledger pack that is no longer bundled.
  ///
  /// The per-pack reconcile only runs for packs still in the asset list, so
  /// a pack dropped from the bundle kept its ledger rows and its questions
  /// in the bank forever (r98/r99 panel). Each dropped pack reconciles
  /// against an empty id list: its rows go, and only questions no remaining
  /// pack shares are deleted.
  Future<void> retirePacksNotIn(Set<String> livePackIds) async {
    final t = _db.packQuestions;
    // DISTINCT in SQL: the ledger holds one row per question, and reading
    // it whole materialised ~1M row objects on every Practice mount just
    // to build a handful of pack ids (r101 panel).
    final rows = await (_db.selectOnly(
      t,
      distinct: true,
    )..addColumns([t.packId])).get();
    final known = <String>{
      for (final row in rows)
        if (row.read(t.packId) case final String packId) packId,
    };
    for (final packId in known.difference(livePackIds)) {
      await reconcilePackQuestions(packId, const <String>[]);
    }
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
    // The same exam rule as sampling: the mask is canonical, the tag is the
    // fallback for names without a mask bit (r101 panel - one meaning per
    // filter).
    if (exam != null) q.where((t) => _examFilter(t, {exam})!);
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
    if (exam != null) {
      final examClause = _examFilter(_db.questions, {exam});
      if (examClause != null) q.where(examClause);
    }
    q.where(_db.questions.status.equals('published'));
    final row = await q.getSingle();
    return row.read(_db.questions.id.count()) ?? 0;
  }

  /// Practice attempts since [since], for the weekly digest.
  ///
  /// Only the columns the digest groups by: a full attempt row carries the
  /// serialized answer JSON, and the digest never reads it.
  Future<List<({String subject, bool correct, bool partial})>> attemptsSince(
    DateTime since,
  ) async {
    final t = _db.questionAttempts;
    final query = _db.selectOnly(t)
      ..addColumns([t.subject, t.correct, t.partialCredit])
      ..where(t.createdAt.isBiggerOrEqualValue(since));
    final rows = await query.get();
    return <({String subject, bool correct, bool partial})>[
      for (final row in rows)
        (
          subject: row.read(t.subject)!,
          correct: row.read(t.correct)!,
          partial: row.read(t.partialCredit)!,
        ),
    ];
  }

  /// Published question counts per (subject, type), for one exam filter.
  ///
  /// One GROUP BY for every consumer: the pre-start mock sheet needs a
  /// tally per section, and a call per section was 4-12 full index walks of
  /// the same rows (r99 panel). A section sums the types it accepts.
  Future<Map<(String, String), int>> countQuestionsBySubjectAndType({
    Set<String>? exams,
  }) async {
    final cacheKey = exams == null ? '' : (exams.toList()..sort()).join(',');
    final cached = _subjectTypeCounts[cacheKey];
    if (cached != null) return cached;
    final t = _db.questions;
    final count = t.id.count();
    final q = _db.selectOnly(t)
      ..addColumns([t.subject, t.type, count])
      ..where(t.status.equals('published'))
      ..groupBy([t.subject, t.type]);
    final examFilter = _examFilter(t, exams);
    if (examFilter != null) q.where(examFilter);
    final rows = await q.get();
    return _subjectTypeCounts[cacheKey] = <(String, String), int>{
      for (final row in rows)
        if (row.read(t.subject) case final String subject)
          (subject, row.read(t.type)!): row.read(count) ?? 0,
    };
  }

  Stream<int> watchQuestionCount() {
    final q = _db.selectOnly(_db.questions)
      ..addColumns([_db.questions.id.count()]);
    q.where(_db.questions.status.equals('published'));
    return q.watchSingle().map(
      (row) => row.read(_db.questions.id.count()) ?? 0,
    );
  }

  /// Opens a test session row (a quick test, drill or mock sitting).
  ///
  /// The companion shape stays private: the feature layer describes the
  /// sitting, not the table, so a column rename never reaches a screen
  /// (r99 panel).
  Future<void> startSession({
    required String id,
    required String mode,
    required String exam,
    required DateTime createdAt,
    DateTime? startedAt,
    String? configJson,
    String? questionIdsJson,
    String state = 'running',
  }) async {
    await _db
        .into(_db.testSessions)
        .insert(
          TestSessionsCompanion.insert(
            id: id,
            mode: mode,
            exam: exam,
            configJson: Value(configJson ?? '{}'),
            questionIdsJson: Value(questionIdsJson ?? '[]'),
            state: Value(state),
            createdAt: createdAt,
            startedAt: Value(startedAt),
          ),
        );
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

  /// Shared mastery upsert: reads the topic row, folds the attempt and
  /// writes the snapshot back.
  ///
  /// [topicKey] is the mastery key. Practice and mocks feed a CHAPTER id,
  /// so the value lands in `topic_stats.topic_id` although it names a
  /// chapter: the column predates chapter-level mastery, and renaming it
  /// would be a schema migration with no behaviour change (r93 panel).
  /// The mastery state a stored row decays to at [now].
  ///
  /// Fold into today's mastery, not the raw value a months-old row still
  /// holds: every read decays, so the fold must too.
  MasteryState _currentMastery(TopicStatRow? existing, DateTime now) =>
      existing == null
      ? const MasteryState()
      : MasteryState(
          mastery: decayedMastery(existing.mastery, existing.lastSeenAt, now),
          confidence: existing.confidence,
          attempts: existing.attemptsCount,
          correct: existing.correctCount,
          streakCorrect: existing.streakCorrect,
          streakWrong: existing.streakWrong,
        );

  /// Persists one chapter's folded mastery and returns it.
  Future<MasteryState> _writeMastery({
    required String topicKey,
    required MasteryState next,
    required DateTime now,
    required DateTime? lastCorrectAt,
  }) async {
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
            lastCorrectAt: Value(lastCorrectAt),
            updatedAt: now,
          ),
        );
    return next;
  }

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
    final next = applyAttempt(
      _currentMastery(existing, now),
      score: score,
      difficulty: difficulty,
      correct: correct,
    );
    return _writeMastery(
      topicKey: topicKey,
      next: next,
      now: now,
      lastCorrectAt: correct == true ? now : existing?.lastCorrectAt,
    );
  }

  /// One attempt row from a graded answer.
  ///
  /// Shared by the one-at-a-time and batched paths (the batched path lives in
  /// mastery_repository.dart, a part of this library): the 15-field insert
  /// was written twice and a new column had to be added in both (r98 panel).
  QuestionAttemptsCompanion _attemptRow({
    required Question question,
    required SubmittedAnswer submitted,
    required QuestionGrade grade,
    required String mode,
    required DateTime at,
    int timeSpentMs = 0,
    String? sessionId,
  }) => QuestionAttemptsCompanion.insert(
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
  );

  Future<MasteryState> recordAttempt({
    required QuestionAttemptsCompanion attempt,
    required String topicKey,
    required double score,
    required int difficulty,
    required bool? correct,
    required DateTime now,
  }) async {
    // The row and the mastery fold must agree: an omitted score took the
    // column default (1), storing full credit for a wrong answer (r103
    // panel). The graded score is authoritative, so it fills the gap.
    final row = attempt.score.present
        ? attempt
        : attempt.copyWith(score: Value(score));
    late MasteryState next;
    await _db.transaction(() async {
      await _db.into(_db.questionAttempts).insert(row);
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
      attempt: _attemptRow(
        question: question,
        submitted: submitted,
        grade: grade,
        mode: mode,
        at: at,
        timeSpentMs: timeSpentMs,
        sessionId: sessionId,
      ),
    );
  }
}
