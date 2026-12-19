// The app's theme-mode load/save had no test - only the Settings widget's
// callback was covered (r96 panel). These pump the real app with a seeded
// settings row and read the MaterialApp it builds.

import 'dart:convert';

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:study_companion/data/db/app_database.dart';
import 'package:study_companion/data/repositories/study_repository.dart';
import 'package:study_companion/main.dart';

void main() {
  late AppDatabase db;

  setUp(() => db = AppDatabase(NativeDatabase.memory()));
  tearDown(() => db.close());

  /// Launches the app and returns the resolved theme mode.
  ///
  /// Bounded pumps, not pumpAndSettle: the shell runs continuous work (a
  /// ticking countdown among it), so "settled" never arrives and the first
  /// version of this test hung the gate for its 10-minute timeout (r96).
  Future<ThemeMode> launch(WidgetTester tester) async {
    await tester.pumpWidget(
      StudyCompanionApp(
        container: AppContainer(db),
        debugAdsConsent: (_) async => false,
      ),
    );
    // The stored choice is read from the in-memory database on a microtask,
    // then the MaterialApp animates the theme in (200 ms default).
    for (var i = 0; i < 5; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    // Null means the MaterialApp default, which is the system mode.
    final mode =
        tester.widget<MaterialApp>(find.byType(MaterialApp).first).themeMode ??
        ThemeMode.system;
    // Unmount inside the test so drift's stream-cleanup timer fires here
    // instead of lingering as a pending timer (the reason the first version
    // hung the gate).
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(milliseconds: 1));
    return mode;
  }

  testWidgets('no stored choice follows the system', (tester) async {
    expect(await launch(tester), ThemeMode.system);
  });

  testWidgets('a stored JSON name is applied', (tester) async {
    await SettingsRepository(db)
        .setJson(SettingsRepository.themeModeKey, jsonEncode('dark'));
    expect(await launch(tester), ThemeMode.dark);
  });

  testWidgets('a legacy bare name is applied', (tester) async {
    // Older installs wrote the raw name, not JSON text.
    await SettingsRepository(db)
        .setJson(SettingsRepository.themeModeKey, 'light');
    expect(await launch(tester), ThemeMode.light);
  });

  testWidgets('an unknown name keeps the system default', (tester) async {
    await SettingsRepository(db)
        .setJson(SettingsRepository.themeModeKey, jsonEncode('sepia'));
    expect(await launch(tester), ThemeMode.system);
  });

  testWidgets('a non-string value keeps the system default', (tester) async {
    await SettingsRepository(db).setJson(SettingsRepository.themeModeKey, '42');
    expect(await launch(tester), ThemeMode.system);
  });
}
