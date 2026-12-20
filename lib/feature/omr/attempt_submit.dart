/// The submit path both attempt screens share.
///
/// NEET and the JEE CBT differ in layout and marking copy, but the flow is
/// the same: count what is answered, warn that blanks score 0, only end the
/// attempt on an explicit Submit, and archive the graded result exactly once.
/// One implementation keeps the two screens from drifting (the panel found
/// already-diverged copies).
library;

import 'dart:convert';

import 'package:material_ui/material_ui.dart';

import '../../core/import/paper_import.dart';
import '../../data/repositories/question_repository.dart';
import '../../data/repositories/study_repository.dart';
import '../common/omr_timer.dart';
import 'mock_mastery.dart';
import 'omr_engine.dart';

/// Shows the submit dialog; true only when the student confirms.
Future<bool> confirmAttemptSubmit(
  BuildContext context, {
  required String title,
  required String message,
  required Key confirmKey,
}) async {
  final confirmed = await showDialog<bool>(
    context: context,
    builder: (context) => AlertDialog(
      title: Text(title),
      content: Text(message),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context, false),
          child: const Text('Keep working'),
        ),
        FilledButton(
          key: confirmKey,
          onPressed: () => Navigator.pop(context, true),
          child: const Text('Submit'),
        ),
      ],
    ),
  );
  return confirmed == true;
}

/// The outcome of archiving one finished attempt.
typedef AttemptArchive = ({int? attemptId, String? error, bool draftSaved});

/// Grades the open sitting and archives it: the shared write half of both
/// attempt shells.
///
/// The NEET OMR and JEE CBT screens kept two copies of this sequence that
/// had already drifted (r96 architecture panel). The caller keeps its own
/// prologue (flags, tickers, the OMR stall prompt) and epilogue (setState,
/// the submitted callback).
Future<({OmrResult result, AttemptArchive save})> gradeAndArchive({
  required PaperImport paper,
  required Map<int, Answer> answers,
  required OmrTimer timer,
  required DateTime startedAt,
  required String draftKey,
  required AttemptRepository attempts,
  required QuestionRepository? questions,
  required Future<({String? error, bool draftSaved})> Function(
    Future<void> Function() insert,
  )
  commit,
}) async {
  final result = grade(
    paper,
    AnswerSheet(answers),
    timeSpentMs: timeSpentMsFrom(timer),
  );
  final save = await archiveAttempt(
    attempts: attempts,
    questions: questions,
    paper: paper,
    result: result,
    startedAt: startedAt,
    now: DateTime.now().toUtc(),
    draftKey: draftKey,
    commit: commit,
  );
  return (result: result, save: save);
}

/// Grades nothing - the screen already did - but persists [result] and its
/// mastery evidence: the write half of Submit.
///
/// [commit] is the screen's draft policy (`commitDraftAndSave`): the draft is
/// deleted in the same transaction as the insert, and flushed first when the
/// insert fails, so the newest answers are never lost.
Future<AttemptArchive> archiveAttempt({
  required AttemptRepository attempts,
  required QuestionRepository? questions,
  required PaperImport paper,
  required OmrResult result,
  required DateTime startedAt,
  required DateTime now,
  required String draftKey,
  required Future<({String? error, bool draftSaved})> Function(
    Future<void> Function() insert,
  )
  commit,
}) async {
  int? attemptId;
  final save = await commit(() async {
    attemptId = await attempts.insertAttempt(
      examConfig: paper.examConfig,
      sourceLabel: paper.sourceLabel,
      sittingLabel: paper.sittingLabel,
      kind: 'in-app',
      durationMin: paper.durationMin,
      windowMin: paper.windowMin,
      startedAt: startedAt,
      finishedAt: now,
      rawScore: result.rawScore.toDouble(),
      maxScore: result.maxScore.toDouble(),
      resultsJson: jsonEncode(result.toJson()),
      createdAt: now,
      // The draft is deleted in the same transaction as the insert: a kill
      // can no longer leave a resumable duplicate (round 25/33 panel).
      clearDraftKey: draftKey,
      // Mastery folds in the SAME transaction: a failure rolls the attempt
      // back (the draft is kept) instead of leaving an unfolded attempt
      // behind with no reconciliation (r96/r97 panel).
      inTransaction: questions == null
          ? null
          : () => recordMockMastery(questions, result, now: now),
    );
  });
  return (attemptId: attemptId, error: save.error, draftSaved: save.draftSaved);
}
