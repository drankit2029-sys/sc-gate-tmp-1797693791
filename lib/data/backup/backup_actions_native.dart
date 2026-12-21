/// Native implementation of the Settings backup actions.
///
/// This file imports dart:io, file_picker and [BackupService], so it is only
/// reachable from `main.dart` through `backup_actions_platform.dart` (native
/// today). Keeping it out of `settings_screen.dart` is what lets the Settings
/// UI stay web-compilable, with backup disabled there.
library;

import 'dart:io';
import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:path_provider/path_provider.dart';

import '../db/capture_store.dart';
import 'backup_actions.dart';
import 'backup_service.dart';

/// Deletes [file] when it lives inside [cache] (a picker copy).
///
/// Returns whether it was deleted. Paths outside the cache are the user's
/// own files and are never touched - and on desktop the picker returns the
/// original path from the OS temp dir, so callers pass the picker's own copy
/// directory, not the whole temp dir.
Future<bool> deleteIfInCache(File file, Directory cache) async {
  // Normalized: a raw prefix compare let `cache/../elsewhere.zip` pass as
  // "inside the cache" and delete a file outside it (r97 panel).
  final cachePath = Uri.directory(cache.absolute.path)
      .normalizePath()
      .toFilePath();
  final filePath = Uri.file(file.absolute.path).normalizePath().toFilePath();
  if (!filePath.startsWith(cachePath)) return false;
  if (!await file.exists()) return false;
  await file.delete();
  return true;
}

Future<void> _cleanupPickerCopy(String path) async {
  // Only the mobile pickers COPY the chosen file into our cache. On desktop
  // the returned path is the user's own file - often under the OS temp dir -
  // so deleting it here would delete their backup, even on a cancelled
  // import (r94 panel).
  if (!Platform.isAndroid && !Platform.isIOS) return;
  try {
    final temp = await getTemporaryDirectory();
    // The whole app temp dir, not a guessed plugin subfolder: the plugin
    // renamed its cache folder between versions (Darwin pinned
    // `flutter_file_picker`, this code assumed `file_picker`), and on every
    // platform the temp dir is app-private, so the picked copy is ours to
    // delete wherever the plugin put it (r92 panel).
    await deleteIfInCache(File(path), temp);
  } catch (_) {
    // A leftover cache copy is harmless.
  }
}

/// Deletes backup temp directories a crash left in the cache.
///
/// An export writes a full unencrypted copy of the database into
/// `sc-backup-*` and removes it in `finally`; a kill can leave it behind.
Future<void> sweepStaleBackupDirs() async {
  try {
    final temp = await getTemporaryDirectory();
    if (!await temp.exists()) return;
    await for (final entity in temp.list()) {
      // uri.pathSegments.last is empty for a directory (trailing slash).
      final name = entity.path.split(Platform.pathSeparator).last;
      // Mobile pickers COPY the chosen backup zip into this private temp dir
      // and only a live import deletes it in its finally: a kill leaves a
      // full copy of the student's backup behind (r97 panel). At startup no
      // import is live, so any zip here is stale; desktop never copies.
      final stalePickerCopy =
          (Platform.isAndroid || Platform.isIOS) &&
          entity is File &&
          name.toLowerCase().endsWith('.zip');
      if (!name.startsWith('sc-backup-') && !stalePickerCopy) continue;
      try {
        await entity.delete(recursive: true);
      } catch (_) {
        // Best effort: one locked directory must not abort the sweep.
      }
    }
  } catch (_) {
    // Housekeeping only.
  }
}

