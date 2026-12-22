part of 'study_repository.dart';

/// Vault card CRUD plus the due/review queues.
///
/// The queue streams re-evaluate as the wall clock advances (a periodic tick)
/// as well as when the cards table changes, so a card becoming due while a
/// screen is open is not missed.
/// A card's chapter and cause, the only columns the attempt insight reads.
typedef CardCause = ({String? syllabusItemId, String? cause});

/// The planner's card fields: the FSRS plan, the cause tally, the drill and
/// the front lookup, without the payload the planner never renders.
typedef PlannerCard = ({
  int id,
  String front,
  String? syllabusItemId,
  String? cause,
  String phase,
  DateTime? dueAt,
  DateTime? lastReview,
  DateTime createdAt,
  double? stability,
  double? difficulty,
});

class CardRepository {
  CardRepository(
    this._db, {
    this.queueRefreshInterval = const Duration(minutes: 1),
    DateTime Function()? clock,
  }) : _clock = clock ?? DateTime.now;

  final AppDatabase _db;

  /// How often the queue streams re-check the clock.
  final Duration queueRefreshInterval;

  /// Source of "wall clock" time; injectable for tests.
  final DateTime Function() _clock;

  /// Every non-null capture path, on the image column only: the startup
  /// sweep used to select and decode full card rows just to read this field
  /// (r96 panel).
  Future<List<String>> imagePaths() async {
    final rows =
        await (_db.selectOnly(_db.cards)
              ..addColumns([_db.cards.imagePath])
              ..where(_db.cards.imagePath.isNotNull()))
            .get();
    return <String>[
      for (final row in rows)
        if (row.read(_db.cards.imagePath) case final String path) path,
    ];
  }

  /// Points every card at its new image path after a captures-folder
  /// migration, so the sweep cannot delete a photo the database still
  /// references (r91/r96 panels).
  Future<void> rewriteImagePaths(Map<String, String> moved) async {
    if (moved.isEmpty) return;
    for (final entry in moved.entries) {
      await (_db.update(_db.cards)..where((t) => t.imagePath.equals(entry.key)))
          .write(CardsCompanion(imagePath: Value(entry.value)));
    }
  }

  /// Cards with [ids], in no particular order; empty input reads nothing.
  ///
  /// Used to serve a revision plan's drills even when the cards are not due.
  Future<List<CardRow>> cardsByIds(Iterable<int> ids) {
    final list = ids.toList();
    if (list.isEmpty) return Future.value(const <CardRow>[]);
    return (_db.select(_db.cards)..where((t) => t.id.isIn(list))).get();
  }

  /// Front texts of the cards filed from one attempt.
  ///
  /// The result screen's "add wrong answers" action used to insert one card per
  /// question on every tap: a second tap filed the same mistakes again (r96
  /// panel). The front text is the deterministic per-question identity
  /// (`OMR Q<n>: ...`).
  /// Whether any card already carries exactly [front].
  ///
  /// Filing the same mistake from two sittings used to insert a second card
  /// (the in-run guard only covered one sitting - r103 panel).
  Future<bool> hasCardWithFront(String front) async {
    final row =
        await (_db.selectOnly(_db.cards)
              ..addColumns([_db.cards.id])
              ..where(_db.cards.front.equals(front))
              ..limit(1))
            .getSingleOrNull();
    return row != null;
  }

  Future<List<String>> cardFrontsForAttempt(int attemptId) async {
    final q = _db.selectOnly(_db.cards)
      ..addColumns([_db.cards.front])
      ..where(_db.cards.sourceAttemptId.equals(attemptId));
    final rows = await q.get();
    return <String>[
      for (final row in rows)
        if (row.read(_db.cards.front) != null) row.read(_db.cards.front)!,
    ];
  }

  /// Count per cause code over every card (untagged cards are not counted).
  Stream<Map<String, int>> watchCauseCounts() {
    final count = _db.cards.id.count();
    final query = _db.selectOnly(_db.cards)
      ..addColumns([_db.cards.cause, count])
      ..where(_db.cards.cause.isNotNull())
      ..groupBy([_db.cards.cause]);
    return query
        .map((row) {
          final cause = row.read(_db.cards.cause);
          return cause == null ? null : MapEntry(cause, row.read(count) ?? 0);
        })
        .watch()
        .map(
          (entries) => <String, int>{
            for (final entry in entries)
              if (entry != null) entry.key: entry.value,
          },
        );
  }

  /// How many never-reviewed cards one review batch shows.
  ///
  /// This is a batch size: the queue refills as they are reviewed. The daily
  /// cap is [dailyNewCardLimit]; the dashboard names the batch so its
  /// new-card count never disagrees with what Review actually shows.
  static const int newCardLimit = 20;

