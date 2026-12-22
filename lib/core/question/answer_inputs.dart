/// One place that turns raw answer input into a [SubmittedAnswer].
///
/// Practice and the quick test each held their own six-way switch over the
/// answer type (twice each: "is it answered" and "build the answer"), so a
/// new answer type had to be added in four places and they could drift
/// (r98 panel). The screens still own their controllers; only the dispatch
/// lives here.
library;

import 'question.dart';

/// The raw input a question screen holds for the current question.
typedef AnswerInputs = ({
  /// Numeric entry text (unparsed).
  String numeric,

  /// Free-text entry.
  String text,

  /// Selected option keys, in tap order (ordering formats read it as is).
  Set<String> selected,

  /// Matrix-match selection: row key -> column keys.
  Map<String, Set<String>> matrix,

  /// Statement-grid marks: statement key -> true/false.
  Map<String, bool> statements,
});

/// The answer the student has entered, in the shape the grader takes.
///
/// Null when the entry cannot be graded (an unparseable or non-finite
/// number): callers treat it as "nothing to check" rather than a wrong
/// answer.
SubmittedAnswer? buildSubmittedAnswer(Question question, AnswerInputs in_) {
  final answer = question.answer;
  if (answer is NumericAnswer) {
    final value = num.tryParse(in_.numeric.trim());
    // 'NaN'/'Infinity' parse as num but cannot be graded or stored.
    if (value == null || !value.isFinite) return null;
    return SubmittedAnswer.numeric(value);
  }
  if (answer is OptionAnswer) {
    return SubmittedAnswer.option(in_.selected.toList()..sort());
  }
  if (answer is OrderedAnswer) {
    // Insertion order IS the answer for ordering formats; never sort it.
    return SubmittedAnswer.ordered(in_.selected.toList());
  }
  if (answer is MatrixAnswer) {
    return SubmittedAnswer.matrix(<String, List<String>>{
      for (final entry in in_.matrix.entries)
        if (entry.value.isNotEmpty) entry.key: (entry.value.toList()..sort()),
    });
  }
  if (answer is StatementGridAnswer) {
    return SubmittedAnswer.statementMarks(Map<String, bool>.of(in_.statements));
  }
  if (answer is TextAnswer) {
    // Stored as typed: the grader owns normalisation.
    return SubmittedAnswer.text(in_.text);
  }
  return null;
}

/// Whether the entered input is a complete answer for [question].
bool isAnswerComplete(Question question, AnswerInputs in_) {
  final answer = question.answer;
  if (answer is NumericAnswer) {
    final value = num.tryParse(in_.numeric.trim());
    return value != null && value.isFinite;
  }
  if (answer is OptionAnswer) return in_.selected.isNotEmpty;
  if (answer is OrderedAnswer) {
    // Every item must be placed: a partial arrangement is not an answer.
    return in_.selected.length == question.options.length;
  }
  if (answer is MatrixAnswer) {
    // Every row of the key must be matched: one filled row used to count
    // as a complete answer (r105 panel).
    final rows = answer.mapping.keys;
    return rows.isNotEmpty &&
        rows.every((row) => in_.matrix[row]?.isNotEmpty ?? false);
  }
  if (answer is StatementGridAnswer) {
    // Every statement needs a mark: a partial grid is not an answer.
    final options = question.options;
    return options.isNotEmpty &&
        options.every((option) => in_.statements.containsKey(option.key));
  }
  if (answer is TextAnswer) return in_.text.trim().isNotEmpty;
  return false;
}