/// Builds the real backup actions for a native build.
///
/// - Export asks for a directory and writes [BackupService.backupFileName]
///   into it.
/// - Import picks a `.zip`; the caller confirms before
///   [SettingsBackupActions.importBackup] runs.
/// - [filesDir] receives the restored card images.
SettingsBackupActions createNativeBackupActions({
  required BackupService backupService,
  required Directory filesDir,
}) {
  return SettingsBackupActions(
    exportBackup: () async {
      // Build the zip in the app's own temp dir (not the shared one), then
      // hand its bytes to the SAF save dialog (getDirectoryPath is
      // deprecated; content:// URIs are not readable file paths on Android).
      final cache = await getTemporaryDirectory();
      final tmp = await cache.createTemp('sc-backup-');
      try {
        final file = await backupService.exportAll(outDir: tmp);
        final fileName = file.uri.pathSegments.last;
        final Uri? uri;
        if (FilePicker.supportsSaveFileFromStream) {
          // Streamed write: the archive never has to fit in memory, so a
          // photo-heavy vault can still be backed up (r93 panel).
          uri = await FilePicker.saveFileFromStream(
            dialogTitle: 'Save Study Companion backup',
            fileName: fileName,
            data: file.openRead().map(
              (chunk) => chunk is Uint8List ? chunk : Uint8List.fromList(chunk),
            ),
            mimeType: 'application/zip',
          );
        } else {
          // The in-memory picker needs the whole archive as bytes: refuse
          // anything the import side would reject rather than OOM a
          // low-end phone right after the export appeared to succeed
          // (round 34 panel).
          final length = await file.length();
          if (length > BackupService.maxInMemorySaveBytes) {
            final mib = (length / (1024 * 1024)).ceil();
            final cap = BackupService.maxInMemorySaveBytes ~/ (1024 * 1024);
            return '$backupNotSavedPrefix - this backup is $mib MiB, larger '
                'than the $cap MiB this build can hand to the save dialog in '
                'one piece. Free some space or reduce data, then retry.';
          }
          uri = await FilePicker.saveFile(
            dialogTitle: 'Save Study Companion backup',
            fileName: fileName,
            bytes: await file.readAsBytes(),
            mimeType: 'application/zip',
          );
        }
        if (uri == null) return null;
        final missing = backupService.lastExportMissingImages;
        return missing == 0
            ? 'Backup saved'
            : 'Backup saved, but $missing card photo(s) were missing on this '
                  'device and are not inside it.';
      } finally {
        // The temp copy is the unencrypted archive: delete it, but a
        // cleanup failure must not turn a successful save into "Export
        // failed" nor mask the picker's own error (r101 panel).
        try {
          await tmp.delete(recursive: true);
        } catch (_) {}
      }
    },
    pickBackupFile: () async {
      final result = await FilePicker.pickFiles(
        dialogTitle: 'Choose a Study Companion backup',
        type: FileType.custom,
        allowedExtensions: const ['zip'],
      );
      if (result.isEmpty) return null;
      return result.single.path;
    },
    cleanupPickedBackup: _cleanupPickerCopy,
    importBackup: (path) async {
      try {
        final counts = await backupService.importAll(
          zipFile: File(path),
          filesDir: filesDir,
        );
        // The replaced profile's camera/cropper copies belonged to data
        // that is gone now: leaving them kept old photos after a "replace"
        // (r97 panel). Best effort - the import already committed, so a
        // cleanup failure must not report it as failed (r101 panel).
        try {
          await clearAppCacheCopies();
        } catch (_) {}
        return 'Imported ${counts.cards} cards, ${counts.reviews} reviews, '
            '${counts.progress} progress rows, ${counts.attempts} attempts, '
            '${counts.questionAttempts} practice attempts, '
            '${counts.testSessions} test sessions, '
            '${counts.topicStats} topic stats, ${counts.settings} settings '
            'and ${counts.files} images.'
            '${counts.droppedImages == 0 ? '' : ' ${counts.droppedImages} card photo(s) could not be restored.'}'
            '${counts.droppedSettings == 0 ? '' : ' ${counts.droppedSettings} setting(s) were unreadable and not restored.'}'
            '${counts.warning == null ? '' : ' Note: ${counts.warning}.'}';
      } finally {
        // Even a failed import must not leave the unencrypted backup the
        // picker copied in the app cache.
        await _cleanupPickerCopy(path);
      }
    },
  );
}
