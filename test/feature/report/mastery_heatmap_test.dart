// The mastery heatmap: weakest first, banded by the coach's weak line, with a
// spoken label per cell (colour is never the only signal).

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:study_companion/feature/report/mastery_heatmap.dart';

/// The one scheme the app under test and the expectations share.
final ColorScheme scheme = ColorScheme.fromSeed(
  seedColor: const Color(0xFF3366AA),
);

Widget _app(List<MasteryCell> cells) => MaterialApp(
  theme: ThemeData(colorScheme: scheme),
  home: Scaffold(
    body: SingleChildScrollView(child: MasteryHeatmap(cells: cells)),
  ),
);

void main() {
  test('bands split at the coach weak line', () {
    expect(MasteryBand.of(0), MasteryBand.starting);
    expect(MasteryBand.of(0.3), MasteryBand.shaky);
    expect(MasteryBand.of(0.5), MasteryBand.developing);
    // MasteryState.isWeak flags below 0.55 with enough confidence, so the
    // map must not paint 0.54 as solid.
    expect(MasteryBand.of(0.54), MasteryBand.developing);
    expect(MasteryBand.of(0.55), MasteryBand.solid);
    expect(MasteryBand.of(1), MasteryBand.strong);
  });

  testWidgets('cells are weakest first and carry the numbers', (tester) async {
    await tester.pumpWidget(
      _app(const [
        (
          chapterId: 'c-strong',
          title: 'Laws of motion',
          mastery: 0.9,
          attempts: 30,
        ),
        (
          chapterId: 'c-weak',
          title: 'Rotational motion',
          mastery: 0.1,
          attempts: 4,
        ),
        (
          chapterId: 'c-mid',
          title: 'Thermodynamics',
          mastery: 0.5,
          attempts: 12,
        ),
      ]),
    );

    expect(find.byKey(const ValueKey('mastery-c-weak')), findsOneWidget);
    expect(find.byKey(const ValueKey('mastery-c-mid')), findsOneWidget);
    expect(find.byKey(const ValueKey('mastery-c-strong')), findsOneWidget);

    // Tooltip order is tree order: weakest first.
    final tips = tester
        .widgetList<Tooltip>(find.byType(Tooltip))
        .map((tooltip) => tooltip.message)
        .toList();
    expect(tips, hasLength(3));
    expect(tips[0], 'Rotational motion: 10% mastery over 4 attempts');
    expect(tips[1], 'Thermodynamics: 50% mastery over 12 attempts');
    expect(tips[2], 'Laws of motion: 90% mastery over 30 attempts');

    // Each band has its own fill from the theme roles.
    Color fillOf(String id) {
      final box = tester.widget<Container>(find.byKey(ValueKey('mastery-$id')));
      return (box.decoration! as BoxDecoration).color!;
    }

    expect(fillOf('c-weak'), MasteryBand.starting.color(scheme));
    expect(fillOf('c-mid'), MasteryBand.developing.color(scheme));
    expect(fillOf('c-strong'), MasteryBand.strong.color(scheme));

    // The legend names every band in words.
    for (final band in MasteryBand.values) {
      expect(find.text(band.label), findsOneWidget);
    }
  });

  testWidgets('an empty map renders the card with no cells', (tester) async {
    await tester.pumpWidget(_app(const []));
    expect(find.text('Chapter mastery'), findsOneWidget);
    expect(find.byType(Tooltip), findsNothing);
  });
}
