/// Widget tests for the progress report against an in-memory database.
library;

import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:study_companion/core/theme/app_theme.dart';
import 'package:study_companion/data/db/app_database.dart';
import 'package:study_companion/data/repositories/question_repository.dart';
import 'package:study_companion/data/repositories/study_repository.dart';
import 'package:study_companion/feature/report/progress_report_screen.dart';

Future<void> _pumpReport(
  WidgetTester tester,
  AppDatabase db, {
  double textScale = 1,
  void Function(String chapterId, String title)? onPractise,
}) async {
  await tester.pumpWidget(
    MaterialApp(
      theme: appLightTheme(),
      home: MediaQuery(
        data: MediaQueryData(textScaler: TextScaler.linear(textScale)),
        child: ProgressReportScreen(
          questions: QuestionRepository(db),
          attempts: AttemptRepository(db),
          reviews: ReviewRepository(db, SettingsRepository(db)),
          onPractise: onPractise,
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

Future<void> _unmount(WidgetTester tester) async {
  await tester.pumpWidget(const SizedBox.shrink());
  await tester.pump(const Duration(milliseconds: 1));
}

Future<void> _seedQuestionAttempt(
  AppDatabase db, {
  String? exam,
  String subject = 'PHYSICS',
  String chapterId = 'P-11-02',
  bool correct = true,
  int timeSpentMs = 0,
  DateTime? createdAt,
}) {
  return QuestionRepository(db).insertAttempt(
    QuestionAttemptsCompanion.insert(
      questionId: 'q-1',
      subject: subject,
      chapterId: chapterId,
      type: 'MCQ_SINGLE',
      difficulty: 3,
      correct: correct,
      timeSpentMs: Value(timeSpentMs),
      exam: Value(exam),
      createdAt: createdAt ?? DateTime.utc(2026, 1, 1),
    ),
  );
}

Future<void> _seedMock(
  AppDatabase db, {
  String examConfig = 'neet-2025/26',
  double? rawScore,
  double maxScore = 720,
}) {
  return AttemptRepository(db).insertAttempt(
    examConfig: examConfig,
    sourceLabel: 'Coaching',
    sittingLabel: 'Mock 1',
    kind: 'in-app',
    durationMin: 200,
    startedAt: DateTime.utc(2026, 1, 1),
    finishedAt: rawScore == null ? null : DateTime.utc(2026, 1, 2),
    rawScore: rawScore,
    maxScore: maxScore,
    createdAt: DateTime.utc(2026, 1, 1),
  );
}

String? _text(WidgetTester tester, String key) =>
    tester.widget<Text>(find.byKey(ValueKey(key))).data;

void main() {
  late AppDatabase db;

  setUp(() {
    db = AppDatabase(NativeDatabase.memory());
  });

  tearDown(() async {
    await db.close();
  });

  testWidgets('an empty history says so instead of showing zeroes', (
    tester,
  ) async {
    await _pumpReport(tester, db);

    expect(find.byKey(const ValueKey('progress-report-empty')), findsOneWidget);
    expect(find.text('No exam stats yet'), findsOneWidget);
    // No exam card is invented for an exam with no attempt.
    for (final id in <String>['neet', 'jeeMain', 'jeeAdvanced', 'other']) {
      expect(
        find.byKey(ValueKey('progress-report-exam-$id')),
        findsNothing,
        reason: id,
      );
    }

    await _unmount(tester);
  });

  testWidgets('recorded attempts render one honest card per exam', (
    tester,
  ) async {
    // Tall viewport: all four cards must be built at once.
    tester.view.physicalSize = const Size(800, 2000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    // NEET: 3 practice rows (1 correct) and one scored mock.
    await _seedQuestionAttempt(db, exam: 'NEET', timeSpentMs: 60000);
    await _seedQuestionAttempt(
      db,
      exam: 'NEET',
      subject: 'PHYSICS',
      chapterId: 'P-11-02',
      correct: false,
      timeSpentMs: 120000,
    );
    await _seedQuestionAttempt(
      db,
      exam: 'NEET',
      subject: 'CHEMISTRY',
      chapterId: 'P-11-02',
      correct: false,
    );
    await _seedMock(db, rawScore: 500);
    // JEE Main: a mock only, no practice rows.
    await _seedMock(db, examConfig: 'jee-main', rawScore: 120, maxScore: 300);
    // JEE Advanced: one correct practice answer.
    await _seedQuestionAttempt(db, exam: 'JEE_ADV');
    // No exam tag: must land in Other, never a guessed exam.
    await _seedQuestionAttempt(db, exam: null, correct: false);

    await _pumpReport(tester, db);

    for (final id in <String>['neet', 'jeeMain', 'jeeAdvanced', 'other']) {
      expect(
        find.byKey(ValueKey('progress-report-exam-$id')),
        findsOneWidget,
        reason: id,
      );
    }

    // NEET: 1 of 3 correct = 33%; mean time over the two timed rows only.
    expect(_text(tester, 'progress-report-accuracy-neet'), '33%');
    expect(
      _text(tester, 'progress-report-counts-neet'),
      '3 attempted · 1 correct',
    );
    expect(
      _text(tester, 'progress-report-time-neet'),
      'Average 1m 30s per timed question.',
    );
    expect(
      _text(tester, 'progress-report-subjects-neet'),
      'CHEMISTRY 1 · PHYSICS 1',
    );
    expect(find.text('2 wrong'), findsOneWidget);
    expect(
      _text(tester, 'progress-report-mock-best-neet'),
      'Best 500 / 720 (69%)',
    );

    // JEE Main has only a mock: no accuracy is invented for zero questions.
    expect(
      find.byKey(const ValueKey('progress-report-accuracy-jeeMain')),
      findsNothing,
    );
    expect(_text(tester, 'progress-report-mocks-jeeMain'), '1 mock recorded');
    expect(
      _text(tester, 'progress-report-mock-best-jeeMain'),
      'Best 120 / 300 (40%)',
    );

    expect(_text(tester, 'progress-report-accuracy-jeeAdvanced'), '100%');
    expect(
      find.byKey(const ValueKey('progress-report-mocks-jeeAdvanced')),
      findsNothing,
    );

    // Other is labelled and explained, with its real 0% (one wrong answer).
    expect(_text(tester, 'progress-report-accuracy-other'), '0%');
    expect(
      find.text('Attempts with a missing or unrecognised exam tag.'),
      findsOneWidget,
    );

    await _unmount(tester);
  });

  testWidgets('two scored mocks draw the trend strip', (tester) async {
    await _seedMock(db, rawScore: 300);
    await _seedMock(db, rawScore: 500);
    await _pumpReport(tester, db);

    expect(
      find.byKey(const ValueKey('progress-report-trend-neet')),
      findsOneWidget,
    );
    // 300/720 -> 500/720 is +28 points.
    expect(find.text('Last 2 mocks (+28 pts)'), findsOneWidget);

    await _unmount(tester);
  });

  testWidgets('2x text scale renders the report without overflow', (
    tester,
  ) async {
    // A phone viewport: a wide one hides horizontal overflow (r106 critic).
    tester.view.physicalSize = const Size(411, 891);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await _seedQuestionAttempt(db, exam: 'NEET');
    await _pumpReport(tester, db, textScale: 2);
    expect(tester.takeException(), isNull);
    await _unmount(tester);
  });

  testWidgets('the weekly digest counts only the last seven days', (
    tester,
  ) async {
    final now = DateTime.now();
    final cardId = await CardRepository(db).insertCard(front: 'F', back: 'B');
    await db
        .into(db.reviews)
        .insert(
          ReviewsCompanion.insert(
            cardId: cardId,
            reviewedAt: now.subtract(const Duration(days: 1)),
            rating: 3,
            elapsedDays: 1,
            scheduledDaysBefore: 1,
            stabilityAfter: 2,
            difficultyAfter: 5,
            stateAfter: 'review',
          ),
        );
    // One practice row inside the window, one long before it.
    await _seedQuestionAttempt(
      db,
      createdAt: now.subtract(const Duration(days: 2)),
    );
    await _seedQuestionAttempt(db, createdAt: DateTime.utc(2026, 1, 1));

    await _pumpReport(tester, db);

    expect(
      tester
          .widget<Text>(find.byKey(const ValueKey('progress-digest-counts')))
          .data,
      '1 review · 1 practice question · active on 2 of 7 days',
    );
    expect(find.text('PHYSICS: 100% of 1'), findsOneWidget);

    await _unmount(tester);
  });

  testWidgets('a weakest chapter row opens practice for it', (tester) async {
    const chapterId = 'phy-02-motion-in-a-straight-line';
    await _seedQuestionAttempt(
      db,
      exam: 'NEET',
      chapterId: chapterId,
      correct: false,
    );
    String? tappedId;
    String? tappedTitle;
    await _pumpReport(
      tester,
      db,
      onPractise: (chapterId, title) {
        tappedId = chapterId;
        tappedTitle = title;
      },
    );

    final row = find.byKey(const ValueKey('progress-practise-neet-$chapterId'));
    await tester.scrollUntilVisible(row, 200);
    await tester.tap(row);
    await tester.pumpAndSettle();

    expect(tappedId, chapterId);
    // The title comes from the seed load, which may still be in flight in a
    // widget test; the id fallback is the documented honest behaviour.
    expect(tappedTitle, isNotNull);

    await _unmount(tester);
  });

  testWidgets('the heatmap practises its weakest chapter', (tester) async {
    // Tall surface: the heatmap sits at the end of the lazy list.
    tester.view.physicalSize = const Size(800, 2400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    const chapterId = 'phy-02-motion-in-a-straight-line';
    await _seedQuestionAttempt(
      db,
      exam: 'NEET',
      chapterId: chapterId,
      correct: false,
    );
    // The heatmap reads topic mastery, not raw attempt rows.
    await db
        .into(db.topicStats)
        .insert(
          TopicStatsCompanion.insert(
            topicId: chapterId,
            mastery: const Value(0.2),
            attemptsCount: const Value(2),
            updatedAt: DateTime.now(),
          ),
        );
    String? tappedId;
    await _pumpReport(tester, db, onPractise: (id, _) => tappedId = id);

    final button = find.byKey(const ValueKey('heatmap-practise'));
    await tester.ensureVisible(button);
    await tester.pumpAndSettle();
    await tester.tap(button);
    await tester.pumpAndSettle();

    expect(tappedId, chapterId);
    await _unmount(tester);
  });

  testWidgets('the weakest list expands past three', (tester) async {
    tester.view.physicalSize = const Size(800, 1600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    for (var i = 0; i < 4; i++) {
      await _seedQuestionAttempt(
        db,
        exam: 'NEET',
        chapterId: 'weak-$i',
        correct: false,
      );
    }
    await _pumpReport(tester, db);

    expect(find.text('Show all 4'), findsOneWidget);
    expect(find.text('weak-3'), findsNothing);
    await tester.tap(find.byKey(const ValueKey('progress-weakest-more')));
    await tester.pumpAndSettle();

    expect(find.text('Show fewer'), findsOneWidget);
    expect(find.text('weak-3'), findsOneWidget);
    await _unmount(tester);
  });

  testWidgets('a milestone is persisted only once its chip is built', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(800, 1600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final cardId = await CardRepository(db).insertCard(front: 'F', back: 'B');
    for (var i = 0; i < 100; i++) {
      await db
          .into(db.reviews)
          .insert(
            ReviewsCompanion.insert(
              cardId: cardId,
              reviewedAt: DateTime.now().subtract(Duration(minutes: i)),
              rating: 3,
              elapsedDays: 1,
              scheduledDaysBefore: 1,
              stabilityAfter: 2,
              difficultyAfter: 5,
              stateAfter: 'review',
            ),
          );
    }
    await _pumpReport(tester, db);
    // The chip persists in a post-frame callback, then writes to settings.
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 50)),
    );
    await tester.pumpAndSettle();

    expect(find.byKey(const ValueKey('progress-milestones')), findsOneWidget);
    expect(
      await SettingsRepository(db).getJson('engagement.milestonesShown'),
      contains('hundredReviews'),
    );
    await _unmount(tester);
  });

  testWidgets('an unscored mock is counted but never shown as best', (
    tester,
  ) async {
    await _seedMock(db);
    await _pumpReport(tester, db);

    expect(_text(tester, 'progress-report-mocks-neet'), '1 mock recorded');
    expect(
      _text(tester, 'progress-report-mock-best-neet'),
      'No scored mock yet.',
    );
    expect(find.textContaining('Best '), findsNothing);

    await _unmount(tester);
  });
}
