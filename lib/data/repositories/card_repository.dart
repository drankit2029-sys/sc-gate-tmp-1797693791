part of 'study_repository.dart';

/// Vault card CRUD plus the due/review queues.
///
/// The queue streams re-evaluate as the wall clock advances (a periodic tick)
/// as well as when the cards table changes, so a card becoming due while a
/// screen is open is not missed.
/// A card's chapter and cause, the only columns the attempt insight reads.
typedef CardCause = ({String? syllabusItemId, String? cause});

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

  /// All cards, oldest id first.
  Stream<List<CardRow>> watchAllCards() =>
      (_db.select(_db.cards)..orderBy([(t) => OrderingTerm.asc(t.id)])).watch();

  /// Rows one Vault page streams before the student narrows the list.
  static const int defaultVaultLimit = 500;

  /// Due cards served at once by the review queue (it slides as cards are
  /// graded, so a large backlog is never loaded into memory).
  static const int dueWindow = 200;

  /// The Vault list: every card except the memorisation decks (mistakes,
  /// formulas and custom cards alike), newest first, filtered in SQL. [query] matches front, back or tags, case-insensitively;
  /// [cause] is an exact code. [limit] bounds the stream so a huge Vault does
  /// not push every row into the widget.
  Stream<List<CardRow>> watchVaultCards({
    String query = '',
    String? cause,
    int limit = defaultVaultLimit,
  }) {
    final q = _db.select(_db.cards)
      ..where((t) => t.cardType.equals('memory').not())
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

  /// Escapes LIKE wildcards (and the escape char itself) for a literal match.
  static String _escapeLike(String raw) =>
      raw.replaceAll(r'\', r'\\').replaceAll('%', r'\%').replaceAll('_', r'\_');

  /// One-shot snapshot of every card, for summaries that do not need to
  /// re-render on change.
  Future<List<CardRow>> allCards() =>
      (_db.select(_db.cards)..orderBy([(t) => OrderingTerm.asc(t.id)])).get();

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

  /// Cards due at or before [now], earliest due first, re-evaluated on a tick.
  ///
  /// New cards (null due date) and future cards are excluded; use
  /// [watchReviewQueue] for the mixed review queue.
  Stream<List<CardRow>> watchDueCards(DateTime now) => _watchTicking(
    now,
    (effectiveNow) =>
        (_db.select(_db.cards)
              ..where(
                (t) =>
                    t.dueAt.isNotNull() &
                    t.dueAt.isSmallerOrEqualValue(effectiveNow),
              )
              ..orderBy([(t) => OrderingTerm.asc(t.dueAt)]))
            .get(),
  );

  /// Count of cards due at or before [now].
  ///
  /// The dashboard needs the number, not the rows: counting in SQL keeps a
  /// large vault from being loaded into Dart just to call `.length`.
  /// One-shot for callers that only need a snapshot (the focus unlock gate);
  /// [watchDueCount] re-evaluates the same count on a tick.
  Future<int> dueCount(DateTime now) => _dueCountAt(now);

  Stream<int> watchDueCount(DateTime now) =>
      _watchTicking(now, (effectiveNow) => _dueCountAt(effectiveNow));

  Future<int> _dueCountAt(DateTime at) async {
    final count = _db.cards.id.count();
    final query = _db.selectOnly(_db.cards)
      ..addColumns([count])
      ..where(
        _db.cards.dueAt.isNotNull() & _db.cards.dueAt.isSmallerOrEqualValue(at),
      );
    return (await query.getSingle()).read(count) ?? 0;
  }

  /// Total number of cards.
  Stream<int> watchCardCount() {
    final count = _db.cards.id.count();
    return (_db.selectOnly(
      _db.cards,
    )..addColumns([count])).map((row) => row.read(count) ?? 0).watchSingle();
  }

  /// Never-reviewed cards (no due date yet).
  /// New cards the daily allowance still admits today, re-read on the
  /// cards table and the queue tick (reviews are picked up by the tick).
  Stream<int> watchNewAllowance(DateTime now) =>
      _watchTicking(now, (effectiveNow) async {
        final dayStart = DateTime(
          effectiveNow.year,
          effectiveNow.month,
          effectiveNow.day,
        );
        final introduced = await introducedSince(dayStart);
        final left = CardRepository.dailyNewCardLimit - introduced;
        return left < 0 ? 0 : left;
      });

  Stream<int> watchNewCount() {
    final count = _db.cards.id.count();
    final query = _db.selectOnly(_db.cards)
      ..addColumns([count])
      ..where(_db.cards.dueAt.isNull());
    return query.map((row) => row.read(count) ?? 0).watchSingle();
  }

  /// Earliest due time strictly after [now], or null.
  Stream<DateTime?> watchNextDue(DateTime now) =>
      _watchTicking(now, (effectiveNow) async {
        final earliest = _db.cards.dueAt.min();
        final query = _db.selectOnly(_db.cards)
          ..addColumns([earliest])
          ..where(_db.cards.dueAt.isBiggerThanValue(effectiveNow));
        return (await query.getSingle()).read(earliest);
      });

  /// Every non-null capture path, on the image column only: the startup
  /// sweep used to select and decode full card rows just to read this field
  /// (r96 panel).
  Future<List<String>> imagePaths() async {
    final rows = await (_db.selectOnly(_db.cards)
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
      await (_db.update(
        _db.cards,
      )..where((t) => t.imagePath.equals(entry.key))).write(
        CardsCompanion(imagePath: Value(entry.value)),
      );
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

  /// Inserts a mistake card; the scheduler treats it as new.
  Future<int> insertCard({
    required String front,
    required String back,
    String cardType = 'mistake',
    String? cause,
    String? imagePath,
    String? syllabusItemId,
    List<String> tags = const <String>[],
    int? sourceAttemptId,
  }) {
    final now = DateTime.now();
    return _db
        .into(_db.cards)
        .insert(
          CardsCompanion.insert(
            front: front,
            back: back,
            cardType: cardType,
            cause: Value(cause),
            imagePath: Value(imagePath),
            syllabusItemId: Value(syllabusItemId),
            tagsJson: Value(encodeTags(tags)),
            sourceAttemptId: Value(sourceAttemptId),
            createdAt: now,
            updatedAt: now,
          ),
        );
  }

  /// Inserts Anki-style memory cards in one transaction; returns how many
  /// were added.
  ///
  /// Fronts already present as memory cards are skipped, as are repeats
  /// within [entries] - importing a deck twice never duplicates it. One
  /// transaction and one front preload keeps a 1000-card deck from paying a
  /// transaction and a full-table scan per card. New cards have no due time,
  /// so they enter the new-card queue.
  Future<int> insertMemoryCards(
    Iterable<
      ({String front, String back, String? syllabusItemId, List<String> tags})
    >
    entries,
  ) => _db.transaction(() async {
    final list = entries.toList();
    if (list.isEmpty) return 0;
    final fronts = {for (final entry in list) entry.front};
    final existing = await (_db.select(
      _db.cards,
    )..where((t) => t.cardType.equals('memory') & t.front.isIn(fronts))).get();
    final seen = {for (final row in existing) row.front};
    final now = DateTime.now();
    var added = 0;
    for (final entry in list) {
      if (!seen.add(entry.front)) continue;
      await _db
          .into(_db.cards)
          .insert(
            CardsCompanion.insert(
              front: entry.front,
              back: entry.back,
              cardType: 'memory',
              syllabusItemId: Value(entry.syllabusItemId),
              tagsJson: Value(encodeTags(entry.tags)),
              createdAt: now,
              updatedAt: now,
            ),
          );
      added++;
    }
    return added;
  });

  /// Updates the user-editable fields of [card] and bumps its updated time.
  ///
  /// Writes only those columns with a `WHERE id` update (returns whether a
  /// row was affected). `replace()` used to re-INSERT a card deleted in the
  /// meantime and overwrote the scheduling columns from the editor's stale
  /// snapshot (lost update).
  Future<bool> updateCard(
    CardRow card, {
    required String front,
    required String back,
    // Required (null clears): an omitted optional used to silently wipe the
    // stored value (r94 panel).
    required String? cause,
    required String? syllabusItemId,
    List<String> tags = const <String>[],
  }) async {
    final affected =
        await (_db.update(_db.cards)..where((t) => t.id.equals(card.id))).write(
          CardsCompanion(
            front: Value(front),
            back: Value(back),
            cause: Value(cause),
            syllabusItemId: Value(syllabusItemId),
            tagsJson: Value(encodeTags(tags)),
            updatedAt: Value(DateTime.now()),
          ),
        );
    return affected > 0;
  }

  /// Whether any card (other than [exceptCardId]) still points at
  /// [imagePath].
  ///
  /// One image can be shared by several cards (restore, undo, imported
  /// backups), so deleting a card must not delete the file out from under
  /// the others (round 33 panel).
  Future<bool> isImageReferenced(String imagePath, {int? exceptCardId}) async {
    // Two rows are enough: either one is not the excepted card, or none is.
    final rows =
        await (_db.select(_db.cards)
              ..where((t) => t.imagePath.equals(imagePath))
              ..limit(2))
            .get();
    return rows.any((row) => row.id != exceptCardId);
  }

  /// Deletes the card and, through the foreign-key cascade, its reviews.
  Future<int> deleteCard(int id) =>
      (_db.delete(_db.cards)..where((t) => t.id.equals(id))).go();

  /// Reviews of [cardId], oldest first, for an undo snapshot.
  Future<List<ReviewRow>> reviewsForCard(int cardId) =>
      (_db.select(_db.reviews)
            ..where((t) => t.cardId.equals(cardId))
            ..orderBy([(t) => OrderingTerm.asc(t.id)]))
          .get();

  /// Reinserts [card] and its [reviews] in one transaction.
  ///
  /// The card gets a new auto-increment id, so every review is re-pointed at
  /// it. Either the whole history comes back or nothing does: a partial undo
  /// would leave the card looking reviewed with no matching review rows.
  Future<int> restoreCard(CardRow card, List<ReviewRow> reviews) {
    return _db.transaction(() async {
      // The row is turned into a companion by the generator, not by hand:
      // a hand-listed companion silently misses any column added later. The
      // id stays absent so the restore gets a fresh one.
      final cardId = await _db
          .into(_db.cards)
          .insert(card.toCompanion(false).copyWith(id: const Value.absent()));
      for (final review in reviews) {
        await _db
            .into(_db.reviews)
            .insert(
              ReviewsCompanion.insert(
                cardId: cardId,
                reviewedAt: review.reviewedAt,
                rating: review.rating,
                elapsedDays: review.elapsedDays,
                scheduledDaysBefore: review.scheduledDaysBefore,
                stabilityAfter: review.stabilityAfter,
                difficultyAfter: review.difficultyAfter,
                stateAfter: review.stateAfter,
              ),
            );
      }
      return cardId;
    });
  }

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
          controller.add(rows);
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
}
