// The bundled diagrams are authored on opaque white; the frame around them
// must not turn them into white squares in dark mode.

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:study_companion/core/theme/app_theme.dart';
import 'package:study_companion/feature/common/question_diagram.dart';

void main() {
  testWidgets('the diagram frame stays light in dark mode', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: appDarkTheme(),
        home: const Scaffold(
          body: QuestionDiagram(asset: 'assets/question_bank/diagrams/x.png'),
        ),
      ),
    );
    await tester.pump();

    final box = tester.widget<DecoratedBox>(
      find
          .descendant(
            of: find.byType(QuestionDiagram),
            matching: find.byType(DecoratedBox),
          )
          .first,
    );
    final decoration = box.decoration as BoxDecoration;
    expect(decoration.color, const Color(0xFFFDFCFF));
  });
}
