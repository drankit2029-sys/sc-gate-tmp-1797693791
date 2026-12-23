import 'dart:io';

import 'package:drift/native.dart';
import 'package:path_provider/path_provider.dart';

import 'app_database.dart';
import 'db_opener_types.dart';
import 'web_storage_status.dart';

/// Native path, unchanged from M2: one SQLite file in the app support dir.
/// Moves the SQLite file (and its -wal/-shm sidecars) aside, returning the
/// quarantined path, or null when there is no database file.
///
/// Nothing is deleted: a database that cannot be opened stays on disk under
/// the returned name for manual recovery, while the app starts on a fresh
/// file from which a backup can be imported. Startup offers this only after a
/// failed open, with a confirmation.
Future<String?> quarantineLocalDatabase() async {
  final supportDir = await getApplicationSupportDirectory();
  final base =
      '${supportDir.path}${Platform.pathSeparator}study_companion.sqlite';
  final stamp = DateTime.now().toUtc().toIso8601String().replaceAll(':', '-');
  final target = '$base.corrupt-$stamp';
  var moved = false;
  // Sidecars first: a kill between renames must never leave a stale WAL
  // beside a freshly created database (SQLite could recover foreign pages
  // into it). With the sidecars moved the old database simply fails to open
  // again and quarantine can retry; a lone WAL without its database is also
  // moved away so it cannot poison the next fresh file.
  final movedSidecars = <String>[];
  // -journal too: after a crash in a non-WAL connection a hot rollback
  // journal can pair with the fresh database created at the old path
  // (r101 panel).
  for (final suffix in const ['-wal', '-shm', '-journal']) {
    final sidecar = File('$base$suffix');
    if (await sidecar.exists()) {
      await sidecar.rename('$target$suffix');
      movedSidecars.add(suffix);
      moved = true;
    }
  }
  final file = File(base);
  if (await file.exists()) {
    try {
      await file.rename(target);
    } catch (_) {
      // Put the sidecars back: without its WAL the database can lose
      // committed frames, while the UI promised the old data is kept
      // (r96 panel). Best effort, then the original error.
      for (final suffix in movedSidecars) {
        try {
          await File('$target$suffix').rename('$base$suffix');
        } catch (_) {
          // Nothing more to do; the quarantine copy stays on disk.
        }
      }
      rethrow;
    }
    moved = true;
  }
  return moved ? target : null;
}

/// Deletes every database quarantined by [quarantineLocalDatabase].
///
/// Quarantine keeps a copy for manual recovery on purpose, but an explicit
/// "Delete all my data" must not leave a complete copy of the database
/// behind (round 36 panel). Returns how many copies could not be deleted, so
/// the caller can report a leftover instead of a flat success (r99 panel).
Future<int> clearQuarantinedDatabases() async {
  final supportDir = await getApplicationSupportDirectory();
  if (!await supportDir.exists()) return 0;
  var failed = 0;
  await for (final entity in supportDir.list()) {
    final name = entity.uri.pathSegments.last;
    if (!name.startsWith('study_companion.sqlite.corrupt-')) continue;
    try {
      await entity.delete(recursive: true);
    } catch (_) {
      // One locked file must not abort the wipe - it is counted instead.
      failed++;
    }
  }
  return failed;
}

/// Whether a quarantined database copy is waiting on disk.
///
/// Its cards still reference capture photos, so the startup capture sweep
/// must not run while it exists: it would delete the photos of the very data
/// the reset promised to keep for recovery (r106 critic).
Future<bool> hasQuarantinedDatabases() async {
  final supportDir = await getApplicationSupportDirectory();
  if (!await supportDir.exists()) return false;
  await for (final entity in supportDir.list()) {
    if (entity.uri.pathSegments.last.startsWith(
      'study_companion.sqlite.corrupt-',
    )) {
      return true;
    }
  }
  return false;
}

/// Whether this platform has POSIX permissions to harden.
///
/// Mobile sandboxes already isolate the app's files; Windows has no chmod.
bool get _posixPermissions =>
    !Platform.isAndroid && !Platform.isIOS && !Platform.isWindows;

Future<AppDatabaseOpenResult> openAppDatabase() async {
  final supportDir = await getApplicationSupportDirectory();
  final file = File(
    '${supportDir.path}${Platform.pathSeparator}study_companion.sqlite',
  );
  // Desktop is multi-user: a 700 support dir keeps the database and its
  // sidecars unreachable for other users even when the umask leaves the
  // files readable (r101 security panel). Best effort - a read-only or
  // exotic filesystem must not stop the launch.
  if (_posixPermissions) {
    try {
      await Process.run('chmod', ['700', supportDir.path]);
    } catch (_) {
      // Hardening only.
    }
  }
  return AppDatabaseOpenResult(
    // createInBackground runs every query (and full scan) on a database
    // isolate, so a large Vault read no longer blocks frames; the pragmas are
    // applied in that isolate before the schema is opened.
    db: AppDatabase(
      NativeDatabase.createInBackground(
        file,
        setup: (db) {
          // Second layer: the file itself is private too, not just the
          // directory around it (r101 security panel).
          if (_posixPermissions) {
            try {
              Process.runSync('chmod', ['600', file.path]);
            } catch (_) {
              // Hardening only.
            }
          }
          // WAL lets readers run while a write is in flight; NORMAL is the
          // recommended durability trade for WAL; the busy timeout waits
          // instead of throwing SQLITE_BUSY; -20000 is a 20 MiB page cache
          // (SQLite reads negative values as KiB).
          db.execute('PRAGMA journal_mode = WAL');
          db.execute('PRAGMA synchronous = NORMAL');
          db.execute('PRAGMA busy_timeout = 5000');
          db.execute('PRAGMA cache_size = -20000');
        },
      ),
    ),
    storage: const WebStorageStatus.native(),
  );
}
