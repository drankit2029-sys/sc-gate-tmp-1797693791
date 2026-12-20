/// Zip backup export/import for Study Companion v2 (FEATURE_SET §8.1 M2).
///
/// Uses `package:archive` plus dart:io only, and takes explicit [Directory]
/// parameters so it is testable without platform channels. The backup layout:
///
/// - `data.json`: `{schemaVersion, exportedAt, tables, files, missingImages}`
///   - `tables` holds one array per table (cards, reviews, progress, attempts,
///     question_attempts, test_sessions, topic_stats, settings). Rows use
///     Drift's generated row JSON, whose DateTime encoding is Drift's default
///     value serializer (Unix epoch seconds, read back as local time). An
///     `entitlement` row in an older backup is validated on import but never
///     exported: it is the install's Play anchor, not profile data.
///   - `files` records each archived image by basename (`name -> name`; the
///     entry itself is `files/<basename>`). On import, cards are rebound to the
///     restored file under the import directory.
///   - `missingImages` lists the card `imagePath` basenames whose file no
///     longer existed at export time. Those cards are exported without an image
///     entry and their `imagePath` is cleared on import, so a restore can never
///     leave a dangling absolute path. The list is informational: import clears
///     any `imagePath` that has no restored file, including one whose `files`
///     entry is present but whose archive entry is missing.
/// - `files/<basename>`: one entry per existing, non-null card image.
library;

import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:archive/archive_io.dart';
import 'package:drift/drift.dart' show Value;

import '../../core/drafts/draft_keys.dart';
import '../../core/fsrs/fsrs.dart';
import '../../core/import/json_depth.dart';
import '../db/app_database.dart';
import 'backup_archive.dart';

part 'backup_validation.dart';

/// Counts of rows/files restored by [BackupService.importAll].
typedef BackupImportCounts = ({
  int cards,
  int reviews,
  int progress,
  int attempts,
  int questionAttempts,
  int testSessions,
  int topicStats,
  int settings,
  int entitlement,
  int files,

  /// Card photo links dropped because their image was not in the archive:
  /// the card imports, but its picture does not.
  int droppedImages,

  /// A non-fatal problem after the import committed (the replaced
  /// profile's old bytes could not be compacted away), or null.
  String? warning,
});

/// Exports and imports the whole database as a zip.
/// Parsed and validated archive payload, with the planned restore paths.
class _ArchivePayload {
  const _ArchivePayload({
    required this.version,
    required this.tables,
    required this.files,
    required this.entryByName,
    required this.restoredPaths,
  });

  final int version;
  final Map<String, dynamic> tables;
  final Map<String, String> files;
  final Map<String, ArchiveFile> entryByName;
  final Map<String, String> restoredPaths;
}

class BackupService {
  BackupService(this._db);

  final AppDatabase _db;

  /// Backup format version written by [exportAll].
  ///
  /// Version 3 adds the practice history (question attempts, test sessions,
  /// topic mastery) on top of v2's persisted FSRS card columns and
  /// entitlement merge semantics. [importAll] still accepts v2 backups - the
  /// practice tables import as empty, which matches a v2 device - but rejects
  /// v1 rather than half-reading it.
  /// The entitlement row is NOT exported: it is the install's local anchor
  /// and a shareable zip must neither carry nor grant it (import keeps the
  /// local row and never adopts the zip's). Old backups that still contain
  /// it import unchanged.
  /// `missingImages` is additive metadata, not a version bump: readers ignore
  /// unknown fields, and a v2 backup without it still imports.
  static const int schemaVersion = 3;

  /// Versions [importAll] can restore.
  static const Set<int> supportedImportVersions = {2, 3};

  /// Name of the zip written by [exportAll].
  static const String backupFileName = 'study-companion-backup.zip';

  /// Hard cap on the compressed backup archive read into memory (512 MiB).
  ///
  /// A local backup of study cards and images is far smaller; the cap exists
  /// so a hostile or corrupt zip cannot exhaust memory before it is parsed.
  static const int maxBackupBytes = BackupLimits.maxBackupBytes;

  /// Cap for the in-memory save path (the SAF dialog needs the whole zip as
  /// bytes). A photo-heavy vault can reach hundreds of MiB, and allocating
  /// that right after a successful export OOMs a low-end phone, so the save
  /// refuses well below the restore cap instead.
  static const int maxInMemorySaveBytes = 128 * 1024 * 1024;

  /// Hard cap on one decompressed archive entry (128 MiB).
  static const int maxEntryBytes = BackupLimits.maxEntryBytes;

  /// Hard cap on data.json specifically (32 MiB).
  ///
  /// The 128 MiB entry cap exists for image entries; data.json holds only
  /// rows, and a decade of daily study is a few MB. A hostile payload at the
  /// full entry cap multiplies several times over once decoded into Dart
  /// objects, so the rows get their own, much smaller bound.
  static const int maxDataJsonBytes = 32 * 1024 * 1024;

  /// Hard cap on the total string content of the decoded data.json (64 MiB).
  static const int maxDecodedDataBytes = 64 * 1024 * 1024;

  /// Why [json] exceeds [budget] bytes of decoded content, or null.
  ///
  /// The entry cap bounds the raw bytes; decoding can expand them (each
  /// node becomes an object with overhead), so the decoded payload is
  /// measured before any row is materialized. Every node is charged a fixed
  /// overhead - a payload of millions of empty lists carries no strings at
  /// all but still materializes as millions of objects (r94 panel), and map
  /// keys are strings like any other.
  static String? decodedBudgetError(
    Object? json, {
    int budget = maxDecodedDataBytes,
    String label = 'backup data.json',
  }) {
    var total = 0;
    void walk(Object? node) {
      if (total > budget) return;
      total += 16;
      if (node is String) {
        total += node.length;
      } else if (node is Map) {
        for (final entry in node.entries) {
          walk(entry.key);
          walk(entry.value);
        }
      } else if (node is List) {
        for (final value in node) {
          walk(value);
        }
      }
    }

    walk(json);
    return total > budget
        ? '$label expands beyond $budget bytes of content'
        : null;
  }

