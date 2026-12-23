part of 'study_repository.dart';

/// Vault read queries, split from CardRepository.
///
/// The card aggregates (vault listing, due queue, review queue, CRUD) lived
/// in one 560-line class; this is the first slice, on the same pattern as
/// the question repository split (r97 panel).
/// The due queue and its counts, split with the vault reads.
///
/// These share [_watchTicking] (still a CardRepository member) and the
/// clock the repository owns.
extension DueQueueQueries on CardRepository {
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

  /// Never-reviewed cards (no due date yet).
  Stream<int> watchNewCount() {
    final count = _db.cards.id.count();
    final query = _db.selectOnly(_db.cards)
      ..addColumns([count])
      ..where(_db.cards.dueAt.isNull());
    return query.map((row) => row.read(count) ?? 0).watchSingle();
  }

  /// Earliest due time at or after [now], or null.
  ///
  /// Inclusive like the due queue: with a strict `>` a card due exactly now
  /// was not the "next card" hint, so the empty state could say "No cards are
  /// scheduled yet" while a card was due (r105 panel).
  Stream<DateTime?> watchNextDue(DateTime now) =>
      _watchTicking(now, (effectiveNow) async {
        final earliest = _db.cards.dueAt.min();
        final query = _db.selectOnly(_db.cards)
          ..addColumns([earliest])
          ..where(_db.cards.dueAt.isBiggerOrEqualValue(effectiveNow));
        return (await query.getSingle()).read(earliest);
      });
}

/// Memory-deck card lookups: the planner matches a deck to the queue by
/// front (the import is idempotent on it) so a deck can be managed as a unit.
extension MemoryDeckQueries on CardRepository {
  /// Fronts of every imported memory-deck card.
  Future<Set<String>> memoryCardFronts() async {
    final query = _db.selectOnly(_db.cards)
      ..addColumns([_db.cards.front])
      ..where(_db.cards.cardType.equals('memory'));
    return <String>{
      for (final row in await query.get())
        if (row.read(_db.cards.front) case final String front) front,
    };
  }

  /// Deletes the memory cards whose front is in [fronts]; returns how many.
  ///
  /// Only memory cards: a mistake sharing a front is never touched. The deck
  /// asset stays, so re-adding the deck is the undo.
  Future<int> deleteMemoryCardsByFronts(Set<String> fronts) async {
    if (fronts.isEmpty) return 0;
    return (_db.delete(
      _db.cards,
    )..where((t) => t.cardType.equals('memory') & t.front.isIn(fronts))).go();
  }
}

/// Card writes and history: create, edit, delete, restore.
///
/// The last big cluster of CardRepository; [_watchTicking] and the
/// overridable entry points stay on the class.
extension CardWriteQueries on CardRepository {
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

  /// Inserts a mistake card only when no card shares its front.
  ///
  /// One transaction: a read-then-insert across two calls let two overlapping
  /// filings both see "absent" and duplicate the card (r106 critic). Returns
  /// the new id, or null when the front already existed.
  Future<int?> insertCardIfAbsent({
    required String front,
    required String back,
    String? syllabusItemId,
    List<String> tags = const <String>[],
  }) => _db.transaction(() async {
    final existing =
        await (_db.select(_db.cards)
              ..where((t) => t.front.equals(front))
              ..limit(1))
            .getSingleOrNull();
    if (existing != null) return null;
    return insertCard(
      front: front,
      back: back,
      syllabusItemId: syllabusItemId,
      tags: tags,
    );
  });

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
    // One batch, not one awaited insert per card: a 1000-card deck import
    // meant 1000 round trips to the database isolate (r98 panel).
    final rows = <CardsCompanion>[
      for (final entry in list)
        if (seen.add(entry.front))
          CardsCompanion.insert(
            front: entry.front,
            back: entry.back,
            cardType: 'memory',
            syllabusItemId: Value(entry.syllabusItemId),
            tagsJson: Value(encodeTags(entry.tags)),
            createdAt: now,
            updatedAt: now,
          ),
    ];
    if (rows.isNotEmpty) {
      await _db.batch((batch) => batch.insertAll(_db.cards, rows));
    }
    return rows.length;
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
    // Same rule: the editor owns the photo, so removing it must reach the
    // row (r105 panel: an attached photo could never be removed).
    required String? imagePath,
    List<String> tags = const <String>[],
  }) async {
    final affected =
        await (_db.update(_db.cards)..where((t) => t.id.equals(card.id))).write(
          CardsCompanion(
            front: Value(front),
            back: Value(back),
            cause: Value(cause),
            syllabusItemId: Value(syllabusItemId),
            imagePath: Value(imagePath),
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
}
