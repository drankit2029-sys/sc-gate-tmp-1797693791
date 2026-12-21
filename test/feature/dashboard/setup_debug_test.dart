// Temporary: prints the dashboard card geometry while the first-run card
// is under construction.
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:study_companion/core/syllabus/syllabus_seed.dart';
import 'package:study_companion/core/theme/app_theme.dart';
import 'package:study_companion/data/db/app_database.dart';
import 'package:study_companion/data/repositories/question_repository.dart';
import 'package:study_companion/data/repositories/study_repository.dart';
import 'package:study_companion/feature/dashboard/dashboard_screen.dart';

void main() {
  testWidgets('geometry', (tester) async {
    tester.view.physicalSize = const Size(800, 2000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    await tester.pumpWidget(
      MaterialApp(
        theme: appLightTheme(),
        home: DashboardScreen(
          reviews: ReviewRepository(db, SettingsRepository(db)),
          attempts: AttemptRepository(db),
          settings: SettingsRepository(db),
          cards: CardRepository(db),
          progress: ProgressRepository(db),
          loadSeed: () async => SyllabusSeed.parse(
            '{"version": 1, "items": []}',
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final cards = find.byType(Card);
    for (var i = 0; i < tester.widgetList(cards).length; i++) {
      debugPrint('card $i: ${tester.getRect(cards.at(i))}');
    }
  });
}