  /// Decoded-node budget for ONE nested JSON string column.
  ///
  /// The outer data.json has its own budget, but a string column is decoded
  /// and materialized on its own; the tree is transient, so bounding each
  /// decode bounds the peak (r96 panel). Set to the whole payload's budget:
  /// a legitimate value (a stored paper is up to 2 MB of dense JSON) charges
  /// far less, while a hostile string of millions of nodes is refused.
  static const int maxNestedJsonBytes = maxDecodedDataBytes;

  /// Hard cap on archive entries, so a zip with millions of tiny entries is
  /// rejected instead of decoded.
  static const int maxEntries = 10000;

  /// Hard cap on one table's row count (200000).
  ///
  /// Nothing legitimate comes near it (a decade of daily study is thousands
  /// of rows), and an unbounded array is the memory cost of the whole import.
  static const int maxTableRows = 200000;

  /// Hard cap on the zip central directory itself (16 MiB).
  ///
  /// [maxEntries] entries with maximal names and extras stay well under it,
  /// while a hostile directory cannot force a single huge allocation.
  static const int maxDirectoryBytes = BackupLimits.maxDirectoryBytes;

  /// Hard cap on the TOTAL declared uncompressed size (sum over entries).
  ///
  /// [ZipDecoder.decodeBytes] materializes every entry in memory, so the
  /// compressed-size cap alone lets a small, highly compressible zip bomb
  /// exhaust a low-end device before any per-entry check runs (round 21
  /// panel). The central directory declares the sizes, so they are summed
  /// BEFORE decoding.
  static const int maxUncompressedBytes = BackupLimits.maxUncompressedBytes;

  /// Card photos that were missing on disk during the LAST [exportAll].
  ///
  /// The zip is still valid (those cards import without an image), but the
  /// UI must say so instead of promising "every photo".
  int lastExportMissingImages = 0;

