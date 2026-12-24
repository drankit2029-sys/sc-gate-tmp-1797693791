/// Pure-logic model of one review sitting: a queue snapshot, the current
/// position and the counts the Review screen shows in its header.
///
/// Deliberately free of Flutter and of the persistence layer so the queue
/// behaviour can be unit-tested without widgets or a database. Scheduling
/// itself lives in `ReviewRepository.recordReview`; the screen persists a
/// grade first and then advances this model.
library;

import '../../core/fsrs/fsrs.dart';
import '../common/due_label.dart';

/// One card in a review sitting, snapshotted from a `CardRow`.
class ReviewItem {
  const ReviewItem({
    required this.cardId,
    required this.front,
    required this.back,
    required this.phase,
    this.dueAt,
    this.imagePath,
  });

  final int cardId;
  final String front;
  final String back;

  /// Local file path of the card's photo, when it has one.
  final String? imagePath;

  /// Raw persisted phase name: `newCard`, `learning`, `review` or
  /// `relearning`.
  final String phase;

  /// When the card is next due; null for a never-reviewed card.
  final DateTime? dueAt;

  /// The queue classifies never-reviewed cards by a null due date, so this
  /// matches `CardRepository.watchReviewQueue` exactly.
  bool get isNew => dueAt == null;

  /// Short badge label for the card's lifecycle phase.
  String get phaseLabel => switch (phase) {
    'newCard' => 'New',
    'learning' => 'Learning',
    'review' => 'Review',
    'relearning' => 'Relearning',
    _ => 'Review',
  };
}

/// Mutable cursor over an immutable-ish queue snapshot.
///
/// The screen feeds it every queue emission through [sync] and advances it
/// with [grade]. Because the queue stream re-emits after each grade, a tick
/// and any card edit, [sync] is written to keep the user's place instead of
/// restarting: graded cards never come back from a stale snapshot, cards that
/// appeared mid-sitting are appended, and a finished sitting only restarts
/// when there is genuinely new work.
class ReviewSession {
  ReviewSession([Iterable<ReviewItem> queue = const []])
    : _queue = <ReviewItem>[...queue];

  final List<ReviewItem> _queue;

  /// Cards graded during this sitting. Kept until the card leaves the queue
  /// snapshot, so a stale emission cannot resurrect it, but a card graded
  /// "Again" can be reviewed again once it is due again later.
  final Set<int> _gradedCardIds = <int>{};

  /// Due dates around each grade of a card, newest last.
  ///
  /// A later emission with a DIFFERENT due date is a real reschedule ("Again"
  /// puts the card back in learning); the same due date is a stale snapshot
  /// taken before the grade was persisted (r95 panel). A stack, because Undo
  /// rolls back only its own grade: dropping the whole entry stranded a card
  /// that had been graded twice (round-4 panel).
  final Map<int, List<({DateTime? before, DateTime? after})>> _gradeDue =
      <int, List<({DateTime? before, DateTime? after})>>{};

  /// Cards graded at least once in this sitting and not undone. Never pruned
  /// by [sync] (cleared only on a genuine restart) so a plan-pinned card that
  /// fell out of the due snapshot cannot be re-forced back into the sitting.
  final Set<int> _gradedEverIds = <int>{};

  /// Grades recorded per card in this sitting. An undo of a card's LATEST
  /// grade must not clear the suppression of its earlier one (r105 panel).
  final Map<int, int> _gradeCounts = <int, int>{};

  int _index = 0;

  /// Cards actually graded in this sitting. [_index] can move past cards that
  /// vanished from the snapshot without being graded, so it is not the
  /// completed count.
  int _gradedCount = 0;

  /// Snapshot of the queue, including cards already graded in this sitting.
  List<ReviewItem> get queue => List<ReviewItem>.unmodifiable(_queue);

  /// The card waiting for an answer, or null when the sitting is finished.
  ReviewItem? get current => _index < _queue.length ? _queue[_index] : null;

  bool get isFinished => current == null;

  /// Cards graded so far in this sitting.
  int get completed => _gradedCount;

  /// The card after [current] in the snapshot, for the up-next strip.
  ReviewItem? get next =>
      _index + 1 < _queue.length ? _queue[_index + 1] : null;

  /// Cards left to grade.
  int get remaining => _queue.length - _index;

  /// Size of the queue snapshot, graded cards included.
  int get total => _queue.length;

  /// Remaining cards that are scheduled reviews (learning/relearning/review).
  /// Remaining cards actually due by [now].
  ///
  /// A planned row is served by id even before its due date, so counting
  /// every non-new row as "due" showed 30 due for a plan where few were
  /// (r102/r103 panel).
  int dueCountAt(DateTime now) => _remaining
      .where(
        (item) =>
            !item.isNew && item.dueAt != null && !item.dueAt!.isAfter(now),
      )
      .length;

