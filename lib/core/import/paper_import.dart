import 'dart:convert';

import 'import_values.dart';
import 'json_depth.dart';

/// Exam configuration identifiers shared by the paper-import and quick-log
/// schemas (FEATURE_SET §3-A2).
abstract final class ExamConfigs {
  /// NEET (UG) 2025/26 paper.
  static const String neet = 'neet-2025/26';

  /// JEE (Main) paper.
  static const String jeeMain = 'jee-main';

  /// JEE (Advanced) practice paper.
  ///
  /// Its exact pattern changes every year (research brief §1), so no question
  /// count is expected for it - a practice mock is labelled approximate.
  static const String jeeAdvanced = 'jee-advanced';

  static const List<String> values = <String>[neet, jeeMain, jeeAdvanced];

  /// Question count of a full paper per exam configuration. Short imports
  /// (burst drills, partial key entry) are legal and only warn.
  static const Map<String, int> expectedQuestionCounts = <String, int>{
    neet: 180,
    jeeMain: 75,
  };

  static bool isKnown(String value) => values.contains(value);

  static int? expectedQuestionCount(String value) =>
      expectedQuestionCounts[value];
}

/// Marking scheme for one imported paper. The M2 schema only accepts the
/// official NEET/JEE scheme: +4 correct, -1 wrong, 0 unattempted.
class Marks {
  const Marks({
    required this.correct,
    required this.wrong,
    required this.unattempted,
  });

  static const Marks standard = Marks(correct: 4, wrong: -1, unattempted: 0);

  final int correct;
  final int wrong;
  final int unattempted;

  @override
  bool operator ==(Object other) =>
      other is Marks &&
      other.correct == correct &&
      other.wrong == wrong &&
      other.unattempted == unattempted;

  @override
  int get hashCode => Object.hash(correct, wrong, unattempted);

  @override
  String toString() =>
      'Marks(correct: $correct, wrong: $wrong, unattempted: $unattempted)';
}

/// Question kind is derived from the payload: a non-empty `options` list is
/// an MCQ, no options is a numeric (JEE Section B) question.
enum QuestionType { mcq, numeric }

/// One imported question. `correctKey` is a zero-based option index for MCQs
/// (JSON `A`-`D` is normalised to 0-3) and any integer for numeric questions:
/// a JEE Advanced numerical answer can be negative, so the sign alone cannot
/// say whether a key is missing ([correctKeyIsSet] does).
///
/// A multi-correct question (JEE Advanced) keeps [correctKey] as its first key
/// and lists the rest in [extraCorrectKeys]; [answerKeys] is the full key.
class PaperQuestion {
  const PaperQuestion({
    required this.correctKey,
    this.correctKeyIsSet = true,
    this.extraCorrectKeys = const <int>[],
    required this.syllabusItemId,
    this.stemText,
    this.options,
    this.droppedOrMultiCorrect = false,
    this.fractionalKeyDropped = false,
    this.explanation,
    this.solutionSteps = const <String>[],
    this.imageAsset,
    this.imageCaption,
    this.imageAlt,
  });

  final String? stemText;
  final List<String>? options;

  /// Bundled diagram of the question, if any (bank mocks used to drop it,
  /// leaving 19 image-dependent questions unanswerable - r89 panel).
  final String? imageAsset;
  final String? imageCaption;
  final String? imageAlt;

  /// The single key, or the first key of a multi-correct question.
  ///
  /// Meaningless when [correctKeyIsSet] is false (it is -1 there).
  final int correctKey;

  /// Whether the source actually carried a key.
  ///
  /// The old test was `correctKey < 0`, which rejected a legitimate negative
  /// numerical answer (r93 panel).
  final bool correctKeyIsSet;

  /// True when the question has a usable key.
  ///
  /// For an MCQ a negative key is not usable (options are 0-3), so legacy
  /// papers that encode "no key" as -1 stay keyless; a numerical answer may
  /// legitimately be negative.
  bool get hasCorrectKey =>
      correctKeyIsSet && (type == QuestionType.numeric || correctKey >= 0);

  /// The remaining correct option indexes (empty for a single-key question).
  ///
  /// Kept apart from [correctKey] so every existing single-key reader (key
  /// editor, stored key edits, result labels) keeps its exact behaviour.
  final List<int> extraCorrectKeys;

  final String syllabusItemId;
  final bool droppedOrMultiCorrect;