  /// Writes `<outDir>/study-companion-backup.zip` and returns the file.
  ///
  /// Card image files are copied into the archive only when the path is
  /// non-null and the file exists on disk; the original path is recorded in
  /// the `files` mapping of `data.json` against the archive basename. Paths
  /// whose file is gone are recorded in `missingImages` instead, and import
  /// clears those cards' `imagePath` rather than keeping a dangling path.
  Future<File> exportAll({required Directory outDir}) async {
    // One read transaction for all exported tables: a review or edit committed
    // between two selects would otherwise produce a zip with mismatched
    // cards/reviews (e.g. a review row whose card is in the newer snapshot).
    final snapshot = await _db.transaction(() async {
      return (
        cards: await _db.select(_db.cards).get(),
        reviews: await _db.select(_db.reviews).get(),
        progress: await _db.select(_db.progress).get(),
        attempts: await _db.select(_db.attempts).get(),
        questionAttempts: await _db.select(_db.questionAttempts).get(),
        testSessions: await _db.select(_db.testSessions).get(),
        topicStats: await _db.select(_db.topicStats).get(),
        settings: await _db.select(_db.settings).get(),
      );
    });
    final cards = snapshot.cards;
    final reviews = snapshot.reviews;
    final progress = snapshot.progress;
    final attempts = snapshot.attempts;
    final questionAttempts = snapshot.questionAttempts;
    final testSessions = snapshot.testSessions;
    final topicStats = snapshot.topicStats;
    final settings = snapshot.settings;

    final fileMap = <String, String>{};
    final usedNames = <String>{};
    // LinkedHashSet: de-duplicated but still in card order for a stable JSON.
    final missingImages = <String>{};
    // The importer rejects a zip over [maxBackupBytes] and an entry over
    // [maxEntryBytes]: a backup the app writes must be one it can restore,
    // so the same limits are enforced here (r94 panel).
    var imageBytes = 0;
    for (final card in cards) {
      final imagePath = card.imagePath;
      if (imagePath == null) continue;
      if (fileMap.containsKey(imagePath)) continue;
      final image = File(imagePath);
      if (!await image.exists()) {
        missingImages.add(imagePath);
        continue;
      }
      final length = await image.length();
      if (length > maxEntryBytes) {
        throw StateError(
          'One saved photo is ${(length / 1024 / 1024).toStringAsFixed(1)} MB; '
          'a backup holds at most ${maxEntryBytes ~/ (1024 * 1024)} MB per '
          'photo. Remove or shrink it and try again.',
        );
      }
      imageBytes += length;
      if (imageBytes > maxBackupBytes) {
        throw StateError(
          'The saved photos exceed '
          '${maxBackupBytes ~/ (1024 * 1024)} MB; that is more than a backup '
          'can restore. Remove some photos and try again.',
        );
      }
      final base = _basename(imagePath);
      var name = base;
      var suffix = 1;
      // files/<basename> per spec; only disambiguate on a basename clash.
      while (!usedNames.add(name)) {
        name = '${suffix++}_$base';
      }
      fileMap[imagePath] = name;
    }

    // The archive is shareable, so it must not carry this device's absolute
    // paths (round 33 panel). A card's image is referenced by its archive
    // name (the import resolves `files[name]` the same way it always did),
    // the files map is name -> name, and draft settings drop their image
    // handle exactly as the import does - exporting it was pointless leakage.
    final payload = <String, dynamic>{
      'schemaVersion': schemaVersion,
      'exportedAt': DateTime.now().toUtc().toIso8601String(),
      'tables': <String, dynamic>{
        'cards': [
          for (final row in cards)
            row.toJson()..['imagePath'] = fileMap[row.imagePath],
        ],
        'reviews': [for (final row in reviews) row.toJson()],
        'progress': [for (final row in progress) row.toJson()],
        'attempts': [for (final row in attempts) row.toJson()],
        'question_attempts': [for (final row in questionAttempts) row.toJson()],
        'test_sessions': [for (final row in testSessions) row.toJson()],
        'topic_stats': [for (final row in topicStats) row.toJson()],
        'settings': [
          for (final row in settings)
            if (!_isDeviceLocalSetting(row.key)) _exportedSetting(row),
        ],
      },
      'files': <String, String>{for (final name in fileMap.values) name: name},
      'missingImages': [for (final path in missingImages) _basename(path)],
    };
    lastExportMissingImages = missingImages.length;

    // Encoding tens of MB of JSON on the UI isolate is the same freeze the
    // import decode already avoids, so the encode runs off the main path
    // too (r89 performance panel).
    final jsonBytes = await _encodeDataJsonOffMain(payload);
    // A backup the app writes must be one it can restore: the importer
    // enforces these caps, so an oversized export has to fail here with a
    // clear message instead of producing an unrestorable zip.
    if (jsonBytes.length > maxDataJsonBytes) {
      throw StateError(
        'The backup data is ${(jsonBytes.length / 1024 / 1024).toStringAsFixed(1)} MB; '
        'the limit is ${maxDataJsonBytes ~/ (1024 * 1024)} MB. '
        'Delete some old attempts or papers and try again.',
      );
    }
    // The importer caps the SUM of every entry's uncompressed size at
    // [maxBackupBytes], so the photo budget above must also pay for the
    // data itself - a photo-heavy export could otherwise be written and
    // then refused on restore (r95 panel).
    if (imageBytes + jsonBytes.length > maxBackupBytes) {
      throw StateError(
        'The saved photos plus the study data exceed '
        '${maxBackupBytes ~/ (1024 * 1024)} MB; that is more than a backup '
        'can restore. Remove some photos and try again.',
      );
    }
    // The importer also caps the DECODED content (a per-node charge on top
    // of the strings): a near-cap payload of millions of empty fields would
    // otherwise be written and then refused by the app itself on restore
    // (r96 panel).
    final budgetError = decodedBudgetError(payload);
    if (budgetError != null) {
      throw StateError(
        'The study data is too large to restore once decoded. '
        'Delete some old attempts or papers and try again.',
      );
    }
    final tables = payload['tables']! as Map<String, dynamic>;
    for (final entry in tables.entries) {
      final rows = entry.value as List<dynamic>;
      if (rows.length > maxTableRows) {
        throw StateError(
          'This profile has ${rows.length} ${entry.key} rows; '
          'a backup holds at most $maxTableRows per table.',
        );
      }
    }
    if (fileMap.length + 2 > maxEntries) {
      throw StateError(
        'This profile has ${fileMap.length} saved images; '
        'a backup holds at most ${maxEntries - 2}.',
      );
    }
    await outDir.create(recursive: true);
    final zipPath = '${outDir.path}${Platform.pathSeparator}$backupFileName';
    // The encoder streams to the file (one image in memory at a time, round
    // 22), but deflating image bytes synchronously froze the UI for seconds
    // to minutes on a low-end phone - the import side was already off the
    // main path, so the write runs on a background isolate too (round 35
    // panel). The database reads stay here: drift is not sendable, and only
    // the finished payload and the image paths cross.
    try {
      await _writeZipOffMain(zipPath, jsonBytes, fileMap);
    } catch (_) {
      // A half-written zip must not stay in the export directory looking
      // like a backup (r95 panel).
      try {
        final partial = File(zipPath);
        if (await partial.exists()) await partial.delete();
      } catch (_) {
        // Best effort: the original error is the one worth reporting.
      }
      rethrow;
    }
    // Last check on the real artifact: the compressed zip is capped by the
    // importer too (headers, deflate overhead), so what was just written is
    // measured instead of assumed.
    final zipLength = await File(zipPath).length();
    if (zipLength > maxBackupBytes) {
      await File(zipPath).delete();
      throw StateError(
        'The backup file is ${(zipLength / 1024 / 1024).toStringAsFixed(1)} MB; '
        'the limit is ${maxBackupBytes ~/ (1024 * 1024)} MB. '
        'Remove some photos and try again.',
      );
    }
    return File(zipPath);
  }

  /// Reads [entry] fully, refusing more than [cap] bytes.
  ///
  /// The header's declared size is only a claim: a crafted zip can declare a
  /// small entry and decompress to gigabytes, and the archive materialises an
  /// entry in one allocation. The read itself is bounded instead of trusting
  /// `entry.size` (round 34 panel, shard 0).
  static Uint8List _readCapped(ArchiveFile entry, int cap) {
    final stream = entry.getContent();
    if (stream == null) return Uint8List(0);
    final out = BytesBuilder(copy: false);
    while (!stream.isEOS) {
      final chunk = stream.readBytes(64 * 1024).toUint8List();
      if (chunk.isEmpty) break;
      if (out.length + chunk.length > cap) {
        throw FormatException(
          'backup entry ${entry.name} is larger than $cap bytes',
        );
      }
      out.add(chunk);
    }
    return out.takeBytes();
  }