  /// Remaining cards that have never been reviewed.
  int get newCount => _remaining.where((item) => item.isNew).length;

  /// Remaining cards served before their due date (a plan drill pins them):
  /// neither due nor new, so without this the header said "0 due / 0 new"
  /// while a card was on screen (r106 critic).
  int plannedCountAt(DateTime now) => _remaining
      .where(
        (item) => !item.isNew && item.dueAt != null && item.dueAt!.isAfter(now),
      )
      .length;

  Iterable<ReviewItem> get _remaining => _queue.skip(_index);

  /// Applies [rating] to [item] (the current card by default) and advances
  /// past it only while it is still the current one.
  ///
  /// Returns the graded card together with the rating that was applied, or
  /// null when there is nothing to grade. The rating is echoed back so
  /// callers can keep it with the persisted review; the session only orders
  /// the queue.
  ///
  /// The card is passed explicitly because persisting a review is async: a
  /// queue sync delivered meanwhile can move the cursor, and advancing
  /// whatever is current then would mark a card graded that has no review
  /// row while the graded one stays queued (round 35 panel).
  ({ReviewItem item, Rating rating})? grade(
    Rating rating, {
    ReviewItem? item,
    DateTime? dueAfter,
  }) {
    final graded = item ?? current;
    if (graded == null) return null;
    _gradedCardIds.add(graded.cardId);
    // The FRESH scheduling when the caller has it: "Again" moves a card's
    // due date EARLIER for a plan-pinned card served before its due date,
    // and the old forward-only rule then suppressed it for the whole
    // sitting (r104 panel).
    (_gradeDue[graded.cardId] ??= <({DateTime? before, DateTime? after})>[])
        .add((before: graded.dueAt, after: dueAfter));
    _gradedEverIds.add(graded.cardId);
    _gradeCounts.update(graded.cardId, (n) => n + 1, ifAbsent: () => 1);
    _gradedCount++;
    if (current?.cardId == graded.cardId) _index++;
    return (item: graded, rating: rating);
  }

  /// Whether [cardId] was graded in this sitting (and not undone since).
  /// Backed by the never-pruned ever-set so plan-pinned cards stay filtered
  /// even after they drop out of the due-queue snapshot.
  bool isGraded(int cardId) => _gradedEverIds.contains(cardId);

  /// Whether [item] is the database's fresh scheduling of a card graded
  /// earlier in this sitting, not a stale repeat of the snapshot it was
  /// graded from.
  ///
  /// A card graded "Again" is due again shortly with a new due date and must
  /// rejoin the sitting; a queue emission that arrives before the grade is
  /// persisted still carries the OLD due date, and re-serving it would apply
  /// a duplicate same-day FSRS update (r95 panel).
  bool isRescheduled(ReviewItem item) {
    // The ever-set, not the pruned suppression set: sync drops a card from
    // [_gradedCardIds] as soon as it leaves the snapshot, so keying this
    // check off it made an "Again" card look permanently ungraded-and-
    // suppressed and it never rejoined (r96 panel).
    if (!_gradedEverIds.contains(item.cardId)) return false;
    // The latest grade's entry, not a null check: a never-reviewed card was
    // graded with a null due date, and `gradedDue != null` then said "not
    // rescheduled" forever, so its fresh emission was suppressed (r99 panel).
    final history = _gradeDue[item.cardId];
    if (history == null || history.isEmpty) return false;
    // The database's fresh scheduling is the stored post-grade due: equal to
    // it, and the grade actually MOVED the date. A forward-only rule missed a
    // plan-pinned "Again" that moves it earlier (r104 panel); pure equality
    // would re-admit a stale snapshot whose due never changed (r95 panel).
    final due = item.dueAt;
    if (due == null) return false;
    final before = history.last.before;
    final after = history.last.after;
    if (after == null) return before == null || before.isBefore(due);
    return due == after && after != before;
  }