  /// How many never-reviewed cards a day may introduce.
  ///
  /// Without this the queue refilled after every batch, so a student could
  /// introduce hundreds of new cards in one day. A card counts once its
  /// first-ever review happens today; grading it Again does not refund the
  /// slot (the day already introduced it).
  static const int dailyNewCardLimit = 20;

  /// Cards whose first-ever review happened at or after [dayStart].
  ///
  /// Written as "reviewed today and never before" instead of a GROUP BY over
  /// every review ever: the outer scan reads only today's slice, and the NOT
  /// EXISTS probe is a point lookup on `idx_reviews_card_reviewed` (r94
  /// panel). `INDEXED BY` pins the outer scan to the reviewed_at index: with
  /// the drift-built query SQLite preferred a full scan of the covering
  /// (card_id, reviewed_at) index - index-only, but the whole history on
  /// every queue emission (r95 panel, verified by test/data/query_plan_test).
  Future<int> introducedSince(DateTime dayStart) async {
    final seconds =
        dayStart.millisecondsSinceEpoch ~/ Duration.millisecondsPerSecond;
    final row = await _db
        .customSelect(
          '''
SELECT COUNT(*) AS n FROM (
  SELECT DISTINCT card_id FROM reviews INDEXED BY idx_reviews_reviewed_at
    WHERE reviewed_at >= ?
) today
WHERE NOT EXISTS (
  SELECT 1 FROM reviews earlier
    WHERE earlier.card_id = today.card_id AND earlier.reviewed_at < ?
)
''',
          variables: [Variable.withInt(seconds), Variable.withInt(seconds)],
          readsFrom: {_db.reviews},
        )
        .getSingle();
    return row.read<int>('n');
  }

  /// The review queue at [now]: due cards first (earliest due first), then up
  /// to [newCardLimit] never-reviewed cards ordered by creation time.
  ///
  /// At most [dueLimit] due cards are served at once: grading reschedules a
  /// card out of the window, so the queue slides forward instead of loading a
  /// huge backlog into memory. Re-evaluates both on card-table changes and on
  /// a periodic tick.
  Stream<List<CardRow>> watchReviewQueue(
    DateTime now, {
    int newCardLimit = CardRepository.newCardLimit,
    int dailyNewLimit = CardRepository.dailyNewCardLimit,
    int dueLimit = CardRepository.dueWindow,
  }) => _watchTicking(now, (effectiveNow) async {
    final due =
        await (_db.select(_db.cards)
              ..where(
                (t) =>
                    t.dueAt.isNotNull() &
                    t.dueAt.isSmallerOrEqualValue(effectiveNow),
              )
              ..orderBy([
                (t) => OrderingTerm.asc(t.dueAt),
                (t) => OrderingTerm.asc(t.id),
              ])
              ..limit(dueLimit))
            .get();
    // The daily allowance, not the batch size, caps how many new cards a
    // day introduces; a card introduced today already used its slot.
    final dayStart = DateTime(
      effectiveNow.year,
      effectiveNow.month,
      effectiveNow.day,
    );
    final introduced = await introducedSince(dayStart);
    final allowance = dailyNewLimit - introduced;
    final fresh = allowance <= 0
        ? const <CardRow>[]
        : await (_db.select(_db.cards)
                ..where((t) => t.dueAt.isNull())
                ..orderBy([(t) => OrderingTerm.asc(t.createdAt)])
                ..limit(newCardLimit < allowance ? newCardLimit : allowance))
              .get();
    return <CardRow>[...due, ...fresh];
  });

  /// Runs [read] once on listen, on every cards-table write and on every tick.
  ///
  /// [now] is the clock at subscription; each read adds the time elapsed on
  /// [_clock] since then, keeping an injected clock authoritative.
  Stream<T> _watchTicking<T>(
    DateTime now,
    Future<T> Function(DateTime effectiveNow) read,
  ) {
    late final StreamController<T> controller;
    StreamSubscription<Set<TableUpdate>>? updates;
    Timer? timer;
    final startedAt = _clock();
    var active = true;
    var reading = false;
    var dirty = false;
    final noValue = Object();
    Object? last = noValue;

    /// Value equality for a list payload (drift rows compare by value, the
    /// list itself does not).
    bool sameRows(T a, T b) {
      if (a is List && b is List) {
        if (a.length != b.length) return false;
        for (var i = 0; i < a.length; i++) {
          if (a[i] != b[i]) return false;
        }
        return true;
      }
      return a == b;
    }

    DateTime effectiveNow() {
      final elapsed = _clock().difference(startedAt);
      return now.add(elapsed.isNegative ? Duration.zero : elapsed);
    }

    Future<void> refresh() async {
      if (!active) return;
      if (reading) {
        // Coalesce a table update or tick that arrives mid-read.
        dirty = true;
        return;
      }
      reading = true;
      try {
        do {
          dirty = false;
          final rows = await read(effectiveNow());
          if (!active) return;
          // A tick that changed nothing must not rebuild every listener:
          // the queue used to re-emit (and the Review screen fully rebuild)
          // every minute with identical rows (r105 panel).
          if (identical(last, noValue) || !sameRows(rows, last as T)) {
            last = rows;
            controller.add(rows);
          }
        } while (dirty);
      } catch (error, stackTrace) {
        if (active) controller.addError(error, stackTrace);
      } finally {
        reading = false;
      }
    }

    controller = StreamController<T>(
      onListen: () {
        updates = _db
            .tableUpdates(TableUpdateQuery.onTable(_db.cards))
            .listen((_) => refresh());
        timer = Timer.periodic(queueRefreshInterval, (_) => refresh());
        refresh();
      },
      onCancel: () async {
        // Release everything the stream holds: stop the tick and the
        // table-update subscription, then close the controller. `active`
        // makes an already-running read discard its rows instead of adding
        // them after cancellation.
        active = false;
        timer?.cancel();
        timer = null;
        await updates?.cancel();
        updates = null;
        unawaited(controller.close());
      },
    );
    return controller.stream;
  }

