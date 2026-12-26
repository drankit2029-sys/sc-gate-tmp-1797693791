/// The zip-level guards a backup import runs before decoding anything.
///
/// Split from [BackupService] (the row-level export/import) so the arithmetic
/// of the zip directory - the part a hostile archive attacks - lives on its
/// own, is unit-testable without a database, and stays small enough to review
/// (r95 panel: the service was a 1,285-line god class).
library;

import 'dart:io';
import 'dart:typed_data';

/// Caps shared by the writer (which must produce restorable backups) and the
/// reader (which must refuse hostile ones).
abstract final class BackupLimits {
  /// Hard cap on the compressed backup archive read into memory (512 MiB).
  static const int maxBackupBytes = 512 * 1024 * 1024;

  /// Hard cap on one decompressed archive entry (128 MiB).
  static const int maxEntryBytes = 128 * 1024 * 1024;

  /// Hard cap on the zip central directory itself (16 MiB).
  static const int maxDirectoryBytes = 16 * 1024 * 1024;

  /// Hard cap on the TOTAL declared uncompressed size (sum over entries).
  static const int maxUncompressedBytes = maxBackupBytes;

  /// Hard cap on archive entries, enforced from the EOCD count BEFORE the
  /// directory is read or anything is decoded (round-4 panel).
  static const int maxEntries = 10000;
}

/// Zip directory guards for a backup archive.
abstract final class BackupArchive {
  /// The declared uncompressed total of [zipBytes], refusing an archive whose
  /// entries declare more than [BackupLimits.maxEntryBytes] each or
  /// [BackupLimits.maxUncompressedBytes] together.
  ///
  /// This is a pre-decode guard, not a substitute for the per-entry checks:
  /// a zip that lies in its directory is still bounded by the compressed-size
  /// cap during decode. Zip64 size markers (0xFFFFFFFF) are rejected as
  /// oversized - every real value they could stand for exceeds the caps.
  static int declaredUncompressedBytes(List<int> zipBytes) {
    final bytes = zipBytes is Uint8List
        ? zipBytes
        : Uint8List.fromList(zipBytes);
    final info = directoryInfo(bytes, endOfCentralDirectory(bytes));
    return sumDeclaredSizes(
      bytes,
      entryCount: info.entryCount,
      firstEntry: info.directoryOffset,
      baseOffset: 0,
    );
  }

  /// [declaredUncompressedBytes] for a backup on disk, reading only the
  /// end-of-central-directory record and the central directory.
  ///
  /// The import used to read the whole zip into memory before this guard ran;
  /// with the archive streamed instead (round 27 panel), the declared sizes
  /// are still checked first, but from the directory alone.
  static Future<void> guardDeclaredSizes(File zipFile) async {
    final length = await zipFile.length();
    final tailLength = length < 22 + 0xFFFF ? length : 22 + 0xFFFF;
    final handle = await zipFile.open();
    try {
      await handle.setPosition(length - tailLength);
      final tail = await handle.read(tailLength);
      final info = directoryInfo(
        tail,
        endOfCentralDirectory(tail),
        baseOffset: length - tailLength,
      );
      final directorySize = info.directorySize;
      final directoryOffset = info.directoryOffset;
      if (directoryOffset + directorySize > length) {
        throw const FormatException('backup has a corrupt zip directory');
      }
      if (directorySize > BackupLimits.maxDirectoryBytes) {
        // The entry count is 16-bit, but each entry may pad 64 KiB of
        // name/extra/comment: without this the declared directory alone
        // could allocate most of the file cap (round 35 panel).
        throw FormatException(
          'backup zip directory is $directorySize bytes '
          '(limit ${BackupLimits.maxDirectoryBytes})',
        );
      }
      await handle.setPosition(directoryOffset);
      final directory = await handle.read(directorySize);
      sumDeclaredSizes(
        directory,
        entryCount: info.entryCount,
        firstEntry: directoryOffset,
        baseOffset: directoryOffset,
      );
    } finally {
      await handle.close();
    }
  }

  /// Entry count, central-directory size and offset from the EOCD record,
  /// reading the zip64 record when the 16/32-bit fields overflow.
  ///
  /// A small archive written by a zip64-aware tool stores 0xFFFF/0xFFFFFFFF
  /// placeholders in the classic EOCD even though nothing is huge; refusing
  /// them as "oversized" would reject a perfectly valid backup (r95 panel).
  /// [bytes] holds the archive from [baseOffset] onward (the tail read on
  /// disk); all offsets are absolute in the archive.
  static ({int entryCount, int directorySize, int directoryOffset})
  directoryInfo(Uint8List bytes, int eocd, {int baseOffset = 0}) {
    final data = ByteData.sublistView(bytes);
    final entryCount = data.getUint16(eocd + 10, Endian.little);
    final directorySize = data.getUint32(eocd + 12, Endian.little);
    final directoryOffset = data.getUint32(eocd + 16, Endian.little);
    if (entryCount != 0xFFFF &&
        directorySize != 0xFFFFFFFF &&
        directoryOffset != 0xFFFFFFFF) {
      // Reject on the declared count alone, before any directory read or
      // decode: the post-decode check in the importer came too late to bound
      // the ArchiveFile materialization (round-4 panel).
      if (entryCount > BackupLimits.maxEntries) {
        throw FormatException(
          'backup has $entryCount entries (limit ${BackupLimits.maxEntries})',
        );
      }
      return (
        entryCount: entryCount,
        directorySize: directorySize,
        directoryOffset: directoryOffset,
      );
    }
    // The zip64 locator sits immediately before the EOCD record and points
    // at the zip64 EOCD record.
    if (eocd < 20 || data.getUint32(eocd - 20, Endian.little) != 0x07064B50) {
      throw const FormatException('backup has a corrupt zip64 directory');
    }
    final record = data.getUint64(eocd - 12, Endian.little);
    final at = record - baseOffset;
    if (at < 0 ||
        at + 56 > bytes.length ||
        data.getUint32(at, Endian.little) != 0x06064B50) {
      throw const FormatException('backup has a corrupt zip64 directory');
    }
    final count = data.getUint64(at + 32, Endian.little);
    final size = data.getUint64(at + 40, Endian.little);
    final offset = data.getUint64(at + 48, Endian.little);
    // A hostile value above 2^63-1 comes back negative from the 64-bit read.
    if (count < 0 || size < 0 || offset < 0) {
      throw const FormatException('backup has a corrupt zip64 directory');
    }
    if (count > BackupLimits.maxEntries) {
      throw FormatException(
        'backup has $count entries (limit ${BackupLimits.maxEntries})',
      );
    }
    return (entryCount: count, directorySize: size, directoryOffset: offset);
  }

