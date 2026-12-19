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

  /// Every review event, oldest first (one-shot history for model training).
  Future<List<ReviewRow>> allReviews() => (_db.select(
    _db.reviews,
  )..orderBy([(t) => OrderingTerm.asc(t.reviewedAt)])).get();

  /// How many reviews were completed at or after [since] (today's ring).
  Future<int> reviewCountSince(DateTime since) async {
    final count = _db.reviews.id.count();
    final query = _db.selectOnly(_db.reviews)
      ..addColumns([count])
      ..where(_db.reviews.reviewedAt.isBiggerOrEqualValue(since));
    return (await query.getSingle()).read(count) ?? 0;
  }

  /// Just the review timestamps: the streak math needs dates, not rows, and
  /// the reviews table only grows (round 33 panel).
  Stream<List<DateTime>> watchReviewDates() {
    return (_db.selectOnly(_db.reviews)..addColumns([_db.reviews.reviewedAt]))
        .map((row) => row.read(_db.reviews.reviewedAt)!)
        .watch()
        .map((dates) => dates.toList(growable: false));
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
      await (_db.update(_db.cards)
            ..where((t) => t.id.equals(recorded.before.id)))
          .write(recorded.before.toCompanion(false));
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