  /// Rows one Vault page streams before the student narrows the list.
  static const int defaultVaultLimit = 500;

  /// Due cards served at once by the review queue (it slides as cards are
  /// graded, so a large backlog is never loaded into memory).
  static const int dueWindow = 200;

  static String _escapeLike(String raw) =>
      raw.replaceAll(r'\', r'\\').replaceAll('%', r'\%').replaceAll('_', r'\_');

  /// One-shot snapshot of every card, for summaries that do not need to
  /// re-render on change.
  Future<List<CardRow>> allCards() =>
      (_db.select(_db.cards)..orderBy([(t) => OrderingTerm.asc(t.id)])).get();

  /// The planner's card fields only: enough for the FSRS plan, the cause
  /// tally, the drill and the front lookup, without the back text, tags and
  /// image payload it never shows. The full-row snapshot materialised every
  /// card on the UI isolate at planner open (r99 panel).
  Future<List<PlannerCard>> plannerCards() async {
    final t = _db.cards;
    final query = _db.selectOnly(t)
      ..addColumns([
        t.id,
        t.front,
        t.syllabusItemId,
        t.cause,
        t.phase,
        t.dueAt,
        t.lastReview,
        t.createdAt,
        t.stability,
        t.difficulty,
      ])
      ..orderBy([OrderingTerm.asc(t.id)]);
    final rows = await query.get();
    return <PlannerCard>[
      for (final row in rows)
        (
          id: row.read(t.id)!,
          front: row.read(t.front)!,
          syllabusItemId: row.read(t.syllabusItemId),
          cause: row.read(t.cause),
          phase: row.read(t.phase)!,
          dueAt: row.read(t.dueAt),
          lastReview: row.read(t.lastReview),
          createdAt: row.read(t.createdAt)!,
          stability: row.read(t.stability),
          difficulty: row.read(t.difficulty),
        ),
    ];
  }

  /// Only the two columns the attempt insight aggregates: reading every full
  /// card row (front/back text, FSRS state) for a cause tally is wasted work
  /// at scale (r92 panel).
  Future<List<CardCause>> chapterCauses() async {
    final t = _db.cards;
    final query = _db.selectOnly(t)..addColumns([t.syllabusItemId, t.cause]);
    final rows = await query.get();
    return <CardCause>[
      for (final row in rows)
        (syllabusItemId: row.read(t.syllabusItemId), cause: row.read(t.cause)),
    ];
  }

  /// The Vault list: every card except the memorisation decks (mistakes,
  /// formulas and custom cards alike), newest first, filtered in SQL. [query] matches front, back or tags, case-insensitively;
  /// [cause] is an exact code. [limit] bounds the stream so a huge Vault does
  /// not push every row into the widget. [memoryOnly] flips the list to the
  /// imported memory-deck cards, which are otherwise review-queue only.
  Stream<List<CardRow>> watchVaultCards({
    String query = '',
    String? cause,
    int limit = CardRepository.defaultVaultLimit,
    bool memoryOnly = false,
  }) {
    final q = _db.select(_db.cards)
      ..where(
        (t) => memoryOnly
            ? t.cardType.equals('memory')
            : t.cardType.equals('memory').not(),
      )
      ..orderBy([
        (t) => OrderingTerm.desc(t.createdAt),
        (t) => OrderingTerm.desc(t.id),
      ])
      ..limit(limit);
    if (cause != null) q.where((t) => t.cause.equals(cause));
    final needle = query.trim().toLowerCase();
    if (needle.isNotEmpty) {
      // A student's % or _ is a literal, not a wildcard.
      final like = '%${_escapeLike(needle)}%';
      q.where(
        (t) =>
            t.front.lower().like(like, escapeChar: r'\') |
            t.back.lower().like(like, escapeChar: r'\') |
            t.tagsJson.lower().like(like, escapeChar: r'\'),
      );
    }
    return q.watch();
  }
}
