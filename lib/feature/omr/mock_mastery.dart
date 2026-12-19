/// Per-chapter mastery evidence from one graded attempt.
///
/// A mock is the strongest evidence the coach can get: 180 exam-like
/// outcomes with chapter ids. Aggregating per chapter matches what quick log
/// already does (one mastery update per chapter, not one per question), and
/// dropped questions are excluded - they award marks to everyone and say
/// nothing about the student.
library;

import '../../data/repositories/question_repository.dart';
import 'omr_engine.dart';

/// One chapter's tally inside an attempt.
///
/// [partial] counts JEE Advanced multi-correct answers that earned some
/// positive marks without being fully correct; they are half-weighted
/// evidence (the exact fraction depends on the paper's scheme, which the
/// attempt model does not carry).
typedef ChapterOutcome = ({
  String chapterId,
  int total,
  int correct,
  int partial,
});

/// Groups [perQuestion] by syllabus chapter, skipping dropped questions,
/// unattempted ones (they say nothing about knowledge, and quick test/quick
/// log treat a skip as neutral - r91 panel) and ones without a chapter.
List<ChapterOutcome> chapterOutcomes(List<QuestionResult> perQuestion) {
  final byChapter = <String, ({int total, int correct, int partial})>{};
  for (final question in perQuestion) {
    if (question.dropped) continue;
    if (question.correct == null) continue;
    final chapter = question.syllabusItemId;
    if (chapter.isEmpty) continue;
    final previous = byChapter[chapter] ?? (total: 0, correct: 0, partial: 0);
    final isPartial = question.correct == false && question.partial > 0;
    byChapter[chapter] = (
      total: previous.total + 1,
      correct: previous.correct + (question.correct == true ? 1 : 0),
      partial: previous.partial + (isPartial ? 1 : 0),
    );
  }
  return <ChapterOutcome>[
    for (final entry in byChapter.entries)
      (
        chapterId: entry.key,
        total: entry.value.total,
        correct: entry.value.correct,
        partial: entry.value.partial,
      ),
  ];
}

/// Folds one mock's per-chapter outcomes into topic mastery.
///
/// Runs INSIDE the attempt's transaction (see `archiveAttempt`): a failure
/// rolls the attempt back too, so mastery and attempt never disagree. The
/// old best-effort fold could leave an attempt with no mastery and nothing
/// to reconcile it (r96 panel). One transaction covers every chapter - a
/// mock spans dozens of them.
Future<void> recordMockMastery(
  QuestionRepository? questions,
  OmrResult result, {
  required DateTime now,
}) async {
  if (questions == null) return;
  await questions.recordTopicOutcomes([
      for (final outcome in chapterOutcomes(result.perQuestion))
        (
          topicKey: outcome.chapterId,
          score: outcome.total == 0
              ? 0
              : (outcome.correct + 0.5 * outcome.partial) / outcome.total,
          // The attempt model carries no per-question difficulty; 3 is the
          // neutral mid value rather than an invented estimate.
          difficulty: 3,
          // Correct only when the whole chapter was right, the same rule
          // quick log uses (zero wrong): a half-right chapter used to claim
          // a correct streak while its score already carries the partial
          // credit (r93 panel).
          correct: outcome.total > 0 && outcome.correct == outcome.total,
        ),
    ], now: now);
}
