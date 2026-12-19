/// Guards the committed Drift web assets against the pinned Drift version.
///
/// `web/sqlite3.wasm` and `web/drift_worker.dart.js` are downloaded from a
/// Drift release, and nothing else links them to `pubspec.lock`: a Drift bump
/// would keep the web build green and fail only at runtime in a browser
/// (r94 panel). `web/DRIFT_ASSETS_VERSION` records the release they came
/// from; this test fails when it no longer matches the locked package.
library;

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// The locked version of [package] in pubspec.lock.
String? _lockedVersion(String lock, String package) {
  final match = RegExp(
    '^  $package:\\n(?:.*\\n)*?    version: "([^"]+)"',
    multiLine: true,
  ).firstMatch(lock);
  return match?.group(1);
}

void main() {
  test('the web assets come from the locked Drift release', () {
    final locked = _lockedVersion(
      File('pubspec.lock').readAsStringSync(),
      'drift',
    );
    expect(locked, isNotNull, reason: 'drift is not in pubspec.lock');

    final recorded = File('web/DRIFT_ASSETS_VERSION')
        .readAsLinesSync()
        .first
        .trim();
    expect(
      recorded,
      locked,
      reason:
          're-download sqlite3.wasm and drift_worker.dart.js from the '
          'drift-$locked release and update web/DRIFT_ASSETS_VERSION',
    );
  });

  test('both web assets are committed and non-empty', () {
    for (final path in const ['web/sqlite3.wasm', 'web/drift_worker.dart.js']) {
      final file = File(path);
      expect(file.existsSync(), isTrue, reason: path);
      expect(file.lengthSync(), greaterThan(1024), reason: path);
    }
  });
}
