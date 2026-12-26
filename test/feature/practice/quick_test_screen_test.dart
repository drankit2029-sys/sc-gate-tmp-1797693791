/// Widget tests for the timed quick test.
library;

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:study_companion/core/theme/app_theme.dart';
import 'package:study_companion/data/db/app_database.dart';
import 'package:study_companion/core/question/question.dart';
import 'package:study_companion/data/repositories/question_repository.dart';
import 'package:study_companion/data/repositories/study_repository.dart';
import 'package:study_companion/feature/practice/question_pack_loader.dart';
import 'package:study_companion/feature/practice/quick_test_draft.dart';
import 'package:study_companion/feature/practice/quick_test_screen.dart';

import 'practice_fixtures.dart';

const String _twoQuestionPack = '''
{"pack_id":"qt1","version":1,"questions":[
{"id":"qt_mcq_1","exam":"JEE_MAIN","examMask":3,"subject":"PHYSICS",
 "chapterId":"P-11-02","type":"MCQ_SINGLE","difficulty":2,
 "stemJson":{"text":"The SI unit of force is:"},
 "optionsJson":[{"key":"A","text":"newton"},{"key":"B","text":"joule"},
   {"key":"C","text":"watt"},{"key":"D","text":"pascal"}],
 "answerJson":{"correct":"A"},"solutionJson":{"steps":["newton"]},
 "explanation":"Newton is the SI unit of force.","tagsJson":[],"source":"original"},
{"id":"qt_mcq_2","exam":"JEE_MAIN","examMask":3,"subject":"CHEMISTRY",
 "chapterId":"C-11-P01","type":"MCQ_SINGLE","difficulty":3,
 "stemJson":{"text":"Avogadro number is approximately:"},
 "optionsJson":[{"key":"A","text":"6.022e23"},{"key":"B","text":"6.022e20"},
   {"key":"C","text":"3.14e23"},{"key":"D","text":"9.8e23"}],
 "answerJson":{"correct":"A"},"solutionJson":{"steps":["NA"]},
 "tagsJson":[],"source":"original"}
]}
''';

const String _multiPack = '''
{"pack_id":"qt2","version":1,"questions":[
{"id":"qt_multi_1","exam":"JEE_MAIN","examMask":3,"subject":"PHYSICS",
 "chapterId":"P-11-02","type":"MCQ_MULTI","difficulty":2,
 "stemJson":{"text":"Which of these are SI base units?"},
 "optionsJson":[{"key":"A","text":"metre"},{"key":"B","text":"newton"},
   {"key":"C","text":"second"},{"key":"D","text":"joule"}],
 "answerJson":{"correct":["A","C"]},
 "solutionJson":{"steps":["metre and second are base units"]},
 "explanation":"Newton and joule are derived units.","tagsJson":[],"source":"original"}
]}
''';

// JEE Advanced has 5-option multi items; the official subset table is by
// correct-key count, not option count (r102 panel).
const String _advancedMultiPack = '''
{"pack_id":"qt5","version":1,"questions":[
{"id":"qt_adv_1","exam":"JEE_ADV","examMask":2,"subject":"CHEMISTRY",
 "chapterId":"C-05-01","type":"MCQ_MULTI","difficulty":3,
 "stemJson":{"text":"Which statements are true?"},
 "optionsJson":[{"key":"A","text":"a"},{"key":"B","text":"b"},
   {"key":"C","text":"c"},{"key":"D","text":"d"},{"key":"E","text":"e"}],
 "answerJson":{"correct":["A","C","E"]},
 "solutionJson":{"steps":["a, c and e"]},
 "explanation":"a, c and e are true.","tagsJson":[],"source":"original"}
]}
''';

const String _mixedExamPack = '''
{"pack_id":"qt4","version":1,"questions":[
{"id":"qt_neet_1","exam":"NEET","examMask":4,"subject":"PHYSICS",
 "chapterId":"P-11-02","type":"MCQ_SINGLE","difficulty":2,
 "stemJson":{"text":"NEET-only stem marker"},
 "optionsJson":[{"key":"A","text":"1"},{"key":"B","text":"2"},
   {"key":"C","text":"3"},{"key":"D","text":"4"}],
 "answerJson":{"correct":"A"},"solutionJson":{"steps":["1"]},
 "tagsJson":[],"source":"original"},
{"id":"qt_jee_1","exam":"JEE_MAIN","examMask":1,"subject":"PHYSICS",
 "chapterId":"P-11-02","type":"MCQ_SINGLE","difficulty":2,
 "stemJson":{"text":"JEE-only stem marker"},
 "optionsJson":[{"key":"A","text":"1"},{"key":"B","text":"2"},
   {"key":"C","text":"3"},{"key":"D","text":"4"}],
 "answerJson":{"correct":"A"},"solutionJson":{"steps":["1"]},
 "tagsJson":[],"source":"original"}
]}
''';

