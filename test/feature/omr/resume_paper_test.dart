// An unfinished attempt can be resumed (or discarded) without re-picking the
// paper file: the raw paper JSON is stored beside the draft.

import 'dart:convert';
import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:study_companion/core/import/paper_import.dart';
import 'package:study_companion/core/syllabus/syllabus_seed.dart';
import 'package:study_companion/data/db/app_database.dart';
import 'package:study_companion/data/repositories/study_repository.dart';
import 'package:study_companion/feature/omr/attempt_draft.dart';
import 'package:study_companion/feature/omr/omr_screen.dart';
import 'package:study_companion/feature/omr/paper_keys.dart';

void main() {
  late AppDatabase db;
  late SettingsRepository settings;
  late String paperBody;
  late String paperId;

  setUp(() async {
    db = AppDatabase(NativeDatabase.memory());
    settings = SettingsRepository(db);
    paperBody = File('assets/sample-paper.json').readAsStringSync();
    paperId = PaperImportParser.parse(
      paperBody,
      knownSyllabusIds: const <String>{},
    ).paper!.paperId;
  });

  tearDown(() => db.close());

  Future<void> seedUnfinished() async {
    await settings.setJson('omr.paper.$paperId', paperBody);
    await settings.setJson('omr.keys.$paperId', '[0]');
    final paper = applyPaperKeys(
      PaperImportParser.parse(
        paperBody,
        knownSyllabusIds: const <String>{},
      ).paper!,
      '[0]',
    );
    await settings.setJson(
      'omr.draft.$paperId.full',
      jsonEncode({
        'paperId': paperId,
        'mode': 'full',
        'index': 0,
        'startedAt': DateTime.now().toUtc().toIso8601String(),
        'savedAt': DateTime.now().toUtc().toIso8601String(),
        'remainingMs': 600000,
        'answers': <Object?>[],
        'paperFingerprint': paperContentFingerprint(paper),
      }),
    );
  }

  /// One minimal stored draft under [key] (OMR mode or `jee.draft.`).
  ///
  /// Carries the content fingerprint the screen will check on resume; a
  /// draft without one is discarded by design (it may belong to an edited
  /// paper).
  Future<void> seedDraft(String key) async {
    final parsed = PaperImportParser.parse(
      paperBody,
      knownSyllabusIds: const <String>{},
    ).paper!;
    final paper = applyPaperKeys(
      parsed,
      await settings.getJson(paperKeysSetting(paperId)),
    );
    await settings.setJson(
      key,
      jsonEncode({
        'paperId': paperId,
        'index': 0,
        'startedAt': DateTime.now().toUtc().toIso8601String(),
        'savedAt': DateTime.now().toUtc().toIso8601String(),
        'remainingMs': 600000,
        'answers': <Object?>[],
        'paperFingerprint': paperContentFingerprint(paper),
      }),
    );
  }

  Future<void> pump(WidgetTester tester, {double textScale = 1}) async {
    tester.view.physicalSize = const Size(800, 2400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (context) => MediaQuery(
            data: MediaQuery.of(context)
                .copyWith(textScaler: TextScaler.linear(textScale)),
            child: OmrScreen(
              attempts: AttemptRepository(db),
              settings: settings,
              cards: CardRepository(db),
              seedLoader: () async => SyllabusSeed.parse(
                File('assets/syllabus_seed.json').readAsStringSync(),
              ),
              pickPaperJson: () async => null,
              loadSamplePaper: () async => paperBody,
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  testWidgets('an unfinished attempt is offered and resumes into the paper', (
    tester,
  ) async {
    await seedUnfinished();
    await pump(tester);

    expect(find.byKey(ValueKey('omr-resume-$paperId-full')), findsOneWidget);
    await tester.tap(find.byKey(ValueKey('omr-resume-start-$paperId-full')));
    await tester.pumpAndSettle();

    // The attempt reopened from the stored paper alone.
    expect(find.byKey(const ValueKey('omr-attempt')), findsOneWidget);
    // The resume card already confirmed: no second dialog (r103 panel).
    expect(find.text('Resume this attempt?'), findsNothing);

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(milliseconds: 1));
  });

  testWidgets('2x text scale opens the attempt without overflow', (
    tester,
  ) async {
    await seedUnfinished();
    await pump(tester, textScale: 2);

    await tester.tap(find.byKey(ValueKey('omr-resume-start-$paperId-full')));
    await tester.pumpAndSettle();

    // An overflowing row reports a FlutterError in debug (r94 panel: the
    // dense attempt screens had no 2x coverage).
    expect(tester.takeException(), isNull);

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(milliseconds: 1));
  });

  testWidgets('an expired draft is graded and archived, not deleted', (
    tester,
  ) async {
    await seedUnfinished();
    // Time ran out while the app was closed: the draft has answers but no
    // clock left.
    final stored = jsonDecode(
      (await settings.getJson('omr.draft.$paperId.full'))!,
    ) as Map<String, Object?>;
    await settings.setJson(
      'omr.draft.$paperId.full',
      jsonEncode({
        ...stored,
        'remainingMs': 0,
        'answers': <Object?>[
          <String, Object?>{'q': 0, 'o': 1, 'm': false},
        ],
      }),
    );
    await pump(tester);

    expect(find.text('Unfinished attempt - time ran out'), findsOneWidget);
    await tester.tap(find.byKey(ValueKey('omr-resume-start-$paperId-full')));
    await tester.pumpAndSettle();

    // The answers became a saved attempt instead of vanishing with the
    // draft (r94 panel).
    final attempts = await AttemptRepository(db).recentAttempts();
    expect(attempts, hasLength(1));
    expect(await settings.getJson('omr.draft.$paperId.full'), isNull);

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(milliseconds: 1));
  });

  testWidgets('discarding removes both the draft and the stored paper', (
    tester,
  ) async {
    await seedUnfinished();
    await pump(tester);

    await tester.tap(find.byKey(ValueKey('omr-resume-discard-$paperId-full')));
    await tester.pumpAndSettle();

    expect(find.byKey(ValueKey('omr-resume-$paperId-full')), findsNothing);
    expect(await settings.getJson('omr.paper.$paperId'), isNull);
    expect(await settings.getJson('omr.draft.$paperId.full'), isNull);
    expect(await settings.getJson('omr.keys.$paperId'), isNull);
  });

  testWidgets('a submitted attempt leaves no resume card behind', (
    tester,
  ) async {
    // Paper stored, but the draft is gone (the save transaction cleared it).
    await settings.setJson('omr.paper.$paperId', paperBody);
    await pump(tester);

    expect(find.byKey(ValueKey('omr-resume-$paperId-full')), findsNothing);
  });

  testWidgets('a JEE-only draft is listed and opens the JEE screen', (
    tester,
  ) async {
    await settings.setJson('omr.paper.$paperId', paperBody);
    await seedDraft('jee.draft.$paperId');
    await pump(tester);

    expect(find.byKey(ValueKey('omr-resume-$paperId-jee')), findsOneWidget);
    expect(find.textContaining('· JEE CBT'), findsOneWidget);

    await tester.tap(find.byKey(ValueKey('omr-resume-start-$paperId-jee')));
    await tester.pumpAndSettle();

    // The resume card already confirmed: the JEE screen restores the draft
    // without a second dialog (r103 panel).
    expect(find.text('Resume this attempt?'), findsNothing);

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(milliseconds: 1));
  });

  testWidgets('discarding one mode keeps the paper a JEE draft still needs', (
    tester,
  ) async {
    await settings.setJson('omr.paper.$paperId', paperBody);
    await settings.setJson('omr.keys.$paperId', '[0]');
    await seedDraft('omr.draft.$paperId.full');
    await seedDraft('jee.draft.$paperId');
    await pump(tester);

    await tester.tap(find.byKey(ValueKey('omr-resume-discard-$paperId-full')));
    await tester.pumpAndSettle();

    expect(await settings.getJson('omr.draft.$paperId.full'), isNull);
    expect(await settings.getJson('jee.draft.$paperId'), isNotNull);
    expect(await settings.getJson('omr.paper.$paperId'), isNotNull);
    expect(await settings.getJson('omr.keys.$paperId'), isNotNull);
    // The JEE draft is still resumable: the card stays, now as jee.
    expect(find.byKey(ValueKey('omr-resume-$paperId-jee')), findsOneWidget);
    expect(find.textContaining('· JEE CBT'), findsOneWidget);

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(milliseconds: 1));
  });
}