  /// The source key was a fractional number (a JEE Advanced numerical answer
  /// like 0.25) and was dropped: the paper imported, but that question needs
  /// a key. The attempt engine grades integer keys only (r95 panel).
  final bool fractionalKeyDropped;

  /// The full key, primary first.
  List<int> get answerKeys => extraCorrectKeys.isEmpty
      ? <int>[correctKey]
      : <int>[correctKey, ...extraCorrectKeys];

  /// The full key as a set, for exact-set grading.
  Set<int> get answerKeySet => <int>{correctKey, ...extraCorrectKeys};

  /// True when more than one option is correct (JEE Advanced multi-correct):
  /// the attempt UI toggles options instead of replacing the choice.
  bool get isMultiKey => extraCorrectKeys.isNotEmpty;

  /// Why the key is right, when the source carried it (bank mocks do; a text
  /// import usually does not).
  final String? explanation;

  /// Worked steps, when the source carried them.
  final List<String> solutionSteps;

  /// This question with a corrected [correctKey] (manual key entry).
  ///
  /// The editor still edits one key: the other keys are kept (minus a
  /// duplicate of the new one) until the multi-key editor lands.
  PaperQuestion withCorrectKey(int key) => PaperQuestion(
    correctKey: key,
    correctKeyIsSet: true,
    extraCorrectKeys: <int>[
      for (final extra in extraCorrectKeys)
        if (extra != key) extra,
    ],
    syllabusItemId: syllabusItemId,
    stemText: stemText,
    options: options,
    droppedOrMultiCorrect: droppedOrMultiCorrect,
    fractionalKeyDropped: fractionalKeyDropped,
    explanation: explanation,
    solutionSteps: solutionSteps,
    imageAsset: imageAsset,
    imageCaption: imageCaption,
    imageAlt: imageAlt,
  );

  /// This question with a corrected key SET (the multi-key editor).
  ///
  /// Sorted and de-duplicated; an empty set clears the key so a paper is
  /// honestly keyless again.
  PaperQuestion withCorrectKeys(Set<int> keys) {
    final sorted = keys.toList()..sort();
    return PaperQuestion(
      correctKey: sorted.isEmpty ? -1 : sorted.first,
      correctKeyIsSet: sorted.isNotEmpty,
      extraCorrectKeys: sorted.skip(1).toList(),
      syllabusItemId: syllabusItemId,
      stemText: stemText,
      options: options,
      droppedOrMultiCorrect: droppedOrMultiCorrect,
      fractionalKeyDropped: fractionalKeyDropped,
      explanation: explanation,
      solutionSteps: solutionSteps,
      imageAsset: imageAsset,
      imageCaption: imageCaption,
      imageAlt: imageAlt,
    );
  }

  QuestionType get type =>
      (options?.isNotEmpty ?? false) ? QuestionType.mcq : QuestionType.numeric;

  /// The import-format shape [PaperImportParser] reads back.
  Map<String, Object?> toJson() => <String, Object?>{
    if (stemText != null) 'stem_text': stemText,
    'options': options,
    // The legacy int for one key; a list only when the question has more.
    // Absent when the source had no key, so a round trip stays keyless
    // instead of turning -1 into a "real" key (r93 panel).
    if (correctKeyIsSet)
      'correct_key': extraCorrectKeys.isEmpty ? correctKey : answerKeys,
    'syllabus_item_id': syllabusItemId,
    'dropped_or_multi_correct': droppedOrMultiCorrect,
    if (explanation != null) 'explanation': explanation,
    if (solutionSteps.isNotEmpty) 'solution_steps': solutionSteps,
    if (imageAsset != null) 'image_asset': imageAsset,
    if (imageCaption != null) 'image_caption': imageCaption,
    if (imageAlt != null) 'image_alt': imageAlt,
  };

  bool get hasContent =>
      (stemText?.trim().isNotEmpty ?? false) || (options?.isNotEmpty ?? false);
}

/// A parsed paper-import payload (FEATURE_SET §3-A2 path 1).
class PaperImport {
  const PaperImport({
    required this.paperId,
    required this.sourceLabel,
    required this.examConfig,
    required this.sittingLabel,
    required this.durationMin,
    required this.questions,
    required this.marks,
    this.windowMin,
  });

  final String paperId;
  final String sourceLabel;
  final String examConfig;
  final String sittingLabel;
  final int durationMin;
  final int? windowMin;
  final List<PaperQuestion> questions;
  final Marks marks;

