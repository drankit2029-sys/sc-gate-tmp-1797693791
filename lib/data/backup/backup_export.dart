/// The export half of the backup service, split out of it.
///
/// A part extension of the same library: it keeps the service's private
/// helpers reachable while the import, validation and cleanup paths stay in
/// backup_service.dart (r98 panel: god class).
part of 'backup_service.dart';

extension BackupExport on BackupService {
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
    // The importer rejects a zip over [BackupService.maxBackupBytes] and an entry over
    // [BackupService.maxEntryBytes]: a backup the app writes must be one it can restore,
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
      if (length > BackupService.maxEntryBytes) {
        throw StateError(
          'One saved photo is ${(length / 1024 / 1024).toStringAsFixed(1)} MB; '
          'a backup holds at most ${BackupService.maxEntryBytes ~/ (1024 * 1024)} MB per '
          'photo. Remove or shrink it and try again.',
        );
      }
      imageBytes += length;
      if (imageBytes > BackupService.maxBackupBytes) {
        throw StateError(
          'The saved photos exceed '
          '${BackupService.maxBackupBytes ~/ (1024 * 1024)} MB; that is more than a backup '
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
      'schemaVersion': BackupService.schemaVersion,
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
    if (jsonBytes.length > BackupService.maxDataJsonBytes) {
      throw StateError(
        'The backup data is ${(jsonBytes.length / 1024 / 1024).toStringAsFixed(1)} MB; '
        'the limit is ${BackupService.maxDataJsonBytes ~/ (1024 * 1024)} MB. '
        'Delete some old attempts or papers and try again.',
      );
    }
    // The importer caps the SUM of every entry's uncompressed size at
    // [BackupService.maxBackupBytes], so the photo budget above must also pay for the
    // data itself - a photo-heavy export could otherwise be written and
    // then refused on restore (r95 panel).
    if (imageBytes + jsonBytes.length > BackupService.maxBackupBytes) {
      throw StateError(
        'The saved photos plus the study data exceed '
        '${BackupService.maxBackupBytes ~/ (1024 * 1024)} MB; that is more than a backup '
        'can restore. Remove some photos and try again.',
      );
    }
    // The importer also caps the DECODED content (a per-node charge on top
    // of the strings): a near-cap payload of millions of empty fields would
    // otherwise be written and then refused by the app itself on restore
    // (r96 panel).
    final budgetError = BackupService.decodedBudgetError(payload);
    if (budgetError != null) {
      throw StateError(
        'The study data is too large to restore once decoded. '
        'Delete some old attempts or papers and try again.',
      );
    }
    final tables = payload['tables']! as Map<String, dynamic>;
    for (final entry in tables.entries) {
      final rows = entry.value as List<dynamic>;
      if (rows.length > BackupService.maxTableRows) {
        throw StateError(
          'This profile has ${rows.length} ${entry.key} rows; '
          'a backup holds at most $BackupService.maxTableRows per table.',
        );
      }
    }
    if (fileMap.length + 2 > BackupService.maxEntries) {
      throw StateError(
        'This profile has ${fileMap.length} saved images; '
        'a backup holds at most ${BackupService.maxEntries - 2}.',
      );
    }
    await outDir.create(recursive: true);
    final zipPath =
        '${outDir.path}${Platform.pathSeparator}${BackupService.backupFileName}';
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
    if (zipLength > BackupService.maxBackupBytes) {
      await File(zipPath).delete();
      throw StateError(
        'The backup file is ${(zipLength / 1024 / 1024).toStringAsFixed(1)} MB; '
        'the limit is ${BackupService.maxBackupBytes ~/ (1024 * 1024)} MB. '
        'Remove some photos and try again.',
      );
    }
    return File(zipPath);
  }
}
