// The expiry path auto-submits exactly once: when the answering clock runs
// out the attempt is saved, the draft is cleared and the result is shown
// (r89 panel: only the pure timer model was covered, not the screen path).

import 'dart:convert';

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:study_companion/core/import/paper_import.dart';
import 'package:study_companion/data/db/app_database.dart';
import 'package:study_companion/data/repositories/study_repository.dart';
import 'package:study_companion/feature/omr/omr_screen.dart';

void main() {
  late AppDatabase db;

  setUp(() {
    db = AppDatabase(NativeDatabase.memory());
  });

  tearDown(() => db.close());

  PaperImport oneQuestionPaper() => const PaperImport(
    paperId: 'expiry-paper',
    sourceLabel: 'Expiry test',
    examConfig: 'neet-2025/26',
    sittingLabel: 'Test',
    durationMin: 1,
    questions: <PaperQuestion>[
      PaperQuestion(
        correctKey: 0,
        syllabusItemId: 'neet-phy-1',
        options: <String>['one', 'two', 'three', 'four'],
      ),
    ],
    marks: Marks.standard,
  );

  testWidgets('expiry auto-submits once, saves the attempt and clears the '
      'draft', (tester) async {
    var now = DateTime.utc(2026, 1, 2, 9);
    final settings = SettingsRepository(db);
    await tester.pumpWidget(
      MaterialApp(
        home: OmrAttemptView(
          paper: oneQuestionPaper(),
          attempts: AttemptRepository(db),
          settings: settings,
          tickInterval: const Duration(milliseconds: 50),
          clock: () => now,
        ),
      ),
    );
    await tester.pump();

    // Answer the question, then let the clock pass the answering duration.
    await tester.tap(find.byKey(const ValueKey('omr-option-0-0')));
    await tester.pump();
    now = now.add(const Duration(minutes: 2));
    await tester.pump(const Duration(milliseconds: 120));
    await tester.pumpAndSettle();

    // Exactly one saved attempt, the result on screen and the draft gone.
    expect(find.byKey(const ValueKey('omr-result')), findsOneWidget);
    final attempts = await db.select(db.attempts).get();
    expect(attempts, hasLength(1));
    expect(await settings.getJson('omr.draft.expiry-paper.full'), isNull);

    // The ticker is stopped: further ticks neither save a second attempt nor
    // rebuild the finished view.
    now = now.add(const Duration(minutes: 5));
    await tester.pump(const Duration(milliseconds: 120));
    expect(await db.select(db.attempts).get(), hasLength(1));

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(milliseconds: 1));
  });

  testWidgets('an expired rescue draft is salvaged, not resumed with a '
      'fresh clock', (tester) async {
    // A failed insert used to leave a clock-less draft behind: the next open
    // rebuilt a FULL timer, so the failed submit became a free pause (r95
    // panel). The rescue copy keeps the clock, and an expired one is graded
    // and re-inserted on reopen.
    var now = DateTime.utc(2026, 1, 2, 9);
    final settings = SettingsRepository(db);
    await db.customStatement(
      'CREATE TRIGGER fail_attempt_insert BEFORE INSERT ON attempts '
      "BEGIN SELECT RAISE(ABORT, 'disk full'); END",
    );
    Future<void> open() async {
      await tester.pumpWidget(
        MaterialApp(
          home: OmrAttemptView(
            paper: oneQuestionPaper(),
            attempts: AttemptRepository(db),
            settings: settings,
            tickInterval: const Duration(milliseconds: 50),
            clock: () => now,
          ),
        ),
      );
      await tester.pump();
    }

    await open();
    now = now.add(const Duration(minutes: 2));
    await tester.pump(const Duration(milliseconds: 120));
    await tester.pumpAndSettle();
    expect(await db.select(db.attempts).get(), isEmpty);
    final rescue = await settings.getJson('omr.draft.expiry-paper.full');
    expect(rescue, isNotNull);
    expect(
      (jsonDecode(rescue!) as Map<String, dynamic>)['remainingMs'],
      isA<int>(),
    );

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(milliseconds: 1));

    // Reopen with the failure gone: no resume prompt, the expired draft is
    // salvaged and the attempt lands in history.
    await db.customStatement('DROP TRIGGER fail_attempt_insert');
    await open();
    await tester.pumpAndSettle();
    expect(find.text('Resume this attempt?'), findsNothing);
    expect(await db.select(db.attempts).get(), hasLength(1));
    expect(await settings.getJson('omr.draft.expiry-paper.full'), isNull);

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(milliseconds: 1));
  });
}