const String _orderingPack = '''
{"pack_id":"qt5","version":1,"questions":[
{"id":"qt_ord_1","exam":"JEE_MAIN","examMask":3,"subject":"PHYSICS",
 "chapterId":"P-11-02","type":"ORDERING","difficulty":2,
 "stemJson":{"text":"Arrange the metric prefixes from smallest to largest."},
 "optionsJson":[{"key":"A","text":"milli"},{"key":"B","text":"kilo"},
   {"key":"C","text":"micro"}],
 "answerJson":{"order":["C","A","B"]},
 "solutionJson":{"steps":["micro < milli < kilo"]},
 "explanation":"micro 1e-6, milli 1e-3, kilo 1e3.",
 "tagsJson":[],"source":"original"}
]}
''';

const String _matrixPack = '''
{"pack_id":"qt3","version":1,"questions":[
{"id":"qt_matrix_1","exam":"JEE_MAIN","examMask":3,"subject":"PHYSICS",
 "chapterId":"P-11-02","type":"MATRIX_MATCH","difficulty":2,
 "stemJson":{"text":"Match the quantity to its SI unit."},
 "optionsJson":[{"key":"P","text":"force"},{"key":"Q","text":"energy"},
   {"key":"1","text":"newton"},{"key":"2","text":"joule"}],
 "answerJson":{"mapping":{"P":["1"],"Q":["2"]}},
 "solutionJson":{"steps":["force: newton; energy: joule"]},
 "tagsJson":[],"source":"original"}
]}
''';

const String _statementGridPack = '''
{"pack_id":"qt6","version":1,"questions":[
{"id":"qt_grid_1","exam":"JEE_MAIN","examMask":3,"subject":"PHYSICS",
 "chapterId":"P-11-02","type":"STATEMENT_GRID","difficulty":2,
 "stemJson":{"text":"Mark each statement about force."},
 "optionsJson":[{"key":"A","text":"Force is a vector."},
   {"key":"B","text":"Mass is a vector."}],
 "answerJson":{"marks":{"A":true,"B":false}},
 "solutionJson":{"steps":["Force has direction; mass is a scalar."]},
 "tagsJson":[],"source":"original"}
]}
''';

const String _textPack = '''
{"pack_id":"qt7","version":1,"questions":[
{"id":"qt_text_1","exam":"JEE_MAIN","examMask":3,"subject":"PHYSICS",
 "chapterId":"P-11-02","type":"TEXT","difficulty":2,
 "stemJson":{"text":"Name the SI unit of force."},
 "optionsJson":null,
 "answerJson":{"accepted":["newton","N"]},
 "solutionJson":{"steps":["newton"]},
 "tagsJson":[],"source":"original"}
]}
''';

Future<void> _unmount(WidgetTester tester) async {
  await tester.pumpWidget(const SizedBox.shrink());
  await tester.pump(const Duration(milliseconds: 1));
}