  /// Rolls a [grade] back after an Undo: the card is unmarked, the completed
  /// count drops, and when its entry is still queued the cursor returns to
  /// it so it can be reviewed again in this sitting.
  void unmark(ReviewItem item) {
    final wasSuppressed = _gradedCardIds.remove(item.cardId);
    // Pop only this grade's due entry: an earlier grade of the same card
    // keeps the bookkeeping its suppression depends on.
    final history = _gradeDue[item.cardId];
    if (history != null) {
      if (history.length > 1) {
        history.removeLast();
      } else {
        _gradeDue.remove(item.cardId);
      }
    }
    final grades = _gradeCounts[item.cardId] ?? 0;
    final wasEver = _gradedEverIds.contains(item.cardId);
    if (grades > 1) {
      // One grade still stands: keep the card suppressed.
      _gradeCounts[item.cardId] = grades - 1;
    } else {
      _gradeCounts.remove(item.cardId);
      _gradedEverIds.remove(item.cardId);
    }
    if (!wasSuppressed && !wasEver) return;
    if (_gradedCount > 0) _gradedCount--;
    // The LAST occurrence: after a card was graded, re-served and graded
    // again, rewinding to its first entry put every card graded in between
    // back in front of the cursor and served them twice (r103 panel).
    final position = _queue.lastIndexWhere(
      (entry) => entry.cardId == item.cardId,
    );
    if (position >= 0 && position < _index) {
      _index = position;
      // Drop any later duplicate of the same card (can appear when a card was
      // re-appended by sync after becoming due again, then undone).
      for (var i = _queue.length - 1; i > _index; i--) {
        if (_queue[i].cardId == item.cardId) _queue.removeAt(i);
      }
    } else if (position < 0) {
      // Card was dropped from the queue (e.g. deleted/replaced mid-sitting).
      // Reinsert at the cursor so Undo still returns the user to it.
      _queue.insert(_index.clamp(0, _queue.length), item);
    }
  }

  /// Reconciles the sitting with a fresh queue [snapshot].
  ///
  /// While a sitting is running the current card is kept and only newly
  /// visible cards are appended. A finished sitting restarts when the
  /// snapshot has visible work again and stays finished otherwise.
  void sync(Iterable<ReviewItem> snapshot) {
    final rows = snapshot.toList();
    final presentIds = rows.map((item) => item.cardId).toSet();

    // Forget graded cards once they leave the queue: if one comes due again
    // (for example after "Again") it should be reviewable in a later sitting.
    _gradedCardIds.removeWhere((id) => !presentIds.contains(id));

    // The ever-set, not the pruned suppression set: only a genuine
    // reschedule (a new due date) re-admits a graded card.
    final visible = <ReviewItem>[
      for (final item in rows)
        if (!_gradedEverIds.contains(item.cardId) || isRescheduled(item)) item,
    ];

    if (!isFinished) {
      // A current card that vanished from the snapshot (deleted in the
      // Vault, an import replaced the database) cannot be graded: skip it
      // instead of dead-ending the sitting on a phantom (round 35 panel).
      // Its id is not marked graded, so an Undo that brings it back makes it
      // reviewable again.
      final byId = {for (final item in rows) item.cardId: item};
      while (_index < _queue.length &&
          !byId.containsKey(_queue[_index].cardId)) {
        // Drop it (not just step over) so a deleted card stops counting in
        // the total (r106 critic). The done prefix is left alone: a graded
        // card rescheduled to the future ("Again") is absent from the
        // snapshot too, and pruning it lost its history and skewed the
        // progress bar.
        _queue.removeAt(_index);
      }
      // A card whose id survived is refreshed in place (an import may have
      // replaced its content); one that vanished is dropped, not kept: it
      // used to stay in the queue, counting in the total and showing as
      // "up next" although it no longer exists.
      var write = _index;
      for (var read = _index; read < _queue.length; read++) {
        final fresh = byId[_queue[read].cardId];
        if (fresh != null) _queue[write++] = fresh;
      }
      _queue.length = write;
      // Only the cards still ahead of the cursor count as "already queued":
      // a card graded "Again" reappears in the snapshot after its learning
      // step and should be appended for another attempt, even though the old
      // entry is still behind the cursor.
      final aheadIds = _queue.skip(_index).map((item) => item.cardId).toSet();
      for (final item in visible) {
        if (aheadIds.add(item.cardId)) _queue.add(item);
      }
      return;
    }

    _queue
      ..clear()
      ..addAll(visible);
    _index = 0;
    _gradedCount = 0;
    // Neither graded set is cleared here: the ever-set keeps a re-planned
    // card the student already graded from being forced back (r91 panel),
    // and the suppression set keeps a STALE snapshot of the just-graded card
    // from restarting the sitting - only an emission with a new due date
    // ("Again") re-admits it (r95 panel). Only the suppression set is pruned
    // as cards leave the snapshot; the ever-set intentionally lives for the
    // whole screen (pruning it would break the stale-emission guard).
  }

  /// Earliest due time strictly after [now] among [items], for the empty
  /// state's "next card" line. New cards (null due) and already-due cards are
  /// ignored; null when nothing is scheduled ahead.
  static DateTime? nextDue(Iterable<ReviewItem> items, DateTime now) {
    return earliestNextDue(items.map((item) => item.dueAt), now);
  }
}
