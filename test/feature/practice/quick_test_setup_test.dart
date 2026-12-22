/// Quick test setup: the form's selections reach the started [QuickTestScreen].
library;

import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:study_companion/core/syllabus/syllabus_seed.dart';
import 'package:study_companion/core/theme/app_theme.dart';
import 'package:study_companion/data/db/app_database.dart';
import 'package:study_companion/data/repositories/question_repository.dart';
import 'package:study_companion/data/repositories/study_repository.dart';
import 'package:study_companion/feature/practice/question_pack_loader.dart';
import 'package:study_companion/feature/practice/quick_test_screen.dart';
import 'package:study_companion/feature/practice/quick_test_setup_screen.dart';

Future<SyllabusSeed> _realSeed() async =>
    SyllabusSeed.parse(File('assets/syllabus_seed.json').readAsStringSync());

void main() {
  late AppDatabase db;

  setUp(() => db = AppDatabase(NativeDatabase.memory()));
  tearDown(() => db.close());

  Future<void> pumpSetup(
    WidgetTester tester, {
    DateTime Function()? now,
    double textScale = 1,
  }) async {
    final questions = QuestionRepository(db);
    await tester.pumpWidget(
      MaterialApp(
        theme: appLightTheme(),
        home: Builder(
          builder: (context) => MediaQuery(
            data: MediaQuery.of(context)
                .copyWith(textScaler: TextScaler.linear(textScale)),
            child: QuickTestSetupScreen(
              questions: questions,
              // No pack paths: the started test reads the empty bank instead
              // of the real 38 MB assets.
              loader: QuestionPackLoader(
                repository: questions,
                assetPaths: const <String>[],
              ),
              settings: SettingsRepository(db),
              seedLoader: _realSeed,
              now: now,
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  testWidgets('the setup form at 2x text scale does not overflow', (
    tester,
  ) async {
    // A phone width with the WCAG 1.4.4 200% scale: the segmented rows are
    // the ones that cannot wrap (r96 panel).
    tester.view.physicalSize = const Size(411, 891);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await pumpSetup(tester, textScale: 2);
    expect(tester.takeException(), isNull);
  });

  testWidgets('selections configure the started quick test', (tester) async {
    final fixed = DateTime(2026, 5, 4, 12);
    await pumpSetup(tester, now: () => fixed);

    await tester.tap(find.text('30'));
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('quick-setup-exam-JEE_MAIN')));
    await tester.pump();
    await tester.tap(find.text('30 min'));
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('quick-setup-difficulty-Hard')));
    await tester.pump();

    // The form is taller than the viewport: the lazy list has not built
    // the Start button yet, so scroll to it (ensureVisible needs an element).
    await tester.scrollUntilVisible(
      find.byKey(const ValueKey('quick-setup-start')),
      100,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.tap(find.byKey(const ValueKey('quick-setup-start')));
    // Two pumps: the push, then the route transition. pumpAndSettle would
    // chase the countdown ticker.
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));

    final screen = tester.widget<QuickTestScreen>(find.byType(QuickTestScreen));
    expect(screen.questionCount, 30);
    expect(screen.duration, const Duration(minutes: 30));
    expect(screen.examFilter, 'JEE_MAIN');
    expect(screen.difficulties, <int>{4, 5});
    expect(screen.chapterIds, isNull);
    expect(screen.sessionSeed, fixed.millisecondsSinceEpoch & 0x7fffffff);

    await _disposeStartedTest(tester);
  });

  testWidgets('a subject chip starts a section test over its chapters', (
    tester,
  ) async {
    await pumpSetup(tester);
    final seed = await _realSeed();
    final physics = {
      for (final item in seed.items)
        if (item.subject == 'Physics') item.id,
    };
    expect(physics, isNotEmpty);

    final chip = find.byKey(const ValueKey('quick-setup-subject-Physics'));
    await tester.ensureVisible(chip);
    await tester.tap(chip);
    await tester.pump();
    // The form is taller than the viewport: the lazy list has not built
    // the Start button yet, so scroll to it (ensureVisible needs an element).
    await tester.scrollUntilVisible(
      find.byKey(const ValueKey('quick-setup-start')),
      100,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.tap(find.byKey(const ValueKey('quick-setup-start')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));

    final screen = tester.widget<QuickTestScreen>(find.byType(QuickTestScreen));
    // A section test: exactly the subject's chapters, nothing else.
    expect(screen.chapterIds, physics);

    await _disposeStartedTest(tester);
  });

  testWidgets('untimed starts a sitting with no time limit', (tester) async {
    await pumpSetup(tester);

    await tester.tap(find.byKey(const ValueKey('quick-setup-untimed')));
    await tester.pump();
    // The form is taller than the viewport: the lazy list has not built
    // the Start button yet, so scroll to it (ensureVisible needs an element).
    await tester.scrollUntilVisible(
      find.byKey(const ValueKey('quick-setup-start')),
      100,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.tap(find.byKey(const ValueKey('quick-setup-start')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));

    final screen = tester.widget<QuickTestScreen>(find.byType(QuickTestScreen));
    expect(screen.duration, Duration.zero);
    // The label says so instead of a red 00:00 ...
    expect(find.text('Untimed'), findsOneWidget);
    // ... and no ticker runs: the first tick used to auto-submit the test
    // one second in (r97 panel).
    await tester.pump(const Duration(seconds: 3));
    expect(find.byKey(const ValueKey('quick-test-results')), findsNothing);

    await _disposeStartedTest(tester);
  });

  testWidgets('the chapter picker narrows the test', (tester) async {
    await pumpSetup(tester);

    // scrollUntilVisible stops as soon as the widget exists (it may still
    // be off-screen in the cache area), so drag the form up first and only
    // then ensure the button is really visible before tapping.
    await tester.drag(find.byType(Scrollable).first, const Offset(0, -400));
    await tester.pumpAndSettle();
    await tester.ensureVisible(
      find.byKey(const ValueKey('quick-setup-chapters')),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('quick-setup-chapters')));
    await tester.pumpAndSettle();
    await tester.enterText(
      find.byKey(const ValueKey('chapter-picker-search')),
      'Units and Measurements',
    );
    await tester.pump();
    await tester.tap(find.byType(CheckboxListTile).first);
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('chapter-picker-done')));
    await tester.pumpAndSettle();

    expect(find.text('1 chapter selected'), findsOneWidget);

    // The form is taller than the viewport: the lazy list has not built
    // the Start button yet, so scroll to it (ensureVisible needs an element).
    await tester.scrollUntilVisible(
      find.byKey(const ValueKey('quick-setup-start')),
      100,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.tap(find.byKey(const ValueKey('quick-setup-start')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    final screen = tester.widget<QuickTestScreen>(find.byType(QuickTestScreen));
    expect(screen.chapterIds, hasLength(1));

    await _disposeStartedTest(tester);
  });
}

/// Tears the started test down inside the test body: its countdown ticker and
/// drift stream closes (zero-duration timers) would otherwise be reported as
/// pending timers.
Future<void> _disposeStartedTest(WidgetTester tester) async {
  await tester.pumpWidget(const SizedBox());
  // 1 ms, not 0: drift's deferred stream close is a zero-duration timer that
  // a zero-elapse pump does not run.
  await tester.pump(const Duration(milliseconds: 1));
}
