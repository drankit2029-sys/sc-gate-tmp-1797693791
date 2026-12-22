import 'dart:io';

import 'package:path_provider/path_provider.dart';

/// Deletes a captured image the student chose to discard (best effort).
///
/// Only called on the just-captured source file after a cancelled crop, so a
/// full-resolution camera original is never kept by accident.
Future<void> discardCapturedImage(String path) async {
  try {
    await File(path).delete();
  } catch (_) {
    // Already gone or not deletable: nothing is kept either way.
  }
}

Future<Directory> _capturesDirectory() async {
  // Mobile sandboxes Documents; desktop Documents is the user's shared folder,
  // so desktop uses the app-private support dir (r90 shard 13).
  final base = (Platform.isAndroid || Platform.isIOS)
      ? await getApplicationDocumentsDirectory()
      : await getApplicationSupportDirectory();
  final captures = Directory('${base.path}${Platform.pathSeparator}captures');
  if (!await captures.exists()) {
    await captures.create(recursive: true);
  }
  return captures;
}

/// Names this app itself creates (see [persistCapturedImage]): the strict
/// shape, not just a prefix, so a user file that merely starts with
/// `mistake-` is never copied, rewritten or deleted (r104 panel).
final RegExp _ownCaptureName = RegExp(
  r'^mistake-\d+\.(jpg|jpeg|png|webp)$',
);

/// Copies legacy desktop captures from `<Documents>/captures` into the
/// app-private support folder (never used on mobile, where Documents is
/// already the app sandbox) and returns the old->new path of every file.
///
/// The caller must rewrite stored references (cards, drafts) with the map
/// before the unreferenced sweep runs, and only then call
/// [cleanupLegacyCaptures]. Copying first keeps the old file in place until
/// the database points at the new one: a kill in between can never lose a
/// photo to the sweep (r92 panel).
/// Idempotent: an empty or absent legacy folder returns an empty map, and a
/// file already copied is still reported.
Future<Map<String, String>> migrateLegacyCaptures() async {
  if (Platform.isAndroid || Platform.isIOS) return const <String, String>{};
  final captures = await _capturesDirectory();
  final legacyBase = await getApplicationDocumentsDirectory();
  final legacy = Directory(
    '${legacyBase.path}${Platform.pathSeparator}captures',
  );
  if (legacy.path == captures.path || !await legacy.exists()) {
    return const <String, String>{};
  }
  final moved = <String, String>{};
  await for (final entity in legacy.list()) {
    if (entity is! File) continue;
    final name = entity.path.split(Platform.pathSeparator).last;
    // Only files this app created (see [persistCapturedImage]): the
    // Documents folder is shared with the user, and a same-name collision
    // silently discarded their version (r94 panel). The full name shape,
    // not a prefix: `mistake-notes.jpg` is the user's.
    if (!_ownCaptureName.hasMatch(name)) continue;
    final target = File('${captures.path}${Platform.pathSeparator}$name');
    if (await target.exists()) {
      // A previous run copied it but died before the cleanup: report it so
      // the stored path gets rewritten this time.
      moved[entity.path] = target.path;
      continue;
    }
    try {
      await entity.copy(target.path);
      moved[entity.path] = target.path;
    } catch (_) {
      // Best effort: a locked file stays where it was.
    }
  }
  return moved;
}

/// Maps stored capture references to their file under the CURRENT captures
/// folder when the stored path no longer exists there.
///
/// On iOS the app container path changes when the container is recreated
/// (restore to a new device, reinstall): the database keeps the old absolute
/// paths while the files live under the new root, and the startup sweep
/// would delete every restored photo as unreferenced (r99 panel). Only
/// paths whose file is missing and whose name exists in the current folder
/// are rebased; the caller rewrites the database before sweeping.
Future<Map<String, String>> rebaseCapturePaths(Iterable<String> stored) async {
  final captures = await _capturesDirectory();
  final rebased = <String, String>{};
  for (final path in stored) {
    if (path.isEmpty) continue;
    final name = path.split(Platform.pathSeparator).last;
    if (name.isEmpty) continue;
    final target = '${captures.path}${Platform.pathSeparator}$name';
    if (path == target) continue;
    if (await File(path).exists()) continue;
    if (await File(target).exists()) rebased[path] = target;
  }
  return rebased;
}

/// Deletes the legacy copies after the database was rewritten to the new
/// paths. A file whose new copy is missing is kept (never lose the only
/// copy), and when [referenced] is given only files whose new path the
/// database actually references are deleted: a file nothing points at may
/// still be the user's.
Future<void> cleanupLegacyCaptures({Set<String>? referenced}) async {
  if (Platform.isAndroid || Platform.isIOS) return;
  final captures = await _capturesDirectory();
  final legacyBase = await getApplicationDocumentsDirectory();
  final legacy = Directory(
    '${legacyBase.path}${Platform.pathSeparator}captures',
  );
  if (legacy.path == captures.path || !await legacy.exists()) return;
  await for (final entity in legacy.list()) {
    if (entity is! File) continue;
    final name = entity.path.split(Platform.pathSeparator).last;
    // Never delete a user file that merely shares the folder.
    if (!_ownCaptureName.hasMatch(name)) continue;
    final targetPath = '${captures.path}${Platform.pathSeparator}$name';
    if (referenced != null && !referenced.contains(targetPath)) continue;
    if (!await File(targetPath).exists()) continue;
    try {
      await entity.delete();
    } catch (_) {}
  }
  try {
    if (await legacy.exists() && await legacy.list().isEmpty) {
      await legacy.delete();
    }
  } catch (_) {}
}

