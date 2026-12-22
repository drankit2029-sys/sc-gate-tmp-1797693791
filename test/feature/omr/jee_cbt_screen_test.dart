// Widget tests for the JEE CBT (M5b): import the 75-question fixture, answer
// one MCQ and one Section-B integer through the keypad, submit, see the exact
// 8 / 300 score and verify the persisted jee-main attempt row. Timers are
// disabled with tickInterval zero so pumpAndSettle settles.

import 'dart:convert';
import 'dart:io';

import 'dart:ui' show CheckedState;

import 'package:drift/native.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:study_companion/core/import/paper_import.dart';
import 'package:study_companion/data/db/app_database.dart';
import 'package:study_companion/data/repositories/study_repository.dart';
import 'package:study_companion/feature/common/feature_metrics.dart';
import 'package:study_companion/feature/omr/jee_cbt_screen.dart';
import 'package:study_companion/feature/omr/jee_palette_card.dart';
import 'package:study_companion/feature/omr/omr_screen.dart';
import 'package:study_companion/core/theme/app_theme.dart';

void main() {
  late AppDatabase db;

  setUp(() {
    db = AppDatabase(NativeDatabase.memory());
  });

  tearDown(() => db.close());

  PaperImport loadFixture(String path) {
    final body = File(path).readAsStringSync();
    final parsed = PaperImportParser.parse(
      body,
      knownSyllabusIds: const <String>{},
    );
    expect(
      parsed.paper,
      isNotNull,
      reason: parsed.validation.errors.join(', '),
    );
    return parsed.paper!;
  }

  /// One multi-key MCQ (A and C) and one Section-B integer.
  PaperImport multiJeePaper({
    String examConfig = ExamConfigs.jeeMain,
    String paperId = 'jee-multi',
  }) => PaperImport(
    paperId: paperId,
    sourceLabel: 'JEE Multi',
    examConfig: examConfig,
    sittingLabel: 'Session 1',
    durationMin: 60,
    marks: Marks.standard,
    questions: <PaperQuestion>[
      PaperQuestion(
        stemText: 'Multi MCQ',
        options: const <String>['A', 'B', 'C', 'D'],
        correctKey: 0,
        extraCorrectKeys: const <int>[2],
        syllabusItemId: 'phy-04-laws-of-motion',
      ),
      PaperQuestion(
        stemText: 'Integer',
        correctKey: 5,
        syllabusItemId: 'math-01-sets-and-relations',
      ),
    ],
  );

  Future<void> tapKey(WidgetTester tester, Key key) async {
    final finder = find.byKey(key);
    await tester.ensureVisible(finder);
    await tester.pump();
    await tester.tap(finder);
    await tester.pump();
  }

  String numericValue(WidgetTester tester) {
    final text = tester.widget<Text>(
      find.byKey(const ValueKey('jee-numeric-value')),
    );
    return text.data ?? '';
  }

  testWidgets('MCQ + keypad numeric grade to 8 / 300 and save the attempt', (
    tester,
  ) async {
    final paper = loadFixture('test/fixtures/jee75_fixture.json');
    await tester.pumpWidget(
      MaterialApp(
        home: JeeCbtScreen(
          paper: paper,
          attempts: AttemptRepository(db),
          settings: SettingsRepository(db),
          tickInterval: Duration.zero,
        ),
      ),
    );
    await tester.pump();

    expect(find.text('Question 1 of 75'), findsOneWidget);
    expect(find.byKey(const ValueKey('jee-timer')), findsOneWidget);
    expect(find.text('Physics'), findsOneWidget);
    expect(find.text('Section A · MCQ'), findsOneWidget);

    // Q1 is an MCQ whose key is option A (index 0).
    await tapKey(tester, const ValueKey('jee-option-0-0'));

    // Q61 is the first Section-B integer question (key 0).
    await tapKey(tester, const ValueKey('jee-palette-60'));
    // Jumping from the palette leaves the list scrolled past the question
    // card (it is the first list item), so bring the header back into view
    // before asserting the switch.
    await tester.scrollUntilVisible(
      find.text('Question 61 of 75'),
      -200,
      scrollable: find.byType(Scrollable).first,
    );
    expect(find.text('Question 61 of 75'), findsOneWidget);
    expect(find.text('Section B · Integer'), findsOneWidget);

    // Keypad: append, backspace, then the correct zero.
    await tapKey(tester, const ValueKey('jee-key-1'));
    expect(numericValue(tester), '1');
    await tapKey(tester, const ValueKey('jee-key-backspace'));
    expect(numericValue(tester), 'Enter an integer with the keypad');
    await tapKey(tester, const ValueKey('jee-key-0'));
    expect(numericValue(tester), '0');

    // Every keypad target is at least 48dp tall.
    expect(
      tester.getSize(find.byKey(const ValueKey('jee-key-5'))).height,
      greaterThanOrEqualTo(48),
    );

    await tester.tap(find.byKey(const ValueKey('jee-submit')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('jee-submit-confirm')));
    await tester.pumpAndSettle();

    expect(find.byKey(const ValueKey('omr-result-score')), findsOneWidget);
    expect(find.text('8 / 300'), findsOneWidget);
    expect(
      find.byKey(const ValueKey('omr-raw-score-disclaimer')),
      findsOneWidget,
    );
    expect(find.byKey(const ValueKey('omr-question-review')), findsOneWidget);

    final rows = await db.select(db.attempts).get();
    expect(rows, hasLength(1));
    final row = rows.single;
    expect(row.examConfig, 'jee-main');
    expect(row.kind, 'in-app');
    expect(row.sourceLabel, 'Fixture JEE Main Mock');
    expect(row.rawScore, 8);
    expect(row.maxScore, 300);
    expect(row.durationMin, 180);
    expect(row.windowMin, isNull);
    final results = jsonDecode(row.resultsJson!) as Map<String, dynamic>;
    expect(results['raw_score'], 8);
    expect(results['max_score'], 300);
    expect(results['dropped_awarded'], 0);
    expect((results['per_question'] as List<dynamic>).length, 75);
  });

  testWidgets('a multi-key JEE MCQ toggles options and saves the set', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(800, 2000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(
      MaterialApp(
        home: JeeCbtScreen(
          paper: multiJeePaper(),
          attempts: AttemptRepository(db),
          settings: SettingsRepository(db),
          tickInterval: Duration.zero,
        ),
      ),
    );
    await tester.pump();
    final semantics = tester.ensureSemantics();

    SemanticsData rowData(int option) => tester
        .getSemantics(find.byKey(ValueKey('jee-option-0-$option')))
        .getSemanticsData();
    // A multi-correct question is a set of checkboxes, not a radio group:
    // announcing "mutually exclusive" is wrong for every JEE Advanced
    // multi-correct and NEET multi-key item (r98 panel).
    expect(rowData(0).flagsCollection.isInMutuallyExclusiveGroup, isFalse);
    expect(rowData(1).flagsCollection.isInMutuallyExclusiveGroup, isFalse);

    await tapKey(tester, const ValueKey('jee-option-0-0'));
    await tapKey(tester, const ValueKey('jee-option-0-2'));

    expect(rowData(0).flagsCollection.isChecked, CheckedState.isTrue);
    expect(rowData(1).flagsCollection.isChecked, CheckedState.isFalse);
    expect(rowData(2).flagsCollection.isChecked, CheckedState.isTrue);
    semantics.dispose();

    // The selected rows carry a check icon too, not only a fill: the JEE
    // selected/unselected fills are 1.4:1 (light) / 2.1:1 (dark) apart
    // (r106 critic).
    expect(find.byKey(const ValueKey('jee-option-check-0-0')), findsOneWidget);
    expect(find.byKey(const ValueKey('jee-option-check-0-1')), findsNothing);
    expect(find.byKey(const ValueKey('jee-option-check-0-2')), findsOneWidget);

    AnimatedContainer tile(int option) => tester.widget<AnimatedContainer>(
      find
          .ancestor(
            of: find.byKey(ValueKey('jee-option-0-$option')),
            matching: find.byType(AnimatedContainer),
          )
          .first,
    );
    final scheme = Theme.of(
      tester.element(find.byKey(const ValueKey('jee-option-0-0'))),
    ).colorScheme;
    // Both selected tiles keep the identity fill; the untouched one does not.
    for (final option in <int>[0, 2]) {
      expect(
        (tile(option).decoration! as BoxDecoration).color,
        scheme.primaryContainer,
      );
    }
    expect(
      (tile(1).decoration! as BoxDecoration).color,
      scheme.surfaceContainerHighest,
    );

    await tester.tap(find.byKey(const ValueKey('jee-submit')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('jee-submit-confirm')));
    await tester.pumpAndSettle();

    final row = (await db.select(db.attempts).get()).single;
    expect(row.rawScore, 4);
    final results = jsonDecode(row.resultsJson!) as Map<String, dynamic>;
    final question =
        (results['per_question'] as List<dynamic>).first
            as Map<String, dynamic>;
    expect(question['given_keys'], <int>[0, 2]);
    expect(question['expected_keys'], <int>[0, 2]);
    expect(question['correct'], isTrue);
  });

  testWidgets('the JEE result can send wrong answers to the Vault', (
    tester,
  ) async {
    final paper = loadFixture('test/fixtures/jee75_fixture.json');
    await tester.pumpWidget(
      MaterialApp(
        home: JeeCbtScreen(
          paper: paper,
          attempts: AttemptRepository(db),
          settings: SettingsRepository(db),
          cards: CardRepository(db),
          tickInterval: Duration.zero,
        ),
      ),
    );
    await tester.pump();

    // Q1's key is A; answering B makes exactly one question wrong.
    await tapKey(tester, const ValueKey('jee-option-0-1'));

    await tester.tap(find.byKey(const ValueKey('jee-submit')));
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('jee-submit-confirm')));
    await tester.pumpAndSettle();

    // Same bulk action as the NEET result: one cause dialog, then cards.
    // The button lives below the fold of the result ListView.
    final add = find.byKey(const ValueKey('omr-add-wrongs'));
    await tester.scrollUntilVisible(add, 200);
    await tester.tap(add);
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('attempt-cause-A')));
    await tester.pumpAndSettle();

    expect(await db.select(db.cards).get(), isNotEmpty);
  });

  testWidgets('nested-tone text stays AA in dark mode', (tester) async {
    final paper = loadFixture('test/fixtures/jee75_fixture.json');
    await tester.pumpWidget(
      MaterialApp(
        theme: appDarkTheme(),
        home: JeeCbtScreen(
          paper: paper,
          attempts: AttemptRepository(db),
          settings: SettingsRepository(db),
          tickInterval: Duration.zero,
        ),
      ),
    );
    await tester.pump();

    // Timer bar on surfaceContainerHighest: the scheme's onSurface role is
    // AA on the shipped tones (#C4BFD2 light / #64666E dark).
    final scheme = Theme.of(
      tester.element(find.byKey(const ValueKey('jee-timer'))),
    ).colorScheme;
    final timer = tester.widget<Text>(find.byKey(const ValueKey('jee-timer')));
    expect(timer.style?.color, scheme.onSurface);

    // Unselected option tile body on the same tone (read before scrolling:
    // the question card is the first child and onstage at first pump).
    final option = tester.widget<Text>(
      find.descendant(
        of: find.byKey(const ValueKey('jee-option-0-0')),
        matching: find.text('Option A'),
      ),
    );
    expect(option.style?.color, scheme.onSurface);

    // Not-visited palette bubble label on the same tone. The palette sits
    // below the question card, so it starts offstage in the sliver cache;
    // finders skip offstage children, so scroll it into view first.
    await tester.scrollUntilVisible(
      find.byKey(const ValueKey('jee-palette-1')),
      100,
      scrollable: find.byType(Scrollable).first,
    );
    final bubble = tester.widget<Text>(
      find.descendant(
        of: find.byKey(const ValueKey('jee-palette-1')),
        matching: find.byType(Text),
      ),
    );
    expect(bubble.style?.color, scheme.onSurface);

    // Every palette state carries the 2 px control outline (the NEET palette
    // uses the same side): the not-visited fill is the nested tone, only
    // 1.70:1 dark / 1.72:1 light against the card, and the outline is
    // 4.93 / 6.55 there. Keeping it in every state keeps the fill geometry
    // identical whatever the state.
    final bubbleBox = tester.widget<AnimatedContainer>(
      find.ancestor(
        of: find.byKey(const ValueKey('jee-palette-1')),
        matching: find.byType(AnimatedContainer),
      ),
    );
    // The border paints over the content now: the tap target is the full
    // 48 box while the visible fill keeps the 44 px geometry (r105 panel).
    final bubbleDecoration = bubbleBox.foregroundDecoration! as BoxDecoration;
    final bubbleSide = (bubbleDecoration.border! as Border).top;
    expect(bubbleSide.color, scheme.outline);
    expect(bubbleSide.width, 2);
    expect(
      _contrast(bubbleSide.color, scheme.surfaceContainerLow),
      greaterThanOrEqualTo(3.0),
    );
  });

  testWidgets('stem out-ranks option labels without moving their boxes', (
    tester,
  ) async {
    // Tall surface: the whole question card stays built.
    tester.view.physicalSize = const Size(800, 2000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final paper = loadFixture('test/fixtures/jee75_fixture.json');
    await tester.pumpWidget(
      MaterialApp(
        theme: appLightTheme(),
        home: JeeCbtScreen(
          paper: paper,
          attempts: AttemptRepository(db),
          settings: SettingsRepository(db),
          tickInterval: Duration.zero,
        ),
      ),
    );
    await tester.pump();

    // Same hierarchy rule as the NEET card: 16 sp stem at w600 over 16 sp
    // bodyLarge option labels at w400.
    final stem = tester.widget<Text>(find.byKey(const ValueKey('jee-stem')));
    expect(stem.style?.fontSize, 16);
    expect(stem.style?.fontWeight, FontWeight.w600);

    final optionLabel = tester.widget<Text>(find.text('Option A'));
    expect(optionLabel.style?.fontSize, 16);
    expect(optionLabel.style?.fontWeight, FontWeight.w400);

    // The option boxes are untouched: every row keeps the 56 px row height
    // and the card content rail.
    final cardRect = tester.getRect(
      find.ancestor(
        of: find.byKey(const ValueKey('jee-option-0-0')),
        matching: find.byType(Card),
      ),
    );
    final sizes = <Size>[];
    for (var option = 0; option < 4; option++) {
      final box = tester.getRect(
        find
            .ancestor(
              of: find.byKey(ValueKey('jee-option-0-$option')),
              matching: find.byType(AnimatedContainer),
            )
            .first,
      );
      expect(box.left - cardRect.left, FeatureMetrics.cardPadding);
      expect(cardRect.right - box.right, FeatureMetrics.cardPadding);
      sizes.add(box.size);
    }
    expect(sizes.toSet(), hasLength(1));
    expect(sizes.first.height, FeatureMetrics.omrOptionRowHeight);
    expect(sizes.first.width, cardRect.width - 2 * FeatureMetrics.cardPadding);

    // Round-55: the letter disc carries the same 2 px scheme.outline ring as
    // the NEET option avatar; the ring box is 32 px, inside the 56 px row.
    final scheme = Theme.of(
      tester.element(find.byKey(const ValueKey('jee-option-0-0'))),
    ).colorScheme;
    final ringFinder = find.byKey(const ValueKey('jee-option-avatar-ring-0-0'));
    final ringDecoration =
        tester.widget<Container>(ringFinder).decoration! as BoxDecoration;
    expect(ringDecoration.shape, BoxShape.circle);
    final ringSide = (ringDecoration.border! as Border).top;
    expect(ringSide.width, 2);
    expect(ringSide.color, scheme.outline);
    expect(tester.getSize(ringFinder), const Size(32, 32));
    final rowBox = tester.widget<AnimatedContainer>(
      find
          .ancestor(
            of: find.byKey(const ValueKey('jee-option-0-0')),
            matching: find.byType(AnimatedContainer),
          )
          .first,
    );
    final rowFill = (rowBox.decoration! as BoxDecoration).color!;
    expect(_contrast(ringSide.color, rowFill), greaterThanOrEqualTo(3.0));
    final avatarFinder = find.descendant(
      of: ringFinder,
      matching: find.byType(CircleAvatar),
    );
    final avatar = tester.widget<CircleAvatar>(avatarFinder);
    expect(avatar.radius, 14);
    expect(tester.getSize(avatarFinder), const Size(28, 28));
    final numeral = tester.widget<Text>(
      find.descendant(of: avatarFinder, matching: find.byType(Text)),
    );
    expect(numeral.style!.color, scheme.onSurface);
    expect(
      _contrast(numeral.style!.color!, avatar.backgroundColor!),
      greaterThanOrEqualTo(4.5),
    );
  });

  testWidgets('landing copy offers NEET OMR and JEE CBT; only JEE branches', (
    tester,
  ) async {
    final jee = loadFixture('test/fixtures/jee75_fixture.json');
    final neet = loadFixture('test/fixtures/neet180_fixture.json');

    expect(opensJeeCbt(jee), isTrue);
    expect(opensJeeCbt(neet), isFalse);

    await tester.pumpWidget(
      MaterialApp(
        home: OmrScreen(
          attempts: AttemptRepository(db),
          settings: SettingsRepository(db),
          cards: CardRepository(db),
        ),
      ),
    );
    await tester.pump();

    expect(find.text('Import a practice paper'), findsOneWidget);
    expect(find.textContaining('NEET papers'), findsOneWidget);
    expect(find.textContaining('JEE Main papers'), findsOneWidget);
    // The landing controls sit on an elevated surface, not the raw page.
    expect(
      find.ancestor(
        of: find.byKey(const ValueKey('omr-import')),
        matching: find.byType(Card),
      ),
      findsOneWidget,
    );
  });

  test('subject derives only from known syllabus prefixes', () {
    expect(jeeSubjectFor('phy-01-units-and-measurements'), JeeSubject.physics);
    expect(jeeSubjectFor('chem-01-some-basic-concepts'), JeeSubject.chemistry);
    expect(jeeSubjectFor('math-01-sets'), JeeSubject.mathematics);
    // Unknown or absent ids are never guessed into a subject.
    expect(jeeSubjectFor('bio-01'), JeeSubject.general);
    expect(jeeSubjectFor(''), JeeSubject.general);
  });

  testWidgets('palette bubbles carry check/flag markers in both themes', (
    tester,
  ) async {
    // Round-61: same census as the NEET palette - the 11 px check had no
    // full-coverage core, so it is 13 px and both themes assert it.
    for (final theme in <ThemeData>[appLightTheme(), appDarkTheme()]) {
      await db.close();
      db = AppDatabase(NativeDatabase.memory());
      final paper = loadFixture('test/fixtures/jee75_fixture.json');
      await tester.pumpWidget(
        MaterialApp(
          theme: theme,
          home: JeeCbtScreen(
            paper: paper,
            attempts: AttemptRepository(db),
            settings: SettingsRepository(db),
            tickInterval: Duration.zero,
          ),
        ),
      );
      await tester.pump();

      await tapKey(tester, const ValueKey('jee-option-0-0'));
      final bubble = find.byKey(const ValueKey('jee-palette-0'));
      await tester.scrollUntilVisible(
        bubble,
        100,
        scrollable: find.byType(Scrollable).first,
      );
      final scheme = theme.colorScheme;
      final check = find.descendant(
        of: bubble,
        matching: find.byIcon(Icons.check),
      );
      expect(check, findsOneWidget, reason: theme.brightness.name);
      expect(
        find.descendant(of: bubble, matching: find.byIcon(Icons.flag)),
        findsNothing,
      );
      final checkIcon = tester.widget<Icon>(check);
      expect(checkIcon.size, 13, reason: theme.brightness.name);
      expect(checkIcon.color, scheme.onPrimaryContainer);
      expect(
        _contrast(checkIcon.color!, scheme.primaryContainer),
        greaterThanOrEqualTo(4.5),
      );
      final bubbleRect = tester.getRect(bubble);
      final checkRect = tester.getRect(check);
      expect(checkRect.size, const Size(13, 13));
      expect(bubbleRect.contains(checkRect.topLeft), isTrue);
      expect(bubbleRect.contains(checkRect.bottomRight), isTrue);

      await tapKey(tester, const ValueKey('jee-mark'));
      await tester.scrollUntilVisible(
        bubble,
        100,
        scrollable: find.byType(Scrollable).first,
      );
      // Answered and marked share one collapsed dark fill; the check plus flag
      // keep the two states distinguishable without colour.
      expect(
        find.descendant(of: bubble, matching: find.byIcon(Icons.check)),
        findsOneWidget,
      );
      expect(
        find.descendant(of: bubble, matching: find.byIcon(Icons.flag)),
        findsOneWidget,
      );
      expect(tester.widget<Icon>(check).color, scheme.onSecondaryContainer);

      // Unmount before the next iteration closes the database.
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(milliseconds: 1));
    }
  });

  testWidgets('an unfinished CBT resumes its index and answers', (
    tester,
  ) async {
    final paper = loadFixture('test/fixtures/jee75_fixture.json');
    Future<void> open() async {
      await tester.pumpWidget(
        MaterialApp(
          home: JeeCbtScreen(
            paper: paper,
            attempts: AttemptRepository(db),
            settings: SettingsRepository(db),
            tickInterval: Duration.zero,
          ),
        ),
      );
      await tester.pump();
    }

    Future<void> leave() async {
      await tester.pump(const Duration(milliseconds: 500));
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(milliseconds: 1));
    }

    await open();
    expect(find.text('Resume this attempt?'), findsNothing);

    await tapKey(tester, const ValueKey('jee-option-0-0')); // Q1 answered
    await tapKey(tester, const ValueKey('jee-palette-2')); // jump to Q3
    await leave();

    await open();
    await tester.pumpAndSettle();
    expect(find.text('Resume this attempt?'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('jee-draft-resume')));
    await tester.pumpAndSettle();

    expect(find.text('Question 3 of 75'), findsOneWidget);
    // The palette sits below the question in a lazy list: bring it into view
    // before asserting the restored answered marker.
    final bubble = find.byKey(const ValueKey('jee-palette-0'));
    await tester.scrollUntilVisible(
      bubble,
      100,
      scrollable: find.byType(Scrollable).first,
    );
    expect(
      find.descendant(of: bubble, matching: find.byIcon(Icons.check)),
      findsOneWidget,
    );

    await leave();
  });

  testWidgets('a resumed CBT restores its numeric entry and sign', (
    tester,
  ) async {
    // The resume test above only covers MCQ answers and the index; the
    // Section-B keypad text (with its leading '-') is restored by a separate
    // path (r95 panel). A tall surface keeps the keypad built in the lazy list.
    tester.view.physicalSize = const Size(800, 2000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    // Advanced: only it has a sign key (Main's Section B is digits-only).
    final paper = multiJeePaper(examConfig: ExamConfigs.jeeAdvanced);
    Future<void> open() async {
      await tester.pumpWidget(
        MaterialApp(
          home: JeeCbtScreen(
            paper: paper,
            attempts: AttemptRepository(db),
            settings: SettingsRepository(db),
            tickInterval: Duration.zero,
          ),
        ),
      );
      await tester.pump();
    }

    await open();
    await tapKey(tester, const ValueKey('jee-palette-1'));
    await tapKey(tester, const ValueKey('jee-key-5'));
    await tapKey(tester, const ValueKey('jee-key-sign'));
    expect(numericValue(tester), '-5');

    await tester.pump(const Duration(milliseconds: 500));
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(milliseconds: 1));

    await open();
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('jee-draft-resume')));
    await tester.pumpAndSettle();

    expect(find.text('Question 2 of 2'), findsOneWidget);
    expect(numericValue(tester), '-5');

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(milliseconds: 1));
  });

  testWidgets('a matrix question renders its rows and grades the mapping', (
    tester,
  ) async {
    final paper = PaperImport(
      paperId: 'jee-matrix',
      sourceLabel: 'JEE Matrix',
      examConfig: ExamConfigs.jeeAdvanced,
      sittingLabel: 'Session 1',
      durationMin: 60,
      marks: Marks.standard,
      questions: const <PaperQuestion>[
        PaperQuestion(
          stemText: 'Match the columns',
          options: <String>['one', 'two', 'three', 'four'],
          optionKeys: <String>['A', 'B', 'C', 'D'],
          correctKey: -1,
          correctKeyIsSet: false,
          matrixRows: <String>['A', 'B'],
          matrixColumns: <String>['A', 'B', 'C', 'D'],
          matrixMapping: <String, List<String>>{
            'A': <String>['C'],
            'B': <String>['D'],
          },
          syllabusItemId: 'phy-04-laws-of-motion',
        ),
      ],
    );
    await tester.pumpWidget(
      MaterialApp(
        home: JeeCbtScreen(
          paper: paper,
          attempts: AttemptRepository(db),
          settings: SettingsRepository(db),
          tickInterval: Duration.zero,
        ),
      ),
    );
    await tester.pump();

    // The rows and their labels come from the paper, not a rotated order.
    expect(find.text('A. one'), findsWidgets);
    expect(find.byKey(const ValueKey('jee-matrix-A-C')), findsOneWidget);
    // A row never matches itself.
    expect(find.byKey(const ValueKey('jee-matrix-A-A')), findsNothing);

    await tapKey(tester, const ValueKey('jee-matrix-A-C'));
    await tapKey(tester, const ValueKey('jee-matrix-B-D'));
    await tester.tap(find.byKey(const ValueKey('jee-submit')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('jee-submit-confirm')));
    await tester.pumpAndSettle();

    // The exact mapping scores the +4 the advanced match-list pays.
    expect(find.text('4 / 4'), findsOneWidget);

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(milliseconds: 1));
  });

  testWidgets('a resumed matrix keeps its selections when a cell toggles', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(800, 2000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final paper = PaperImport(
      paperId: 'jee-matrix-resume',
      sourceLabel: 'JEE Matrix',
      examConfig: ExamConfigs.jeeAdvanced,
      sittingLabel: 'Session 1',
      durationMin: 60,
      marks: Marks.standard,
      questions: const <PaperQuestion>[
        PaperQuestion(
          stemText: 'Match the columns',
          options: <String>['one', 'two', 'three', 'four'],
          optionKeys: <String>['A', 'B', 'C', 'D'],
          correctKey: -1,
          correctKeyIsSet: false,
          matrixRows: <String>['A', 'B'],
          matrixColumns: <String>['A', 'B', 'C', 'D'],
          matrixMapping: <String, List<String>>{
            'A': <String>['C'],
            'B': <String>['D'],
          },
          syllabusItemId: 'phy-04-laws-of-motion',
        ),
      ],
    );
    Future<void> open() async {
      await tester.pumpWidget(
        MaterialApp(
          home: JeeCbtScreen(
            paper: paper,
            attempts: AttemptRepository(db),
            settings: SettingsRepository(db),
            tickInterval: Duration.zero,
          ),
        ),
      );
      await tester.pump();
    }

    Future<void> leave() async {
      await tester.pump(const Duration(milliseconds: 500));
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(milliseconds: 1));
    }

    FilterChip chip(String key) =>
        tester.widget<FilterChip>(find.byKey(ValueKey(key)));

    await open();
    await tapKey(tester, const ValueKey('jee-matrix-A-C'));
    await tapKey(tester, const ValueKey('jee-matrix-B-D'));
    await leave();

    await open();
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('jee-draft-resume')));
    await tester.pumpAndSettle();

    // The grid is the restored sheet, not an empty side map (r105 panel).
    expect(chip('jee-matrix-A-C').selected, isTrue);
    expect(chip('jee-matrix-B-D').selected, isTrue);

    // Toggling one more cell must not discard the restored ones.
    await tapKey(tester, const ValueKey('jee-matrix-A-B'));
    expect(chip('jee-matrix-A-C').selected, isTrue);
    expect(chip('jee-matrix-A-B').selected, isTrue);
    expect(chip('jee-matrix-B-D').selected, isTrue);

    await leave();
  });

  testWidgets('a resumed matrix keeps its selections when a cell is toggled', (
    tester,
  ) async {
    final paper = PaperImport(
      paperId: 'jee-matrix-resume',
      sourceLabel: 'JEE Matrix',
      examConfig: ExamConfigs.jeeAdvanced,
      sittingLabel: 'Session 1',
      durationMin: 60,
      marks: Marks.standard,
      questions: const <PaperQuestion>[
        PaperQuestion(
          stemText: 'Match the columns',
          options: <String>['one', 'two', 'three', 'four'],
          correctKey: -1,
          correctKeyIsSet: false,
          matrixRows: <String>['A', 'B'],
          matrixColumns: <String>['A', 'B', 'C', 'D'],
          matrixMapping: <String, List<String>>{
            'A': <String>['C'],
            'B': <String>['D'],
          },
          syllabusItemId: 'phy-04-laws-of-motion',
        ),
      ],
    );
    Future<void> open() async {
      await tester.pumpWidget(
        MaterialApp(
          home: JeeCbtScreen(
            paper: paper,
            attempts: AttemptRepository(db),
            settings: SettingsRepository(db),
            tickInterval: Duration.zero,
          ),
        ),
      );
      await tester.pump();
    }

    Future<void> leave() async {
      await tester.pump(const Duration(milliseconds: 500));
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(milliseconds: 1));
    }

    FilterChip chip(String key) =>
        tester.widget<FilterChip>(find.byKey(ValueKey(key)));

    await open();
    await tapKey(tester, const ValueKey('jee-matrix-A-C'));
    await tapKey(tester, const ValueKey('jee-matrix-B-D'));
    await leave();

    await open();
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('jee-draft-resume')));
    await tester.pumpAndSettle();

    // The grid is restored from the sheet, not an empty side map.
    expect(chip('jee-matrix-A-C').selected, isTrue);
    expect(chip('jee-matrix-B-D').selected, isTrue);

    // Toggling one more cell keeps the restored ones (r105 panel: the next
    // tap used to overwrite them).
    await tapKey(tester, const ValueKey('jee-matrix-A-B'));
    expect(chip('jee-matrix-A-B').selected, isTrue);
    expect(chip('jee-matrix-A-C').selected, isTrue);
    expect(chip('jee-matrix-B-D').selected, isTrue);

    await leave();
  });

  testWidgets('the sign key is Advanced-only', (tester) async {
    // JEE Main Section B is NTA's digits-only integer keypad; only Advanced
    // numericals can be negative (r105 panel).
    tester.view.physicalSize = const Size(800, 2000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    Future<void> open(String exam, String paperId) async {
      await tester.pumpWidget(
        MaterialApp(
          home: JeeCbtScreen(
            paper: multiJeePaper(examConfig: exam, paperId: paperId),
            attempts: AttemptRepository(db),
            settings: SettingsRepository(db),
            tickInterval: Duration.zero,
          ),
        ),
      );
      await tester.pump();
      await tapKey(tester, const ValueKey('jee-palette-1'));
    }

    await open(ExamConfigs.jeeMain, 'jee-sign-main');
    expect(find.byKey(const ValueKey('jee-key-sign')), findsNothing);

    await open(ExamConfigs.jeeAdvanced, 'jee-sign-adv');
    expect(find.byKey(const ValueKey('jee-key-sign')), findsOneWidget);

    await tester.pump(const Duration(milliseconds: 500));
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(milliseconds: 1));
  });

  testWidgets('current-question ring is separated from the bubble fill', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(800, 2000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final paper = loadFixture('test/fixtures/jee75_fixture.json');
    await tester.pumpWidget(
      MaterialApp(
        home: JeeCbtScreen(
          paper: paper,
          attempts: AttemptRepository(db),
          settings: SettingsRepository(db),
          tickInterval: Duration.zero,
        ),
      ),
    );
    await tester.pump();

    final bubbleFinder = find.byKey(const ValueKey('jee-palette-0'));
    await tester.ensureVisible(bubbleFinder);
    await tester.pump();
    final bubble = tester.getRect(bubbleFinder);
    final ring = tester.getRect(
      find.byKey(const ValueKey('jee-palette-ring-0')),
    );
    final room =
        FeatureMetrics.omrPaletteRing + FeatureMetrics.omrPaletteRingGap;
    // The keyed bubble is the full 48 dp tap target (the border paints over
    // its content), and the ring sits one ring+gap outside it.
    expect(ring.size, Size(bubble.width + room * 2, bubble.height + room * 2));
    // Card-coloured gap between the fill and the ring's inner edge.
    expect(
      ring.left + FeatureMetrics.omrPaletteRing,
      bubble.left - FeatureMetrics.omrPaletteRingGap,
    );
    expect(
      ring.top + FeatureMetrics.omrPaletteRing,
      bubble.top - FeatureMetrics.omrPaletteRingGap,
    );
    // Whole-pixel ring: the wrap reserves the odd content pixel so its width
    // is even and the centred row starts on a whole pixel (a half-pixel
    // offset paints one exact column plus two 50 % AA columns).
    final wrapRect = tester.getRect(
      find.byKey(const ValueKey('jee-palette-wrap')),
    );
    expect(wrapRect.width % 2, 0);
    expect(ring.left, ring.left.roundToDouble());
  });

  testWidgets('palette numeral is 14sp w700 and fits the 44px fill', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(800, 2000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final paper = loadFixture('test/fixtures/jee75_fixture.json');
    await tester.pumpWidget(
      MaterialApp(
        home: JeeCbtScreen(
          paper: paper,
          attempts: AttemptRepository(db),
          settings: SettingsRepository(db),
          tickInterval: Duration.zero,
        ),
      ),
    );
    await tester.pump();

    // 75 is the largest index in this paper.
    final bubble = find.byKey(const ValueKey('jee-palette-74'));
    await tester.ensureVisible(bubble);
    await tester.pump();
    final numeralFinder = find.descendant(
      of: bubble,
      matching: find.byType(Text),
    );
    final numeral = tester.widget<Text>(numeralFinder);
    expect(numeral.style?.fontSize, 14);
    expect(numeral.style?.fontWeight, FontWeight.w700);

    // The keyed InkWell is the 48 dp tap target; the painted fill is that
    // box minus the 2 px side, 44 x 44 whatever the glyph size.
    final target = tester.getRect(bubble);
    expect(target.size, const Size(48, 48));
    final fill = target.deflate(2);
    final glyph = tester.getRect(numeralFinder);
    expect(glyph.width, lessThanOrEqualTo(fill.width));
    expect(glyph.height, lessThanOrEqualTo(fill.height));
  });

  testWidgets('palette legend keys are bounded in both themes', (tester) async {
    // Tall surface: the whole palette card stays built, so no key is disposed
    // between the theme passes.
    tester.view.physicalSize = const Size(800, 2000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final paper = loadFixture('test/fixtures/jee75_fixture.json');
    for (final theme in <ThemeData>[appLightTheme(), appDarkTheme()]) {
      await tester.pumpWidget(
        MaterialApp(
          theme: theme,
          home: JeeCbtScreen(
            paper: paper,
            attempts: AttemptRepository(db),
            settings: SettingsRepository(db),
            tickInterval: Duration.zero,
          ),
        ),
      );
      // MaterialApp animates theme changes (~200ms): settle so the second
      // pass reads the dark palette, not the light one's tail frame.
      await tester.pumpAndSettle();

      final scheme = theme.colorScheme;
      final card = theme.cardTheme.color ?? scheme.surfaceContainer;
      await tester.ensureVisible(
        find.byKey(const ValueKey('omr-legend-answered')),
      );
      await tester.pump();

      // Every key carries the bubbles' 2 px control side, so the boundary
      // exists even for a fill that is a calm step on the card.
      const slugs = <String>[
        'answered',
        'not-answered',
        'not-visited',
        'marked',
        'answered-&-marked',
      ];
      for (final slug in slugs) {
        final swatch = tester.widget<Container>(
          find.byKey(ValueKey('omr-legend-swatch-$slug')),
        );
        final side =
            ((swatch.decoration! as BoxDecoration).border! as Border).top;
        expect(side.color, scheme.outline, reason: slug);
        expect(side.width, 2, reason: slug);
        expect(
          _contrast(side.color, card),
          greaterThanOrEqualTo(3.0),
          reason: slug,
        );

        // The marker is a label on the card: onSurface, never the
        // on-container ink that is only legible on its own fill.
        for (final marker in tester.widgetList<Icon>(
          find.descendant(
            of: find.byKey(ValueKey('omr-legend-$slug')),
            matching: find.byType(Icon),
          ),
        )) {
          expect(marker.color, scheme.onSurface, reason: slug);
          expect(
            _contrast(marker.color!, card),
            greaterThanOrEqualTo(4.5),
            reason: slug,
          );
        }
      }
    }
  });

  testWidgets('timer band keeps only the bottom 3:1 rule', (tester) async {
    final paper = loadFixture('test/fixtures/jee75_fixture.json');
    for (final theme in <ThemeData>[appLightTheme(), appDarkTheme()]) {
      await tester.pumpWidget(
        MaterialApp(
          theme: theme,
          home: JeeCbtScreen(
            paper: paper,
            attempts: AttemptRepository(db),
            settings: SettingsRepository(db),
            tickInterval: Duration.zero,
          ),
        ),
      );
      // MaterialApp animates theme changes: settle so the second pass reads
      // the dark decoration, not the light one's tail frame.
      await tester.pumpAndSettle();

      final headerFinder = find.byKey(const ValueKey('jee-timer-header'));
      final header = tester.widget<AnimatedContainer>(headerFinder);
      final decoration = header.decoration! as BoxDecoration;
      expect(decoration.color, theme.colorScheme.surfaceContainerHighest);
      // Round-59: only the bottom seam keeps the outlineVariant rule - the
      // AppBar's 1 px bottom rule is the shared top edge, so a second rule
      // would stack into a 3 px seam.
      final border = decoration.border! as Border;
      expect(border.top, BorderSide.none);
      expect(border.top.width, 0);
      final rule = border.bottom;
      expect(rule.width, 2);
      expect(rule.color, theme.colorScheme.outlineVariant);
      expect(
        _contrast(rule.color, theme.colorScheme.surface),
        greaterThanOrEqualTo(3.0),
      );
      expect(
        tester.getRect(headerFinder).top,
        tester.getRect(find.byType(AppBar)).bottom,
      );
    }
  });

  testWidgets('expiry auto-submits once, saves the attempt and clears the '
      'draft', (tester) async {
    // The JEE shell had the same expiry code as OMR but no test (r95 panel).
    var now = DateTime.utc(2026, 1, 2, 9);
    final settings = SettingsRepository(db);
    final paper = PaperImport(
      paperId: 'jee-expiry',
      sourceLabel: 'Expiry',
      examConfig: ExamConfigs.jeeMain,
      sittingLabel: 'Test',
      durationMin: 1,
      marks: Marks.standard,
      questions: const <PaperQuestion>[
        PaperQuestion(
          correctKey: 0,
          syllabusItemId: 'phy-04-laws-of-motion',
          options: <String>['one', 'two', 'three', 'four'],
        ),
      ],
    );
    await tester.pumpWidget(
      MaterialApp(
        home: JeeCbtScreen(
          paper: paper,
          attempts: AttemptRepository(db),
          settings: settings,
          tickInterval: const Duration(milliseconds: 50),
          clock: () => now,
        ),
      ),
    );
    await tester.pump();

    await tester.tap(find.byKey(const ValueKey('jee-option-0-0')));
    await tester.pump();
    now = now.add(const Duration(minutes: 2));
    await tester.pump(const Duration(milliseconds: 120));
    await tester.pumpAndSettle();

    expect(find.byKey(const ValueKey('jee-result')), findsOneWidget);
    expect(await db.select(db.attempts).get(), hasLength(1));
    expect(await settings.getJson('jee.draft.jee-expiry'), isNull);

    // The ticker is stopped: further ticks save no second attempt.
    now = now.add(const Duration(minutes: 5));
    await tester.pump(const Duration(milliseconds: 120));
    expect(await db.select(db.attempts).get(), hasLength(1));

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(milliseconds: 1));
  });
  testWidgets('JEE Advanced numeric accepts a decimal and grades it', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(800, 2000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final paper = PaperImport(
      paperId: 'jee-adv-decimal',
      sourceLabel: 'JEE Advanced',
      examConfig: ExamConfigs.jeeAdvanced,
      sittingLabel: 'Paper 1',
      durationMin: 60,
      marks: Marks.standard,
      questions: <PaperQuestion>[
        PaperQuestion(
          stemText: 'Decimal key',
          correctKey: -1,
          correctKeyText: '0.25',
          syllabusItemId: 'phy-04-laws-of-motion',
        ),
      ],
    );
    await tester.pumpWidget(
      MaterialApp(
        home: JeeCbtScreen(
          paper: paper,
          attempts: AttemptRepository(db),
          settings: SettingsRepository(db),
          tickInterval: Duration.zero,
        ),
      ),
    );
    await tester.pump();

    // Advanced always allows the dot.
    expect(find.byKey(const ValueKey('jee-key-dot')), findsOneWidget);
    for (final key in <String>['0', 'dot', '2', '5']) {
      await tapKey(tester, ValueKey('jee-key-$key'));
    }
    expect(numericValue(tester), '0.25');

    await tester.tap(find.byKey(const ValueKey('jee-submit')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('jee-submit-confirm')));
    await tester.pumpAndSettle();

    expect(find.text('4 / 4'), findsOneWidget);

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(milliseconds: 1));
  });

  testWidgets('2x text scale renders the CBT without overflow', (tester) async {
    // A phone viewport: a wide one hides horizontal overflow (r106 critic).
    tester.view.physicalSize = const Size(411, 891);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      MaterialApp(
        home: MediaQuery(
          data: const MediaQueryData(textScaler: TextScaler.linear(2)),
          child: JeeCbtScreen(
            paper: multiJeePaper(),
            attempts: AttemptRepository(db),
            settings: SettingsRepository(db),
            tickInterval: Duration.zero,
          ),
        ),
      ),
    );
    await tester.pump();
    // An overflowing row reports a FlutterError in debug.
    expect(tester.takeException(), isNull);

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(milliseconds: 1));
  });

  testWidgets('a JEE Main decimal key gets the dot and survives resume', (
    tester,
  ) async {
    // Main is integer-only by default, but an imported paper can carry a
    // decimal key: without the dot the question could never be answered
    // correctly and a stored decimal was reparsed as an integer ('0.25' ->
    // '25') on resume (r99 panel).
    tester.view.physicalSize = const Size(800, 2000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final paper = PaperImport(
      paperId: 'jee-main-decimal',
      sourceLabel: 'JEE Main',
      examConfig: ExamConfigs.jeeMain,
      sittingLabel: 'Session 1',
      durationMin: 60,
      marks: Marks.standard,
      questions: <PaperQuestion>[
        PaperQuestion(
          stemText: 'Decimal key on Main',
          correctKey: -1,
          correctKeyText: '0.25',
          syllabusItemId: 'phy-04-laws-of-motion',
        ),
        PaperQuestion(
          stemText: 'Plain integer',
          correctKey: 5,
          syllabusItemId: 'math-01-sets-and-relations',
        ),
      ],
    );
    Future<void> open() async {
      await tester.pumpWidget(
        MaterialApp(
          home: JeeCbtScreen(
            paper: paper,
            attempts: AttemptRepository(db),
            settings: SettingsRepository(db),
            tickInterval: Duration.zero,
          ),
        ),
      );
      await tester.pump();
    }

    await open();
    expect(find.byKey(const ValueKey('jee-key-dot')), findsOneWidget);
    for (final key in <String>['0', 'dot', '2', '5']) {
      await tapKey(tester, ValueKey('jee-key-$key'));
    }
    expect(numericValue(tester), '0.25');

    await tester.pump(const Duration(milliseconds: 500));
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(milliseconds: 1));

    await open();
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('jee-draft-resume')));
    await tester.pumpAndSettle();
    expect(numericValue(tester), '0.25');

    // The next question keeps the integer keypad: the mode is per question.
    await tapKey(tester, const ValueKey('jee-palette-1'));
    // The switcher animates the old card out; let it finish first.
    await tester.pumpAndSettle();
    expect(find.text('Question 2 of 2'), findsOneWidget);
    expect(find.byKey(const ValueKey('jee-key-dot')), findsNothing);

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(milliseconds: 1));
  });
}

/// WCAG 2.x contrast ratio between two opaque colours.
double _contrast(Color a, Color b) {
  final la = a.computeLuminance();
  final lb = b.computeLuminance();
  final hi = la > lb ? la : lb;
  final lo = la > lb ? lb : la;
  return (hi + 0.05) / (lo + 0.05);
}
