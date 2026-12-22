/// Debounced attempt-draft persistence shared by the NEET and JEE screens.
///
/// What a draft CONTAINS differs per screen ([writeDraft]); the timing, the
/// dirty flag and the dispose rule are identical and must not drift apart
/// (round 34 panel - the two copies had already diverged in an empty-paper
/// clamp).
library;

import 'dart:async';
import 'dart:convert';

import 'package:material_ui/material_ui.dart';

import '../../data/repositories/study_repository.dart';
import '../../core/attempt/answer.dart';
import '../common/omr_timer.dart';
import 'attempt_draft.dart';

/// The draft both attempt shells persist.
///
/// The two `writeDraft` copies had to be fixed twice (the rescue-copy clock
/// rule after a failed submit, the palette's visited marks), so the shape has
/// one owner now; [mode] and [numeric] are the shell-specific parts.
AttemptDraft buildAttemptDraft({
  required String paperId,
  required int index,
  required DateTime startedAt,
  required OmrTimer timer,
  required bool submitted,
  required Map<int, Answer> answers,
  required List<int> visited,
  required String? paperFingerprint,
  String? mode,
  Map<int, String> numeric = const <int, String>{},
}) => AttemptDraft(
  paperId: paperId,
  mode: mode,
  index: index,
  startedAt: startedAt,
  savedAt: DateTime.now().toUtc(),
  // After a submit, this write is the rescue copy of a failed insert. It
  // keeps the clock: with no clock the next open rebuilt a FULL timer and
  // the failed submit became a free pause (r95 panel). An expired copy is
  // salvaged on reopen - graded again and re-inserted - which retries
  // exactly the insert that failed.
  remainingMs: timer.remaining.inMilliseconds,
  windowMs: submitted || timer.windowDuration == null
      ? null
      : timer.windowRemaining.inMilliseconds,
  answers: AttemptDraft.encodeAnswers(answers),
  visited: visited,
  numeric: numeric,
  timeSpentMs: timeSpentMsFrom(timer),
  paperFingerprint: paperFingerprint,
);

/// Persists [draft] under [key], warning once through [onFailure].
///
/// Both shells' `writeDraft` had the same try/persist/warn body: a failed
/// write must never interrupt the attempt (round 31 panel).
Future<bool> persistAttemptDraft(
  SettingsRepository settings,
  String key,
  AttemptDraft draft, {
  required void Function() onFailure,
}) async {
  try {
    await settings.setJson(key, jsonEncode(draft.toJson()));
    return true;
  } catch (_) {
    onFailure();
    return false;
  }
}

/// How long after an attempt screen pops a debounced draft flush may still
/// land: dispose (which flushes) runs after the exit animation, and the
/// autosave debounce is 400 ms. Cleanup that decides "this paper has no
/// draft" must wait at least this long (r92 panel).
const Duration kDraftFlushGrace = Duration(milliseconds: 800);