/// Copies [sourcePath] into the app-private captures folder and returns the saved path.
Future<String> persistCapturedImage(String sourcePath) async {
  final captures = await _capturesDirectory();
  final name =
      'mistake-${DateTime.now().microsecondsSinceEpoch}'
      '${_extensionOf(sourcePath)}';
  final saved = await File(sourcePath)
      .copy('${captures.path}${Platform.pathSeparator}$name');
  return saved.path;
}

/// Keeps a known image extension, defaults to `.jpg` for anything else.
String _extensionOf(String path) {
  final dot = path.lastIndexOf('.');
  if (dot < 0) return '.jpg';
  final extension = path.substring(dot).toLowerCase();
  const known = <String>{'.jpg', '.jpeg', '.png', '.webp'};
  return known.contains(extension) ? extension : '.jpg';
}

/// Deletes every saved capture. Used by the erase-all flow; the directory is
/// recreated on the next capture.
///
/// [cacheIsAppPrivate] overrides the platform rule for the OS temp directory
/// (tests). On Android/iOS the cache path is the app's own sandbox and is
/// emptied completely; on desktop the temp directory is shared with every
/// other program, so only entries this app stages (`sc-` prefix) are removed.
Future<void> clearCapturedImages({bool? cacheIsAppPrivate}) async {
  // Per-file failures below are counted and reported at the end: a silent
  // skip let "Delete all my data" claim a complete wipe while a locked or
  // quarantined copy survived (r97 panel).
  var failed = 0;
  final captures = await _capturesDirectory();
  if (await captures.exists()) {
    try {
      await captures.delete(recursive: true);
    } catch (_) {
      // One locked file must not skip the rest of the wipe (r99 panel: the
      // whole erase reported success while a copy survived).
      failed++;
    }
  }
  // Also remove legacy desktop captures from the shared Documents folder, but
  // only files this app created (mistake-*), never unrelated user files.
  if (!(Platform.isAndroid || Platform.isIOS)) {
    final legacyBase = await getApplicationDocumentsDirectory();
    final legacy = Directory(
      '${legacyBase.path}${Platform.pathSeparator}captures',
    );
    if (legacy.path != captures.path && await legacy.exists()) {
      await for (final entity in legacy.list()) {
        if (entity is! File) continue;
        final name = entity.path.split(Platform.pathSeparator).last;
        if (!name.startsWith('mistake-')) continue;
        try {
          await entity.delete();
        } catch (_) {
          failed++;
        }
      }
      try {
        if (await legacy.exists() && await legacy.list().isEmpty) {
          await legacy.delete();
        }
      } catch (_) {
        failed++;
      }
    }
  }
  failed += await clearAppCacheCopies(cacheIsAppPrivate: cacheIsAppPrivate);
  if (failed > 0) {
    throw StateError('$failed captured file(s) could not be deleted');
  }
}

/// Deletes this app's staged copies from the cache (camera originals,
/// cropper outputs, backup zips).
///
/// Shared by erase-all and an import replace: both discard the profile the
/// cache copies belonged to, and leaving them meant old photos survived a
/// "replace" while erase treats the same files as user data (r97 panel).
///
/// Returns how many entries could not be deleted (the caller decides:
/// erase reports it, an import ignores it). [cacheIsAppPrivate] overrides
/// the platform rule for tests.
Future<int> clearAppCacheCopies({bool? cacheIsAppPrivate}) async {
  var failed = 0;
  final cache = await getTemporaryDirectory();
  if (!await cache.exists()) return 0;
  final appOwnsCache =
      cacheIsAppPrivate ?? (Platform.isAndroid || Platform.isIOS);
  await for (final entity in cache.list()) {
    // On desktop the OS temp dir belongs to everyone: deleting all of it
    // (as the mobile wipe did) destroyed other programs' files. Only our own
    // staged entries go there.
    final name = entity.path.split(Platform.pathSeparator).last;
    // Only the prefix this app actually stages (backup zips, see
    // backup_actions_native): a bare `sc-` match could hit another program's
    // file in the shared temp dir (r95 panel).
    if (!appOwnsCache && !name.startsWith('sc-backup-')) continue;
    try {
      await entity.delete(recursive: true);
    } catch (_) {
      // One locked entry must not abort the wipe of the rest.
      failed++;
    }
  }
  return failed;
}

/// Deletes files in the captures folder that [referenced] does not name.
///
/// Returns how many were removed. [directory] overrides the folder for
/// tests. Best effort: a file that cannot be deleted is left alone.
Future<int> sweepUnreferencedCaptures(
  Set<String> referenced, {
  String? directory,
  Duration minAge = const Duration(minutes: 10),
}) async {
  final path = directory ?? (await _capturesDirectory()).path;
  final captures = Directory(path);
  if (!await captures.exists()) return 0;
  final now = DateTime.now();
  var removed = 0;
  // Snapshot first so deleting cannot race the open directory stream.
  final entries = await captures.list().toList();
  for (final entry in entries) {
    if (entry is! File || referenced.contains(entry.path)) continue;
    // A just-written capture may not be referenced yet (the editor seeds its
    // draft a frame later): never sweep fresh files.
    final stat = await entry.stat();
    if (now.difference(stat.modified) < minAge) continue;
    try {
      await entry.delete();
      removed++;
    } catch (_) {
      // Best effort.
    }
  }
  return removed;
}
