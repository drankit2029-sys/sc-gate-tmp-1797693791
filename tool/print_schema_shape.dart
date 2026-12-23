// Prints the current schema shape (PRAGMA table_info per table) as a Dart
// map literal for test/data/schema_snapshot_test.dart.
//
// Run from the repo root: dart run tool/print_schema_shape.dart

// ignore_for_file: avoid_print

import 'package:drift/native.dart';
import 'package:study_companion/data/db/app_database.dart';

Future<void> main() async {
  final db = AppDatabase(NativeDatabase.memory());
  final tables = await db
      .customSelect(
        "SELECT name FROM sqlite_master WHERE type = 'table' "
        "AND name NOT LIKE 'sqlite_%' ORDER BY name",
      )
      .get();
  print('const Map<String, Map<String, String>> _columnShape = {');
  for (final row in tables) {
    final table = row.data['name'] as String;
    final columns = await db.customSelect('PRAGMA table_info($table)').get();
    print("  '$table': <String, String>{");
    for (final column in columns) {
      final data = column.data;
      final type = data['type'];
      final notNull = data['notnull'];
      final default_ = data['dflt_value'];
      final pk = data['pk'];
      String dart(Object? value) => '$value'
          .replaceAll(r'\', r'\\')
          .replaceAll("'", r"\'")
          .replaceAll(r'$', r'\$');
      print(
        "    '${data['name']}': '${dart(type)}:${dart(notNull)}:"
        "${dart(default_)}:${dart(pk)}',",
      );
    }
    print('  },');
  }
  print('};');
  await db.close();
}
