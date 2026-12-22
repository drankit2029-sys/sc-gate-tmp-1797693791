/// Numeric-entry state shared by the JEE CBT and the OMR attempt shells.
///
/// Both shells bubble or type into the same answer sheet, so the
/// digit/dot/sign/backspace algebra and the mirror into [AttemptRun.answers]
/// live here once; a shell only renders the keypad and decides which
/// questions are numeric.
library;

import '../../core/attempt/answer.dart';
import 'attempt_run.dart';
import 'numeric_entry.dart';

class NumericAnswers {
  NumericAnswers({required this.run, required this.fractionDigitsFor});

  /// The attempt whose answer sheet this mirrors.
  final AttemptRun run;

  /// Fraction digits for question [index]: 0 is integer entry.
  final int Function(int index) fractionDigitsFor;

  final Map<int, NumericEntry> _entries = <int, NumericEntry>{};

  /// The empty entry for [index], in that question's mode.
  NumericEntry emptyEntryFor(int index) {
    final digits = fractionDigitsFor(index);
    return digits > 0
        ? NumericEntry.decimal(fractionDigits: digits)
        : NumericEntry.empty;
  }

  /// The entry for the current question.
  NumericEntry get entry => _entries[run.index] ?? emptyEntryFor(run.index);

  /// The entry for [index] (the keypad and the panel show it).
  NumericEntry entryFor(int index) => _entries[index] ?? emptyEntryFor(index);

  void enterDigit(int digit) => _apply(entry.appendDigit(digit));

  void enterDot() => _apply(entry.appendDot());

  void backspace() => _apply(entry.backspace());

  void toggleSign() => _apply(entry.toggleSign());

  /// Empties the current question's entry (Clear).
  void clearEntry() => _apply(emptyEntryFor(run.index));

  /// Forgets the current entry without touching the answer sheet's other
  /// state (the shell's Clear answer).
  void resetEntry() {
    _entries[run.index] = emptyEntryFor(run.index);
  }

  /// Forgets every entry (a reattempt starts from an empty sheet).
  void resetAll() => _entries.clear();

  /// Rebuilds entries from a stored draft, keeping '-' and each question's
  /// own mode (a decimal answer on an integer paper was reparsed as an
  /// integer - r99 panel).
  void restore(Map<int, String> stored) {
    _entries.clear();
    for (final storedEntry in stored.entries) {
      final rebuilt = NumericEntry.parse(
        storedEntry.value,
        fractionDigits: fractionDigitsFor(storedEntry.key),
      );
      if (rebuilt.isNotEmpty) _entries[storedEntry.key] = rebuilt;
    }
  }

  /// A snapshot for the draft payload.
  Map<int, NumericEntry> get entries => Map<int, NumericEntry>.of(_entries);

  /// Mirrors [entry] into the answer sheet. An empty entry keeps a review
  /// flag (NTA clears the value, not the mark) and otherwise removes the
  /// answer.
  void _apply(NumericEntry entry) {
    _entries[run.index] = entry;
    final value = entry.decimalValue;
    final current = run.answers[run.index];
    final marked = current?.isMarkedForReview ?? false;
    if (value == null) {
      if (marked) {
        run.answers[run.index] = const Answer.markedForReview();
      } else {
        run.answers.remove(run.index);
      }
    } else {
      // A decimal entry keeps its exact text; an integer stays the legacy
      // int answer so every stored payload and comparison is unchanged.
      final text = entry.canonicalText;
      final decimal = text.contains('.');
      run.answers[run.index] = marked
          ? Answer.markedForReview(
              option: decimal ? null : value.toInt(),
              numericText: decimal ? text : null,
            )
          : decimal
          ? Answer.numericText(text)
          : Answer.numeric(value.toInt());
    }
  }
}