  /// Validates and imports the backup at [zipFile], restoring image payloads
  /// into [filesDir].
  ///
  /// The whole database is replaced atomically: after `schemaVersion`
  /// validation, one transaction clears all six tables and inserts the backup
  /// rows (ids preserved). Card image paths are rewritten to the restored
  /// file under [filesDir] (the exported device's absolute path is never
  /// kept); a path with no restored file is cleared to null. The zip never
  /// grants entitlement: its entitlement row is discarded, and this device's
  /// own row keeps `firstInstallAt`, `cohortFlag`, `premiumEnabled` and
  /// `oneTimeUnlockOwned` exactly as they were. Image payloads
  /// are written and flushed into [filesDir] before the transaction starts, so
  /// a failed import leaves the database untouched and never leaves committed
  /// rows pointing at files that were not written.
  Future<BackupImportCounts> importAll({
    required File zipFile,
    required Directory filesDir,
  }) async {
    final zipLength = await zipFile.length();
    if (zipLength > maxBackupBytes) {
      throw FormatException(
        'backup is too large: $zipLength bytes (limit $maxBackupBytes)',
      );
    }
    // Reject a declared oversized expansion from the central directory alone,
    // before any content is materialized.
    await BackupArchive.guardDeclaredSizes(zipFile);
    final input = InputFileStream(zipFile.path);
    try {
      // Entries decompress on demand from the file; the whole archive is
      // never held in memory at once (round 27 panel).
      return await _importArchive(
        archive: ZipDecoder().decodeStream(input),
        filesDir: filesDir,
      );
    } finally {
      await input.close();
    }
  }

  /// Reads and validates the archive's data.json, then plans where each
  /// referenced image will be restored.
  ///
  /// Split out of [_importArchive] (r89 code-structure panel: it was a
  /// ~500-line method mixing parsing, validation, file planning and the
  /// restore transaction). This half touches no database state.
  Future<_ArchivePayload> _readArchivePayload(
    Archive archive,
    Directory filesDir,
  ) async {
    if (archive.length > maxEntries) {
      throw FormatException(
        'backup has too many entries: ${archive.length} '
        '(limit $maxEntries)',
      );
    }
    final dataEntry = archive.find('data.json');
    if (dataEntry == null) {
      throw const FormatException('backup is missing data.json');
    }
    if (dataEntry.size > maxDataJsonBytes) {
      throw FormatException(
        'backup data.json is too large: ${dataEntry.size} bytes '
        '(limit $maxDataJsonBytes)',
      );
    }
    final raw = _readCapped(dataEntry, maxDataJsonBytes);
    if (raw.isEmpty) {
      throw const FormatException('backup data.json is empty');
    }

    // Up to 128 MiB of UTF-8 decode + JSON parse froze the UI; the buffer is
    // moved (not copied) to a background isolate (round 35 panel).
    final transferable = TransferableTypedData.fromList(<TypedData>[raw]);
    final parsed = await _decodeDataJsonOffMain(transferable);
    final decodeError = parsed.error;
    if (decodeError != null) throw FormatException(decodeError);
    final decoded = parsed.json!;
    final budgetError = decodedBudgetError(decoded);
    if (budgetError != null) throw FormatException(budgetError);
    final version = decoded['schemaVersion'];
    if (version is! int || !supportedImportVersions.contains(version)) {
      throw FormatException(
        'unsupported backup schemaVersion: $version '
        '(supported: ${supportedImportVersions.join(', ')})',
      );
    }
    final tables = decoded['tables'];
    if (tables is! Map<String, dynamic>) {
      throw const FormatException('backup data.json is missing "tables"');
    }
    final files = <String, String>{};
    final rawFiles = decoded['files'];
    if (rawFiles is Map) {
      rawFiles.forEach((key, value) {
        if (key is String && value is String) files[key] = value;
      });
    }
    if (files.length > maxEntries) {
      // Every file entry is resolved against the archive; an uncapped map let
      // a hostile data.json force millions of lookups and allocations even
      // though the archive itself was capped (round 37 panel).
      throw FormatException(
        'backup has too many file entries: ${files.length} '
        '(limit $maxEntries)',
      );
    }
    // Index the archive's entries once: the per-file lookup below used to be
    // a linear `archive.find` for every entry.
    final entryByName = <String, ArchiveFile>{
      for (final entry in archive) entry.name: entry,
    };

    final seenFileNames = <String>{};
    for (final name in files.values) {
      if (name.isEmpty ||
          name != _basename(name) ||
          name == '.' ||
          name == '..') {
        throw FormatException('backup file entry has an unsafe name: "$name"');
      }
      if (!seenFileNames.add(name)) {
        throw FormatException(
          'backup maps more than one image to the same file "$name"',
        );
      }
    }

    // Where each referenced archive entry will live after the import. Card
    // rows are rebound to these paths before insertion; the exported
    // device's absolute path must never survive on another device. An
    // existing destination is disambiguated instead of overwritten, so a
    // failed import cannot corrupt the previous images.
    final restoredPaths = <String, String>{};
    final usedDestinations = <String>{};
    for (final name in files.values.toSet()) {
      final entryName = 'files/$name';
      final entry = entryByName[entryName];
      if (entry == null) continue;
      if (entry.size > maxEntryBytes) {
        throw FormatException(
          'backup entry $entryName is too large: ${entry.size} bytes '
          '(limit $maxEntryBytes)',
        );
      }
      final base = _basename(entryName);
      var destination = base;
      var suffix = 1;
      // Folded to lower case: the files are written after the whole plan is
      // made, so the on-disk check cannot see a name planned earlier in this
      // loop, and Windows/macOS treat A.png and a.png as one file - the
      // second write would silently replace the first (round 35 panel).
      while (!usedDestinations.add(destination.toLowerCase()) ||
          await File('${filesDir.path}${Platform.pathSeparator}$destination')
              .exists()) {
        destination = '${suffix++}_$base';
      }
      restoredPaths[entryName] =
          '${filesDir.path}${Platform.pathSeparator}$destination';
    }

    return _ArchivePayload(
      version: version,
      tables: tables,
      files: files,
      entryByName: entryByName,
      restoredPaths: restoredPaths,
    );
  }

