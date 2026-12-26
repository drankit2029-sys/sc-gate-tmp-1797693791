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
import '../db/erase_all.dart';
import '../db/app_database.dart';
import '../db/db_opener_native.dart' show hasQuarantinedDatabases;
import 'backup_archive.dart';

part 'backup_apply.dart';

part 'backup_restore.dart';

part 'backup_export.dart';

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

  /// Settings rows dropped at import (their value was not valid JSON):
  /// counted so the summary does not silently claim they were restored.
  int droppedSettings,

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
  /// rejected instead of decoded. Enforced from the EOCD count in
  /// [BackupLimits.maxEntries] before decoding (round-4 panel).
  static const int maxEntries = BackupLimits.maxEntries;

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

/// Fills the FSRS columns a backup written before DB v2 lacks.
///
/// The v1->v2 migration added them with exactly these SQL defaults (see
/// `app_database.dart`), so an old row restores with the state it had.
/// fromJson hard-casts non-null columns: one missing key used to reject the
/// WHOLE restore as "row malformed" (r104 panel).
/// Keys are the generated fromJson's camelCase field names, not SQL names.
Map<String, dynamic> _withCardDefaults(Map<String, dynamic> row) =>
    <String, dynamic>{
      'phase': 'newCard',
      'step': 0,
      'scheduledDays': 0,
      'reps': 0,
      'lapses': 0,
      ...row,
    };

/// Fills the FSRS snapshot columns a v1 backup's reviews lack.
///
/// The columns arrived with the v2 scheduler state; a v1 review had no
/// snapshot to restore, and the app's own "unknown state" value is what an
/// older row means. Nullable columns (none here) need no default.
Map<String, dynamic> _withReviewDefaults(Map<String, dynamic> row) =>
    <String, dynamic>{
      'elapsedDays': 0,
      'scheduledDaysBefore': 0,
      'stabilityAfter': 0,
      'difficultyAfter': 0,
      'stateAfter': '{}',
      ...row,
    };

/// Fills the columns a backup written before DB v6 lacks.
///
/// Older rows had no partial credit and a right answer scored 1 - exactly
/// what the v5->v6 migration applied to stored rows.
Map<String, dynamic> _withAttemptDefaults(Map<String, dynamic> row) {
  final correct = row['correct'];
  return <String, dynamic>{
    'score': correct == true || correct == 1 ? 1 : 0,
    'partialCredit': false,
    ...row,
  };
}
