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

  test('counts are locked at 119 chapters / 2,181 existing / 755 added', () {
    expect(topics.chapters.length, 119);
    expect(topics.existingCount, 2181);
    expect(topics.addedCount, 755);
  });

  test('a known chapter carries its covered and missing topics', () {
    final kinematics = topics.forChapter('phy-02-motion-in-a-straight-line');
    expect(kinematics, isNotNull);
    expect(kinematics!.officialIds, contains('kinematics'));
    // Existing topics carry their bundled counts, added ones exam tags.
    expect(
      kinematics.existing.every((t) => t.questions > 0),
      isTrue,
      reason: 'an existing topic with zero questions belongs in added',
    );
    expect(kinematics.added, isNotEmpty);
    expect(kinematics.added.every((t) => t.exams.isNotEmpty), isTrue);
  });

  test('a chapter without a bundled bank still lists its official topics', () {
    final pBlock = topics.forChapter('chem-20-p-block-elements');
    expect(pBlock, isNotNull);
    expect(pBlock!.existing, isEmpty);
    expect(pBlock.added, isNotEmpty);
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
