/// Session logic for the practice screen: row -> domain conversion,
/// deterministic question selection and result tallies.
///
/// Pure Dart (no widgets) so the rules are unit-testable on the VM.
library;

import 'dart:convert';
import 'dart:math';

import '../../core/question/question.dart';
import '../../data/db/app_database.dart';

/// Rebuilds the domain [Question] from a persisted bank row.
///
/// Returns null when the row is corrupt (bad JSON) so the caller can skip it
/// instead of crashing.
///
/// This is a lenient adapter over the strict pack parser: the row's columns
/// are re-shaped into the pack JSON and [parseQuestion] does the decoding and
/// validation. The row used to have its own copy of the answer rules, and it
/// drifted - it dropped image alt text, and it lost the key of every matrix,
/// ordering, statement-grid and text answer (r93/r95 panels). One parser
/// means a rule can never exist in two versions again.
Question? questionFromRow(QuestionRow row) {
  try {
    return parseQuestion(<String, Object?>{
      'id': row.id,
      'exam': row.exam,
      'examMask': row.examMask,
      'subject': row.subject,
      'chapterId': row.chapterId,
      'topicId': row.topicId,
      'conceptId': row.conceptId,
      'type': row.type,
      // The named format was persisted but never read back: the 54-format
      // taxonomy had no runtime effect (r101 panel).
      'formatCode': row.formatCode,
      'difficulty': row.difficulty,
      'stemJson': _decode(row.stemJson),
      'optionsJson': row.optionsJson == null ? null : _decode(row.optionsJson!),
      'answerJson': _decode(row.answerJson),
      'solutionJson': row.solutionJson == null
          ? null
          : _decode(row.solutionJson!),
      'explanation': row.explanation,
      'tagsJson': _decode(row.tagsJson),
      'source': row.source,
      'isParametric': row.isParametric,
      'templateId': row.templateId,
      'parentId': row.parentId,
      'status': row.status,
      'version': row.version,
      'canonicalHash': row.canonicalHash,
    });
  } on QuestionParseException {
    return null;
  }
}

/// The passage text of a paragraph parent row.
///
/// Display-only, so it reads the stem alone: resolving it through the full
/// question decoder meant a parent with any other invalid column (an answer
/// key not among its options, say) silently lost its passage for every child
/// (r95 panel).
String? passageTextFromRow(QuestionRow row) {
  final stem = _decode(row.stemJson);
  final text = stem is Map ? stem['text'] : null;
  return text is String ? Question.passageTextOf(text) : null;
}

Object? _decode(String text) {
  try {
    return jsonDecode(text);
  } on FormatException {
    return null;
  }
}

/// Picks [count] questions for a practice run.
///
/// Deterministic for a given [seed] and input order: shuffles by
/// `randomKey`-style hashing so repeated runs with the same seed are
/// reproducible in tests. Unparseable rows are skipped.
List<Question> selectPracticeQuestions(
  List<QuestionRow> rows, {
  int count = 20,
  int seed = 0,
}) {
  if (rows.isEmpty) return const [];
  // Shuffle ROW indices first and decode only the chosen ones: decoding the
  // whole bank (1M rows at scale) to keep 20 questions was the practice
  // screen's memory and jank hot spot.
  final rng = Random(seed);
  final order = List<int>.generate(rows.length, (index) => index)..shuffle(rng);
  final wanted = count.clamp(1, rows.length);
  final selected = <Question>[];
  // At most this many variants of one parametric template per run: the
  // generated packs hold thousands of variants of each archetype, and a
  // session of 20 near-identical items teaches nothing (r89 panel). A
  // second pass fills the session if the cap left it short.
  const perTemplate = 2;
  final seenTemplates = <String, int>{};
  final leftover = <Question>[];
  for (final index in order) {
    final question = questionFromRow(rows[index]);
    if (question == null) continue; // Corrupt rows are skipped, not fatal.
    final template = question.templateId;
    if (template != null && (seenTemplates[template] ?? 0) >= perTemplate) {
      leftover.add(question);
      continue;
    }
    if (template != null) {
      seenTemplates[template] = (seenTemplates[template] ?? 0) + 1;
    }
    selected.add(question);
    if (selected.length == wanted) return selected;
  }
  // Fill the rest round-robin across templates instead of taking the
  // leftover in order: the chapter's dominant archetype would otherwise take
  // every remaining slot and a 20-item session would be near-identical items
  // (r93 panel). Map order follows the shuffled order, so it stays
  // deterministic for a seed.
  if (selected.length < wanted) {
    final byTemplate = <String?, List<Question>>{};
    for (final question in leftover) {
      byTemplate
          .putIfAbsent(question.templateId, () => <Question>[])
          .add(question);
    }
    var added = true;
    while (added && selected.length < wanted) {
      added = false;
      for (final group in byTemplate.values) {
        if (group.isEmpty) continue;
        selected.add(group.removeAt(0));
        added = true;
        if (selected.length == wanted) break;
      }
    }
  }
  return selected;
}

/// Tally of one practice run.
final class PracticeTally {
  const PracticeTally({
    required this.attempted,
    required this.correct,
    required this.partiallyCorrect,
  });

  final int attempted;
  final int correct;
  final int partiallyCorrect;

  int get wrong => attempted - correct;

  /// Rounded whole-percent accuracy; 0 when nothing was attempted.
  int get accuracyPercent =>
      attempted == 0 ? 0 : ((correct * 100) / attempted).round();

  PracticeTally plus(QuestionGrade grade) => PracticeTally(
    attempted: attempted + 1,
    correct: correct + (grade.correct ? 1 : 0),
    partiallyCorrect: partiallyCorrect + (grade.partiallyCorrect ? 1 : 0),
  );
}
