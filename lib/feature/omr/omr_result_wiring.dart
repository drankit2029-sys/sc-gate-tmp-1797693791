/// The result view, wired the same way in both attempt shells.
///
/// The NEET and JEE copies of this block were near-verbatim (the JEE one
/// additionally shows the per-question review), so the Vault bulk action
/// and the reattempt plumbing had to be fixed twice (r103 panel).
library;

import 'package:material_ui/material_ui.dart';

import '../../core/import/paper_import.dart';
import '../../data/repositories/study_repository.dart';
import '../common/omr_timer.dart';
import 'attempt_history_screen.dart';
import 'attempt_run.dart';
import 'omr_engine.dart';
import 'omr_mode.dart';
import 'omr_result_view.dart';

Widget omrResultView(
  BuildContext context, {
  required OmrResult result,
  required PaperImport paper,
  required OmrMode mode,
  required OmrTimer timer,
  required AttemptRun run,
  required Map<String, String> chapterTitles,
  required VoidCallback onReattempt,
  CardRepository? cards,
  bool showPerQuestionReview = false,
}) {
  return OmrResultView(
    result: result,
    paper: paper,
    mode: mode,
    chapterTitles: chapterTitles,
    showPerQuestionReview: showPerQuestionReview,
    timeSpent: timer.snapshotTimeSpent(),
    saveError: run.saveError,
    draftSaved: run.draftSaved,
    onReattempt: onReattempt,
    onDone: () => Navigator.of(context).maybePop(),
    onAddWrongAnswersToVault: run.savedAttemptId == null || cards == null
        ? null
        : (wrong) => addWrongAnswersToVault(
            context,
            cards!,
            run.savedAttemptId!,
            wrong,
          ),
  );
}