Future<AppDatabase> _pumpQuickTest(
  WidgetTester tester, {
  Duration duration = const Duration(minutes: 15),
  DateTime Function()? clock,
  String content = _twoQuestionPack,
  int questionCount = 2,
}) async {
  final db = AppDatabase(NativeDatabase.memory());
  final repo = QuestionRepository(db);
  await tester.pumpWidget(
    MaterialApp(
      theme: appLightTheme(),
      home: QuickTestScreen(
        questions: repo,
        questionCount: questionCount,
        duration: duration,
        clock: clock ?? DateTime.now,
        loader: QuestionPackLoader(
          repository: repo,
          bundle: FakePackBundle(content: content),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
  return db;
}

void main() {
  testWidgets('an untimed sitting shows Untimed, not a zero clock', (
    tester,
  ) async {
    // A zero duration is a practice mode, not "time is up": the header must
    // say so instead of showing 00:00 in the error role (r97 panel).
    final db = await _pumpQuickTest(tester, duration: Duration.zero);

    expect(find.byKey(const ValueKey('quick-test-timer')), findsOneWidget);
    expect(find.text('Untimed'), findsOneWidget);
    expect(find.text('00:00'), findsNothing);

    // The sitting still works without a clock.
    await tester.tap(find.byKey(const ValueKey('quick-test-option-A')));
    await tester.pump();
    expect(find.text('1 answered'), findsOneWidget);

    await _unmount(tester);
    await db.close();
  });

  testWidgets('answers a run, confirms submit and reviews every question', (
    tester,
  ) async {
    final db = await _pumpQuickTest(tester);

    // No feedback during the test: no verdict words yet.
    expect(find.text('Question 1 of 2'), findsOneWidget);
    expect(find.text('Correct'), findsNothing);
    expect(find.text('15:00'), findsOneWidget);

    // Answer the first question.
    await tester.tap(find.byKey(const ValueKey('quick-test-option-A')));
    await tester.pump();
    expect(find.text('1 answered'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('quick-test-next')));
    await tester.pump();

    // Leave the second question blank, then submit.
    await tester.tap(find.byKey(const ValueKey('quick-test-submit')));
    await tester.pumpAndSettle();
    expect(find.text('Submit test?'), findsOneWidget);
    expect(find.text('1 question still unanswered.'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('quick-test-confirm')));
    await tester.pumpAndSettle();

    // +4 for the right one, the blank scores 0; two questions at +4 each.
    expect(find.byKey(const ValueKey('quick-test-results')), findsOneWidget);
    expect(find.text('4 / 8'), findsOneWidget);
    expect(find.textContaining('1 correct'), findsOneWidget);
    // The summary line and the skipped question's row both say "skipped";
    // the summary's exact count is unique.
    expect(find.textContaining('1 skipped'), findsOneWidget);
    // Each result row shows the worked step, not just a promise of one.
    expect(find.text('newton'), findsOneWidget);

    // The reviewed run is persisted as a submitted session.
    final sessions = await db.select(db.testSessions).get();
    expect(sessions, hasLength(1));
    expect(sessions.single.state, 'submitted');
    expect(sessions.single.scoreRaw, 4);
    expect(sessions.single.scoreMax, 8);
    // Only the answered question produced an attempt row: a skipped one is
    // not a wrong answer and must not poison mastery (r87 panel). The stored
    // row is the correct answer, so it cannot be the skipped one.
    final attempts = await db.select(db.questionAttempts).get();
    expect(attempts, hasLength(1));
    expect(attempts.single.correct, isTrue);
    final mastery = await db.select(db.topicStats).get();
    expect(mastery, hasLength(1));
    expect(mastery.single.topicId, attempts.single.chapterId);
    expect(mastery.single.streakWrong, 0);

    await _unmount(tester);
    await db.close();
  });

  testWidgets('an ordering answer counts only when fully placed', (
    tester,
  ) async {
    final db = await _pumpQuickTest(
      tester,
      content: _orderingPack,
      questionCount: 1,
    );

    // Two of three items: a partial arrangement is not an answer.
    await tester.tap(find.byKey(const ValueKey('quick-test-option-C')));
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('quick-test-option-A')));
    await tester.pump();
    expect(find.text('0 answered'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('quick-test-option-B')));
    await tester.pump();
    expect(find.text('1 answered'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('quick-test-submit')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('quick-test-confirm')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('quick-test-results')), findsOneWidget);
    expect(find.textContaining('1 correct'), findsOneWidget);

    await _unmount(tester);
    await db.close();
  });

  testWidgets('an incomplete ordering is labelled skipped, not partial', (
    tester,
  ) async {
    final db = await _pumpQuickTest(
      tester,
      content: _orderingPack,
      questionCount: 1,
    );

    // Two of three items: the ordering is incomplete, so it counts as not
    // answered - the row must say skipped.
    await tester.tap(find.byKey(const ValueKey('quick-test-option-C')));
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('quick-test-option-A')));
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('quick-test-submit')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('quick-test-confirm')));
    await tester.pumpAndSettle();

    expect(find.text('+0 · skipped'), findsOneWidget);
    expect(find.text('+0 · partial'), findsNothing);
    // The summary agrees with the row (r96 panel: it counted it partial).
    expect(find.textContaining('0 partial'), findsOneWidget);
    expect(find.textContaining('1 skipped'), findsOneWidget);

    await _unmount(tester);
    await db.close();
  });

  testWidgets('a single-correct tap replaces, it does not accumulate', (
    tester,
  ) async {
    final handle = tester.ensureSemantics();
    final db = await _pumpQuickTest(tester);

    await tester.tap(find.byKey(const ValueKey('quick-test-option-A')));
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('quick-test-option-B')));
    await tester.pump();

    // The old toggle kept {A,B} on a single-correct question, which graded
    // as wrong even though B alone was right.
    expect(
      tester.getSemantics(find.byKey(const ValueKey('quick-test-option-A'))),
      isSemantics(isSelected: false),
    );
    expect(
      tester.getSemantics(find.byKey(const ValueKey('quick-test-option-B'))),
      isSemantics(isSelected: true),
    );

    handle.dispose();
    await _unmount(tester);
    await db.close();
  });

  testWidgets('a multi-correct question can be fully answered', (tester) async {
    final db = AppDatabase(NativeDatabase.memory());
    final repo = QuestionRepository(db);
    await tester.pumpWidget(
      MaterialApp(
        theme: appLightTheme(),
        home: QuickTestScreen(
          questions: repo,
          questionCount: 1,
          duration: const Duration(minutes: 15),
          loader: QuestionPackLoader(
            repository: repo,
            bundle: FakePackBundle(content: _multiPack),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    // Both correct keys can be selected - one key per index used to make a
    // multi question impossible to get fully right.
    await tester.tap(find.byKey(const ValueKey('quick-test-option-A')));
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('quick-test-option-C')));
    await tester.pump();
    expect(find.text('1 answered'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('quick-test-submit')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('quick-test-confirm')));
    await tester.pumpAndSettle();

    expect(find.textContaining('1 correct'), findsOneWidget);
    final attempts = await db.select(db.questionAttempts).get();
    expect(attempts.single.correct, isTrue);
    expect(attempts.single.userAnswerJson, '{"selected":["A","C"]}');
    // The timed test now feeds the weak-topic coach, chapter-keyed.
    final stats = await db.select(db.topicStats).get();
    expect(stats.single.topicId, 'P-11-02');

    await _unmount(tester);
    await db.close();
  });

  testWidgets('the exam filter from Practice is honoured (product shard #9)', (
    tester,
  ) async {
    final db = AppDatabase(NativeDatabase.memory());
    final repo = QuestionRepository(db);
    await tester.pumpWidget(
      MaterialApp(
        theme: appLightTheme(),
        home: QuickTestScreen(
          questions: repo,
          questionCount: 1,
          duration: const Duration(minutes: 15),
          examFilter: 'NEET',
          loader: QuestionPackLoader(
            repository: repo,
            bundle: FakePackBundle(content: _mixedExamPack),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('NEET-only stem marker'), findsOneWidget);
    expect(find.text('JEE-only stem marker'), findsNothing);

    await _unmount(tester);
    await db.close();
  });

  testWidgets('a matrix question can be answered row by row (R3-12)', (
    tester,
  ) async {
    final db = AppDatabase(NativeDatabase.memory());
    final repo = QuestionRepository(db);
    await tester.pumpWidget(
      MaterialApp(
        theme: appLightTheme(),
        home: QuickTestScreen(
          questions: repo,
          questionCount: 1,
          duration: const Duration(minutes: 15),
          loader: QuestionPackLoader(
            repository: repo,
            bundle: FakePackBundle(content: _matrixPack),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.byKey(const ValueKey('quick-test-matrix')), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('matrix-P-1')));
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('matrix-Q-2')));
    await tester.pump();
    expect(find.text('1 answered'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('quick-test-submit')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('quick-test-confirm')));
    await tester.pumpAndSettle();

    expect(find.textContaining('1 correct'), findsOneWidget);
    final attempts = await db.select(db.questionAttempts).get();
    expect(attempts.single.correct, isTrue);

    await _unmount(tester);
    await db.close();
  });

  testWidgets('wrong answers can be filed into the Vault from the results', (
    tester,
  ) async {
    final db = AppDatabase(NativeDatabase.memory());
    final repo = QuestionRepository(db);
    final filed = <Question>[];
    await tester.pumpWidget(
      MaterialApp(
        theme: appLightTheme(),
        home: QuickTestScreen(
          questions: repo,
          questionCount: 1,
          duration: const Duration(minutes: 15),
          onAddMistake: (question) async => filed.add(question),
          loader: QuestionPackLoader(
            repository: repo,
            bundle: FakePackBundle(content: _twoQuestionPack),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    // A wrong option, then submit: the results offer the Vault action.
    await tester.tap(find.byKey(const ValueKey('quick-test-option-B')));
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('quick-test-submit')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('quick-test-confirm')));
    await tester.pumpAndSettle();

    final action = find.byKey(const ValueKey('quick-test-add-mistakes'));
    expect(action, findsOneWidget);
    await tester.ensureVisible(action);
    await tester.tap(action);
    await tester.pumpAndSettle();

    expect(filed, hasLength(1));

    await _unmount(tester);
    await db.close();
  });

  testWidgets('a 5-option Advanced multi pays the official subset table', (
    tester,
  ) async {
    final db = AppDatabase(NativeDatabase.memory());
    final repo = QuestionRepository(db);
    await tester.pumpWidget(
      MaterialApp(
        theme: appLightTheme(),
        home: QuickTestScreen(
          questions: repo,
          questionCount: 1,
          duration: const Duration(minutes: 15),
          loader: QuestionPackLoader(
            repository: repo,
            bundle: FakePackBundle(content: _advancedMultiPack),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    // Two of the three correct keys: +2, the same table the OMR engine pays
    // (the old 4-option guard scored this 0 - r102 panel).
    await tester.tap(find.byKey(const ValueKey('quick-test-option-A')));
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('quick-test-option-C')));
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('quick-test-submit')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('quick-test-confirm')));
    await tester.pumpAndSettle();

    expect(find.text('+2 · partial'), findsOneWidget);
    final session = await db.select(db.testSessions).get();
    expect(session.single.scoreRaw, 2);

    await _unmount(tester);
    await db.close();
  });

  testWidgets('an untimed draft resumed under a timed setup keeps its clock', (
    tester,
  ) async {
    final db = AppDatabase(NativeDatabase.memory());
    final repo = QuestionRepository(db);
    final settings = SettingsRepository(db);
    var now = DateTime.utc(2026, 1, 2, 10);
    // Saved by an untimed sitting: a stored duration 0 parses to null and
    // the remaining clock was zero, so the resume used to hand back zero
    // time and auto-submit on the first tick (r102 panel).
    final draft = QuickTestDraft(
      sessionId: 's',
      questionIds: const ['qt_mcq_1', 'qt_mcq_2'],
      index: 0,
      mcq: const {},
      numeric: const {},
      startedAt: now,
      savedAt: now,
      remainingMs: 0,
    );
    await settings.setJson(QuickTestDraft.storageKey, draft.encode());
    await tester.pumpWidget(
      MaterialApp(
        theme: appLightTheme(),
        home: QuickTestScreen(
          questions: repo,
          settings: settings,
          questionCount: 2,
          duration: const Duration(minutes: 15),
          clock: () => now,
          loader: QuestionPackLoader(
            repository: repo,
            bundle: FakePackBundle(content: _twoQuestionPack),
          ),
        ),
      ),
    );
    // Not pumpAndSettle: the loading spinner animates while the resume
    // dialog sits above it, so the tree never settles.
    for (var i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }

    await tester.tap(find.text('Resume'));
    // Not pumpAndSettle: the running ticker setStates every second, so the
    // tree never settles while the sitting is live.
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));

    // A live clock for two seconds: the old zero clock submitted at once.
    now = now.add(const Duration(seconds: 2));
    await tester.pump(const Duration(seconds: 2));
    expect(find.byKey(const ValueKey('quick-test-score')), findsNothing);

    await _unmount(tester);
    await db.close();
  });

  testWidgets('an expired draft is graded, not deleted', (tester) async {
    final db = AppDatabase(NativeDatabase.memory());
    final repo = QuestionRepository(db);
    final settings = SettingsRepository(db);
    final now = DateTime.utc(2026, 1, 2, 10);
    // Saved an hour ago with five seconds left: the clock ran out while the
    // app was closed. The open sitting would have auto-submitted, so the
    // stored answers must be graded - not thrown away (r103 panel).
    final draft = QuickTestDraft(
      sessionId: 's',
      questionIds: const ['qt_mcq_1', 'qt_mcq_2'],
      index: 1,
      mcq: const {
        0: <String>['A'],
      },
      numeric: const {},
      startedAt: now.subtract(const Duration(minutes: 16)),
      savedAt: DateTime.now().toUtc().subtract(const Duration(hours: 1)),
      remainingMs: 5000,
      durationMs: 900000,
    );
    await settings.setJson(QuickTestDraft.storageKey, draft.encode());
    await tester.pumpWidget(
      MaterialApp(
        theme: appLightTheme(),
        home: QuickTestScreen(
          questions: repo,
          settings: settings,
          questionCount: 2,
          duration: const Duration(minutes: 15),
          clock: () => now,
          loader: QuestionPackLoader(
            repository: repo,
            bundle: FakePackBundle(content: _twoQuestionPack),
          ),
        ),
      ),
    );
    for (var i = 0; i < 20; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }

    // The results view is up and the draft slot is empty: nothing is
    // re-graded on the next open.
    expect(find.byKey(const ValueKey('quick-test-score')), findsOneWidget);
    expect(find.text('Time up - the test was submitted.'), findsOneWidget);
    expect(await settings.getJson(QuickTestDraft.storageKey), isNull);
    // The answered question reached the bank as a stored attempt.
    final attempts = await db.select(db.questionAttempts).get();
    expect(attempts, isNotEmpty);

    await _unmount(tester);
    await db.close();
  });

  testWidgets('discarding an unfinished draft removes it and starts fresh', (
    tester,
  ) async {
    final db = AppDatabase(NativeDatabase.memory());
    final repo = QuestionRepository(db);
    final settings = SettingsRepository(db);
    final now = DateTime.utc(2026, 1, 2, 10);
    final draft = QuickTestDraft(
      sessionId: 's',
      questionIds: const ['qt_mcq_1', 'qt_mcq_2'],
      index: 1,
      mcq: const {
        0: <String>['A'],
      },
      numeric: const {},
      startedAt: now,
      savedAt: now,
      remainingMs: 0,
    );
    await settings.setJson(QuickTestDraft.storageKey, draft.encode());
    await tester.pumpWidget(
      MaterialApp(
        theme: appLightTheme(),
        home: QuickTestScreen(
          questions: repo,
          settings: settings,
          questionCount: 2,
          duration: const Duration(minutes: 15),
          clock: () => now,
          loader: QuestionPackLoader(
            repository: repo,
            bundle: FakePackBundle(content: _twoQuestionPack),
          ),
        ),
      ),
    );
    for (var i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }

    await tester.tap(find.text('Discard'));
    for (var i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }

    // The stored draft is gone and a fresh sitting is on screen (the
    // sample order is random, so assert the sitting, not a question).
    expect(await settings.getJson(QuickTestDraft.storageKey), isNull);
    expect(find.text('Resume the unfinished test?'), findsNothing);
    expect(find.byKey(const ValueKey('quick-test-option-A')), findsOneWidget);

    await _unmount(tester);
    await db.close();
  });

  testWidgets('a correct subset of a multi answer is partial, not wrong', (
    tester,
  ) async {
    final db = AppDatabase(NativeDatabase.memory());
    final repo = QuestionRepository(db);
    await tester.pumpWidget(
      MaterialApp(
        theme: appLightTheme(),
        home: QuickTestScreen(
          questions: repo,
          questionCount: 1,
          duration: const Duration(minutes: 15),
          loader: QuestionPackLoader(
            repository: repo,
            bundle: FakePackBundle(content: _multiPack),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    // Only one of the two correct keys: a correct subset is partial credit,
    // never the -1 of a wrong answer.
    await tester.tap(find.byKey(const ValueKey('quick-test-option-A')));
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('quick-test-submit')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('quick-test-confirm')));
    await tester.pumpAndSettle();

    expect(find.textContaining('0 correct · 1 partial'), findsOneWidget);
    expect(find.text('+0 · partial'), findsOneWidget);
    // The row reads back what the student chose, not only the key (r102).
    expect(find.textContaining('Your answer:'), findsOneWidget);
    // The headline is the raw score over the sitting's real maximum, not a
    // bare number (r103 panel).
    expect(find.text('0 / 4'), findsOneWidget);
    final session = await db.select(db.testSessions).get();
    expect(session.single.scoreRaw, 0);
    final attempts = await db.select(db.questionAttempts).get();
    expect(attempts.single.correct, isFalse);

    await _unmount(tester);
    await db.close();
  });

  testWidgets('a statement grid counts only when every statement is marked', (
    tester,
  ) async {
    final db = await _pumpQuickTest(
      tester,
      content: _statementGridPack,
      questionCount: 1,
    );

    expect(find.text('0 answered'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('quick-test-statement-A-true')));
    await tester.pump();
    // One of two marked is not an answer.
    expect(find.text('0 answered'), findsOneWidget);

    await tester.tap(
      find.byKey(const ValueKey('quick-test-statement-B-false')),
    );
    await tester.pump();
    expect(find.text('1 answered'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('quick-test-submit')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('quick-test-confirm')));
    await tester.pumpAndSettle();

    expect(find.textContaining('1 correct'), findsOneWidget);
    final attempts = await db.select(db.questionAttempts).get();
    expect(attempts.single.correct, isTrue);
    expect(attempts.single.userAnswerJson, contains('"marks"'));

    await _unmount(tester);
    await db.close();
  });

  testWidgets('a text question is answered by typing', (tester) async {
    final db = await _pumpQuickTest(
      tester,
      content: _textPack,
      questionCount: 1,
    );

    expect(find.text('0 answered'), findsOneWidget);
    await tester.enterText(
      find.byKey(const ValueKey('quick-test-text')),
      'newton',
    );
    await tester.pump();
    expect(find.text('1 answered'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('quick-test-submit')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('quick-test-confirm')));
    await tester.pumpAndSettle();

    expect(find.textContaining('1 correct'), findsOneWidget);
    final attempts = await db.select(db.questionAttempts).get();
    expect(attempts.single.correct, isTrue);
    expect(attempts.single.userAnswerJson, contains('"text":"newton"'));

    await _unmount(tester);
    await db.close();
  });

  testWidgets('a wrong answer is marked -1', (tester) async {
    final db = await _pumpQuickTest(tester);

    await tester.tap(find.byKey(const ValueKey('quick-test-option-B')));
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('quick-test-next')));
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('quick-test-submit')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('quick-test-confirm')));
    await tester.pumpAndSettle();

    expect(find.text('-1 / 8'), findsOneWidget);

    await _unmount(tester);
    await db.close();
  });

  testWidgets('each attempt stores the time spent on its own question', (
    tester,
  ) async {
    // The sitting has one countdown, but analytics read per-question time:
    // moving on must bank the question's share instead of leaving 0.
    var now = DateTime(2026, 1, 1, 9);
    final db = await _pumpQuickTest(tester, clock: () => now);

    await tester.tap(find.byKey(const ValueKey('quick-test-option-A')));
    await tester.pump();
    now = now.add(const Duration(seconds: 3));
    await tester.tap(find.byKey(const ValueKey('quick-test-next')));
    // One frame starts the swap; the AnimatedSwitcher keeps the outgoing
    // question mounted until it finishes, so target the incoming one.
    await tester.pump(const Duration(milliseconds: 400));

    await tester.tap(find.byKey(const ValueKey('quick-test-option-A')).last);
    await tester.pump();
    now = now.add(const Duration(seconds: 2));
    await tester.tap(find.byKey(const ValueKey('quick-test-submit')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('quick-test-confirm')));
    await tester.pumpAndSettle();

    final attempts = await db.select(db.questionAttempts).get();
    expect(attempts, hasLength(2));
    final spent = attempts.map((a) => a.timeSpentMs).toList()..sort();
    expect(spent, <int>[2000, 3000]);

    await _unmount(tester);
    await db.close();
  });

  testWidgets('the timer submits the test automatically at zero', (
    tester,
  ) async {
    // Wall-clock time is faked: the countdown is derived from real elapsed
    // time, not from one second per timer tick.
    var now = DateTime(2026, 1, 1, 9);
    final db = await _pumpQuickTest(
      tester,
      duration: const Duration(minutes: 1),
      clock: () => now,
    );
    expect(find.text('01:00'), findsOneWidget);

    now = now.add(const Duration(seconds: 61));
    await tester.pump(const Duration(seconds: 1));
    await tester.pumpAndSettle();

    expect(find.byKey(const ValueKey('quick-test-results')), findsOneWidget);
    expect(find.text('Time up - the test was submitted.'), findsOneWidget);

    final sessions = await db.select(db.testSessions).get();
    expect(sessions.single.state, 'submitted');

    await _unmount(tester);
    await db.close();
  });
}
