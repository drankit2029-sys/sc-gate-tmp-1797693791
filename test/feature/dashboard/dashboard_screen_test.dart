/// Dashboard aggregate tests: pure streak definition plus a widget test over
/// an in-memory database seeded with cards, reviews and syllabus progress.
library;

import 'dart:async';
import 'dart:io';

import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:study_companion/core/syllabus/syllabus_seed.dart';
import 'package:study_companion/data/db/app_database.dart';
import 'package:study_companion/data/repositories/question_repository.dart';
import 'package:study_companion/data/repositories/study_repository.dart';
import 'package:study_companion/feature/coach/exam_profile.dart';
import 'package:study_companion/feature/common/feature_metrics.dart';
import 'package:study_companion/feature/blocker/blocker_service.dart';
import 'package:study_companion/feature/dashboard/dashboard_screen.dart';
import 'package:study_companion/feature/omr/omr_screen.dart';
import 'package:study_companion/feature/report/progress_report_screen.dart';
import 'package:study_companion/core/theme/app_theme.dart';

Future<SyllabusSeed> _realSeed() async =>
    SyllabusSeed.parse(File('assets/syllabus_seed.json').readAsStringSync());

Future<int> _insertCard(
  AppDatabase db, {
  String? cause,
  DateTime? dueAt,
  String cardType = 'mistake',
}) {
  final when = DateTime(2026, 1, 1);
  return db
      .into(db.cards)
      .insert(
        CardsCompanion.insert(
          front: 'Front',
          back: '',
          cardType: cardType,
          cause: Value(cause),
          dueAt: Value(dueAt),
          createdAt: when,
          updatedAt: when,
        ),
      );
}

Future<void> _insertReview(AppDatabase db, int cardId, DateTime reviewedAt) {
  return db
      .into(db.reviews)
      .insert(
        ReviewsCompanion.insert(
          cardId: cardId,
          reviewedAt: reviewedAt.toUtc(),
          rating: 3,
          elapsedDays: 0,
          scheduledDaysBefore: 0,
          stabilityAfter: 1,
          difficultyAfter: 5,
          stateAfter: '{}',
        ),
      );
}

