import 'package:flutter_test/flutter_test.dart';
import 'package:study_companion/core/fsrs/fsrs.dart';
import 'package:study_companion/feature/review/review_session.dart';

ReviewItem _item(int id, {bool isNew = false, DateTime? dueAt}) => ReviewItem(
  cardId: id,
  front: 'Front $id',
  back: 'Back $id',
  phase: isNew ? 'newCard' : 'review',
  dueAt: isNew ? null : (dueAt ?? DateTime.utc(2026, 1, 1)),
);

void main() {
  group('ReviewSession', () {
    test('starts on the first queued card and counts due vs new', () {
      final session = ReviewSession([
        _item(1, isNew: true),
        _item(2),
        _item(3),
      ]);

      expect(session.current?.cardId, 1);
      expect(session.newCount, 1);
      expect(session.dueCountAt(DateTime.utc(2026, 6, 1)), 2);
      expect(session.total, 3);
      expect(session.remaining, 3);
      expect(session.completed, 0);
      expect(session.isFinished, isFalse);
    });

    test('grading advances the queue and updates counts', () {
      final session = ReviewSession([
        _item(1, isNew: true),
        _item(2),
        _item(3),
      ]);

      final graded = session.grade(Rating.good);

      expect(graded?.item.cardId, 1);
      expect(graded?.rating, Rating.good);
      expect(session.current?.cardId, 2);
      expect(session.completed, 1);
      expect(session.remaining, 2);
      expect(session.newCount, 0);
      expect(session.dueCountAt(DateTime.utc(2026, 6, 1)), 2);
    });

    test('grading a card that stopped being current does not advance', () {
      final session = ReviewSession([_item(1), _item(2)]);
      final graded = _item(1);

      // The card vanished from the snapshot while its review was being
      // persisted: sync skipped it and the cursor sits on 2.
      session.sync([_item(2)]);
      expect(session.current?.cardId, 2);

      final result = session.grade(Rating.good, item: graded);

      expect(result?.item.cardId, 1);
      // 2 must not be consumed by 1's grade.
      expect(session.current?.cardId, 2);
    });

    test('a card skipped by sync does not count as completed', () {
      final session = ReviewSession([_item(1), _item(2)]);
      // 1 vanished from the snapshot (deleted): the cursor skips it.
      session.sync([_item(2)]);
      expect(session.completed, 0);
      expect(session.next, isNull);

      session.grade(Rating.good);
      expect(session.completed, 1);
    });

    test('a pinned planned card is counted as planned', () {
      final now = DateTime(2026, 1, 1, 12);
      final session = ReviewSession([
        _item(1, dueAt: now.add(const Duration(days: 3))),
      ]);
      expect(session.dueCountAt(now), 0);
      expect(session.newCount, 0);
      // Neither due nor new, but it IS work the sitting serves.
      expect(session.plannedCountAt(now), 1);
    });

    test('a card deleted before grading leaves the total', () {
      final session = ReviewSession([_item(1), _item(2), _item(3)]);
      session.sync([_item(1), _item(2), _item(3)]);

      // Deleted in the Vault before it was graded: it can never be graded,
      // so it must not keep the denominator above the cards left (r106
      // critic).
      session.sync([_item(2), _item(3)]);
      expect(session.total, 2);
      expect(session.completed, 0);
      expect(session.remaining, 2);
    });

    test('sync drops cards that vanished from the snapshot', () {
      final session = ReviewSession([_item(1), _item(2), _item(3)]);

      session.sync([_item(1)]);

      expect(session.total, 1);
      expect(session.current?.cardId, 1);
      expect(session.next, isNull);
    });

    test('undo unmarks the card and serves it again', () {
      final session = ReviewSession([_item(1), _item(2)]);
      final graded = session.grade(Rating.again)!;
      expect(session.completed, 1);
      expect(session.current?.cardId, 2);

      session.unmark(graded.item);

      expect(session.completed, 0);
      expect(session.current?.cardId, 1);
    });

    test('undoing the latest of two grades keeps the card suppressed', () {
      final session = ReviewSession([_item(1)]);
      final first = session.grade(Rating.again)!;
      final second = session.grade(Rating.good, item: _item(1))!;

      session.unmark(second.item);

      // The earlier grade still stands: a stale emission must not re-serve
      // the card with a pre-earlier-grade due (r105 panel).
      expect(session.isGraded(1), isTrue);

      session.unmark(first.item);
      expect(session.isGraded(1), isFalse);
    });

    test('undoing a second grade restores the first grade due bookkeeping', () {
      final session = ReviewSession([_item(1)]);
      // Again on a never-reviewed card: due moves to its first learning step.
      session.grade(Rating.again, dueAfter: DateTime.utc(2026, 1, 1, 0, 1));
      // It rejoins and is graded Good.
      final second = session.grade(
        Rating.good,
        item: _item(1, dueAt: DateTime.utc(2026, 1, 1, 0, 1)),
        dueAfter: DateTime.utc(2026, 1, 4),
      )!;

      session.unmark(second.item);

      // The Again grade still stands, so its post-grade due is the one the
      // database will emit. Dropping the whole entry made isRescheduled false
      // and stranded the card for the rest of the sitting (round-4 panel).
      expect(
        session.isRescheduled(_item(1, dueAt: DateTime.utc(2026, 1, 1, 0, 1))),
        isTrue,
      );
      // The undone Good's due is not a real scheduling any more.
      expect(
        session.isRescheduled(_item(1, dueAt: DateTime.utc(2026, 1, 4))),
        isFalse,
      );
    });

    test('a plan-pinned card graded Again rejoins with its earlier due', () {
      // Served early by the planner, so its due is tomorrow. "Again" moves
      // it to a learning step TODAY - earlier than the pre-grade due - and
      // the old forward-only rule kept it out of the sitting (r104 panel).
      final session = ReviewSession([
        _item(1, dueAt: DateTime.utc(2026, 1, 2)),
      ]);
      final graded = session.grade(
        Rating.again,
        dueAfter: DateTime.utc(2026, 1, 1, 0, 1),
      );
      expect(graded, isNotNull);

      final fresh = _item(1, dueAt: DateTime.utc(2026, 1, 1, 0, 1));
      expect(session.isRescheduled(fresh), isTrue);
      session.sync([fresh]);
      // The finished sitting restarts on the fresh row, so it is current.
      expect(session.queue.map((i) => i.cardId), [1]);
      expect(session.current?.cardId, 1);
      // A stale emission carrying the OLD (later) due is still rejected:
      // re-serving it would apply a duplicate same-day FSRS update.
      expect(
        session.isRescheduled(_item(1, dueAt: DateTime.utc(2026, 1, 2))),
        isFalse,
      );
    });

    test('undo after a second grading rewinds to the latest entry', () {
      final session = ReviewSession([_item(1), _item(2)]);
      session.grade(Rating.again);
      // Card 1 comes due again and sync appends it after card 2.
      session.sync([
        _item(2),
        _item(1, dueAt: DateTime.utc(2026, 1, 1, 0, 10)),
      ]);
      expect(session.queue.map((i) => i.cardId), [1, 2, 1]);
      session.grade(Rating.good); // card 2
      final second = session.grade(Rating.good)!; // re-appended card 1
      session.unmark(second.item);

      // Grading the undone card must finish the sitting, not serve the
      // already-graded card 2 again (r103 panel).
      session.grade(Rating.good);
      expect(session.isFinished, isTrue);
    });

    test('grading every card finishes the session', () {
      final session = ReviewSession([_item(1), _item(2)]);

      session.grade(Rating.again);
      session.grade(Rating.easy);

      expect(session.isFinished, isTrue);
      expect(session.current, isNull);
      expect(session.remaining, 0);
      expect(session.grade(Rating.good), isNull);
    });

    test('an empty queue is finished immediately', () {
      final session = ReviewSession();

      expect(session.isFinished, isTrue);
      expect(session.total, 0);
      expect(session.newCount, 0);
      expect(session.dueCountAt(DateTime.utc(2026, 6, 1)), 0);
      expect(session.grade(Rating.good), isNull);
    });

    test(
      'sync keeps the place and appends cards that appeared mid-sitting',
      () {
        final session = ReviewSession([_item(1), _item(2)]);
        session.grade(Rating.good);

        session.sync([_item(1), _item(2), _item(3)]);

        expect(session.current?.cardId, 2);
        expect(session.remaining, 2);
        expect(session.queue.map((item) => item.cardId), [1, 2, 3]);
      },
    );

    test('sync never repeats a graded card from a stale snapshot', () {
      final session = ReviewSession([_item(1), _item(2)]);
      session.grade(Rating.good);

      // A stale emission still contains the card that was just graded.
      session.sync([_item(1), _item(2)]);

      expect(session.current?.cardId, 2);
      expect(session.queue.map((item) => item.cardId), [1, 2]);
    });

    test('sync restarts a finished session only when work is visible', () {
      final session = ReviewSession([_item(1)]);
      session.grade(Rating.good);
      expect(session.isFinished, isTrue);

      // Stale snapshot of the graded card: filtered out, stays finished.
      session.sync([_item(1)]);
      expect(session.isFinished, isTrue);

      // Drained queue forgets the graded card...
      session.sync(const []);
      expect(session.isFinished, isTrue);

      // A card that comes due again later carries a NEW due date (the
      // database rescheduled it) and is reviewable once more.
      session.sync([_item(1, dueAt: DateTime.utc(2026, 1, 1, 0, 10))]);
      expect(session.isFinished, isFalse);
      expect(session.current?.cardId, 1);
    });

    test('the graded-ever set survives a finished sitting restart', () {
      final session = ReviewSession([_item(1)]);
      session.grade(Rating.good);
      expect(session.isFinished, isTrue);

      session.sync(const []);
      expect(session.isGraded(1), isTrue, reason: 'planned filter stays shut');

      // A genuinely rescheduled card still restarts the sitting.
      session.sync([_item(1, dueAt: DateTime.utc(2026, 1, 1, 0, 10))]);
      expect(session.isFinished, isFalse);
    });

    test('a card graded Again rejoins once it is due again', () {
      final session = ReviewSession([_item(1), _item(2)]);
      session.grade(Rating.again);
      expect(session.current?.cardId, 2);

      // While it is out of the queue nothing is appended.
      session.sync([_item(2)]);
      expect(session.remaining, 1);

      // Once its learning step expires it is due again and joins the end.
      // The database re-emits it with a NEW due date: that is what marks it
      // as a real reschedule rather than a stale snapshot.
      session.sync([
        _item(1, dueAt: DateTime.utc(2026, 1, 1, 0, 10)),
        _item(2),
      ]);
      expect(session.remaining, 2);
      expect(session.queue.map((item) => item.cardId), [1, 2, 1]);
    });

    test('a stale snapshot of a graded card never restarts the sitting', () {
      final session = ReviewSession([_item(1)]);
      session.grade(Rating.good);
      expect(session.isFinished, isTrue);

      // The queue emission raced the grade and still carries the OLD due
      // date: re-serving it would apply a duplicate same-day FSRS update.
      session.sync([_item(1)]);
      expect(session.isFinished, isTrue);

      // The real reschedule ("Again") has a new due date and does rejoin.
      session.sync([_item(1, dueAt: DateTime.utc(2026, 1, 1, 0, 10))]);
      expect(session.isFinished, isFalse);
      expect(session.current?.cardId, 1);
    });

    test('a pre-grade snapshot after a second grading is suppressed', () {
      final session = ReviewSession([_item(1)]);
      session.grade(Rating.again);
      // Re-served at its learning step and graded a second time.
      final second = _item(1, dueAt: DateTime.utc(2026, 1, 1, 0, 10));
      session.sync([second]);
      session.grade(Rating.again, item: second);

      // A late emission of the ORIGINAL snapshot (due before both grades)
      // differed from the latest stored due, so the equality check
      // re-served it for a duplicate third grading (r102 panel).
      session.sync([_item(1)]);
      expect(session.isFinished, isTrue);
    });

    test('sync drops a current card that vanished from the snapshot', () {
      final session = ReviewSession([_item(1), _item(2)]);

      // Card 1 was deleted in the Vault while Review kept it current: the
      // sitting must move on instead of dead-ending on a phantom.
      session.sync([_item(2)]);

      expect(session.current?.cardId, 2);
    });

    test('sync refreshes the current card content from the snapshot', () {
      final session = ReviewSession([_item(1)]);

      // An import replaced the row under the same id: the screen must show
      // the new content before a grade lands on it.
      session.sync([
        const ReviewItem(
          cardId: 1,
          front: 'Edited front',
          back: 'Edited back',
          phase: 'review',
        ),
      ]);

      expect(session.current?.front, 'Edited front');
    });

    test('nextDue returns the earliest future due time', () {
      final now = DateTime.utc(2026, 1, 1, 12);
      final items = [
        _item(1, dueAt: now.add(const Duration(days: 3))),
        _item(2, dueAt: now.add(const Duration(hours: 2))),
        _item(3, isNew: true),
        _item(4, dueAt: now.subtract(const Duration(hours: 1))),
      ];

      expect(
        ReviewSession.nextDue(items, now),
        now.add(const Duration(hours: 2)),
      );
      expect(ReviewSession.nextDue(const [], now), isNull);
    });
  });
}
