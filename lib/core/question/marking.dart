/// The marking scheme a question earns in a sitting.
///
/// One source for both the quick test and the bank-mock builder: they used to
/// disagree, so the same JEE Advanced question was +4/-1 in a quick test and
/// +3/-1 (single MCQ) or +4/0 (numerical) in a mock (r98 panel).
library;

import 'question.dart';

/// Base marks for [answer], before any partial-credit table.
///
/// [advanced] is the sitting's scheme, not the question's tag: a JEE
/// Advanced paper marks every question by its rules, while the quick test
/// has no paper and asks by the question's own exam.
///
/// JEE Advanced 2026 (official paper instructions): single MCQ +3/-1,
/// multi-correct +4 with subset awards and -1 for any wrong option,
/// numerical +4/0. NEET and JEE Main mark every question +4/-1.
({int correct, int wrong}) baseMarksFor(
  QuestionAnswer answer, {
  required bool advanced,
}) {
  if (!advanced) return (correct: 4, wrong: -1);
  return switch (answer) {
    OptionAnswer(keys: final keys) when keys.length > 1 => (
      correct: 4,
      wrong: -1,
    ),
    OptionAnswer() => (correct: 3, wrong: -1),
    NumericAnswer() => (correct: 4, wrong: 0),
    // Match-the-column: all rows or nothing, no negative mark.
    MatrixAnswer() => (correct: 4, wrong: 0),
    _ => (correct: 4, wrong: -1),
  };
}

/// The maximum marks of a whole sitting: each question's own correct marks.
///
/// The quick test's result card showed the raw score alone while the session
/// row stored a per-question maximum (r103 panel).
int maxMarksFor(Iterable<Question> questions) => questions.fold(
  0,
  (sum, q) =>
      sum + baseMarksFor(q.answer, advanced: q.exam == 'JEE_ADV').correct,
);
