// The read-only FSRS preset store: a newer version's parameters are kept
// and displayed, never scheduled.

import 'dart:convert';

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:study_companion/data/db/app_database.dart';
import 'package:study_companion/data/repositories/study_repository.dart';

void main() {
  late AppDatabase db;
  late SettingsRepository settings;

  setUp(() {
    db = AppDatabase(NativeDatabase.memory());
    settings = SettingsRepository(db);
  });

  tearDown(() => db.close());

  test('a stored FSRS-7 preset is read back read-only', () async {
    expect(await settings.getFsrsPreset(), isNull);

    final stored = await settings.setFsrsPreset(List<Object?>.filled(34, 0.5));
    expect(stored!.version, 'FSRS-7');
    expect(stored.canSchedule, isFalse);

    final read = await settings.getFsrsPreset();
    expect(read!.weights, hasLength(34));
    expect(read.notice, contains('not in this build'));
  });

  test('an unknown parameter count is not stored', () async {
    expect(await settings.setFsrsPreset(List<Object?>.filled(20, 1)), isNull);
    expect(await settings.getFsrsPreset(), isNull);
  });

  test('corrupt stored JSON reads as no preset', () async {
    await settings.setJson(SettingsRepository.fsrsPresetKey, '{not json');
    expect(await settings.getFsrsPreset(), isNull);
  });

  test('a draft image path is rewritten even when JSON escapes it', () async {
    // A Windows path is stored with doubled backslashes; a raw string
    // replace never matched it, and the migrated capture was then swept
    // (r105 panel).
    const oldPath = r'C:\Users\ankit\captures\mistake-1.jpg';
    const newPath = r'C:\Users\ankit\support\captures\mistake-1.jpg';
    await settings.setJson(
      'draft.card.1',
      jsonEncode(<String, Object?>{'title': 'x', 'imagePath': oldPath}),
    );
    await settings.setJson(
      'draft.card.2',
      jsonEncode(<String, Object?>{'title': 'untouched'}),
    );

    await settings.rewriteDraftPaths(<String, String>{oldPath: newPath});

    final rewritten = await settings.getJson('draft.card.1');
    expect(jsonDecode(rewritten!)['imagePath'], newPath);
    expect(jsonDecode(rewritten)['title'], 'x');
    expect(
      await settings.getJson('draft.card.2'),
      jsonEncode(<String, Object?>{'title': 'untouched'}),
    );
  });
}