  /// The import format this paper can be parsed back from.
  ///
  /// Used to store a paper that never came from a file (a bank mock) so the
  /// attempt can be resumed; a paper imported from text keeps its original
  /// body instead, which may carry fields this model does not keep.
  Map<String, Object?> toJson() => <String, Object?>{
    'paper_id': paperId,
    'source_label': sourceLabel,
    'exam_config': examConfig,
    'sitting_label': sittingLabel,
    'duration_min': durationMin,
    if (windowMin != null) 'window_min': windowMin,
    'marks': <String, int>{
      'correct': marks.correct,
      'wrong': marks.wrong,
      'unattempted': marks.unattempted,
    },
    'questions': [for (final question in questions) question.toJson()],
  };

  /// This paper with a corrected question list (manual key entry).
  PaperImport withQuestions(List<PaperQuestion> questions) => PaperImport(
    paperId: paperId,
    sourceLabel: sourceLabel,
    examConfig: examConfig,
    sittingLabel: sittingLabel,
    durationMin: durationMin,
    windowMin: windowMin,
    questions: List<PaperQuestion>.unmodifiable(questions),
    marks: marks,
  );
}

/// Errors and warnings produced by [PaperImportValidator]. Both lists hold
/// stable string codes from [PaperImportCode].
class PaperImportValidation {
  const PaperImportValidation({
    this.errors = const <String>[],
    this.warnings = const <String>[],
  });

  final List<String> errors;
  final List<String> warnings;

  bool get isValid => errors.isEmpty;
}

/// Hard bounds for an imported paper file.
///
/// A paper is untrusted input (a teacher-shared JSON): the byte cap runs
/// before the file is materialized and the parser bounds follow it, so a
/// huge or crafted file cannot exhaust memory or freeze the palette build
/// (round 22 panel).
abstract final class PaperImportLimits {
  /// Read cap for the picked file (checked via XFile.length()).
  static const int maxPaperBytes = 2 * 1024 * 1024;

  /// NEET is 180 questions, JEE Main 90: nothing legitimate exceeds this.
  static const int maxQuestions = 200;

  /// Per-field cap for a stem or an option text.
  static const int maxTextLength = 5000;

  /// Cap for identifiers and labels (paper id, source/sitting labels, syllabus
  /// item ids). They become settings keys and history titles, so a hostile
  /// file must not be able to store megabytes in them (r95 panel).
  static const int maxIdentifierLength = 200;

  /// Longest accepted attempt duration (10 hours).
  static const int maxDurationMin = 600;

  /// Longest accepted sitting window (24 hours).
  static const int maxWindowMin = 1440;
}

/// Stable validator/parser codes. Tests and UI copy key off these strings.
abstract final class PaperImportCode {
  // Errors.
  static const String missingPaperId = 'missing_paper_id';
  static const String missingSourceLabel = 'missing_source_label';
  static const String invalidExamConfig = 'invalid_exam_config';
  static const String missingSittingLabel = 'missing_sitting_label';
  static const String invalidDurationMin = 'invalid_duration_min';
  static const String missingQuestions = 'missing_questions';
  static const String unsupportedMarkingScheme = 'unsupported_marking_scheme';
  static const String correctKeyOutOfRange = 'correct_key_out_of_range';

  /// A question arrived without an answer key (correctKey -1). The paper is
  /// usable once the key is filled in the editor, so this is a warning.
  static const String missingAnswerKey = 'missing_answer_key';

  /// The source key was fractional (a JEE Advanced numerical answer) and
  /// was dropped: the paper imported, but that question needs a key.
  static const String fractionalAnswerKey = 'fractional_answer_key';
  static const String mcqOptionsNotFour = 'mcq_options_not_four';
  static const String emptyOptionText = 'empty_option_text';
  static const String missingSyllabusItemId = 'missing_syllabus_item_id';
  static const String invalidQuestionEntry = 'invalid_question_entry';
  static const String identifierTooLong = 'identifier_too_long';
  static const String tooManyQuestions = 'too_many_questions';
  static const String invalidWindowMin = 'invalid_window_min';
  static const String malformedJson = 'malformed_json';

  // Warnings.
  static const String questionCountMismatch = 'question_count_mismatch';
  static const String unknownSyllabusItemId = 'unknown_syllabus_item_id';
  static const String emptyQuestionContent = 'empty_question_content';
  static const String duplicateStem = 'duplicate_stem';
}

