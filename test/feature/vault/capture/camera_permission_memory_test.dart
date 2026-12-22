// The real camera "asked before" store: it used to be faked in every test, so
// the persisted contract itself was never exercised (r106 critic).

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:study_companion/data/db/app_database.dart';
import 'package:study_companion/data/repositories/study_repository.dart';
import 'package:study_companion/feature/vault/capture/camera_permission_memory.dart';

void main() {
  test('the asked-before flag round-trips through settings', () async {
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    final memory = CameraPermissionMemory(SettingsRepository(db));

    expect(await memory.wasAsked(), isFalse);
    await memory.markAsked();
    expect(await memory.wasAsked(), isTrue);

    // A fresh instance reads the stored value: the point of persisting it
    // is surviving process death.
    final reopened = CameraPermissionMemory(SettingsRepository(db));
    expect(await reopened.wasAsked(), isTrue);
  });
}