Future<void> _pumpDashboard(
  WidgetTester tester,
  AppDatabase db, {
  VoidCallback? onStartReview,
  VoidCallback? onAddMistake,
  VoidCallback? onOpenSyllabus,
  QuestionRepository? questions,
  ThemeData? theme,
  double textScale = 1,
  BlockerApi? blocker,
}) async {
  await tester.pumpWidget(
    MaterialApp(
      theme: theme ?? ThemeData(useMaterial3: true),
      home: MediaQuery(
        data: MediaQueryData(textScaler: TextScaler.linear(textScale)),
        child: DashboardScreen(
          reviews: ReviewRepository(db, SettingsRepository(db)),
          attempts: AttemptRepository(db),
          settings: SettingsRepository(db),
          cards: CardRepository(db),
          progress: ProgressRepository(db),
          questions: questions,
          onStartReview: onStartReview,
          onAddMistake: onAddMistake,
          onOpenSyllabus: onOpenSyllabus,
          blocker: blocker,
          loadSeed: _realSeed,
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

/// A blocker channel that answers from memory: no platform channel runs in
/// a widget test.
class _FakeBlocker implements BlockerApi {
  _FakeBlocker({this.running = false, this.startedAt});

  bool running;
  DateTime? startedAt;
  final StreamController<BlockerEvent> _events =
      StreamController<BlockerEvent>.broadcast();

  @override
  Future<bool> hasUsageAccess() async => true;

  @override
  Future<bool> openUsageAccessSettings() async => true;

  @override
  Future<bool> hasOverlayPermission() async => true;

  @override
  Future<bool> openOverlaySettings() async => true;

  @override
  Future<bool> startBlocker({
    required List<String> blockedPackages,
    required Duration unlockMinutes,
    bool requestNotificationPermission = true,
  }) async {
    running = true;
    return true;
  }

  @override
  Future<bool> stopBlocker() async {
    running = false;
    return true;
  }

  @override
  Future<bool> clearBlockerData() async {
    running = false;
    return true;
  }

  @override
  Future<bool> hasNotificationPermission() async => true;

  @override
  Future<bool> wasNotificationPermissionAsked() async => true;

  @override
  Future<bool> openNotificationSettings() async => true;

  @override
  Future<bool> grantUnlock(Duration duration) async => true;

  @override
  Future<DateTime?> unlockUntil() async => null;

  @override
  Future<DateTime?> sessionStartedAt() async => running ? startedAt : null;

  @override
  Future<bool> isBlockerRunning() async => running;

  @override
  Stream<BlockerEvent> get events => _events.stream;

  @override
  void dispose() {
    unawaited(_events.close());
  }
}

Future<void> _unmount(WidgetTester tester) async {
  await tester.pumpWidget(const SizedBox.shrink());
  await tester.pump(const Duration(milliseconds: 1));
}

void main() {
  test('streak counts consecutive days ending today or yesterday', () {
    final now = DateTime(2026, 3, 10, 9);

    expect(studyStreakDays(const <DateTime>[], now: now), 0);
    // Only two days ago: the chain already broke.
    expect(studyStreakDays([DateTime(2026, 3, 8, 23, 59)], now: now), 0);
    // Nothing today yet: the run ending yesterday still counts.
    expect(
      studyStreakDays([
        DateTime(2026, 3, 9, 20),
        DateTime(2026, 3, 8, 1),
      ], now: now),
      2,
    );
    // Same-day duplicates collapse; today extends the run to 3.
    expect(
      studyStreakDays([
        DateTime(2026, 3, 10, 0, 5),
        DateTime(2026, 3, 9, 20),
        DateTime(2026, 3, 8, 1),
        DateTime(2026, 3, 8, 22),
      ], now: now),
      3,
    );
  });

  group('DashboardScreen', () {
    late AppDatabase db;

    setUp(() {
      db = AppDatabase(NativeDatabase.memory());
    });

    testWidgets('the consistency strip counts study days over five weeks', (
      tester,
    ) async {
      // Tall surface: the strip sits below the fold on a phone height and a
      // lazy ListView never builds it then.
      tester.view.physicalSize = const Size(800, 2000);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final now = DateTime.now();
      final today = DateTime(now.year, now.month, now.day, 12);
      final cardId = await _insertCard(db);
      await _insertReview(db, cardId, today);
      await _insertReview(db, cardId, today.subtract(const Duration(days: 1)));
      await _pumpDashboard(tester, db);

      expect(
        find.byKey(const ValueKey('dashboard-consistency')),
        findsOneWidget,
      );
      expect(find.text('2 study days in the last five weeks'), findsOneWidget);
      // Five weeks, one square per day, all laid out.
      for (var i = 0; i < 35; i++) {
        expect(find.byKey(ValueKey('consistency-day-$i')), findsOneWidget);
      }
      // The four fills differ only by colour: the scale is labelled and the
      // band counts are spoken (r106 critic).
      expect(find.text('Less'), findsOneWidget);
      expect(find.text('More'), findsOneWidget);
      final consistency = tester.widget<Semantics>(
        find.byKey(const ValueKey('dashboard-consistency')),
      );
      expect(
        consistency.properties.label,
        contains('2 with 1-2 activities, 0 with 3-9, 0 with 10 or more'),
      );

      await _unmount(tester);
    });

    testWidgets('a running focus block shows a banner with a Stop route', (
      tester,
    ) async {
      final blocker = _FakeBlocker(
        running: true,
        startedAt: DateTime.now().subtract(const Duration(minutes: 12)),
      );
      await _pumpDashboard(tester, db, blocker: blocker);

      expect(
        find.byKey(const ValueKey('dashboard-focus-running')),
        findsOneWidget,
      );
      expect(find.text('Focus running · 12 min'), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('dashboard-focus-stop')));
      await tester.pumpAndSettle();
      await tester.tap(
        find.byKey(const ValueKey('dashboard-focus-stop-confirm')),
      );
      await tester.pumpAndSettle();

      expect(blocker.running, isFalse);
      expect(
        find.byKey(const ValueKey('dashboard-focus-running')),
        findsNothing,
      );

      await _unmount(tester);
      blocker.dispose();
    });

    tearDown(() => db.close());

    testWidgets('a block stopped outside the app clears on resume', (
      tester,
    ) async {
      final blocker = _FakeBlocker(
        running: true,
        startedAt: DateTime.now().subtract(const Duration(minutes: 5)),
      );
      await _pumpDashboard(tester, db, blocker: blocker);
      expect(
        find.byKey(const ValueKey('dashboard-focus-running')),
        findsOneWidget,
      );

      // Stopped from the notification shade: the native side emits no
      // event, so only a resume re-read can notice (r106 critic).
      blocker.running = false;
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pumpAndSettle();

      expect(
        find.byKey(const ValueKey('dashboard-focus-running')),
        findsNothing,
      );
      await _unmount(tester);
      blocker.dispose();
    });

    testWidgets('never-reviewed cards are named under the due count', (
      tester,
    ) async {
      await _insertCard(db, cardType: 'custom');
      await _pumpDashboard(tester, db);

      // A new card has no due date, so the literal count is 0 - the footnote
      // must say why instead of leaving "Due today 0" unexplained (round 24).
      expect(
        tester
            .widget<Text>(find.byKey(const ValueKey('dashboard-due-count')))
            .data,
        '0',
      );
      expect(find.textContaining('1 new card waiting'), findsOneWidget);

      await _unmount(tester);
    });

    testWidgets('the new-card note names the review batch size', (
      tester,
    ) async {
      for (var i = 0; i < CardRepository.newCardLimit + 1; i++) {
        await _insertCard(db, cardType: 'custom');
      }
      await _pumpDashboard(tester, db);

      // Review serves new cards in batches; the dashboard must not promise
      // more at once than the queue shows (round 27 panel).
      expect(
        find.textContaining(
          '${CardRepository.newCardLimit} new cards in the next batch, '
          '1 more queued',
        ),
        findsOneWidget,
      );

      await _unmount(tester);
    });

    testWidgets('aggregates due cards, causes, streak and syllabus percent', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(800, 2000);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final now = DateTime.now();
      DateTime day(int offset) =>
          DateTime(now.year, now.month, now.day - offset, 12);

      final dueId = await _insertCard(db, cause: 'A', dueAt: day(1));
      final secondAId = await _insertCard(db, cause: 'A');
      await _insertCard(db, cause: 'R');
      await _insertCard(db, cardType: 'custom');
      await _insertReview(db, dueId, day(0));
      await _insertReview(db, secondAId, day(1));
      await _insertReview(db, dueId, day(2));

      final progress = ProgressRepository(db);
      await progress.setStage('phy-01-units-and-measurements', 6);
      await progress.setStage('phy-02-motion-in-a-straight-line', 3);

      var reviewTaps = 0;
      var mistakeTaps = 0;
      var syllabusTaps = 0;
      await _pumpDashboard(
        tester,
        db,
        onStartReview: () => reviewTaps++,
        onAddMistake: () => mistakeTaps++,
        onOpenSyllabus: () => syllabusTaps++,
      );

      expect(
        tester
            .widget<Text>(find.byKey(const ValueKey('dashboard-due-count')))
            .data,
        '1',
      );
      // Header and chips describe the same set: A 2 + R 1 = 3 with a cause of
      // the 4 cards (the custom card has none).
      expect(find.text('3 of 4 with a cause'), findsOneWidget);
      expect(find.text('A 2'), findsOneWidget);
      expect(find.text('R 1'), findsOneWidget);
      expect(find.text('W 0'), findsOneWidget);
      expect(
        tester
            .widget<Text>(find.byKey(const ValueKey('dashboard-streak')))
            .data,
        '3',
      );
      // The ring measures the daily goal, not the backlog share: one review
      // today against the default 20 is 5% (completed + due used to read
      // 50%) - r99 panel.
      expect(
        tester
            .widget<Text>(find.byKey(const ValueKey('dashboard-today-percent')))
            .data,
        '5%',
      );
      expect(find.text('1 / 20 questions'), findsOneWidget);
      // Scoped to the student's exam track (the default is NEET): a NEET
      // student's completion is measured over the items NEET studies, not
      // all 119 (r104 panel).
      final neetTotal = (await _realSeed()).itemsForExam('NEET').length;
      expect(
        tester
            .widget<Text>(
              find.byKey(const ValueKey('dashboard-syllabus-percent')),
            )
            .data,
        '${(100 / neetTotal).round()}%',
      );
      expect(find.textContaining('1/$neetTotal'), findsOneWidget);

      // Quick actions share the page grid: full width inside the 16px margin.
      final listWidth = tester.getSize(find.byType(ListView)).width;
      for (final key in <String>[
        'dashboard-action-review',
        'dashboard-action-mistake',
        'dashboard-action-omr',
        'dashboard-action-syllabus',
      ]) {
        expect(
          tester.getSize(find.byKey(ValueKey(key))).width,
          listWidth - 32,
          reason: key,
        );
      }

      // One primary action: Start review is accent-filled, Add mistake is the
      // secondary outlined action, 8px below it. Navigation stays outlined.
      final scheme = Theme.of(
        tester.element(find.byKey(const ValueKey('dashboard-action-review'))),
      ).colorScheme;
      Material actionSurface(String key) => tester.widget<Material>(
        find
            .descendant(
              of: find.byKey(ValueKey(key)),
              matching: find.byType(Material),
            )
            .first,
      );
      expect(actionSurface('dashboard-action-review').color, scheme.primary);
      expect(
        tester.widget(find.byKey(const ValueKey('dashboard-action-mistake'))),
        isA<OutlinedButton>(),
      );
      final mistakeTop = tester.getTopLeft(
        find.byKey(const ValueKey('dashboard-action-mistake')),
      );
      final reviewBottom = tester.getBottomLeft(
        find.byKey(const ValueKey('dashboard-action-review')),
      );
      expect(mistakeTop.dy - reviewBottom.dy, 8);

      // The stacked quick actions can extend below the 600px test viewport;
      // scroll each one into view before tapping.
      Future<void> tapAction(String key) async {
        final finder = find.byKey(ValueKey(key));
        await tester.ensureVisible(finder);
        await tester.pump();
        await tester.tap(finder);
      }

      await tapAction('dashboard-action-review');
      await tapAction('dashboard-action-mistake');
      await tapAction('dashboard-action-syllabus');
      await tester.pump();
      expect(reviewTaps, 1);
      expect(mistakeTaps, 1);
      expect(syllabusTaps, 1);

      // OMR practice is a pushed route on the OmrScreen contract.
      await tapAction('dashboard-action-omr');
      await tester.pumpAndSettle();
      expect(find.byType(OmrScreen), findsOneWidget);
      await tester.pageBack();
      await tester.pumpAndSettle();

      await _unmount(tester);
    });

    testWidgets('renders at 200% text without overflow', (tester) async {
      tester.view.physicalSize = const Size(411, 891);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      await _insertCard(db, cause: 'SILLY', dueAt: DateTime(2025, 12, 1));
      await _pumpDashboard(tester, db, textScale: 2);
      // A RenderFlex overflow reports through FlutterError.onError and fails
      // the test on its own; this asserts the screen really built.
      expect(find.byType(DashboardScreen), findsOneWidget);
      expect(tester.takeException(), isNull);

      await _unmount(tester);
    });

    testWidgets('metric cards keep the pageGap rhythm', (tester) async {
      tester.view.physicalSize = const Size(800, 2000);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      await _insertCard(db, cause: 'A');
      // The app theme has zero card margin, so the measured gap is exactly the
      // SizedBox rhythm (round-46 golden page bands y138-153 / y244-259 /
      // y440-455 between the 2 px card sides).
      await _pumpDashboard(
        tester,
        db,
        theme: appLightTheme(),
        onStartReview: () {},
      );

      final cards = find.byType(Card);
      // Exam target (no date yet), Due today, Today goal, Coach plan,
      // Streak, consistency strip, Cause breakdown, Syllabus completion.
      expect(cards, findsNWidgets(8));
      for (var i = 1; i < 8; i++) {
        final above = tester.getRect(cards.at(i - 1));
        final below = tester.getRect(cards.at(i));
        expect(
          below.top - above.bottom,
          FeatureMetrics.pageGap,
          reason: 'gap above metric card $i',
        );
      }
      // The section heading takes the 24 px section gap after the last
      // metric card (the syllabus card - the list grew by the first-run
      // card, so index 5 is no longer last), then the actions stack on the
      // 8 px control gap.
      final title = tester.getRect(find.text('Quick actions'));
      expect(
        title.top - tester.getRect(cards.last).bottom,
        FeatureMetrics.sectionGap,
      );
      expect(
        tester
                .getRect(find.byKey(const ValueKey('dashboard-action-review')))
                .top -
            title.bottom,
        FeatureMetrics.controlGap,
      );

      // Round-59: the metric leading icons use an explicit onSurface token,
      // not material_ui's package default (#212122 light / #FFFFFF dark).
      final scheme = Theme.of(tester.element(cards.first)).colorScheme;
      for (final icon in <IconData>[
        Icons.schedule,
        Icons.local_fire_department_outlined,
        Icons.category_outlined,
        Icons.menu_book_outlined,
      ]) {
        final finder = find.descendant(
          of: find.byType(Card),
          matching: find.byIcon(icon),
        );
        expect(finder, findsOneWidget, reason: '$icon');
        // Effective painted colour: the icon's own color if set, else the
        // ambient IconTheme (the dashboard wraps its icons in onSurface).
        final effectiveColor =
            tester.widget<Icon>(finder).color ??
            IconTheme.of(tester.element(finder)).color;
        expect(effectiveColor, scheme.onSurface, reason: '$icon');
      }

      await _unmount(tester);
    });

    testWidgets('coach card shows the countdown and the next action', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(800, 2000);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final now = DateTime.now();
      final examDate = DateTime(now.year, now.month, now.day + 30);
      await saveExamProfile(
        SettingsRepository(db),
        ExamProfile(track: ExamTrack.jeeMain, examDate: examDate),
      );
      await _insertCard(db, dueAt: DateTime(now.year, now.month, now.day - 1));
      var reviewTaps = 0;
      await _pumpDashboard(tester, db, onStartReview: () => reviewTaps++);

      expect(find.text('Exam on ${encodeExamDate(examDate)}'), findsOneWidget);
      expect(find.text('30 days to JEE Main'), findsOneWidget);
      expect(find.text('Clear 1 due review'), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('coach-review')));
      expect(reviewTaps, 1);

      // Picking another exam persists it and updates the countdown.
      await tester.tap(find.byKey(const ValueKey('coach-track')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('coach-track-jeeAdvanced')));
      await tester.pumpAndSettle();
      // The save's setState lands in a microtask after the menu settles.
      await tester.pump();
      expect(find.text('30 days to JEE Advanced'), findsOneWidget);
      expect(
        (await loadExamProfile(SettingsRepository(db))).track,
        ExamTrack.jeeAdvanced,
      );

      await _unmount(tester);
    });

    testWidgets('the daily goal is editable from the coach card', (
      tester,
    ) async {
      // Tall surface: the coach card sits below the first-run card in the
      // lazy list (r100).
      tester.view.physicalSize = const Size(800, 2400);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      await _pumpDashboard(tester, db);
      expect(find.text('Daily goal: 20 questions'), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('coach-goal')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('coach-goal-30')));
      await tester.pumpAndSettle();
      // The save's setState lands in a microtask after the menu settles.
      await tester.pump();

      expect(find.text('Daily goal: 30 questions'), findsOneWidget);
      // The Today ring reads the same profile copy: a card-local save left
      // its denominator at the old goal (round-4 critic).
      expect(find.text('0 / 30 questions'), findsOneWidget);
      expect(
        (await loadExamProfile(SettingsRepository(db))).dailyQuestionGoal,
        30,
      );

      await _unmount(tester);
    });

    testWidgets('cause chips sit on the card plane with the AA label role', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(800, 2000);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      await _insertCard(db, cause: 'A');
      await _pumpDashboard(tester, db);

      final chip = find.byKey(const ValueKey('dashboard-cause-A'));
      expect(chip, findsOneWidget);
      final scheme = Theme.of(tester.element(chip)).colorScheme;
      // RawChip's Material otherwise falls back to canvasColor (the page), so
      // a chip nested in a card read as a hole in it. It must use the card
      // tone, with the theme side as its boundary, and the AA label role.
      final chipWidget = tester.widget<Chip>(chip);
      expect(chipWidget.backgroundColor, scheme.surfaceContainerLow);
      expect(chipWidget.labelStyle?.color, scheme.onSurfaceVariant);

      // Equal cells: the five chips are one set, so their outer boxes must be
      // identical (text-hugging widths jittered 57/55/59/55/55).
      final widths = <double>{
        for (final code in <String>['A', 'R', 'W', 'S', 'T'])
          tester.getSize(find.byKey(ValueKey('dashboard-cause-$code'))).width,
      };
      expect(widths, hasLength(1), reason: 'cause chip widths: $widths');

      await _unmount(tester);
    });

    testWidgets('five equal cause cells fit one row at the 411 width', (
      tester,
    ) async {
      // 411 wide is the point; tall so the cause card is built in the lazy
      // list below the first-run card (r100).
      tester.view.physicalSize = const Size(411, 2400);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      await _insertCard(db, cause: 'A');
      // The shipped theme: zero card margin, so the card box is the 379 px
      // column and the content is 379 - 2*16 = 347.
      await _pumpDashboard(tester, db, theme: appLightTheme());

      final rects = <Rect>[
        for (final code in <String>['A', 'R', 'W', 'S', 'T'])
          tester.getRect(find.byKey(ValueKey('dashboard-cause-$code'))),
      ];
      // Equal cells (r34) on one row: the 4 px Wrap spacing is box-to-box
      // (the 8 px fill-to-fill gap is 4 + the 2 px side on each neighbour).
      expect(rects.map((r) => r.top).toSet(), hasLength(1));
      expect(rects.map((r) => r.width).toSet(), hasLength(1));
      for (var i = 1; i < rects.length; i++) {
        expect(rects[i].left - rects[i - 1].right, 4);
      }
      // The set fits the card's 347 px content (5 * 64 + 4 * 4 = 336), so the
      // fifth chip no longer wraps to a second row.
      final card = tester.getRect(
        find
            .ancestor(
              of: find.byKey(const ValueKey('dashboard-cause-A')),
              matching: find.byType(Card),
            )
            .first,
      );
      expect(5 * rects.first.width + 4 * 4, lessThanOrEqualTo(card.width - 32));

      await _unmount(tester);
    });

    testWidgets('cause header count ends on the card content rail', (
      tester,
    ) async {
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      await _insertCard(db, cause: 'A');

      // Round-59: the header used to leave the count 47 px short of the rail
      // (ink ended x331 against the x378 content edge at 411). The narrow
      // width forces both header texts to ellipsise, so this also pins the
      // r50 hardening: no overflow, and the count still ends on the rail.
      for (final width in <double>[411, 240]) {
        tester.view.physicalSize = Size(width, 891);
        await _pumpDashboard(tester, db, theme: appLightTheme());

        final count = find.byKey(const ValueKey('dashboard-card-total'));
        // The coach card pushed this below the fold at these heights.
        await tester.scrollUntilVisible(
          count,
          200,
          scrollable: find.byType(Scrollable).first,
        );
        await tester.pump();
        final card = tester.getRect(
          find.ancestor(of: count, matching: find.byType(Card)).first,
        );
        expect(
          tester.getRect(count).right,
          closeTo(card.right - FeatureMetrics.cardPadding, 0.01),
          reason: 'count right edge is the content rail at width $width',
        );
        for (final text in <Finder>[find.text('Cards by cause'), count]) {
          final widget = tester.widget<Text>(text);
          expect(widget.maxLines, 1, reason: 'one line at width $width');
          expect(
            widget.overflow,
            TextOverflow.ellipsis,
            reason: 'ellipsis, not overflow, at width $width',
          );
        }

        await _unmount(tester);
      }
    });

    testWidgets('the progress report action opens the report', (tester) async {
      tester.view.physicalSize = const Size(800, 2000);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      await _pumpDashboard(tester, db, questions: QuestionRepository(db));

      final action = find.byKey(const ValueKey('dashboard-action-report'));
      expect(action, findsOneWidget);
      await tester.ensureVisible(action);
      await tester.pump();
      await tester.tap(action);
      await tester.pumpAndSettle();

      expect(find.byType(ProgressReportScreen), findsOneWidget);

      await _unmount(tester);
    });

    testWidgets('due card names the earliest next due', (tester) async {
      final now = DateTime.now();
      // Anchored at midday: the label counts CALENDAR days, so a due time
      // two hours after now was the next day's date whenever the test ran
      // near midnight ("in 4 days" - a real gate flake, r100).
      final base = DateTime(now.year, now.month, now.day, 12);
      // Two future cards; the nearer one must win.
      await _insertCard(db, dueAt: base.add(const Duration(days: 5)));
      await _insertCard(db, dueAt: base.add(const Duration(days: 3, hours: 2)));

      await _pumpDashboard(tester, db);

      final next = tester.widget<Text>(
        find.byKey(const ValueKey('dashboard-next-due')),
      );
      expect(next.data, contains('Next review'));
      expect(next.data, contains('in 3 days'));

      await _unmount(tester);
    });

    testWidgets('first run sets the exam target and then disappears', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(800, 2400);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      await _pumpDashboard(tester, db);

      expect(
        find.byKey(const ValueKey('dashboard-exam-setup')),
        findsOneWidget,
      );
      // The track saves at once.
      await tester.tap(find.byKey(const ValueKey('exam-setup-jeeMain')));
      await tester.pumpAndSettle();
      expect(
        (await loadExamProfile(SettingsRepository(db))).track,
        ExamTrack.jeeMain,
      );

      // The date is the gate: with one set the card is gone.
      await tester.tap(find.byKey(const ValueKey('exam-setup-date')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('OK'));
      await tester.pumpAndSettle();

      expect(find.byKey(const ValueKey('dashboard-exam-setup')), findsNothing);
      expect(
        (await loadExamProfile(SettingsRepository(db))).examDate,
        isNotNull,
      );
      await _unmount(tester);
    });
  });
}
