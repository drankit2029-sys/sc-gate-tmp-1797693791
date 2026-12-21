part of 'study_repository.dart';

/// Review grading: one transaction updates the card state and logs the review.
/// One persisted review write plus exactly what it replaced.
///
/// Returned by [ReviewRepository.recordReviewUndoable] so a mis-tap can be
/// undone with [ReviewRepository.undoRecordedReview] instead of rewriting
/// months of scheduling by hand.
final class RecordedReview {
  const RecordedReview({
    required this.after,
    required this.before,
    required this.reviewId,
  });

  /// The new card state (what [ReviewRepository.recordReview] returns).
  final CardState after;

  /// The card row before the write, restorable verbatim.
  final CardRow before;

  /// Id of the inserted Reviews row this review created.
  final int reviewId;
}

class ReviewRepository {
  ReviewRepository(this._db, this._settings);

  final AppDatabase _db;

  /// Desired retention for grading. Explicit instead of created internally
  /// (round 32 panel: repositories hid their collaborators).
  final SettingsRepository _settings;

  /// The same store, for screens that persist small UI state (milestones).
  SettingsRepository get settings => _settings;

  /// Every review, oldest first.
  ///
  /// Ties on [reviewedAt] (drift stores whole seconds) break by id: the
  /// order used to be arbitrary within a second, which the revision planner
  /// then had to re-sort itself (r96 panel).
  Future<List<ReviewRow>> allReviews() =>
      (_db.select(_db.reviews)..orderBy([
            (t) => OrderingTerm.asc(t.reviewedAt),
            (t) => OrderingTerm.asc(t.id),
          ]))
          .get();

  /// The most recent [limit] reviews, newest first.
  ///
  /// The model trainer reads a bounded window instead of the whole history:
  /// a multi-year account is tens of MB in RAM on the UI isolate just to
  /// build samples (r96 panel). Newest first because recent evidence is the
  /// most representative of the current model.
  Future<List<ReviewRow>> recentReviews({required int limit}) =>
      (_db.select(_db.reviews)
            ..orderBy([
              (t) => OrderingTerm.desc(t.reviewedAt),
              (t) => OrderingTerm.desc(t.id),
            ])
            ..limit(limit))
          .get();

  /// Reviews completed at or after [since], newest first: the weekly
  /// digest needs the rows (days and count), not just the total.
  Future<List<ReviewRow>> reviewsSince(DateTime since) =>
      (_db.select(_db.reviews)
            ..where((t) => t.reviewedAt.isBiggerOrEqualValue(since))
            ..orderBy([(t) => OrderingTerm.desc(t.reviewedAt)]))
          .get();

  /// How many reviews were completed at or after [since] (today's ring).
  Future<int> reviewCountSince(DateTime since) async {
    final count = _db.reviews.id.count();
    final query = _db.selectOnly(_db.reviews)
      ..addColumns([count])
      ..where(_db.reviews.reviewedAt.isBiggerOrEqualValue(since));
    return (await query.getSingle()).read(count) ?? 0;
  }

  /// Grades card [cardId] with [rating] at [now] using the pure-Dart
  /// [Scheduler], then persists the new FSRS state on the card and inserts the
  /// matching [Reviews] row atomically.
  ///
  /// The desired retention comes from [SettingsRepository]; the scheduler's
  /// fuzz seed stays at its deterministic default. Returns the new state.
  Future<CardState> recordReview(
    int cardId,
    Rating rating,
    DateTime now,
  ) async => (await recordReviewUndoable(cardId, rating, now)).after;

  /// [recordReview], plus exactly what the write replaced so it can be undone.
  Future<RecordedReview> recordReviewUndoable(
    int cardId,
    Rating rating,
    DateTime now,
  ) {
    return _db.transaction(() async {
      final row = await (_db.select(
        _db.cards,
      )..where((t) => t.id.equals(cardId))).getSingleOrNull();
      if (row == null) {
        throw StateError('cannot review missing card $cardId');
      }
      final retention = await _settings.getDesiredRetention();
      final scheduler = Scheduler(desiredRetention: retention);
      final before = CardStateMapper.fromRow(row);
      final after = scheduler
          .reviewCard(before, rating, now)
          .copyWith(algorithmVersion: Scheduler.algorithmVersion);

      await (_db.update(_db.cards)..where((t) => t.id.equals(cardId))).write(
        CardStateMapper.applyTo(after, updatedAt: now),
      );
      final reviewId = await _db
          .into(_db.reviews)
          .insert(
            ReviewsCompanion.insert(
              cardId: cardId,
              reviewedAt: now.toUtc(),
              rating: rating.grade,
              elapsedDays: after.elapsedDays,
              scheduledDaysBefore: before.scheduledDays,
              stabilityAfter: after.stability!,
              difficultyAfter: after.difficulty!,
              // Compact JSON snapshot; the card columns remain the source of
              // truth for resuming a review chain.
              stateAfter: jsonEncode(<String, Object?>{
                'phase': after.phase.name,
                'step': after.step,
                'dueAt': after.due.toUtc().toIso8601String(),
                'scheduledDays': after.scheduledDays,
                'reps': after.reps,
                'lapses': after.lapses,
              }),
            ),
          );
      return RecordedReview(after: after, before: row, reviewId: reviewId);
    });
  }

  /// Undoes one [recordReviewUndoable]: deletes its review row and puts the
  /// card back exactly as it was, in one transaction.
  ///
  /// Only the card's latest review can be undone - restoring an older one
  /// would silently discard everything graded after it.
  Future<void> undoRecordedReview(RecordedReview recorded) {
    return _db.transaction(() async {
      final latest =
          await (_db.select(_db.reviews)
                ..where((t) => t.cardId.equals(recorded.before.id))
                ..orderBy([(t) => OrderingTerm.desc(t.id)])
                ..limit(1))
              .getSingleOrNull();
      if (latest == null || latest.id != recorded.reviewId) {
        throw StateError('only the latest review can be undone');
      }
      await (_db.delete(
        _db.reviews,
      )..where((t) => t.id.equals(recorded.reviewId))).go();
      // Only the scheduler columns: writing the whole stored row back
      // reverted a front/back/tag/image edit made after grading (r97 panel).
      final before = CardStateMapper.fromRow(recorded.before);
      await (_db.update(
        _db.cards,
      )..where((t) => t.id.equals(recorded.before.id))).write(
        CardStateMapper.applyTo(
          before,
          updatedAt: DateTime.now().toUtc(),
          // The state model substitutes the creation time for a null due
          // (the scheduler ignores a new card's due), but the row's real
          // value must come back exactly: a new card stays due-less.
        ).copyWith(dueAt: Value(recorded.before.dueAt)),
      );
    });
  }

  /// The due time each grade would produce for [cardId] at [now], without
  /// writing anything.
  ///
  /// Uses exactly the scheduler path [recordReview] uses (same settings, same
  /// fuzz default), so the preview under the grade buttons cannot drift from
  /// the schedule a tap actually commits. Empty when the card is missing.
  Future<Map<Rating, DateTime>> previewSchedule(
    int cardId,
    DateTime now,
  ) async {
    final row = await (_db.select(
      _db.cards,
    )..where((t) => t.id.equals(cardId))).getSingleOrNull();
    if (row == null) return const {};
    final retention = await _settings.getDesiredRetention();
    final scheduler = Scheduler(desiredRetention: retention);
    final before = CardStateMapper.fromRow(row);
    return {
      for (final rating in Rating.values)
        rating: scheduler.reviewCard(before, rating, now).due,
    };
  }
}