mixin AttemptDraftAutosave<T extends StatefulWidget> on State<T> {
  Timer? _draftDebounce;
  bool _draftDirty = false;
  bool _draftFailureShown = false;

  /// Shows the autosave-failure warning once per attempt.
  ///
  /// A failed draft write must never interrupt the attempt, but the student
  /// should hear once that a crash would lose the answers (round 31 panel:
  /// a full disk was silent). Shared so the two shells cannot word it
  /// differently.
  void showDraftSaveFailure() {
    if (_draftFailureShown || !mounted) return;
    _draftFailureShown = true;
    ScaffoldMessenger.maybeOf(context)?.showSnackBar(
      const SnackBar(
        content: Text(
          'Autosave failed: your answers may not survive a crash or '
          'closing the app.',
        ),
      ),
    );
  }

  /// False once the attempt is submitted or has a result: nothing to save.
  bool get draftWritable;

  /// The settings store the draft lives in.
  SettingsRepository get draftSettings;

  /// Key of this sitting's draft.
  String get draftKey;

  /// Whether [draft] belongs to this paper (and, on OMR, this mode): a draft
  /// written for an edited paper must not restore by index.
  bool draftBelongsTo(AttemptDraft draft);

  /// Key prefix of the resume dialog ('omr' / 'jee').
  String get draftDialogPrefix;

  /// Applies a restored draft to the screen.
  void applyDraft(AttemptDraft draft);

  /// Salvages an expired draft (grades and archives it); see
  /// [offerStoredDraft].
  Future<bool> salvageExpiredDraft(AttemptDraft draft);

  /// Deletes the stored draft, best effort.
  Future<void> clearStoredDraft() async {
    cancelDraftSave();
    try {
      await draftSettings.removeJson(draftKey);
    } catch (_) {
      // Best effort.
    }
  }

  bool _resumePromptOpen = false;

  /// True while the stored-draft prompt is on screen.
  ///
  /// The shells defer expiry while it is open: the stored answers are not
  /// applied yet, so grading now archived an empty attempt and deleted the
  /// draft the student was about to restore (r98 panel).
  bool get resumePromptOpen => _resumePromptOpen;

  /// Offers to restore this sitting's unfinished draft.
  ///
  /// The shells had near-verbatim copies of this wiring (r95 panel).
  Future<void> offerResume({bool confirmed = false}) async {
    _resumePromptOpen = true;
    try {
      await offerStoredDraft(
        resumeConfirmed: confirmed,
        read: () => AttemptDraft.read(draftSettings, draftKey),
        matches: draftBelongsTo,
        dialogPrefix: draftDialogPrefix,
        apply: applyDraft,
        clear: clearStoredDraft,
        // An expired draft is graded and archived, exactly like the
        // on-screen expiry path - never silently deleted (r94 panel).
        salvageExpired: salvageExpiredDraft,
      );
    } finally {
      _resumePromptOpen = false;
    }
  }

  /// Persists the current session, returning whether it reached storage.
  /// A failure never interrupts the attempt.
  Future<bool> writeDraft();

  /// Saves shortly after every change.
  void scheduleDraftSave() {
    if (!draftWritable) return;
    // A dismissed resume prompt leaves the stored draft untouched; without
    // this flag the dispose flush would overwrite it with the fresh session
    // (round 30 panel).
    _draftDirty = true;
    _draftDebounce?.cancel();
    _draftDebounce = Timer(const Duration(milliseconds: 400), () {
      _draftDebounce = null;
      // The attempt may have been submitted while the timer was pending:
      // writing now would recreate the draft its insert just deleted.
      if (!draftWritable) return;
      unawaited(writeDraft());
    });
  }

  /// A pending debounced write must not die with a backgrounded process.
  Future<void> flushDraft() async {
    // While the resume prompt offers the STORED draft, the fresh session
    // must not overwrite it (the quick-log screen guards the same window -
    // r105 panel).
    if (resumePromptOpen) return;
    if (!draftWritable || !_draftDirty) return;
    cancelDraftSave();
    if (await writeDraft()) _draftDirty = false;
  }

  /// Drops the pending save and the dirty flag: a re-attempt starts from an
  /// empty session, and without this a later dispose or background transition
  /// wrote that empty session over the stored draft (the next open offered
  /// "0 answered or marked" back).
  void discardPendingDraft() {
    cancelDraftSave();
    _draftDirty = false;
  }

  /// Offers a stored draft back once: Restore applies it, Discard deletes
  /// it, and a dismissed dialog leaves the stored draft untouched (round 30
  /// panel - a dismissal is not a discard).
  ///
  /// [matches] is the screen's identity test (the same paper content, the
  /// same mode). A stored draft that does not match - an edited paper body
  /// under the same id, or a pre-fingerprint draft - is discarded rather
  /// than offered, because restoring it would put answers on the wrong
  /// questions. [read], [apply] and [clear] are the screen's storage.
  Future<void> offerStoredDraft({
    required Future<AttemptDraft?> Function() read,
    required bool Function(AttemptDraft draft) matches,
    required String dialogPrefix,
    required void Function(AttemptDraft draft) apply,
    required Future<void> Function() clear,
    Future<bool> Function(AttemptDraft draft)? salvageExpired,
    bool resumeConfirmed = false,
  }) async {
    final draft = await read();
    if (draft == null || !mounted || !draftWritable) return;
    if (!matches(draft)) {
      // It belongs to another paper body under the same id (or predates the
      // fingerprint): offering it would restore answers by index onto
      // different questions. Drop it so it is not scanned again either.
      await clear();
      if (mounted) {
        ScaffoldMessenger.maybeOf(context)?.showSnackBar(
          const SnackBar(
            content: Text(
              'Your unfinished attempt was for a different version of this paper and was discarded.',
            ),
          ),
        );
      }
      return;
    }
    if (draft.isExpired) {
      // Time ran out while the app was closed. The on-screen expiry path
      // grades and archives the attempt, so deleting the answers here lost
      // them silently (r94 panel). The screen salvages them when it can;
      // only a refusal discards.
      if (salvageExpired != null && await salvageExpired(draft)) return;
      await clear();
      if (mounted) {
        ScaffoldMessenger.maybeOf(context)?.showSnackBar(
          const SnackBar(
            content: Text(
              'Your previous attempt ran out of time and was discarded.',
            ),
          ),
        );
      }
      return;
    }
    // The resume card already asked: asking again is two confirmations for
    // one decision (r103 panel).
    final bool? resume = resumeConfirmed
        ? true
        : await showAttemptResumeDialog(
            context,
            answered: draft.answeredCount,
            prefix: dialogPrefix,
          );
    if (!mounted || resume == null) return;
    // The countdown may have hit zero while the dialog was open: the attempt
    // was submitted and its draft deleted, so applying it would restore
    // answers into a finished screen (round 37 panel).
    if (!draftWritable) return;
    if (resume) {
      apply(draft);
    } else {
      await clear();
    }
  }

  /// Commits the attempt and settles its draft.
  ///
  /// [error] is null on success. The ordering is the shared rule: on success
  /// the pending autosave is dropped (the insert deleted the draft in its own
  /// transaction); on failure the final draft is flushed FIRST - the newest
  /// answers may live only in the debounce window, and the draft is the last
  /// copy - and [draftSaved] says whether that last copy actually reached
  /// storage, so the result screen never promises a draft that is not there
  /// (round 35 panel).
  Future<({String? error, bool draftSaved})> commitDraftAndSave(
    Future<void> Function() insert,
  ) async {
    // Cancelled BEFORE the insert, not after: a pending save firing while
    // the insert runs (it deletes the draft in its transaction) would write
    // the draft back and leave a resumable copy of a submitted attempt.
    cancelDraftSave();
    try {
      await insert();
      _draftDirty = false;
      return (error: null, draftSaved: true);
    } catch (error) {
      final draftSaved = await writeDraft();
      return (error: error.toString(), draftSaved: draftSaved);
    }
  }

  /// Drops a pending debounced write (a committed attempt, a cleared draft).
  void cancelDraftSave() {
    _draftDebounce?.cancel();
    _draftDebounce = null;
  }

  @override
  void dispose() {
    cancelDraftSave();
    super.dispose();
  }
}
