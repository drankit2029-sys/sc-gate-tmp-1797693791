/// The answer sheet and run flags shared by the attempt shells.
///
/// The second slice of the attempt controller (r99/r100 panel: the NEET and
/// JEE shells carried the same fields and the same reset rules, and copies
/// had already diverged once). The countdown timer stays shell-owned - its
/// window and question rules differ - and [AttemptTicker] drives its
/// repaint.
library;

import 'attempt_submit.dart';
import 'omr_engine.dart';

class AttemptRun {
  final Map<int, Answer> answers = <int, Answer>{};

  /// Questions the student has seen: the palette separates "not answered"
  /// (visited) from "not visited", and its legend promises that
  /// distinction.
  final Set<int> visited = <int>{};
  int index = 0;

  /// When the sitting began (its clock, drafts and saved attempt all read it).
  late DateTime startedAt;
  bool submitted = false;
  String? saveError;

  /// Id of the attempt saved for the shown result; the bulk Vault action
  /// needs it (null when the save failed).
  int? savedAttemptId;
  bool draftSaved = true;
  OmrResult? result;

  /// Moves to [value], marking it visited.
  void goTo(int value) {
    index = value;
    visited.add(value);
  }

  /// Restores the shared half of a stored draft.
  void applyRestored({
    required Map<int, Answer> answers,
    required int index,
    required List<int> visited,
  }) {
    this.answers
      ..clear()
      ..addAll(answers);
    this.visited
      ..clear()
      ..addAll(visited)
      ..add(index);
    this.index = index;
  }

  /// Stores what a submit produced, for the result view.
  ///
  /// One owner for the four fields the result screen reads: the two shells
  /// assigned them in identical setState blocks.
  void recordSubmit(OmrResult result, AttemptArchive save) {
    this.result = result;
    saveError = save.error;
    draftSaved = save.draftSaved;
    savedAttemptId = save.attemptId;
  }

  /// Clears everything for a reattempt.
  void reset() {
    answers.clear();
    visited
      ..clear()
      ..add(0);
    index = 0;
    result = null;
    saveError = null;
    draftSaved = true;
    savedAttemptId = null;
    submitted = false;
  }
}
