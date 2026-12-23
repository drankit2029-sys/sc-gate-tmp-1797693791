/// Erase-all: wipes the student's content from this device in one place.
///
/// The entitlement singleton is deliberately KEPT: its `firstInstallAt` and
/// `cohortFlag` are the install's grandfather anchor (FEATURE_SET §6), not
/// user content - deleting them would quietly reset the cohort. Everything
/// else (cards, reviews, progress, attempts, settings - which also holds the
/// editor drafts - and the practice history: question attempts, test
/// sessions, topic mastery) plus the captured photos is removed. The seeded
/// question bank itself is content, not user data, so it stays.
library;

import 'package:drift/drift.dart';

import 'app_database.dart';
import 'capture_store.dart';

/// Removes all user content and captured images. Irreversible.
///
/// [clearFiles] is injectable so database tests need no platform file
/// channel; production uses [clearCapturedImages].
/// Returns a warning when the WAL could not be truncated (an open reader
/// keeps the pre-delete frames), else null.
Future<String?> eraseAllUserData(
  AppDatabase db, {
  Future<void> Function() clearFiles = clearCapturedImages,
  Future<void> Function()? clearQuarantine,
}) async {
  // Zero freed pages as they are released: without it the deleted rows stay
  // readable in the file's free pages long after erase (round 34 panel).
  // Read it first: the pragma is connection-wide, and leaving it on made
  // every later delete in the process pay page zeroing (r99 panel).
  final priorSecureDelete = await db
      .customSelect('PRAGMA secure_delete')
      .getSingleOrNull();
  final secureDeleteWasOn =
      priorSecureDelete != null &&
      priorSecureDelete.data.isNotEmpty &&
      priorSecureDelete.data.values.first == 1;
  await db.customStatement('PRAGMA secure_delete = ON');
  try {
    await db.transaction(() async {
      // Children before parents so foreign keys stay satisfied.
      await db.delete(db.reviews).go();
      await db.delete(db.cards).go();
      await db.delete(db.progress).go();
      await db.delete(db.attempts).go();
      await db.delete(db.questionAttempts).go();
      await db.delete(db.testSessions).go();
      await db.delete(db.topicStats).go();
      // The question bank survives the wipe (it is app content, not the
      // student's), so its metadata does too: deleting the pack stamps and
      // the imported-pack ledger re-parsed every pack next launch and let
      // the reconciliation retire the imported packs' questions while
      // pack_questions was kept (r106 critic).
      await (db.delete(
        db.settings,
      )..where((t) => t.key.like('bank.%').not())).go();
      // AUTOINCREMENT counters are metadata the VACUUM keeps: the highest id
      // ever used would survive "Delete all my data" without this (r96 panel).
      await db.customStatement('DELETE FROM sqlite_sequence');
    });
    // secure_delete covers freed pages, but a WAL still holds the pre-delete
    // ones and the file keeps its old size: truncate the log and compact.
    // Best effort: the rows and files are already gone, so a full disk must
    // not report the wipe itself as failed (round 37 panel).
    final warnings = <String>[];
    // File clears get their own guard: a failure there used to skip the
    // compaction below and the caller's post-erase refresh, even though the
    // rows were already deleted (r95 panel). A failure is folded into the
    // warnings instead.
    try {
      await clearFiles();
    } catch (_) {
      warnings.add('some captured files could not be deleted');
    }
    // Quarantined copies of the database are user data too (the opener keeps
    // them for manual recovery, but an explicit erase removes them).
    try {
      await clearQuarantine?.call();
    } catch (_) {
      warnings.add('a quarantined database copy could not be deleted');
    }
    try {
      // The pragma RETURNS a row (busy, log, checkpointed) instead of throwing
      // when it cannot truncate, so the outcome must be read, not assumed.
      final rows = await db
          .customSelect('PRAGMA wal_checkpoint(TRUNCATE)')
          .get();
      // Every failure is kept: a single `??=` slot reported only the first,
      // so a second surviving copy went unmentioned (r97 panel).
      final checkpoint = walCheckpointWarning(
        rows.isEmpty ? null : rows.first.data['busy'] as int?,
      );
      if (checkpoint != null) warnings.add(checkpoint);
      await db.customStatement('VACUUM');
    } catch (_) {
      // The rows and files are gone, but a failed compaction can leave old
      // bytes in free pages: do not claim a complete wipe (r93 panel).
      warnings.add('the database file could not be compacted');
    }
    return warnings.isEmpty ? null : warnings.join('; ');
  } finally {
    // Put the connection-wide pragma back: erase is done, and the rest of
    // the process should not keep zeroing every freed page (r99 panel).
    if (!secureDeleteWasOn) {
      try {
        await db.customStatement('PRAGMA secure_delete = OFF');
      } catch (_) {
        // The wipe itself already finished; a stuck pragma is not its failure.
      }
    }
  }
}

/// The leftover warning for a checkpoint result, or null when the WAL was
/// truncated (busy is 0 or absent).
String? walCheckpointWarning(int? busy) => busy == null || busy == 0
    ? null
    : 'the write-ahead log could not be truncated';