/// Pure semantic validation for [PaperImport].
abstract final class PaperImportValidator {
  static PaperImportValidation validate(
    PaperImport paper, {
    required Set<String> knownSyllabusIds,
  }) {
    final errors = <String>[];
    final warnings = <String>[];

    if (paper.paperId.trim().isEmpty) {
      errors.add(PaperImportCode.missingPaperId);
    }
    if (paper.sourceLabel.trim().isEmpty) {
      errors.add(PaperImportCode.missingSourceLabel);
    }
    if (!ExamConfigs.isKnown(paper.examConfig)) {
      errors.add(PaperImportCode.invalidExamConfig);
    }
    if (paper.sittingLabel.trim().isEmpty) {
      errors.add(PaperImportCode.missingSittingLabel);
    }
    if (paper.durationMin <= 0 ||
        paper.durationMin > PaperImportLimits.maxDurationMin) {
      errors.add(PaperImportCode.invalidDurationMin);
    }
    final windowMin = paper.windowMin;
    if (windowMin != null &&
        (windowMin <= 0 || windowMin > PaperImportLimits.maxWindowMin)) {
      errors.add(PaperImportCode.invalidWindowMin);
    }
    if (paper.questions.length > PaperImportLimits.maxQuestions) {
      errors.add(PaperImportCode.tooManyQuestions);
    }
    if (paper.marks != Marks.standard) {
      errors.add(PaperImportCode.unsupportedMarkingScheme);
    }
    bool tooLong(String value) =>
        value.length > PaperImportLimits.maxIdentifierLength;
    if (tooLong(paper.paperId) ||
        tooLong(paper.sourceLabel) ||
        tooLong(paper.sittingLabel)) {
      errors.add(PaperImportCode.identifierTooLong);
    }

    final seenStems = <String>{};
    final duplicateStems = <String>{};

    for (final question in paper.questions) {
      if (question.syllabusItemId.trim().isEmpty) {
        errors.add(PaperImportCode.missingSyllabusItemId);
      } else if (tooLong(question.syllabusItemId)) {
        errors.add(PaperImportCode.identifierTooLong);
      } else if (!knownSyllabusIds.contains(question.syllabusItemId)) {
        warnings.add(PaperImportCode.unknownSyllabusItemId);
      }

      final keys = question.answerKeys;
      if (question.type == QuestionType.mcq) {
        final options = question.options ?? const <String>[];
        if (options.length != 4) {
          errors.add(PaperImportCode.mcqOptionsNotFour);
        }
        if (options.any((option) => option.trim().isEmpty)) {
          errors.add(PaperImportCode.emptyOptionText);
        }
        if (question.hasCorrectKey && keys.any((key) => key < 0 || key > 3)) {
          errors.add(PaperImportCode.correctKeyOutOfRange);
        }
      } else {
        // Numeric keys are any integer, negative included (a JEE Advanced
        // numerical answer can be negative - r93 panel); do not
        // over-constrain to the historical virtual keypad. A numeric entry
        // is one integer, so a multi-key list is out of range by shape.
        if (keys.length > 1) {
          errors.add(PaperImportCode.correctKeyOutOfRange);
        }
      }
      if (question.fractionalKeyDropped) {
        warnings.add(PaperImportCode.fractionalAnswerKey);
      } else if (!question.hasCorrectKey) {
        warnings.add(PaperImportCode.missingAnswerKey);
      }

      if (!question.hasContent) {
        warnings.add(PaperImportCode.emptyQuestionContent);
      }

      final stem = question.stemText?.trim() ?? '';
      if (stem.length > PaperImportLimits.maxTextLength ||
          (question.options ?? const <String>[]).any(
            (option) => option.length > PaperImportLimits.maxTextLength,
          )) {
        errors.add(PaperImportCode.invalidQuestionEntry);
      }
      if (stem.isNotEmpty && !seenStems.add(stem)) {
        duplicateStems.add(stem);
      }
    }

    if (duplicateStems.isNotEmpty) {
      warnings.add(PaperImportCode.duplicateStem);
    }

    final expected = ExamConfigs.expectedQuestionCount(paper.examConfig);
    if (expected != null && paper.questions.length != expected) {
      warnings.add(PaperImportCode.questionCountMismatch);
    }

    return PaperImportValidation(
      errors: List<String>.unmodifiable(errors),
      warnings: List<String>.unmodifiable(warnings),
    );
  }
}

/// Parse result for [PaperImportParser]. `paper` is null when the JSON is
/// malformed or a required top-level field is missing.
class PaperImportParseResult {
  const PaperImportParseResult({required this.paper, required this.validation});

