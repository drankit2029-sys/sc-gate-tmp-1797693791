import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:study_companion/data/db/app_database.dart';
import 'package:study_companion/main.dart';

void main() {
  late AppDatabase db;
  late AppContainer container;

  setUp(() {
    db = AppDatabase(NativeDatabase.memory());
    container = AppContainer(db);
  });

  tearDown(() => db.close());

  testWidgets('mistake vault: empty, add through the editor, delete', (
    tester,
  ) async {
    await tester.pumpWidget(
      StudyCompanionApp(
        container: container,
        debugAdsConsent: (_) async => false,
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('No mistakes logged yet'), findsOneWidget);

    // Empty vault: the card CTA is the single add affordance (no FAB), and
    // the shell leaves a short content area, so scroll it into view first.
    final emptyCta = find.byKey(const ValueKey('vault-empty-add'));
    await tester.ensureVisible(emptyCta);
    await tester.pumpAndSettle();
    await tester.tap(emptyCta);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Type mistake'));
    await tester.pumpAndSettle();

    await tester.enterText(
      find.byKey(const ValueKey('editor-front')),
      'Forgot the units',
    );
    await tester.enterText(
      find.byKey(const ValueKey('editor-back')),
      'Always check units',
    );
    await tester.tap(find.text('Save'));
    await tester.pumpAndSettle();

    expect(find.text('Forgot the units'), findsOneWidget);
    expect(find.text('No mistakes logged yet'), findsNothing);

    await tester.tap(find.byTooltip('Card actions'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Delete'));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(FilledButton, 'Delete'));
    await tester.pumpAndSettle();

    expect(find.text('Forgot the units'), findsNothing);
    expect(find.text('No mistakes logged yet'), findsOneWidget);

    // Dispose the tree inside the test so drift's zero-duration stream
    // cleanup timer fires before the framework's pending-timer invariant.
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(milliseconds: 1));
  });

  testWidgets('startup failure offers retry and details, not a dead launch', (
    tester,
  ) async {
    var retries = 0;
    await tester.pumpWidget(
      StartupFailureApp(
        error: StateError('database is corrupt'),
        onRetry: () async {
          retries++;
        },
      ),
    );

    expect(find.text('Study Companion could not start'), findsOneWidget);
    expect(find.textContaining('database is corrupt'), findsOneWidget);
    expect(find.textContaining('has not been deleted'), findsOneWidget);
    // Without a reset action (web), the copy names the browser remedy.
    expect(find.textContaining('clearing this site'), findsOneWidget);
    expect(find.textContaining('Starting fresh'), findsNothing);

    await tester.tap(find.byKey(const ValueKey('startup-retry')));
    await tester.pumpAndSettle();
    expect(retries, 1);
  });

  testWidgets('starting fresh needs a confirmation and re-arms on failure', (
    tester,
  ) async {
    var resets = 0;
    var fail = true;
    // No outer MaterialApp: in production this widget IS the root, and the
    // dialog must find the navigator it builds itself (r106 critic).
    await tester.pumpWidget(
      StartupFailureApp(
        error: StateError('database is corrupt'),
        onRetry: () async {},
        onReset: () async {
          resets++;
          if (fail) throw StateError('disk full');
        },
      ),
    );

    TextButton resetButton() =>
        tester.widget<TextButton>(find.byKey(const ValueKey('startup-reset')));

    // Cancelling the dialog changes nothing.
    await tester.tap(find.byKey(const ValueKey('startup-reset')));
    await tester.pumpAndSettle();
    expect(find.text('Start with a fresh database?'), findsOneWidget);
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    expect(resets, 0);

    // A failed rename is caught (no unhandled error) and the button re-arms.
    await tester.tap(find.byKey(const ValueKey('startup-reset')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('startup-reset-confirm')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(resets, 1);
    // The failure is reported through the app's own messenger, not asserted.
    expect(find.textContaining('Could not start fresh'), findsOneWidget);
    expect(resetButton().onPressed, isNotNull);

    // And it still works once the rename succeeds.
    fail = false;
    await tester.tap(find.byKey(const ValueKey('startup-reset')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('startup-reset-confirm')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(resets, 2);
  });
}
