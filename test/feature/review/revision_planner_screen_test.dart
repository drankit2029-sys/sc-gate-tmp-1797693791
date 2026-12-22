// The planner screen: plan, forecast and deck import from stored cards.

import 'dart:io';

import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:study_companion/core/question/mastery.dart';
import 'package:study_companion/feature/revision/memory_decks.dart';
import 'package:study_companion/core/revision/revision_planner.dart';
import 'package:study_companion/feature/revision/revision_model_store.dart'
    show revisionModelKey;
import 'package:study_companion/core/syllabus/syllabus_seed.dart';
import 'package:study_companion/data/db/app_database.dart';
import 'package:study_companion/data/repositories/study_repository.dart';
import 'package:study_companion/feature/review/revision_planner_screen.dart';
import 'package:study_companion/feature/review/review_screen.dart';

void main() {
  late AppDatabase db;

  setUp(() {
    db = AppDatabase(NativeDatabase.memory());
  });

  tearDown(() => db.close());

  Future<MemoryDeckLibrary> oneDeck() async {
    return MemoryDeckLibrary.parse(
      '{"version": 1, "decks": [{"id": "d1", "title": "Deck One",'
      ' "subject": "PHYSICS",'
      ' "cards": [{"front": "F?", "back": "B"}]}]}',
    );
  }

  Future<void> pump(
    WidgetTester tester, {
    MasteryLoader? masteryLoader,
    Future<MemoryDeckLibrary> Function()? deckLoader,
    Future<void> Function(BuildContext context, List<int> ids)? onOpenReview,
    ForgetRiskValidator? validator,
    DateTime Function()? clock,
  }) async {
    // Train on the test thread: a worker isolate is not deterministic under
    // the widget-test clock (the production path is exercised on device).
    tester.view.physicalSize = const Size(800, 2400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(
      MaterialApp(
        home: RevisionPlannerScreen(
          cards: CardRepository(db),
          reviews: ReviewRepository(db, SettingsRepository(db)),
          settings: SettingsRepository(db),
          masteryLoader: masteryLoader,
          seedLoader: () async => SyllabusSeed.parse(
            File('assets/syllabus_seed.json').readAsStringSync(),
          ),
          deckLoader: deckLoader ?? oneDeck,
          trainer: (data) async => ForgetRiskModel.train([
            for (final sample in data)
              (features: sample.features, lapsed: sample.lapsed),
          ]),
          validator:
              validator ?? (rows) async => ForgetRiskModel.beatsBaseline(rows),
          // The real host (ReviewScreen) owns the drill route; this test
          // supplies the same one to keep the cycle broken.
          clock: clock,
          onOpenReview:
              onOpenReview ??
              (context, ids) => Navigator.of(context).push<void>(
                MaterialPageRoute<void>(
                  builder: (context) => ReviewScreen(
                    cards: CardRepository(db),
                    reviews: ReviewRepository(db, SettingsRepository(db)),
                    settings: SettingsRepository(db),
                    plannedCardIds: ids,
                    restrictToPlanned: true,
                  ),
                ),
              ),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  Future<void> seedCards() async {
    final cards = CardRepository(db);
    final now = DateTime.now();
    final dueId = await cards.insertCard(front: 'Due card', back: 'Answer');
    await (db.update(db.cards)..where((t) => t.id.equals(dueId))).write(
      CardsCompanion(
        dueAt: Value(now.subtract(const Duration(days: 1))),
        stability: const Value(10),
        lastReview: Value(now.subtract(const Duration(days: 10))),
      ),
    );
    await cards.insertCard(front: 'New card', back: 'Answer');
  }

  test('the coach line names a cause only on a strict majority', () {
    ChapterRevisionRisk risk(Map<String, int> causes) => ChapterRevisionRisk(
      chapterId: 'c',
      itemCount: 3,
      dueCount: 0,
      averageRetrievability: 0.5,
      worstWrongStreak: 0,
      causes: causes,
      riskScore: 0.5,
      topDriver: null,
    );
    // A tie names neither cause.
    expect(
      revisionCoachLine(risk(<String, int>{'A': 2, 'R': 2})),
      isNot(contains('Mostly')),
    );
    expect(
      revisionCoachLine(risk(<String, int>{'A': 3, 'R': 1})),
      contains('Mostly application mistakes here.'),
    );
    expect(revisionCoachLine(risk(<String, int>{})), 'No clear pattern yet.');
  });

  test('the streak hint only suggests a drill that can start', () {
    ChapterRevisionRisk risk({required int due, required int streak}) =>
        ChapterRevisionRisk(
          chapterId: 'c',
          itemCount: 3,
          dueCount: due,
          averageRetrievability: 0.5,
          worstWrongStreak: streak,
          causes: const <String, int>{},
          riskScore: 0.5,
          topDriver: null,
        );
    // Nothing due: the drill can only answer "nothing to drill" (r99 panel).
    expect(
      revisionCoachLine(risk(due: 0, streak: 5)),
      isNot(contains('drill helps')),
    );
    expect(revisionCoachLine(risk(due: 2, streak: 5)), contains('drill helps'));
  });

  testWidgets('a broken deck asset warns without blanking the plan', (
    tester,
  ) async {
    await seedCards();
    await pump(
      tester,
      deckLoader: () async => throw const FormatException('bad deck asset'),
    );
    expect(
      find.textContaining('Memory decks could not be read'),
      findsOneWidget,
    );
    // The FSRS plan does not depend on the decks.
    expect(find.byKey(const ValueKey('planner-plan')), findsOneWidget);
  });

  testWidgets('shows plan, forecast and decks from stored cards', (
    tester,
  ) async {
    await seedCards();
    await pump(tester);

    expect(find.byKey(const ValueKey('planner-plan')), findsOneWidget);
    expect(find.text('Today\'s plan'), findsOneWidget);
    expect(find.byKey(const ValueKey('planner-forecast')), findsOneWidget);
    expect(find.byKey(const ValueKey('planner-decks')), findsOneWidget);
    expect(find.text('Deck One'), findsOneWidget);
    expect(find.textContaining('1 new card waiting'), findsOneWidget);
  });

  testWidgets('adding a deck imports it once and says so', (tester) async {
    await pump(tester);

    await tester.tap(find.byKey(const ValueKey('planner-deck-d1')));
    await tester.pumpAndSettle();

    expect(find.textContaining('cards to your review queue'), findsOneWidget);
    expect(await db.select(db.cards).get(), hasLength(1));

    await tester.tap(find.byKey(const ValueKey('planner-deck-d1')));
    await tester.pump();

    // Still one row: the second import is a no-op (the idempotence the
    // screen promised in its first snackbar).
    expect(await db.select(db.cards).get(), hasLength(1));
  });

  testWidgets('an added deck can be removed as a unit', (tester) async {
    await pump(tester);
    await tester.tap(find.byKey(const ValueKey('planner-deck-d1')));
    await tester.pumpAndSettle();
    expect(await db.select(db.cards).get(), hasLength(1));

    // The deck is in the queue: Add is inert and says so, Remove appears.
    final add = tester.widget<FilledButton>(
      find.byKey(const ValueKey('planner-deck-d1')),
    );
    expect(add.onPressed, isNull);
    expect(find.text('Added'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('planner-deck-remove-d1')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('planner-deck-remove-confirm')));
    await tester.pumpAndSettle();
    expect(await db.select(db.cards).get(), isEmpty);

    // The deck asset stays: it can be added again.
    await tester.tap(find.byKey(const ValueKey('planner-deck-d1')));
    await tester.pumpAndSettle();
    expect(await db.select(db.cards).get(), hasLength(1));
  });

  Future<int> seedDueCard({String? cause}) async {
    final cards = CardRepository(db);
    final now = DateTime.now();
    final id = await cards.insertCard(
      front: 'Due card',
      back: 'Answer',
      cause: cause,
      syllabusItemId: 'phy-04-laws-of-motion',
    );
    await (db.update(db.cards)..where((t) => t.id.equals(id))).write(
      CardsCompanion(
        dueAt: Value(now.subtract(const Duration(days: 1))),
        stability: const Value(10),
        lastReview: Value(now.subtract(const Duration(days: 10))),
      ),
    );
    return id;
  }

  testWidgets('the new-card line names the remaining daily allowance', (
    tester,
  ) async {
    final cardId = await seedDueCard();
    await db
        .into(db.reviews)
        .insert(
          ReviewsCompanion.insert(
            cardId: cardId,
            reviewedAt: DateTime.now().toUtc(),
            rating: 3,
            elapsedDays: 0,
            scheduledDaysBefore: 0,
            stabilityAfter: 1,
            difficultyAfter: 5,
            stateAfter: 'review',
          ),
        );
    await CardRepository(db).insertCard(front: 'Fresh', back: 'Answer');
    await pump(tester);

    // One card was introduced today, so 19 of the day's 20 remain.
    expect(find.textContaining('19 left today'), findsOneWidget);
  });

  testWidgets('the daily allowance rolls over at midnight', (tester) async {
    // Anchored to the runner's real day: the seeded card's due date and the
    // stored review both come from it.
    final today = DateTime.now();
    var now = DateTime(today.year, today.month, today.day, 23, 59);
    final cardId = await seedDueCard();
    await db
        .into(db.reviews)
        .insert(
          ReviewsCompanion.insert(
            cardId: cardId,
            reviewedAt: now.toUtc(),
            rating: 3,
            elapsedDays: 0,
            scheduledDaysBefore: 0,
            stabilityAfter: 1,
            difficultyAfter: 5,
            stateAfter: 'review',
          ),
        );
    // The allowance line renders beside the new-card count.
    await CardRepository(db).insertCard(front: 'Fresh', back: 'Answer');
    await pump(tester, clock: () => now);

    // One card was introduced today: 19 remain.
    expect(find.textContaining('19 left today'), findsOneWidget);

    // The screen stays open across midnight: the next minute tick must
    // re-read the allowance instead of showing yesterday's count (r101).
    now = DateTime(today.year, today.month, today.day + 1);
    await tester.pump(const Duration(minutes: 1));
    await tester.pumpAndSettle();

    expect(find.textContaining('20 left today'), findsOneWidget);
  });

  testWidgets('weak spots name the dominant cause and the streak', (
    tester,
  ) async {
    await seedDueCard(cause: 'A');
    await CardRepository(db).insertCard(
      front: 'Second A',
      back: 'Answer',
      cause: 'A',
      syllabusItemId: 'phy-04-laws-of-motion',
    );

    await pump(
      tester,
      masteryLoader: () async => {
        'phy-04-laws-of-motion': const MasteryState(
          mastery: 0.2,
          streakWrong: 3,
        ),
      },
    );

    expect(find.byKey(const ValueKey('planner-weakspots')), findsOneWidget);
    expect(find.text('Laws of Motion'), findsOneWidget);
    expect(
      find.textContaining('Mostly application mistakes here'),
      findsOneWidget,
    );
    expect(find.textContaining('Several wrong in a row'), findsOneWidget);
    // A score out of 100, not a calibrated probability (r96 panel).
    expect(find.textContaining('/100'), findsOneWidget);
    // Not enough reviews yet: no claim of a trained model.
    expect(
      find.textContaining('Ranked by your own forgetting pattern'),
      findsNothing,
    );
  });

  testWidgets('enough reviews train the model and the plan says so', (
    tester,
  ) async {
    final firstCard = await seedDueCard();
    final t0 = DateTime.utc(2026, 1, 1);
    // Twelve distinct cards: samples are per review, so one heavily
    // reviewed card must not satisfy the training minimum alone (r96 panel).
    // Lapses follow difficulty, so the model beats the flat baseline and the
    // chronological holdout accepts it.
    for (var card = firstCard; card < firstCard + 12; card++) {
      if (card > firstCard) {
        await CardRepository(db).insertCard(front: 'Card $card', back: 'A');
      }
      for (var j = 0; j < 6; j++) {
        await db
            .into(db.reviews)
            .insert(
              ReviewsCompanion.insert(
                cardId: card,
                reviewedAt: t0.add(Duration(days: 5 * j, hours: card)),
                rating: j.isEven ? 3 : 1,
                elapsedDays: j == 0 ? 0 : 5,
                scheduledDaysBefore: 5,
                stabilityAfter: 10,
                difficultyAfter: j.isEven ? 2 : 9,
                stateAfter: 'review',
              ),
            );
      }
    }

    await pump(tester);

    expect(
      find.textContaining('Ranked by your own forgetting pattern'),
      findsOneWidget,
    );
    // The trained weights were persisted for the next cold start.
    final stored = await SettingsRepository(db).getJson(revisionModelKey);
    expect(stored, isNotNull);
  });

  testWidgets('an unchanged model and history are not re-validated', (
    tester,
  ) async {
    // Twelve distinct cards: the training minimum counts distinct cards.
    final firstCard = await seedDueCard();
    final t0 = DateTime.utc(2026, 1, 1);
    for (var card = firstCard; card < firstCard + 12; card++) {
      if (card > firstCard) {
        await CardRepository(db).insertCard(front: 'Card $card', back: 'A');
      }
      for (var j = 0; j < 6; j++) {
        await db
            .into(db.reviews)
            .insert(
              ReviewsCompanion.insert(
                cardId: card,
                reviewedAt: t0.add(Duration(days: 5 * j, hours: card)),
                rating: j.isEven ? 3 : 1,
                elapsedDays: j == 0 ? 0 : 5,
                scheduledDaysBefore: 5,
                stabilityAfter: 10,
                difficultyAfter: j.isEven ? 2 : 9,
                stateAfter: 'review',
              ),
            );
      }
    }

    var calls = 0;
    // One instance for both opens: the memo key includes the validator.
    Future<bool> counting(
      List<({List<double> features, bool lapsed})> rows,
    ) async {
      calls++;
      return ForgetRiskModel.beatsBaseline(rows);
    }

    await pump(tester, validator: counting);
    expect(calls, 1);
    // A second open with the same stored model and history reuses the
    // verdict: the 400-epoch holdout fit is not repeated (r99 panel).
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(milliseconds: 1));
    await pump(tester, validator: counting);
    expect(calls, 1);
  });

  testWidgets('a weak-spot drill opens a review session for the chapter', (
    tester,
  ) async {
    final cards = CardRepository(db);
    final now = DateTime.now();
    final id = await cards.insertCard(
      front: 'Weak card',
      back: 'Answer',
      syllabusItemId: 'phy-04-laws-of-motion',
    );
    // A drill only serves already-scheduled, due cards (r89: it must not
    // bypass the daily new-card cap), so seed a review card that is due.
    await (db.update(db.cards)..where((t) => t.id.equals(id))).write(
      CardsCompanion(
        phase: const Value('review'),
        dueAt: Value(now.subtract(const Duration(hours: 1))),
        stability: const Value(1),
        lastReview: Value(now.subtract(const Duration(days: 40))),
      ),
    );
    await pump(tester);

    final drill = find.byKey(
      const ValueKey('planner-drill-phy-04-laws-of-motion'),
    );
    expect(drill, findsOneWidget);
    await tester.ensureVisible(drill);
    await tester.tap(drill);
    await tester.pumpAndSettle();

    expect(find.byType(ReviewScreen), findsOneWidget);

    // Dispose the opened session inside the test: drift schedules a
    // zero-duration timer when the last listener of a query stream goes away,
    // which otherwise surfaces as a pending timer at test end.
    await tester.pumpWidget(const SizedBox());
    // 1 ms, not 0: drift's deferred stream close is a zero-duration timer
    // that a zero-elapse pump does not run.
    await tester.pump(const Duration(milliseconds: 1));
  });

  testWidgets('a scheduled card without a due date is not drilled', (
    tester,
  ) async {
    final cards = CardRepository(db);
    final now = DateTime.now();
    // One due card puts the chapter on the weak-spot list (the drill button
    // only exists there), one review-phase card with no due date must not
    // join it: it is not due (r101 panel).
    final dueId = await cards.insertCard(
      front: 'Due card',
      back: 'Answer',
      syllabusItemId: 'phy-04-laws-of-motion',
    );
    await (db.update(db.cards)..where((t) => t.id.equals(dueId))).write(
      CardsCompanion(
        phase: const Value('review'),
        dueAt: Value(now.subtract(const Duration(hours: 1))),
        stability: const Value(1),
        lastReview: Value(now.subtract(const Duration(days: 40))),
      ),
    );
    final unscheduled = await cards.insertCard(
      front: 'Unscheduled card',
      back: 'Answer',
      syllabusItemId: 'phy-04-laws-of-motion',
    );
    await (db.update(db.cards)..where((t) => t.id.equals(unscheduled))).write(
      CardsCompanion(
        phase: const Value('review'),
        stability: const Value(1),
        lastReview: Value(now.subtract(const Duration(days: 10))),
      ),
    );
    List<int>? drilled;
    await pump(tester, onOpenReview: (context, ids) async => drilled = ids);

    final drill = find.byKey(
      const ValueKey('planner-drill-phy-04-laws-of-motion'),
    );
    expect(drill, findsOneWidget);
    await tester.ensureVisible(drill);
    await tester.tap(drill);
    await tester.pumpAndSettle();

    expect(drilled, <int>[dueId]);
  });

  testWidgets('the drill serves the most overdue cards first', (tester) async {
    final cards = CardRepository(db);
    final now = DateTime.now();
    Future<int> seed(String front, Duration overdue) async {
      final id = await cards.insertCard(
        front: front,
        back: 'Answer',
        syllabusItemId: 'phy-04-laws-of-motion',
      );
      await (db.update(db.cards)..where((t) => t.id.equals(id))).write(
        CardsCompanion(
          phase: const Value('review'),
          dueAt: Value(now.subtract(overdue)),
          stability: const Value(1),
          lastReview: Value(now.subtract(const Duration(days: 40))),
        ),
      );
      return id;
    }

    // The lower id is less overdue: due order must win over id order.
    final recent = await seed('Recently due', const Duration(hours: 1));
    final overdue = await seed('Long overdue', const Duration(days: 3));

    List<int>? served;
    await pump(tester, onOpenReview: (context, ids) async => served = ids);
    final drill = find.byKey(
      const ValueKey('planner-drill-phy-04-laws-of-motion'),
    );
    await tester.ensureVisible(drill);
    await tester.tap(drill);
    await tester.pumpAndSettle();

    expect(served, <int>[overdue, recent]);
  });

  testWidgets('budget chips change the selection and persist it', (
    tester,
  ) async {
    await pump(tester);

    await tester.tap(find.byKey(const ValueKey('planner-budget-60')));
    await tester.pumpAndSettle();

    var chip = tester.widget<ChoiceChip>(
      find.byKey(const ValueKey('planner-budget-60')),
    );
    expect(chip.selected, isTrue);

    // Reopening the planner keeps the choice instead of resetting to 30.
    await pump(tester);
    chip = tester.widget<ChoiceChip>(
      find.byKey(const ValueKey('planner-budget-60')),
    );
    expect(chip.selected, isTrue);
  });

  testWidgets('an empty plan disables Start instead of opening the queue', (
    tester,
  ) async {
    await pump(tester);

    final button = tester.widget<FilledButton>(
      find.byKey(const ValueKey('planner-start')),
    );
    expect(button.onPressed, isNull);
  });

  testWidgets('a non-empty plan enables Start and shows the stop-now recall', (
    tester,
  ) async {
    await seedCards();
    await pump(tester);

    final button = tester.widget<FilledButton>(
      find.byKey(const ValueKey('planner-start')),
    );
    expect(button.onPressed, isNotNull);
    // Either honest line: the remaining-backlog percentage, or the
    // backlog-cleared statement when the plan fits everything.
    expect(
      find.textContaining('expected recall').evaluate().isNotEmpty ||
          find.text('This plan clears the due backlog.').evaluate().isNotEmpty,
      isTrue,
    );
  });

  testWidgets('a chapterless card is labelled Other, not blank', (
    tester,
  ) async {
    final cards = CardRepository(db);
    final now = DateTime.now();
    final id = await cards.insertCard(front: 'Loose card', back: 'Answer');
    await (db.update(db.cards)..where((t) => t.id.equals(id))).write(
      CardsCompanion(
        dueAt: Value(now.add(const Duration(days: 3))),
        stability: const Value(2),
        lastReview: Value(now.subtract(const Duration(days: 5))),
      ),
    );
    await pump(tester);

    expect(find.text('Other'), findsOneWidget);
  });

  testWidgets('a plan longer than the shown list says how many more', (
    tester,
  ) async {
    final cards = CardRepository(db);
    final now = DateTime.now();
    for (var i = 0; i < 9; i++) {
      final id = await cards.insertCard(front: 'Due $i', back: 'Answer');
      await (db.update(db.cards)..where((t) => t.id.equals(id))).write(
        CardsCompanion(
          dueAt: Value(now.subtract(Duration(hours: i + 1))),
          stability: const Value(5),
          lastReview: Value(now.subtract(const Duration(days: 2))),
        ),
      );
    }
    await pump(tester);

    expect(find.textContaining('and 1 more in the plan'), findsOneWidget);
  });
}
