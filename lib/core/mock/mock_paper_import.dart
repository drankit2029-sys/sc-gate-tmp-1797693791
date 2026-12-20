/// Converts a built [MockPaper] into the OMR/JEE attempt engine's paper
/// model, so a full mock is graded and persisted by the SAME engine - no
/// second grading path.
///
/// Only exactly gradeable questions are accepted: an option answer (one key
/// or a multi-correct set, as in JEE Advanced) with options, or an integral
/// numeric answer. Anything else is refused loudly instead of being
/// mis-graded.
library;

import '../import/paper_import.dart';
import '../question/option_order.dart';
import '../question/question.dart';
import 'mock_paper_builder.dart';

/// Whether the attempt engine can grade [question] exactly.
bool isMockGradeable(Question question) {
  final answer = question.answer;
  if (answer is OptionAnswer) {
    return question.options.isNotEmpty && answer.keys.isNotEmpty;
  }
  if (answer is NumericAnswer) {
    // The JEE keypad has a sign key and takes up to two decimals, and a
    // PaperQuestion carries a decimal key as exact text (correctKeyText),
    // so any finite value is gradeable - including 9.4, which the mock used
    // to refuse while Practice accepted it (r98 panel). A tolerance is
    // still refused: the key is compared exactly, so a tolerant question
    // would be marked wrong outside the band Practice allows (r95 panel).
    return answer.value.isFinite && answer.tolerance == 0;
  }
  return false;
}

/// The attempt-engine paper for [paper].
///
/// Throws [ArgumentError] naming the question when the paper contains one the
/// engine cannot grade (the caller must build with [isMockGradeable] as an
/// acceptance filter).
PaperImport mockPaperToImport(MockPaper paper, {String? paperId}) {
  final questions = <PaperQuestion>[];
  for (final section in paper.sections) {
    for (final question in section.questions) {
      if (!isMockGradeable(question)) {
        throw ArgumentError.value(
          question.id,
          'paper',
          'contains a question the attempt engine cannot grade',
        );
      }
      questions.add(
        _paperQuestion(
          question,
          advanced: paper.pattern.examConfig == ExamConfigs.jeeAdvanced,
        ),
      );
    }
  }
  return PaperImport(
    paperId: paperId ?? '${paper.pattern.id}-${paper.seed}',
    sourceLabel: '${paper.pattern.label} (seed ${paper.seed})',
    examConfig: paper.pattern.examConfig,
    sittingLabel: 'Full mock',
    durationMin: paper.pattern.duration.inMinutes,
    marks: Marks.standard,
    questions: questions,
  );
}

/// The official JEE Advanced 2026 marking for one question, by its answer
/// shape: a single MCQ +3/-1, a multi-correct +4 with the partial table, a
/// numerical +4 with NO negative mark (official Paper 1 instructions).
Marks _advancedMarks(QuestionAnswer answer) => switch (answer) {
  OptionAnswer(keys: final keys) when keys.length > 1 => const Marks(
    correct: 4,
    wrong: -1,
    unattempted: 0,
  ),
  OptionAnswer() => const Marks(correct: 3, wrong: -1, unattempted: 0),
  NumericAnswer() => const Marks(correct: 4, wrong: 0, unattempted: 0),
  _ => Marks.standard,
};

PaperQuestion _paperQuestion(Question question, {bool advanced = false}) {
  final answer = question.answer;
  final marks = advanced ? _advancedMarks(answer) : null;
  if (answer is OptionAnswer) {
    // Same stable rotation Practice shows: the authored key is A-biased, and
    // a mock in stored order would teach "always pick A". The engine grades
    // by position, so every key moves with its option.
    //
    // Multi-correct keys (JEE Advanced) are admitted too: the first key is
    // the primary one and the rest travel in extraCorrectKeys, which the
    // attempt engine already grades with the partial-marking scheme.
    final displayed = displayOptions(question);
    final correctIndexes = [
      for (final key in answer.keys)
        displayed.indexWhere((d) => d.option.key == key),
    ]..sort();
    final correctIndex = correctIndexes.first;
    return PaperQuestion(
      stemText: question.stem,
      options: [for (final d in displayed) d.option.text],
      correctKey: correctIndex,
      marks: marks,
      extraCorrectKeys: correctIndexes.skip(1).toList(),
      syllabusItemId: question.chapterId,
      explanation: question.explanation,
      solutionSteps: question.solutionSteps,
      imageAsset: question.imageAsset,
      imageCaption: question.imageCaption,
      imageAlt: question.imageAlt,
    );
  }
  final numeric = answer as NumericAnswer;
  final value = numeric.value;
  final decimal = value != value.roundToDouble();
  return PaperQuestion(
    stemText: question.stem,
    // A fractional key travels as exact text (the engine compares
    // hundredths of both sides); the int field is unused then.
    correctKey: decimal ? -1 : value.round(),
    correctKeyText: decimal ? value.toStringAsFixed(2) : null,
    marks: marks,
    syllabusItemId: question.chapterId,
    explanation: question.explanation,
    solutionSteps: question.solutionSteps,
    imageAsset: question.imageAsset,
    imageCaption: question.imageCaption,
    imageAlt: question.imageAlt,
  );
}
