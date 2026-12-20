part of 'study_repository.dart';

/// Vault read queries, split from CardRepository.
///
/// The card aggregates (vault listing, due queue, review queue, CRUD) lived
/// in one 560-line class; this is the first slice, on the same pattern as
/// the question repository split (r97 panel).
extension VaultQueries on CardRepository {
  /// All cards, oldest id first.
  Stream<List<CardRow>> watchAllCards() =>
      (_db.select(_db.cards)..orderBy([(t) => OrderingTerm.asc(t.id)])).watch();
}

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
}
