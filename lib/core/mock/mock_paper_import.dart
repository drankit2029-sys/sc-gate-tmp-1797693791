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
import '../question/marking.dart';
import '../question/option_order.dart';
import '../question/question.dart';
import 'mock_paper_builder.dart';

/// Whether the attempt engine can grade [question] exactly.
bool isMockGradeable(Question question) {
  final answer = question.answer;
  if (answer is OptionAnswer) {
    return question.options.isNotEmpty && answer.keys.isNotEmpty;
  }
  if (answer is MatrixAnswer) {
    // The JEE shell renders the rows; the engine grades the mapping.
    return question.options.isNotEmpty && answer.mapping.isNotEmpty;
  }
  if (answer is NumericAnswer) {
    // The JEE keypad has a sign key and takes up to two decimals, and a
    // PaperQuestion carries a decimal key as exact text (correctKeyText),
    // so any finite hundredths value is gradeable - including 9.4, which
    // the mock used to refuse while Practice accepted it (r98 panel). A
    // value with more decimals cannot be entered or compared exactly
    // (conversion would silently rekey 1.234 to 1.23), so it is refused
    // here and the builder reports a shortfall (round-4 panel). A
    // tolerance is still refused: the key is compared exactly, so a
    // tolerant question would be marked wrong outside the band Practice
    // allows (r95 panel).
    final hundredths = answer.value * 100;
    return answer.value.isFinite &&
        answer.tolerance == 0 &&
        (hundredths - hundredths.roundToDouble()).abs() < 1e-9;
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
PaperQuestion _paperQuestion(Question question, {bool advanced = false}) {
  final answer = question.answer;
  // The one marking source, shared with the quick test (r98 panel). The
  // paper's scheme decides, not the question's tag: a NEET-tagged item
  // inside an Advanced paper is still marked by Advanced rules.
  final base = baseMarksFor(answer, advanced: advanced);
  final marks = advanced
      ? Marks(correct: base.correct, wrong: base.wrong, unattempted: 0)
      : null;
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
      subject: question.subject,
      explanation: question.explanation,
      solutionSteps: question.solutionSteps,
      imageAsset: question.imageAsset,
      imageCaption: question.imageCaption,
      imageAlt: question.imageAlt,
    );
  }
  if (answer is MatrixAnswer) {
    // Matrix match: the row statements are the options, and the mapping is
    // the key. Authored order, not the display rotation: the row keys ARE
    // the option keys, so rotating texts without their keys would mislabel
    // every row (r104 panel).
    final rows = answer.mapping.keys.toList()..sort();
    final columns = <String>{
      // Only real column keys: the row keys are also options, and offering
      // them as matchable columns let a student match a row to itself
      // (r105 panel).
      for (final option in question.options)
        if (!rows.contains(option.key)) option.key,
      for (final values in answer.mapping.values) ...values,
    }.toList()..sort();
    return PaperQuestion(
      stemText: question.stem,
      options: [for (final option in question.options) option.text],
      optionKeys: [for (final option in question.options) option.key],
      correctKey: -1,
      correctKeyIsSet: false,
      matrixRows: List<String>.unmodifiable(rows),
      matrixColumns: List<String>.unmodifiable(columns),
      matrixMapping: answer.mapping,
      marks: marks,
      syllabusItemId: question.chapterId,
      subject: question.subject,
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
    subject: question.subject,
    explanation: question.explanation,
    solutionSteps: question.solutionSteps,
    imageAsset: question.imageAsset,
    imageCaption: question.imageCaption,
    imageAlt: question.imageAlt,
  );
}