  /// Index of the end-of-central-directory record, searching the last 64 KiB
  /// of [bytes] like a zip reader must (the record may carry a comment).
  ///
  /// The signature can also occur inside the archive comment, so - exactly
  /// like the decoder this guard protects (archive's ZipDirectory) - the
  /// candidate whose comment reaches the end of the file is preferred, and
  /// the latest candidate is only a fallback for trailing junk. Taking the
  /// last signature alone let a decoy record in the comment aim the guard at
  /// small declared sizes while the decoder still read the real directory
  /// (round 35 panel).
  static int endOfCentralDirectory(Uint8List bytes) {
    final min = bytes.length - 22 - 0xFFFF < 0 ? 0 : bytes.length - 22 - 0xFFFF;
    final data = ByteData.sublistView(bytes);
    var fallback = -1;
    for (var i = bytes.length - 22; i >= min; i--) {
      if (bytes[i] == 0x50 &&
          bytes[i + 1] == 0x4B &&
          bytes[i + 2] == 0x05 &&
          bytes[i + 3] == 0x06) {
        if (fallback < 0) fallback = i;
        final commentLength = data.getUint16(i + 20, Endian.little);
        if (i + 22 + commentLength == bytes.length) return i;
      }
    }
    if (fallback >= 0) return fallback;
    throw const FormatException('backup is not a zip archive');
  }

  /// Walks the central directory and sums each entry's declared uncompressed
  /// size, enforcing [BackupLimits.maxEntryBytes] and
  /// [BackupLimits.maxUncompressedBytes].
  ///
  /// [firstEntry] is the directory offset from the EOCD record, absolute in
  /// the archive; [bytes] starts at [baseOffset] in that archive.
  static int sumDeclaredSizes(
    Uint8List bytes, {
    required int entryCount,
    required int firstEntry,
    required int baseOffset,
  }) {
    final data = ByteData.sublistView(bytes);
    var offset = firstEntry - baseOffset;
    var total = 0;
    for (var entry = 0; entry < entryCount; entry++) {
      if (offset < 0 ||
          offset + 46 > bytes.length ||
          data.getUint32(offset, Endian.little) != 0x02014B50) {
        throw const FormatException('backup has a corrupt zip directory');
      }
      final nameLen = data.getUint16(offset + 28, Endian.little);
      final extraLen = data.getUint16(offset + 30, Endian.little);
      final commentLen = data.getUint16(offset + 32, Endian.little);
      var uncompressed = data.getUint32(offset + 24, Endian.little);
      if (uncompressed == 0xFFFFFFFF) {
        // A zip64-written entry keeps its real size in the extra field; read
        // as 4 GiB it was rejected as oversized (r97 panel).
        uncompressed = _zip64UncompressedSize(
          data,
          offset + 46 + nameLen,
          extraLen,
        );
      }
      // A value above 2^63-1 decodes negative: never let that pass.
      if (uncompressed < 0 || uncompressed > BackupLimits.maxEntryBytes) {
        throw FormatException(
          'backup entry expands to $uncompressed bytes '
          '(limit ${BackupLimits.maxEntryBytes})',
        );
      }
      total += uncompressed;
      if (total > BackupLimits.maxUncompressedBytes) {
        throw FormatException(
          'backup expands to more than '
          '${BackupLimits.maxUncompressedBytes} bytes',
        );
      }
      offset += 46 + nameLen + extraLen + commentLen;
    }
    return total;
  }

  /// The uncompressed size from a central-directory entry's zip64 extra
  /// field (id 0x0001).
  ///
  /// The field lists only the values the 32-bit record masked, in the fixed
  /// order uncompressed, compressed, local-header offset, disk: when the
  /// caller saw 0xFFFFFFFF for the uncompressed size, it is the first eight
  /// bytes here.
  static int _zip64UncompressedSize(ByteData data, int start, int length) {
    // The declared extra length is untrusted: a truncated central directory
    // would otherwise make the reads below throw RangeError instead of the
    // documented FormatException (r101 panel).
    if (start < 0 || start + length > data.lengthInBytes) {
      throw const FormatException('backup has a truncated zip64 field');
    }
    var at = start;
    final end = start + length;
    while (at + 4 <= end) {
      final id = data.getUint16(at, Endian.little);
      final size = data.getUint16(at + 2, Endian.little);
      final body = at + 4;
      if (id == 0x0001) {
        if (body + 8 > end) {
          throw const FormatException('backup has a truncated zip64 field');
        }
        return data.getUint64(body, Endian.little);
      }
      at = body + size;
    }
    throw const FormatException('backup zip64 entry has no size field');
  }
}