  /// Validates and stores an already-opened [archive] into [filesDir].
  /// Parses and validates every table row of an import before anything is
  /// written, so a malformed backup is rejected without side effects.
  ///
  /// Split out of [_importArchive] (r89 code-structure panel: it was a
  /// ~500-line god method mixing parsing, validation, file planning and the
  /// restore transaction). This half touches no database state and no files;
  /// it returns the raw rows, which the restore step re-parses.
  ({
    List<Map<String, dynamic>> cards,
    List<Map<String, dynamic>> reviews,
    List<Map<String, dynamic>> progress,
    List<Map<String, dynamic>> attempts,
    List<Map<String, dynamic>> questionAttempts,
    List<Map<String, dynamic>> testSessions,
    List<Map<String, dynamic>> topicStats,
    List<Map<String, dynamic>> settings,
    List<Map<String, dynamic>> entitlement,
  })
  _validateRows(Map<String, dynamic> tables, int version) {
    final cardRows = _rows(tables, 'cards');
    final reviewRows = _rows(tables, 'reviews');
    final progressRows = _rows(tables, 'progress');
    final attemptRows = _rows(tables, 'attempts');
    // v3 tables are optional for a v2 backup: their rows import as empty,
    // which is exactly a v2 device's practice history.
    final questionAttemptRows = version >= 3
        ? _rows(tables, 'question_attempts')
        : const <Map<String, dynamic>>[];
    // Normalized once, at the source: a backup written before DB v6 predates
    // the score columns and the format version was never bumped for them, so
    // both the validation pass and the insert used to throw a bare TypeError
    // (r98 panel). The v5->v6 migration's rule is the default.
    for (var i = 0; i < questionAttemptRows.length; i++) {
      questionAttemptRows[i] = _withAttemptDefaults(questionAttemptRows[i]);
    }
    final testSessionRows = version >= 3
        ? _rows(tables, 'test_sessions')
        : const <Map<String, dynamic>>[];
    final topicStatRows = version >= 3
        ? _rows(tables, 'topic_stats')
        : const <Map<String, dynamic>>[];
    final settingRows = _rows(tables, 'settings');
    final settingKeys = <String>{};
    for (final row in settingRows) {
      final key = SettingRow.fromJson(row).key;
      if (!settingKeys.add(key)) {
        throw FormatException('backup has a duplicate setting "$key"');
      }
    }
    // Optional: current exports deliberately drop the install anchor, while
    // older backups still carry it (it is validated, never adopted).
    final entitlementRows = tables.containsKey('entitlement')
        ? _rows(tables, 'entitlement')
        : const <Map<String, dynamic>>[];
    if (entitlementRows.length > 1) {
      throw const FormatException(
        'backup tables.entitlement must contain at most one row',
      );
    }
    for (final row in entitlementRows) {
      if (EntitlementRow.fromJson(row).id != 1) {
        throw const FormatException('backup entitlement row must have id 1');
      }
    }
    final attemptIds = <int>{};
    for (final row in attemptRows) {
      // A duplicated primary key used to pass validation and then die on a
      // raw SQLite constraint mid-import: atomic, but an opaque message
      // after a wasted restore (r96 panel).
      if (!attemptIds.add(AttemptRow.fromJson(row).id)) {
        throw const FormatException('backup has a duplicate attempt id');
      }
    }
    final cardIds = <int>{};
    for (final row in cardRows) {
      final card = _schedulableCard(
        _withoutDanglingAttempt(CardRow.fromJson(row), attemptIds),
      );
      _validateCard(card);
      if (!cardIds.add(card.id)) {
        throw FormatException('backup has a duplicate card id ${card.id}');
      }
    }
    final reviewIds = <int>{};
    for (final row in reviewRows) {
      final review = ReviewRow.fromJson(row);
      if (!reviewIds.add(review.id)) {
        throw FormatException('backup has a duplicate review id ${review.id}');
      }
      if (!cardIds.contains(review.cardId)) {
        throw FormatException(
          'backup review ${review.id} references missing card '
          '${review.cardId}',
        );
      }
      if (review.rating < 1 || review.rating > 4) {
        throw FormatException(
          'backup review ${review.id} has invalid rating ${review.rating}',
        );
      }
      // Scheduling history is replayed by export/analysis, so impossible
      // values are rejected here instead of surfacing later (round 23 panel).
      if (review.elapsedDays < 0 || review.scheduledDaysBefore < 0) {
        throw FormatException(
          'backup review ${review.id} has negative day counts',
        );
      }
      if (!review.stabilityAfter.isFinite ||
          !review.difficultyAfter.isFinite ||
          review.stabilityAfter < 0 ||
          review.difficultyAfter < 0) {
        throw FormatException(
          'backup review ${review.id} has invalid scheduling values',
        );
      }
    }
    final progressIds = <String>{};
    for (final row in progressRows) {
      final progress = ProgressRow.fromJson(row);
      // A duplicate primary key would otherwise pass validation and die on
      // a raw SQLite constraint inside the import transaction (r97 panel).
      if (!progressIds.add(progress.syllabusItemId)) {
        throw FormatException(
          'backup has a duplicate progress row ${progress.syllabusItemId}',
        );
      }
      if (progress.stageIndex < 0) {
        throw FormatException(
          'backup progress ${progress.syllabusItemId} has a negative stage',
        );
      }
    }
    for (final row in attemptRows) {
      final attempt = AttemptRow.fromJson(row);
      final rawScore = attempt.rawScore;
      if (attempt.durationMin < 0 ||
          (attempt.windowMin ?? 0) < 0 ||
          attempt.maxScore < 0 ||
          (rawScore != null && !rawScore.isFinite)) {
        throw FormatException(
          'backup attempt ${attempt.id} has invalid numbers',
        );
      }
      for (final json in <String?>[attempt.resultsJson, attempt.summaryJson]) {
        if (json == null) continue;
        try {
          _decodeNestedJson(json);
        } on FormatException {
          throw FormatException(
            'backup attempt ${attempt.id} has unparseable result data',
          );
        }
      }
    }

    final questionAttemptIds = <int>{};
    for (final row in questionAttemptRows) {
      final QuestionAttemptRow attempt;
      try {
        attempt = QuestionAttemptRow.fromJson(row);
      } on TypeError catch (error) {
        // A crafted or newer backup with a wrong field type must be a named
        // format error, not an anonymous crash mid-restore.
        throw FormatException(
          'backup practice attempt row ${row['id']} is unreadable: $error',
        );
      }
      if (!questionAttemptIds.add(attempt.id)) {
        throw FormatException(
          'backup has a duplicate practice attempt id ${attempt.id}',
        );
      }
      if (attempt.timeSpentMs < 0 ||
          attempt.difficulty < 1 ||
          attempt.difficulty > 5 ||
          // R3-18: a crafted backup must not store a score outside 0..1.
          !attempt.score.isFinite ||
          attempt.score < 0 ||
          attempt.score > 1) {
        throw FormatException(
          'backup question attempt ${attempt.id} has invalid numbers',
        );
      }
    }
    final testSessionIds = <String>{};
    for (final row in testSessionRows) {
      final session = TestSessionRow.fromJson(row);
      if (!testSessionIds.add(session.id)) {
        throw FormatException(
          'backup has a duplicate test session id ${session.id}',
        );
      }
      final raw = session.scoreRaw;
      final max = session.scoreMax;
      if ((raw != null && !raw.isFinite) || (max != null && !max.isFinite)) {
        throw FormatException(
          'backup test session ${session.id} has invalid scores',
        );
      }
      // Inserted verbatim later and parsed as a list of question ids by
      // any history reader: a corrupt list is rejected here. `state` is
      // left alone - nothing reads it yet, and an old build's vocabulary
      // must not make a backup unrestorable (r94 panel).
      try {
        final ids = _decodeNestedJson(session.questionIdsJson);
        if (ids is! List || ids.any((id) => id is! String)) {
          throw const FormatException('not a list of strings');
        }
      } on FormatException {
        throw FormatException(
          'backup test session ${session.id} has invalid question ids',
        );
      }
    }
    final topicStatIds = <String>{};
    for (final row in topicStatRows) {
      final stat = TopicStatRow.fromJson(row);
      if (!topicStatIds.add(stat.topicId)) {
        throw FormatException(
          'backup has a duplicate topic stat ${stat.topicId}',
        );
      }
      if (!stat.mastery.isFinite ||
          !stat.confidence.isFinite ||
          stat.attemptsCount < 0 ||
          stat.correctCount < 0) {
        throw FormatException('backup topic stat ${stat.topicId} is invalid');
      }
    }
    return (
      cards: cardRows,
      reviews: reviewRows,
      progress: progressRows,
      attempts: attemptRows,
      questionAttempts: questionAttemptRows,
      testSessions: testSessionRows,
      topicStats: topicStatRows,
      settings: settingRows,
      entitlement: entitlementRows,
    );
  }

