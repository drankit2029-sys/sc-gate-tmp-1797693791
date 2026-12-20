/// The marking scheme one question earns under its own exam.
///
/// One source for both the quick test and the bank-mock builder: they used to
/// disagree, so the same JEE Advanced question was +4/-1 in a quick test and
/// +3/-1 (single MCQ) or +4/0 (numerical) in a mock (r98 panel).
library;

import 'question.dart';

/// Base marks for [question], before any partial-credit table.
///
/// JEE Advanced 2026 (official paper instructions): single MCQ +3/-1,
/// multi-correct +4 with subset awards and -1 for any wrong option,
/// numerical +4/0. NEET and JEE Main mark every question +4/-1.
({int correct, int wrong}) baseMarksFor(Question question) {
  if (question.exam != 'JEE_ADV') return (correct: 4, wrong: -1);
  return switch (question.answer) {
    OptionAnswer(keys: final keys) when keys.length > 1 => (
      correct: 4,
      wrong: -1,
    ),
    OptionAnswer() => (correct: 3, wrong: -1),
    NumericAnswer() => (correct: 4, wrong: 0),
    _ => (correct: 4, wrong: -1),
  };
}
