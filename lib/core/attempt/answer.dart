/// The answer-sheet value type, independent of the OMR/JEE shells.
///
/// Moved out of the OMR feature so shared widgets (`feature/common`) can use
/// it without importing a feature (r97 architecture panel). The OMR engine
/// re-exports it, so every existing import keeps working.
library;

enum AnswerKind { mcq, unanswered, markedForReview }

final class Answer {
  // No non-negative assert: MCQ option indexes are validated by the paper
  // importer (0..3), while numeric answers legitimately share this field and
  // may be negative (e.g. -5) - the assert crashed on those in debug (r93
  // panel).
  const Answer._(this.kind, this.option, {this.numericText})
    : extraOptions = const <int>[],
      matrixRows = null;

  /// A bubbled option. 0-3 for NEET MCQs; numeric questions reuse the same
  /// field for their entered integer value.
  const Answer.mcq(int option) : this._(AnswerKind.mcq, option);

  /// A JEE Section-B integer value. It is stored in the same [option] field,
  /// so [grade] compares it against the question's integer `correctKey`
  /// without a second grading path (research/02 §2.2: +4/-1 applies to
  /// numericals too).
  const Answer.numeric(int value) : this._(AnswerKind.mcq, value);

  /// A decimal numeric entry, canonical text ('0.25').
  ///
  /// JEE Advanced numericals may carry two decimal places (official 2026
  /// Paper 1 instructions), which the int field cannot hold. The int paths
  /// are unchanged: this lives beside [option].
  const Answer.numericText(String text)
    : this._(AnswerKind.mcq, null, numericText: text);

  /// No bubble at all.
  const Answer.unanswered() : this._(AnswerKind.unanswered, null);

  /// Flagged for review, optionally with a bubbled option or decimal text.
  const Answer.markedForReview({int? option, String? numericText})
    : this._(AnswerKind.markedForReview, option, numericText: numericText);

  Answer._multi(this.kind, List<int> options)
    : option = options.isEmpty ? null : options.first,
      numericText = null,
      matrixRows = null,
      extraOptions = List<int>.unmodifiable(options.skip(1));

  /// A matrix-match answer: row key -> selected column keys.
  ///
  /// The shells render the rows the paper carries; the engine grades this
  /// against the paper's mapping. [markedForReview] keeps the review flag
  /// and the whole mapping together.
  factory Answer.matrix(
    Map<String, List<String>> rows, {
    bool markedForReview = false,
  }) {
    return Answer._matrix(
      markedForReview ? AnswerKind.markedForReview : AnswerKind.mcq,
      <String, List<String>>{
        for (final entry in rows.entries)
          if (entry.value.isNotEmpty)
            entry.key: List<String>.unmodifiable(entry.value.toList()..sort()),
      },
    );
  }

  const Answer._matrix(this.kind, this.matrixRows)
    : option = null,
      numericText = null,
      extraOptions = const <int>[];

  /// A multi-correct selection (JEE Advanced). Order does not matter:
  /// options are sorted and de-duplicated.
  ///
  /// [markedForReview] keeps the review flag and the whole set together, as
  /// NTA-style marking preserves the bubbled answer.
  factory Answer.multi(Iterable<int> options, {bool markedForReview = false}) {
    final sorted = options.toSet().toList()..sort();
    if (sorted.any((option) => option < 0)) {
      throw ArgumentError.value(options, 'options', 'must be non-negative');
    }
    return Answer._multi(
      markedForReview ? AnswerKind.markedForReview : AnswerKind.mcq,
      sorted,
    );
  }

  final AnswerKind kind;

  /// The only bubbled option, or the first of a multi-correct selection.
  final int? option;

  /// The remaining options of a multi-correct selection (always empty for a
  /// single answer).
  final List<int> extraOptions;

  /// Decimal numeric entry text, when this is a decimal answer.
  final String? numericText;

  /// Matrix-match selection (row key -> sorted column keys), or null.
  final Map<String, List<String>>? matrixRows;

  bool get isMarkedForReview => kind == AnswerKind.markedForReview;

  /// True when at least one option was bubbled, even on a marked question.
  bool get isAnswered =>
      selectedOptions.isNotEmpty ||
      (numericText?.isNotEmpty ?? false) ||
      (matrixRows?.isNotEmpty ?? false);

  /// Every selected option; one element for the existing single-answer paths.
  Set<int> get selectedOptions =>
      option == null ? const <int>{} : <int>{option!, ...extraOptions};

  @override
  bool operator ==(Object other) =>
      other is Answer &&
      other.kind == kind &&
      other.option == option &&
      other.numericText == numericText &&
      _sameOptions(other.extraOptions, extraOptions) &&
      _sameMatrix(other.matrixRows, matrixRows);

  @override
  int get hashCode => Object.hash(
    kind,
    option,
    numericText,
    Object.hashAll(extraOptions),
    matrixRows == null
        ? null
        : Object.hashAll([
            for (final entry in matrixRows!.entries)
              Object.hash(entry.key, Object.hashAll(entry.value)),
          ]),
  );

  @override
  String toString() {
    final matrix = matrixRows;
    if (matrix != null) {
      final rows = matrix.keys.toList()..sort();
      return 'Answer.matrix({${[for (final row in rows) '$row: ${matrix[row]}'].join(', ')}})';
    }
    final keys = selectedOptions.toList()..sort();
    if (kind == AnswerKind.unanswered) return 'Answer.unanswered()';
    if (numericText != null) {
      return 'Answer.numericText($numericText)';
    }
    final joined = keys.join(',');
    if (kind == AnswerKind.markedForReview) {
      return 'Answer.markedForReview(option: ${keys.isEmpty ? null : joined})';
    }
    return keys.length == 1
        ? 'Answer.mcq(${keys.single})'
        : 'Answer.multi($keys)';
  }
}

bool _sameMatrix(Map<String, List<String>>? a, Map<String, List<String>>? b) {
  if (a == null || b == null) return a == b;
  if (a.length != b.length) return false;
  for (final entry in a.entries) {
    final other = b[entry.key];
    if (other == null || other.length != entry.value.length) return false;
    for (var i = 0; i < entry.value.length; i++) {
      if (other[i] != entry.value[i]) return false;
    }
  }
  return true;
}

bool _sameOptions(List<int> a, List<int> b) {
  if (a.length != b.length) return false;
  for (var index = 0; index < a.length; index++) {
    if (a[index] != b[index]) return false;
  }
  return true;
}
