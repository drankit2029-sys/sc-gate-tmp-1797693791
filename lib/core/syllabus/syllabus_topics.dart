import 'dart:convert';

/// Pure-Dart model and parser for the complete official topic inventory.
///
/// The inventory JSON is the asset `assets/syllabus_topics.json`: for every
/// syllabus item it lists the topics the bundled bank already carries
/// (`existing`, with question counts) and the official topics it does not
/// cover yet (`added`, with exam membership). It is the authoring target for
/// "every topic should hold questions", so it performs no file IO and
/// imports no Flutter packages.
final class SyllabusTopicEntry {
  const SyllabusTopicEntry({
    required this.id,
    required this.exams,
    required this.added,
    this.questions = 0,
  });

  factory SyllabusTopicEntry.fromJson(
    Map<String, dynamic> json, {
    required bool added,
  }) {
    final exams = json['exams'];
    return SyllabusTopicEntry(
      id: json['id']! as String,
      exams: added && exams is List
          ? List<String>.unmodifiable(exams.cast<String>())
          : const <String>[],
      added: added,
      questions: (json['count'] as num?)?.toInt() ?? 0,
    );
  }

  /// Topic slug, as it appears in a question's `topicId`.
  final String id;

  /// Exams the topic belongs to (`NEET`, `JEE`); empty for existing topics,
  /// whose membership the inventory does not restate.
  final List<String> exams;

  /// Whether the bank has no questions for this topic yet.
  final bool added;

  /// Bundled questions for an existing topic.
  final int questions;
}

/// The inventory for one syllabus item.
final class SyllabusChapterTopics {
  SyllabusChapterTopics({
    required this.chapterId,
    required this.existing,
    required this.added,
  });

  factory SyllabusChapterTopics.fromJson(
    String chapterId,
    Map<String, dynamic> json,
  ) {
    List<SyllabusTopicEntry> entries(String key, {required bool added}) =>
        List<SyllabusTopicEntry>.unmodifiable(
          (json[key] as List? ?? const []).cast<Map<String, dynamic>>().map(
            (e) => SyllabusTopicEntry.fromJson(e, added: added),
          ),
        );
    return SyllabusChapterTopics(
      chapterId: chapterId,
      existing: entries('existing', added: false),
      added: entries('added', added: true),
    );
  }

  final String chapterId;

  /// Topics already covered by the bank.
  final List<SyllabusTopicEntry> existing;

  /// Official topics with no bundled question yet.
  final List<SyllabusTopicEntry> added;

  /// Every official topic of this chapter, covered or not.
  List<String> get officialIds => [
    for (final entry in [...existing, ...added]) entry.id,
  ];
}

/// The whole inventory, parsed.
final class SyllabusTopics {
  SyllabusTopics({
    required this.chapters,
    required this.existingCount,
    required this.addedCount,
  });

  /// Parses the asset JSON. Throws [FormatException] on a malformed body.
  factory SyllabusTopics.parse(String jsonBody) {
    final decoded = jsonDecode(jsonBody);
    if (decoded is! Map<String, dynamic>) {
      throw const FormatException('topics inventory is not an object');
    }
    final raw = decoded['chapters'];
    if (raw is! Map<String, dynamic>) {
      throw const FormatException('topics inventory has no chapters');
    }
    final chapters = <String, SyllabusChapterTopics>{};
    for (final entry in raw.entries) {
      chapters[entry.key] = SyllabusChapterTopics.fromJson(
        entry.key,
        entry.value as Map<String, dynamic>,
      );
    }
    return SyllabusTopics(
      chapters: Map<String, SyllabusChapterTopics>.unmodifiable(chapters),
      existingCount: chapters.values.fold(
        0,
        (sum, c) => sum + c.existing.length,
      ),
      addedCount: chapters.values.fold(0, (sum, c) => sum + c.added.length),
    );
  }

  final Map<String, SyllabusChapterTopics> chapters;
  final int existingCount;
  final int addedCount;

  SyllabusChapterTopics? forChapter(String chapterId) => chapters[chapterId];
}
