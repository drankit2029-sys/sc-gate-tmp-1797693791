/// Applying a validated backup, split out of the service.
///
/// A part extension of the same library: the insert order, failure cleanup
/// and image rebinding keep the service's private helpers while the export
/// and archive-reading halves live in their own parts (r98 panel: god class).
part of 'backup_service.dart';

/// The validated rows of one backup, by table.
///
/// Named so the applying step can take them as one value (r101 panel).
typedef BackupRows = ({
  List<Map<String, dynamic>> cards,
  List<Map<String, dynamic>> reviews,
  List<Map<String, dynamic>> progress,
  List<Map<String, dynamic>> attempts,
  List<Map<String, dynamic>> questionAttempts,
  List<Map<String, dynamic>> testSessions,
  List<Map<String, dynamic>> topicStats,
  List<Map<String, dynamic>> settings,
  List<Map<String, dynamic>> entitlement,
});

/// Row counts of one replaced profile, by table.
typedef BackupTableCounts = ({
  int cards,
  int reviews,
  int progress,
  int attempts,
  int questionAttempts,
  int testSessions,
  int topicStats,
  int settings,
  int entitlement,
});

extension BackupApply on BackupService {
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
    // The secure_delete pragma below is connection-wide and is put back at
    // both exits, or every later delete in the process pays page zeroing
    // (r99 panel). Read it before the try so the catch can restore it.
    final priorSecureDelete = await _db
        .customSelect('PRAGMA secure_delete')
        .getSingleOrNull();
    final secureDeleteWasOn =
        priorSecureDelete != null &&
        priorSecureDelete.data.isNotEmpty &&
        priorSecureDelete.data.values.first == 1;
    try {
      // Write and flush the image payloads first: if this fails, the
      // database was never touched. The transaction below only commits
      // after every referenced file exists.
      restoredFiles = (await _restoreImageFiles(
        restoredPaths: restoredPaths,
        entryByName: entryByName,
        filesDir: filesDir,
        // Shared with the failure cleanup: a path is recorded before its
        // write, so a half-written set is still swept.
        writtenPaths: writtenPaths,
      )).files;

      // Zero freed pages as the replaced profile is deleted: the import
      // dialog promises the old data is not kept, and without this its
      // bytes stay readable in free pages (r91 panel). The VACUUM below
      // rewrites the file anyway; the pragma covers a vacuum that cannot
      // run.
      await _db.customStatement('PRAGMA secure_delete = ON');
      final replaced = await _replaceTables(
        rows: rows,
        files: files,
        restoredPaths: restoredPaths,
      );
      final counts = replaced.counts;
      final droppedImages = replaced.droppedImages;
      final droppedSettings = replaced.droppedSettings;

      final warning = await _sweepAndCompact(
        preExistingFiles: preExistingFiles,
        secureDeleteWasOn: secureDeleteWasOn,
      );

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
        droppedSettings: droppedSettings,
        warning: warning,
      );
    } catch (_) {
      await _cleanupFailedImport(
        writtenPaths: writtenPaths,
        filesDir: filesDir,
        hadFilesDir: hadFilesDir,
        secureDeleteWasOn: secureDeleteWasOn,
      );
      rethrow;
    }
  }

  /// Undoes a failed import's on-disk side effects, always keeping the
  /// original error: the connection-wide pragma is put back, the images this
  /// import wrote are deleted, and a directory it created is removed when
  /// empty.
  ///
  /// Split out of [_importArchive] (r101 panel: the cleanup half was the
  /// tail of the body).
  Future<void> _cleanupFailedImport({
    required List<String> writtenPaths,
    required Directory filesDir,
    required bool hadFilesDir,
    required bool secureDeleteWasOn,
  }) async {
    if (!secureDeleteWasOn) {
      try {
        await _db.customStatement('PRAGMA secure_delete = OFF');
      } catch (_) {
        // Keep the original import error.
      }
    }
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
  }

  /// Writes and flushes every referenced image payload within the archive
  /// limits, appending each path to [writtenPaths] before its write.
  ///
  /// Split out of [_importArchive] (r101 panel: image restore, table
  /// replace and failure cleanup shared one 322-line body).
  Future<({int files, int bytes})> _restoreImageFiles({
    required Map<String, String> restoredPaths,
    required Map<String, ArchiveFile> entryByName,
    required Directory filesDir,
    required List<String> writtenPaths,
  }) async {
    var files = 0;
    var bytes = 0;
    if (restoredPaths.isNotEmpty) {
      await filesDir.create(recursive: true);
    }
    for (final entry in restoredPaths.entries) {
      final fileEntry = entryByName[entry.key];
      if (fileEntry == null) continue;
      final data = BackupService._readCapped(
        fileEntry,
        BackupService.maxEntryBytes,
      );
      bytes += data.length;
      if (bytes > BackupService.maxBackupBytes) {
        throw FormatException(
          'backup images are too large: more than ${BackupService.maxBackupBytes} bytes',
        );
      }
      writtenPaths.add(entry.value);
      await File(entry.value).writeAsBytes(data, flush: true);
      // readBytes() caches the decompressed entry on the ArchiveFile:
      // drop it so only one image is in memory at a time.
      fileEntry.clear();
      files++;
    }
    return (files: files, bytes: bytes);
  }

  /// Post-commit housekeeping, never failing the import: sweeps the replaced
  /// profile's unreferenced images, compacts the file and puts the
  /// connection-wide pragma back.
  ///
  /// Returns the warning shown with the result. Split out of
  /// [_importArchive] (r101 panel: the tail of the 322-line body).
  Future<String?> _sweepAndCompact({
    required Set<String> preExistingFiles,
    required bool secureDeleteWasOn,
  }) async {
    // Import-replace is a replace: images that existed before it and are
    // referenced by no card afterwards would otherwise linger forever
    // (round 24 panel). Best effort - a leftover file is not worth failing
    // an otherwise good import, and this runs AFTER the transaction
    // committed: a failure here must never reach the catch below, which
    // deletes the newly written images the committed rows reference
    // (round 31 panel: a sweep error reported failure and left the DB
    // replaced with dangling image paths).
    String? leftoverWarning;
    // The startup capture sweep has the same guard: a quarantined database
    // kept for recovery still references its photos, and deleting them here
    // would silently strip the copy the reset promised to keep (round-4
    // panel). An unreadable support directory keeps the old sweep behaviour.
    var quarantined = false;
    if (preExistingFiles.isNotEmpty) {
      try {
        quarantined = await hasQuarantinedDatabases();
      } catch (_) {
        quarantined = false;
      }
    }
    if (preExistingFiles.isNotEmpty && quarantined) {
      leftoverWarning =
          'old images were kept: a quarantined database may still need them';
    } else if (preExistingFiles.isNotEmpty) {
      var undeleted = 0;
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
            undeleted++;
          }
        }
      } catch (_) {
        // The rows could not even be read: every file may be left.
        undeleted = preExistingFiles.length;
      }
      // Reported, not swallowed: the import dialog says the device was
      // replaced, so the old profile's photos must not linger silently
      // (r106 critic).
      if (undeleted > 0) {
        leftoverWarning =
            '$undeleted old image file${undeleted == 1 ? '' : 's'} could '
            'not be deleted';
      }
    }

    // Compact the file so the replaced profile's pages are actually
    // released, not just marked free (the erase path does the same).
    // The import already committed, so a failure is a warning, not an
    // error - but a silent one would hide old rows in free pages (r97).
    String? warning;
    try {
      final rows = await _db
          .customSelect('PRAGMA wal_checkpoint(TRUNCATE)')
          .get();
      // The pragma RETURNS a row instead of throwing when it cannot
      // truncate; a busy checkpoint can still be followed by a
      // successful VACUUM, so ignoring it reported no warning while
      // pre-import frames remained in the log (r99 panel).
      final checkpoint = walCheckpointWarning(
        rows.isEmpty ? null : rows.first.data['busy'] as int?,
      );
      if (checkpoint != null) warning = checkpoint;
      await _db.customStatement('VACUUM');
    } catch (_) {
      warning = 'the database file could not be compacted';
    }

    if (!secureDeleteWasOn) {
      try {
        await _db.customStatement('PRAGMA secure_delete = OFF');
      } catch (_) {
        // The import itself succeeded; a stuck pragma is not its failure.
      }
    }
    if (leftoverWarning == null) return warning;
    return warning == null ? leftoverWarning : '$warning; $leftoverWarning';
  }

  /// Replaces every table with the backup's rows and remaps the references.
  ///
  /// One transaction; returns the row counts and the images no card could
  /// link. Split out of [_importArchive] (r101 panel: the last piece of the
  /// 322-line body).
  Future<({BackupTableCounts counts, int droppedImages, int droppedSettings})>
  _replaceTables({
    required BackupRows rows,
    required Map<String, String> files,
    required Map<String, String> restoredPaths,
  }) async {
    final cardRows = rows.cards;
    final reviewRows = rows.reviews;
    final progressRows = rows.progress;
    final attemptRows = rows.attempts;
    final questionAttemptRows = rows.questionAttempts;
    final testSessionRows = rows.testSessions;
    final topicStatRows = rows.topicStats;
    final settingRows = rows.settings;
    final entitlementRows = rows.entitlement;
    var droppedImages = 0;
    var droppedSettings = 0;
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
      // AUTOINCREMENT high-water marks are metadata the table deletes keep:
      // without this the restored profile's next ids continue from the old
      // one's maximum (erase_all.dart documents the same rule - r99 panel).
      await _db.customStatement('DELETE FROM sqlite_sequence');

      final restoredAttemptIds = <int>{
        for (final row in attemptRows) AttemptRow.fromJson(row).id,
      };
      final cardInserts = <CardRow>[];
      for (final row in cardRows) {
        final card = _schedulableCard(CardRow.fromJson(row));
        final imagePath = card.imagePath;
        var toInsert = _withoutDanglingAttempt(card, restoredAttemptIds);
        if (imagePath != null) {
          // A path is kept only when its payload was actually restored. The
          // exporting device's absolute path (including one listed in
          // missingImages) is never carried over, so no card keeps a dangling
          // image path.
          // The planner accepts either the map key or its value as the
          // card's stored path, so apply must resolve both - key-only
          // resolution wrote an image the card then never linked (r101).
          final name = files[imagePath];
          final entryName = name != null
              ? 'files/$name'
              : files.containsValue(imagePath)
              ? 'files/$imagePath'
              : null;
          final restoredPath = entryName == null
              ? null
              : restoredPaths[entryName];
          if (restoredPath == null) droppedImages++;
          toInsert = toInsert.copyWith(imagePath: Value(restoredPath));
        }
        cardInserts.add(toInsert);
      }

      // One statement per row fsynced the whole import: the rows are
      // already parsed and validated, so each table goes in one batch
      // (r99 panel).
      final settingInserts = <SettingRow>[];
      for (final row in settingRows) {
        final setting = _sanitizedSetting(row);
        if (setting != null) {
          settingInserts.add(setting);
        } else {
          droppedSettings++;
        }
      }
      await _db.batch((b) {
        b.insertAll(_db.cards, cardInserts);
        b.insertAll(_db.reviews, [
          for (final row in reviewRows) ReviewRow.fromJson(row),
        ]);
        b.insertAll(_db.progress, [
          for (final row in progressRows) ProgressRow.fromJson(row),
        ]);
        b.insertAll(_db.attempts, [
          for (final row in attemptRows) AttemptRow.fromJson(row),
        ]);
        b.insertAll(_db.questionAttempts, [
          for (final row in questionAttemptRows)
            QuestionAttemptRow.fromJson(row),
        ]);
        b.insertAll(_db.testSessions, [
          for (final row in testSessionRows) TestSessionRow.fromJson(row),
        ]);
        b.insertAll(_db.topicStats, [
          for (final row in topicStatRows) TopicStatRow.fromJson(row),
        ]);
        b.insertAll(_db.settings, settingInserts);
        // The replace dropped this device's own permission memory; put it
        // back exactly as it was.
        b.insertAllOnConflictUpdate(_db.settings, deviceLocalSettings);
      });
      final restoredSettings = settingInserts.length;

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
    return (
      counts: counts,
      droppedImages: droppedImages,
      droppedSettings: droppedSettings,
    );
  }
}