  Future<BackupImportCounts> _importArchive({
    required Archive archive,
    required Directory filesDir,
  }) async {
    final payload = await _readArchivePayload(archive, filesDir);
    final version = payload.version;
    final tables = payload.tables;
    final files = payload.files;
    final entryByName = payload.entryByName;
    final restoredPaths = payload.restoredPaths;
    final rows = _validateRows(tables, version);
    final cardRows = rows.cards;
    final reviewRows = rows.reviews;
    final progressRows = rows.progress;
    final attemptRows = rows.attempts;
    final questionAttemptRows = rows.questionAttempts;
    final testSessionRows = rows.testSessions;
    final topicStatRows = rows.topicStats;
    final settingRows = rows.settings;
    final entitlementRows = rows.entitlement;
    final hadFilesDir = await filesDir.exists();
    // Snapshot what was on disk before this import: after a successful
    // replace those files are swept if nothing references them (the UI
    // promises the replaced data is not kept). Files written by this import
    // are never candidates - they are referenced by definition.
    final preExistingFiles = hadFilesDir
        ? <String>{
            await for (final entry in filesDir.list())
              if (entry is File) entry.path,
          }
        : <String>{};
    final writtenPaths = <String>[];
    var restoredFiles = 0;
    var restoredBytes = 0;
    try {
      if (restoredPaths.isNotEmpty) {
        await filesDir.create(recursive: true);
      }
      // Write and flush the image payloads first: if this fails, the
      // database was never touched. The transaction below only commits
      // after every referenced file exists.
      for (final entry in restoredPaths.entries) {
        final fileEntry = entryByName[entry.key];
        if (fileEntry == null) continue;
        final bytes = _readCapped(fileEntry, maxEntryBytes);
        restoredBytes += bytes.length;
        if (restoredBytes > maxBackupBytes) {
          throw FormatException(
            'backup images are too large: more than $maxBackupBytes bytes',
          );
        }
        writtenPaths.add(entry.value);
        await File(entry.value).writeAsBytes(bytes, flush: true);
        // readBytes() caches the decompressed entry on the ArchiveFile:
        // drop it so only one image is in memory at a time.
        fileEntry.clear();
        restoredFiles++;
      }

      // Zero freed pages as the replaced profile is deleted: the import
      // dialog promises the old data is not kept, and without this its
      // bytes stay readable in free pages (r91 panel). The VACUUM below
      // rewrites the file anyway; the pragma covers a vacuum that cannot
      // run.
      await _db.customStatement('PRAGMA secure_delete = ON');
      // Outside the transaction so the success record can report it.
      var droppedImages = 0;
      final counts = await _db.transaction(() async {
        final localEntitlement = await (_db.select(
          _db.entitlement,
        )..where((t) => t.id.equals(1))).getSingleOrNull();

        // Permission memory describes THIS install, not the student's data:
        // the zip may not restore it (see _isDeviceLocalSetting), but the
        // import must not erase it either (round 87).
        final deviceLocalSettings = <SettingRow>[
          for (final row in await _db.select(_db.settings).get())
            if (_isDeviceLocalSetting(row.key)) row,
        ];

        // Children before parents: foreign keys may be enforced.
        await _db.delete(_db.reviews).go();
        await _db.delete(_db.cards).go();
        await _db.delete(_db.progress).go();
        await _db.delete(_db.attempts).go();
        await _db.delete(_db.questionAttempts).go();
        await _db.delete(_db.testSessions).go();
        await _db.delete(_db.topicStats).go();
        await _db.delete(_db.settings).go();
        await _db.delete(_db.entitlement).go();

        final restoredAttemptIds = <int>{
          for (final row in attemptRows) AttemptRow.fromJson(row).id,
        };
        for (final row in cardRows) {
          final card = _schedulableCard(CardRow.fromJson(row));
          final imagePath = card.imagePath;
          var toInsert = _withoutDanglingAttempt(card, restoredAttemptIds);
          if (imagePath != null) {
            // A path is kept only when its payload was actually restored. The
            // exporting device's absolute path (including one listed in
            // missingImages) is never carried over, so no card keeps a dangling
            // image path.
            final name = files[imagePath];
            final entryName = name == null ? null : 'files/$name';
            final restoredPath = entryName == null
                ? null
                : restoredPaths[entryName];
            if (restoredPath == null) droppedImages++;
            toInsert = toInsert.copyWith(imagePath: Value(restoredPath));
          }
          await _db.into(_db.cards).insert(toInsert);
        }

        for (final row in reviewRows) {
          await _db.into(_db.reviews).insert(ReviewRow.fromJson(row));
        }

        for (final row in progressRows) {
          await _db.into(_db.progress).insert(ProgressRow.fromJson(row));
        }

        for (final row in attemptRows) {
          await _db.into(_db.attempts).insert(AttemptRow.fromJson(row));
        }

        for (final row in questionAttemptRows) {
          await _db
              .into(_db.questionAttempts)
              .insert(QuestionAttemptRow.fromJson(row));
        }

        for (final row in testSessionRows) {
          await _db.into(_db.testSessions).insert(TestSessionRow.fromJson(row));
        }

        for (final row in topicStatRows) {
          await _db.into(_db.topicStats).insert(TopicStatRow.fromJson(row));
        }

        var restoredSettings = 0;
        for (final row in settingRows) {
          final setting = _sanitizedSetting(row);
          if (setting == null) continue;
          await _db.into(_db.settings).insert(setting);
          restoredSettings++;
        }
        // The replace dropped this device's own permission memory; put it
        // back exactly as it was.
        for (final row in deviceLocalSettings) {
          await _db.into(_db.settings).insertOnConflictUpdate(row);
        }

        final importedEntitlement = entitlementRows.isEmpty
            ? null
            : EntitlementRow.fromJson(entitlementRows.single);

        EntitlementRow? storedEntitlement;
        if (importedEntitlement == null) {
          // No entitlement row in the backup: keep the local grandfather
          // anchor and a purchase this device already owns - neither can come
          // from the zip, so neither is discarded (round 34 panel).
          if (localEntitlement != null) {
            storedEntitlement = EntitlementRow(
              id: 1,
              premiumEnabled: false,
              oneTimeUnlockOwned: localEntitlement.oneTimeUnlockOwned,
              firstInstallAt: localEntitlement.firstInstallAt,
              cohortFlag: localEntitlement.cohortFlag,
              updatedAt: localEntitlement.updatedAt,
            );
          }
        } else {
          // The install anchor and grandfather cohort are LOCAL facts: a
          // shareable backup could otherwise backdate a post-v1 install into
          // the v1 cohort (round 21 panel). Never adopt them from the zip:
          // keep the local row when present, else use what a fresh local
          // install would have (the import runs after app init in practice;
          // v1.0 is the schema default for a new install's cohort).
          final baselineInstall =
              localEntitlement?.firstInstallAt ?? DateTime.now().toUtc();
          final baselineCohort = localEntitlement?.cohortFlag ?? 'v1.0';
          storedEntitlement = EntitlementRow(
            id: 1,
            premiumEnabled: false,
            // The zip's ownership is never adopted, but this device's own
            // purchase is not the zip's to erase.
            oneTimeUnlockOwned: localEntitlement?.oneTimeUnlockOwned ?? false,
            firstInstallAt: baselineInstall,
            cohortFlag: baselineCohort,
            updatedAt: importedEntitlement.updatedAt,
          );
        }
        if (storedEntitlement != null) {
          // premiumEnabled is a legacy column: enablement is build-owned
          // (kPremiumEnabled), so writing false here cannot disable the
          // store surface any more (round 27 panel).
          await _db.into(_db.entitlement).insert(storedEntitlement);
        }

        return (
          cards: cardRows.length,
          reviews: reviewRows.length,
          progress: progressRows.length,
          attempts: attemptRows.length,
          questionAttempts: questionAttemptRows.length,
          testSessions: testSessionRows.length,
          topicStats: topicStatRows.length,
          settings: restoredSettings,
          entitlement: storedEntitlement == null ? 0 : 1,
        );
      });

      // Import-replace is a replace: images that existed before it and are
      // referenced by no card afterwards would otherwise linger forever
      // (round 24 panel). Best effort - a leftover file is not worth failing
      // an otherwise good import, and this runs AFTER the transaction
      // committed: a failure here must never reach the catch below, which
      // deletes the newly written images the committed rows reference
      // (round 31 panel: a sweep error reported failure and left the DB
      // replaced with dangling image paths).
      if (preExistingFiles.isNotEmpty) {
        try {
          final referenced = <String>{
            for (final row in await (_db.select(
              _db.cards,
            )..where((t) => t.imagePath.isNotNull())).get())
              row.imagePath!,
          };
          for (final path in preExistingFiles.difference(referenced)) {
            try {
              await File(path).delete();
            } catch (_) {
              // Best effort.
            }
          }
        } catch (_) {
          // Best effort: the import itself succeeded.
        }
      }

      // Compact the file so the replaced profile's pages are actually
      // released, not just marked free (the erase path does the same).
      // The import already committed, so a failure is a warning, not an
      // error - but a silent one would hide old rows in free pages (r97).
      String? warning;
      try {
        await _db.customSelect('PRAGMA wal_checkpoint(TRUNCATE)').get();
        await _db.customStatement('VACUUM');
      } catch (_) {
        warning = 'the database file could not be compacted';
      }

      return (
        cards: counts.cards,
        reviews: counts.reviews,
        progress: counts.progress,
        attempts: counts.attempts,
        questionAttempts: counts.questionAttempts,
        testSessions: counts.testSessions,
        topicStats: counts.topicStats,
        settings: counts.settings,
        entitlement: counts.entitlement,
        files: restoredFiles,
        droppedImages: droppedImages,
        warning: warning,
      );
    } catch (_) {
      for (final path in writtenPaths) {
        try {
          await File(path).delete();
        } catch (_) {
          // Best effort: the import failure is the error worth surfacing.
        }
      }
      if (!hadFilesDir && await filesDir.exists()) {
        try {
          final empty = await filesDir.list().isEmpty;
          if (empty) await filesDir.delete();
        } catch (_) {
          // Best effort cleanup; keep the original import error.
        }
      }
      rethrow;
    }
  }
}

