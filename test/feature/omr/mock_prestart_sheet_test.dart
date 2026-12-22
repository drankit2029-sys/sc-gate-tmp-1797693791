// The pre-start mock sheet: coverage honesty, seed shuffle, start/cancel.

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:study_companion/core/mock/mock_paper_builder.dart';
import 'package:study_companion/feature/omr/omr_screen.dart';

void main() {
  late int? result;
  late bool opened;

  Future<void> open(
    WidgetTester tester,
    List<int> coverage, {
    int seed = 12345,
  }) async {
    tester.view.physicalSize = const Size(800, 1600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    result = null;
    opened = false;
    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (context) => Center(
            child: ElevatedButton(
              onPressed: () async {
                opened = true;
                result = await Navigator.of(context).push<int>(
                  MaterialPageRoute<int>(
                    builder: (_) => MockPrestartSheet(
                      pattern: neetPattern,
                      coverage: coverage,
                      initialSeed: seed,
                    ),
                  ),
                );
              },
              child: const Text('open'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    expect(opened, isTrue);
  }

  testWidgets('a short section says the shortfall in words', (tester) async {
    // Physics full, Chemistry short by 5, Botany and Zoology empty.
    await open(tester, <int>[45, 40, 0, 0]);

    // The supply is an upper bound (shared Biology pools, gradeability),
    // so every count says "up to" (r105 panel).
    expect(find.text('up to 45 / 45'), findsOneWidget);
    expect(find.text('up to 40 / 45 · short by 5'), findsOneWidget);
    expect(find.text('up to 0 / 45 · short by 45'), findsNWidgets(2));
    // The short rows carry an icon, not colour alone.
    expect(find.byIcon(Icons.error_outline), findsNWidgets(3));
    expect(find.byIcon(Icons.check_circle_outline), findsOneWidget);
  });

  testWidgets('shuffle changes the variant and Start returns it', (
    tester,
  ) async {
    await open(tester, <int>[45, 45, 45, 45]);
    expect(find.text('Paper variant #12345'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('omr-mock-shuffle')));
    await tester.pumpAndSettle();
    expect(find.text('Paper variant #12345'), findsNothing);
    final shown = tester
        .widgetList<Text>(find.textContaining('Paper variant #'))
        .single
        .data!;
    final seed = int.parse(shown.split('#').last);

    await tester.tap(find.byKey(const ValueKey('omr-mock-start')));
    await tester.pumpAndSettle();
    expect(result, seed);
  });

  testWidgets('an empty bank disables Start and says why', (tester) async {
    await open(tester, <int>[0, 0, 0, 0]);

    expect(find.textContaining('no questions this paper can use'), findsOne);
    final button = tester.widget<FilledButton>(
      find.byKey(const ValueKey('omr-mock-start')),
    );
    expect(button.onPressed, isNull);
  });

  testWidgets('closing the sheet returns null', (tester) async {
    await open(tester, <int>[1, 1, 1, 1]);

    await tester.tap(find.byTooltip('Close'));
    await tester.pumpAndSettle();
    expect(result, isNull);
  });
}
