// The shared palette bubble: geometry guards at the extremes the palettes
// actually meet (3-digit numbers, 200% text scale) and the content it owns
// (numeral plus markers).

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:study_companion/feature/common/palette_bubble.dart';
import 'package:study_companion/feature/common/palette_state.dart';

Widget _bubble({double textScale = 1}) {
  return MaterialApp(
    home: MediaQuery(
      data: MediaQueryData(textScaler: TextScaler.linear(textScale)),
      child: Center(
        child: PaletteBubble(
          index: 180,
          keyPrefix: 'omr',
          current: true,
          background: const Color(0xFF30323A),
          foreground: const Color(0xFFFFFFFF),
          state: PaletteState.answeredAndMarked,
          onTap: () {},
        ),
      ),
    ),
  );
}

void main() {
  testWidgets('the bubble keeps its 48 px box and ring', (tester) async {
    await tester.pumpWidget(_bubble());

    expect(tester.getSize(find.byType(PaletteBubble)), const Size(48, 48));
    expect(find.byKey(const ValueKey('omr-palette-ring-180')), findsOneWidget);
    expect(find.byKey(const ValueKey('omr-palette-180')), findsOneWidget);
  });

  testWidgets('a 3-digit numeral fits at 200% text scale', (tester) async {
    // FittedBox(scaleDown) is what keeps the numeral inside the 44 px fill;
    // this guards it against a future layout change.
    await tester.pumpWidget(_bubble(textScale: 2));

    expect(tester.takeException(), isNull);
    expect(tester.getSize(find.byType(PaletteBubble)), const Size(48, 48));
  });
}