  final PaperImport? paper;
  final PaperImportValidation validation;
}

/// Pure-Dart JSON parser for [PaperImport]. Uses snake_case JSON keys exactly
/// as specified in FEATURE_SET §3-A2 and exposes camelCase Dart fields.
abstract final class PaperImportParser {
  static PaperImportParseResult parse(
    String jsonBody, {
    required Set<String> knownSyllabusIds,
  }) {
    if (jsonExceedsDepth(jsonBody)) {
      return const PaperImportParseResult(
        paper: null,
        validation: PaperImportValidation(
          errors: <String>[PaperImportCode.malformedJson],
        ),
      );
    }
    Object? decoded;
    try {
      decoded = jsonDecode(jsonBody);
    } on FormatException {
      return const PaperImportParseResult(
        paper: null,
        validation: PaperImportValidation(
          errors: <String>[PaperImportCode.malformedJson],
        ),
      );
    }

    if (decoded is! Map<String, dynamic> ||
        _hasNonIntegralStructuralNumber(decoded)) {
      return const PaperImportParseResult(
        paper: null,
        validation: PaperImportValidation(
          errors: <String>[PaperImportCode.malformedJson],
        ),
      );
    }

    final errors = <String>[];

    if (!decoded.containsKey('paper_id')) {
      errors.add(PaperImportCode.missingPaperId);
    }
    if (!decoded.containsKey('source_label')) {
      errors.add(PaperImportCode.missingSourceLabel);
    }
    if (!decoded.containsKey('exam_config')) {
      errors.add(PaperImportCode.invalidExamConfig);
    }
    if (!decoded.containsKey('sitting_label')) {
      errors.add(PaperImportCode.missingSittingLabel);
    }

    final durationValue = decoded['duration_min'];
    if (durationValue is! num) {
      errors.add(PaperImportCode.invalidDurationMin);
    }

    final questionsRaw = decoded['questions'];
    if (questionsRaw is! List) {
      errors.add(PaperImportCode.missingQuestions);
    } else if (questionsRaw.isEmpty) {
      // An empty list is as unusable as a missing one: the attempt screens
      // have nothing to show. (Round 21 panel: it passed as a warning.)
      errors.add(PaperImportCode.missingQuestions);
    }

    final marksRaw = decoded['marks'];
    Marks marks = Marks.standard;
    if (marksRaw is Map<String, dynamic>) {
      marks = Marks(
        correct: asInt(marksRaw['correct']),
        wrong: asInt(marksRaw['wrong']),
        unattempted: asInt(marksRaw['unattempted']),
      );
    } else {
      errors.add(PaperImportCode.unsupportedMarkingScheme);
    }

    if (errors.isNotEmpty) {
      return PaperImportParseResult(
        paper: null,
        validation: PaperImportValidation(
          errors: List<String>.unmodifiable(errors),
        ),
      );
    }

    final questions = <PaperQuestion>[];
    for (final entry in questionsRaw as List<dynamic>) {
      if (entry is! Map<String, dynamic>) {
        errors.add(PaperImportCode.invalidQuestionEntry);
        continue;
      }
      final rawKeys = entry['correct_key'] ?? entry['correct'];
      final keys = _parseCorrectKeys(rawKeys);
      questions.add(
        PaperQuestion(
          fractionalKeyDropped: keys.isEmpty && _hasFractionalKey(rawKeys),
          stemText: entry['stem_text'] is String
              ? entry['stem_text'] as String
              : null,
          options: _parseOptions(entry['options']),
          correctKey: keys.isEmpty ? -1 : keys.first,
          correctKeyIsSet: keys.isNotEmpty,
          extraCorrectKeys: keys.skip(1).toList(growable: false),
          syllabusItemId: asString(entry['syllabus_item_id']),
          droppedOrMultiCorrect: entry['dropped_or_multi_correct'] == true,
          explanation: _cappedText(entry['explanation']),
          solutionSteps: _cappedSteps(entry['solution_steps']),
          // Same rule as Question.fromJson: only bundled asset paths reach
          // Image.asset - a paper file is untrusted input (r92 panel).
          imageAsset:
              entry['image_asset'] is String &&
                  (entry['image_asset'] as String).startsWith('assets/')
              ? entry['image_asset'] as String
              : null,
          imageCaption: _cappedText(entry['image_caption']),
          imageAlt: _cappedText(entry['image_alt']),
        ),
      );
    }

    if (errors.isNotEmpty) {
      return PaperImportParseResult(
        paper: null,
        validation: PaperImportValidation(
          errors: List<String>.unmodifiable(errors),
        ),
      );
    }

    final paper = PaperImport(
      paperId: asString(decoded['paper_id']),
      sourceLabel: asString(decoded['source_label']),
      examConfig: asString(decoded['exam_config']),
      sittingLabel: asString(decoded['sitting_label']),
      durationMin: (decoded['duration_min'] as num).toInt(),
      windowMin: _asNullableInt(decoded['window_min']),
      questions: List<PaperQuestion>.unmodifiable(questions),
      marks: marks,
    );

    return PaperImportParseResult(
      paper: paper,
      validation: PaperImportValidator.validate(
        paper,
        knownSyllabusIds: knownSyllabusIds,
      ),
    );
  }
}

