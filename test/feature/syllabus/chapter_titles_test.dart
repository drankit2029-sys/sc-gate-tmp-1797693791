// The shared syllabus-id -> chapter-title map used by both attempt results.

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:study_companion/core/syllabus/syllabus_seed.dart';
import 'package:study_companion/feature/syllabus/chapter_titles.dart';
import 'package:study_companion/feature/syllabus/syllabus_seed_loader.dart';

void main() {
  test('maps every seeded id to its title', () async {
    final seed = SyllabusSeed.parse(
      File('assets/syllabus_seed.json').readAsStringSync(),
    );
    final titles = await loadChapterTitles(() async => seed);

    expect(titles, hasLength(seed.items.length));
    for (final item in seed.items) {
      expect(titles[item.id], item.title, reason: item.id);
    }
  });

  test('a failed load is an empty map, not a throw', () async {
    // The result breakdown falls back to the ids; it must never crash.
    final titles = await loadChapterTitles(
      () => Future<SyllabusSeed>.error(StateError('asset down')),
    );
    expect(titles, isEmpty);
  });
}
