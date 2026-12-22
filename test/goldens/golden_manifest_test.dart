// Every committed golden must be compared by the harness.
//
// `flutter test --update-goldens` never deletes a PNG whose test is gone, so
// a stale file keeps looking like coverage of a screen that no test renders
// (r106 critic: attempt history had two).

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

void main() {
  test('every golden file is referenced by the golden harness', () {
    final source = File('test/goldens/app_screens_golden_test.dart')
        .readAsStringSync();
    final unreferenced = <String>[
      for (final entity in Directory('test/goldens/golden').listSync())
        if (entity is File && entity.path.endsWith('.png'))
          if (!source.contains(
            entity.uri.pathSegments.last.replaceAll(
              RegExp(r'_(light|dark)\.png$'),
              '',
            ),
          ))
            entity.path,
    ];
    expect(unreferenced, isEmpty);
  });
}