List<String>? _parseOptions(Object? value) {
  if (value is! List) {
    return null;
  }
  return List<String>.unmodifiable(
    value.map((option) => option is String ? option : ''),
  );
}

/// A `correct_key`/`correct` value: one key or a list of keys.
///
/// -1 is the missing-key sentinel, so it is dropped from a list (an empty or
/// all-missing list keeps one sentinel for the validator/editor). The first
/// entry is the primary key; input order is kept and duplicates collapse.
/// The parsed keys, empty when the source carried none.
///
/// A key of -1 is kept: it is a legitimate numerical answer, and dropping it
/// made it indistinguishable from "no key" (r93 panel).
/// [hasNonIntegralNumber], except that answer keys are skipped.
///
/// A fractional number anywhere else is malformed input (round 30 panel),
/// but a JEE Advanced numerical key like 0.25 must not reject the WHOLE
/// paper (r95 panel): it is dropped per question instead.
bool _hasNonIntegralStructuralNumber(Object? value) {
  if (value is Map) {
    for (final entry in value.entries) {
      if (entry.key == 'correct_key' || entry.key == 'correct') continue;
      if (_hasNonIntegralStructuralNumber(entry.value)) return true;
    }
    return false;
  }
  if (value is List) return value.any(_hasNonIntegralStructuralNumber);
  if (value is double) {
    return !value.isFinite || value != value.truncateToDouble();
  }
  return false;
}

/// Whether [value] (a key or key list) contains a finite fractional number.
bool _hasFractionalKey(Object? value) {
  final raw = value is List ? value : <Object?>[value];
  return raw.any(
    (item) => item is num && item.isFinite && item != item.truncateToDouble(),
  );
}

List<int> _parseCorrectKeys(Object? value) {
  final raw = value is List ? value : <Object?>[value];
  final keys = <int>[];
  for (final item in raw) {
    final key = _parseCorrectKey(item);
    if (key != null) keys.add(key);
  }
  return keys.toSet().toList(growable: false);
}

int? _parseCorrectKey(Object? value) {
  if (value is int) {
    return value;
  }
  if (value is num) {
    // A fractional key is dropped (the question imports keyless) instead of
    // truncating 0.25 to 0 and grading against the wrong answer (r95 panel).
    return value.isFinite && value == value.truncateToDouble()
        ? value.toInt()
        : null;
  }
  if (value is String) {
    final normalised = value.trim().toUpperCase();
    switch (normalised) {
      case 'A':
        return 0;
      case 'B':
        return 1;
      case 'C':
        return 2;
      case 'D':
        return 3;
    }
    final parsed = int.tryParse(normalised);
    if (parsed != null) {
      return parsed;
    }
  }
  return null;
}

/// An optional free-text field, capped like a stem so a hostile file cannot
/// park megabytes of explanation in one paper row.
String? _cappedText(Object? value) {
  if (value is! String || value.isEmpty) return null;
  return value.length > PaperImportLimits.maxTextLength
      ? value.substring(0, PaperImportLimits.maxTextLength)
      : value;
}

/// Worked-step list, bounded in count and in each step's length.
List<String> _cappedSteps(Object? value) => <String>[
  if (value is List)
    for (final step in value.take(_maxSolutionSteps))
      if (step is String && step.isNotEmpty)
        step.length > PaperImportLimits.maxTextLength
            ? step.substring(0, PaperImportLimits.maxTextLength)
            : step,
];

/// A worked solution never needs more steps than this; the cap bounds a
/// crafted paper.
const int _maxSolutionSteps = 50;

int? _asNullableInt(Object? value) => value is num ? value.toInt() : null;