/// Runs [_writeZipArchive] on a background isolate.
///
/// Static on purpose: a closure created inside an instance method shares that
/// method's context, which includes `this` - and with it the drift database,
/// which is not sendable to an isolate (round 35 panel).
Future<void> _writeZipOffMain(
  String zipPath,
  List<int> jsonBytes,
  Map<String, String> fileMap,
) => Isolate.run(() => _writeZipArchive(zipPath, jsonBytes, fileMap));

/// Writes [zipPath] with `data.json` plus one entry per image.
Future<void> _writeZipArchive(
  String zipPath,
  List<int> jsonBytes,
  Map<String, String> fileMap,
) async {
  final encoder = ZipFileEncoder()..create(zipPath);
  try {
    encoder.addArchiveFile(
      ArchiveFile('data.json', jsonBytes.length, jsonBytes),
    );
    for (final MapEntry(key: path, value: name) in fileMap.entries) {
      encoder.addFileSync(File(path), 'files/$name');
    }
  } finally {
    await encoder.close();
  }
}

/// Runs [_decodeDataJson] on a background isolate.
///
/// Top-level so the closure shares no instance context - a closure created in
/// an instance method captures `this` (and the drift database with it), which
/// is not sendable (round 35 panel).
/// Encodes `data.json` text off the UI isolate: the payload is a plain
/// JSON map (primitives, lists and maps), so it is sendable as-is.
Future<Uint8List> _encodeDataJsonOffMain(Map<String, dynamic> payload) =>
    Isolate.run(
      () => utf8.encode(JsonEncoder.withIndent('  ').convert(payload)),
    );

