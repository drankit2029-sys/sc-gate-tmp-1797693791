import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:study_companion/core/syllabus/syllabus_seed.dart';
import 'package:study_companion/core/syllabus/syllabus_topics.dart';

void main() {
  late SyllabusTopics topics;
  late SyllabusSeed seed;

  setUpAll(() {
    topics = SyllabusTopics.parse(
      File('assets/syllabus_topics.json').readAsStringSync(),
    );
    seed = SyllabusSeed.parse(
      File('assets/syllabus_seed.json').readAsStringSync(),
    );
  });

  test('the inventory covers every seeded chapter exactly once', () {
    // Two files that must agree: a chapter in the inventory but not in the
    // seed is unreachable from the app (or vice versa).
    final seedIds = seed.items.map((item) => item.id).toSet();
    expect(topics.chapters.keys.toSet(), seedIds);
  });

  test('counts are locked at 119 chapters / 2,936 existing / 0 added', () {
    // The bundled bank now covers every official topic; the counts come from
    // `tool/regenerate_syllabus_topics.py`, which CI re-checks.
    expect(topics.chapters.length, 119);
    expect(topics.existingCount, 2936);
    expect(topics.addedCount, 0);
  });

  test('a known chapter carries its covered topics with real counts', () {
    final kinematics = topics.forChapter('phy-02-motion-in-a-straight-line');
    expect(kinematics, isNotNull);
    expect(kinematics!.officialIds, contains('kinematics'));
    // A topic is existing only with questions, and never listed twice.
    expect(
      kinematics.existing.every((t) => t.questions > 0),
      isTrue,
      reason: 'an existing topic with zero questions belongs in added',
    );
    expect(
      kinematics.existing.map((t) => t.id).toSet(),
      hasLength(kinematics.existing.length),
    );
    expect(
      kinematics.added.every((t) => t.exams.isNotEmpty),
      isTrue,
      reason: 'an added topic carries its exam membership',
    );
  });

  test('every chapter keeps at least one official topic', () {
    for (final entry in topics.chapters.entries) {
      expect(entry.value.officialIds, isNotEmpty, reason: entry.key);
      final existing = entry.value.existing.map((t) => t.id).toSet();
      for (final added in entry.value.added) {
        expect(existing, isNot(contains(added.id)), reason: entry.key);
      }
    }
  });

  test('malformed entries throw FormatException, not TypeError', () {
    // The parser documents FormatException: a caller with a fallback must
    // not get a cast error instead (round-4 critic).
    expect(
      () => SyllabusTopics.parse('{"chapters": {"P-1": []}}'),
      throwsFormatException,
    );
    expect(
      () => SyllabusTopics.parse('{"chapters": {"P-1": {"existing": 1}}}'),
      throwsFormatException,
    );
    expect(
      () => SyllabusTopics.parse('{"chapters": {"P-1": {"existing": [1]}}}'),
      throwsFormatException,
    );
    expect(
      () =>
          SyllabusTopics.parse('{"chapters": {"P-1": {"added": [{"id": 5}]}}}'),
      throwsFormatException,
    );
    expect(
      () => SyllabusTopics.parse(
        '{"chapters": {"P-1": {"added": [{"id": "t", "exams": "NEET"}]}}}',
      ),
      throwsFormatException,
    );
    expect(
      () => SyllabusTopics.parse(
        '{"chapters": {"P-1": {"added": [{"id": "t", "count": "many"}]}}}',
      ),
      throwsFormatException,
    );
  });
}
