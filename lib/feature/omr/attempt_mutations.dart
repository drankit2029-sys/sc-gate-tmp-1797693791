/// Answer-state algebra shared by the OMR and JEE attempt screens.
///
/// Both screens keep the same sparse `Map<int, Answer>` and implement the
/// same mark-preserving rules; this is their single implementation (round 27
/// panel: the attempt State was duplicated in both files). Platform-specific
/// extras (JEE's numeric keyboard) stay in the screen around these calls.
library;

import 'omr_engine.dart';

abstract final class AttemptMutations {
  /// Selects [option] for [index], preserving a review mark.
  ///
  /// A single-key question replaces its choice (one bubble). A multi-key
  /// question ([multi]) toggles the option: checkbox semantics, so a second
  /// tap removes it and the whole set is kept.
  static void selectOption(
    Map<int, Answer> answers,
    int index,
    int option, {
    bool multi = false,
  }) {
    final current = answers[index];
    final marked = current?.isMarkedForReview ?? false;
    if (!multi) {
      answers[index] = marked
          ? Answer.markedForReview(option: option)
          : Answer.mcq(option);
      return;
    }
    final selected = <int>{...(current?.selectedOptions ?? const <int>{})};
    if (!selected.remove(option)) selected.add(option);
    if (selected.isEmpty) {
      // Clearing the last option keeps only the review mark (NTA clears the
      // value, not the mark).
      if (marked) {
        answers[index] = const Answer.markedForReview();
      } else {
        answers.remove(index);
      }
      return;
    }
    answers[index] = Answer.multi(selected, markedForReview: marked);
  }

  /// Clears [index]; a review mark survives (NTA behaviour).
  static void clearAnswer(Map<int, Answer> answers, int index) {
    final current = answers[index];
    if (current == null) return;
    if (current.isMarkedForReview) {
      answers[index] = const Answer.markedForReview();
    } else {
      answers.remove(index);
    }
  }

  /// Flips the review mark, keeping any chosen option set.
  static void toggleMark(Map<int, Answer> answers, int index) {
    final current = answers[index];
    if (current == null) {
      answers[index] = const Answer.markedForReview();
      return;
    }
    if (current.isMarkedForReview && !current.isAnswered) {
      // Unmarking a question with no option leaves no state at all: a
      // lingering empty entry made the map claim work that was never done.
      answers.remove(index);
      return;
    }
    // A matrix selection is a mapping, not an option set: rebuilding from
    // selectedOptions would drop it.
    final matrix = current.matrixRows;
    if (matrix != null && matrix.isNotEmpty) {
      answers[index] = Answer.matrix(
        matrix,
        markedForReview: !current.isMarkedForReview,
      );
      return;
    }
    // A decimal numeric answer is text, not a selected option: rebuilding
    // from selectedOptions dropped it, and the keypad still showed the old
    // digits while the answer graded as unattempted (r97 panel).
    final text = current.numericText;
    if (text != null && text.isNotEmpty) {
      final marked = !current.isMarkedForReview;
      answers[index] = marked
          ? Answer.markedForReview(numericText: text)
          : Answer.numericText(text);
      return;
    }
    final selected = current.selectedOptions;
    if (selected.length == 1 && selected.single < 0) {
      // A negative numeric answer cannot go through Answer.multi (which
      // rejects negatives as invalid MCQ indexes): keep the value and just
      // flip the mark (r93 panel).
      final marked = !current.isMarkedForReview;
      answers[index] = marked
          ? Answer.markedForReview(option: selected.single)
          : Answer.numeric(selected.single);
      return;
    }
    answers[index] = Answer.multi(
      selected,
      markedForReview: !current.isMarkedForReview,
    );
  }
}