Future<({Map<String, dynamic>? json, String? error})> _decodeDataJsonOffMain(
  TransferableTypedData data,
) => Isolate.run(() => _decodeDataJson(data.materialize().asUint8List()));

/// Decodes a JSON-bearing STRING column of an untrusted backup.
///
/// The outer data.json is depth-guarded before decoding, but a string inside
/// it can carry arbitrarily nested JSON of its own, and jsonDecode recurses
/// per level - catching FormatException does not stop a stack overflow
/// (r95 panel). Every nested decode goes through here.
Object? _decodeNestedJson(String text) {
  if (jsonExceedsDepth(text)) {
    throw const FormatException('nested JSON is too deep');
  }
  final decoded = jsonDecode(text);
  final budgetError = BackupService.decodedBudgetError(
    decoded,
    budget: BackupService.maxNestedJsonBytes,
    label: 'a backup JSON field',
  );
  if (budgetError != null) throw FormatException(budgetError);
  return decoded;
}

/// Decodes `data.json` text: the decoded object, or the rejection message.
({Map<String, dynamic>? json, String? error}) _decodeDataJson(Uint8List raw) {
  final text = utf8.decode(raw);
  if (jsonExceedsDepth(text)) {
    return (
      json: null,
      error: 'backup data.json nests deeper than $maxImportJsonDepth levels',
    );
  }
  try {
    final decoded = jsonDecode(text);
    if (decoded is! Map<String, dynamic>) {
      return (json: null, error: 'backup data.json must be a JSON object');
    }
    return (json: decoded, error: null);
  } on FormatException catch (error) {
    return (
      json: null,
      error: 'backup data.json is not valid JSON: ${error.message}',
    );
  }
}

/// Fills the columns a backup written before DB v6 lacks.
///
/// Older rows had no partial credit and a right answer scored 1 - exactly
/// what the v5->v6 migration applied to stored rows.
Map<String, dynamic> _withAttemptDefaults(Map<String, dynamic> row) {
  final correct = row['correct'];
  return <String, dynamic>{
    'score': correct == true || correct == 1 ? 1 : 0,
    'partial_credit': false,
    ...row,
  };
}
