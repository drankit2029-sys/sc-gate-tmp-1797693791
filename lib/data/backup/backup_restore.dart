/// The restore half of the backup service, split out of it.
///
/// A part extension of the same library: reading and validating an archive
/// keeps the service's private helpers and limits reachable while the
/// export side lives in backup_export.dart (r98 panel: god class).
part of 'backup_service.dart';

extension BackupRestore on BackupService {
  /// Parses every [rows] entry once, naming the table and row on failure.
  ///
  /// Generated `fromJson` throws a raw TypeError for a malformed row, with
  /// no table or row named, halfway through a restore (r99 panel). The
  /// real reads below still do the work; this pass only turns the error
  /// into a named FormatException before anything is written.
  void _checkRows<T>(
    String table,
    List<Map<String, dynamic>> rows,
    T Function(Map<String, dynamic>) parse,
  ) {
    for (var i = 0; i < rows.length; i++) {
      try {
        parse(rows[i]);
      } catch (error) {
        final id = rows[i]['id'];
        throw FormatException(
          'backup table "$table" row $i${id == null ? '' : ' (id $id)'} '
          'is malformed: $error',
        );
      }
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
    if (archive.length > BackupService.maxEntries) {
      throw FormatException(
        'backup has too many entries: ${archive.length} '
        '(limit ${BackupService.maxEntries})',
      );
    }
    final dataEntry = archive.find('data.json');
    if (dataEntry == null) {
      throw const FormatException('backup is missing data.json');
    }
    if (dataEntry.size > BackupService.maxDataJsonBytes) {
      throw FormatException(
        'backup data.json is too large: ${dataEntry.size} bytes '
        '(limit ${BackupService.maxDataJsonBytes})',
      );
    }
    final raw = BackupService._readCapped(
      dataEntry,
      BackupService.maxDataJsonBytes,
    );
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
    final budgetError = BackupService.decodedBudgetError(decoded);
    if (budgetError != null) throw FormatException(budgetError);
    final version = decoded['schemaVersion'];
    if (version is! int ||
        !BackupService.supportedImportVersions.contains(version)) {
      throw FormatException(
        'unsupported backup schemaVersion: $version '
        '(supported: ${BackupService.supportedImportVersions.join(', ')})',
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
    if (files.length > BackupService.maxEntries) {
      // Every file entry is resolved against the archive; an uncapped map let
      // a hostile data.json force millions of lookups and allocations even
      // though the archive itself was capped (round 37 panel).
      throw FormatException(
        'backup has too many file entries: ${files.length} '
        '(limit ${BackupService.maxEntries})',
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
    // Only images a card still references: a crafted backup could
    // otherwise write up to 10,000 files / 512 MiB that nothing reads
    // (r100 panel). The map's key is the path stored on the card, so an
    // unreferenced entry has no reader by construction.
    // Both stored forms count: `image_path` keeps the exporting device's
    // path and `imagePath` is the archive-name alias older exports write.
    final referencedImages = <String>{
      for (final row in _rows(tables, 'cards'))
        for (final key in const <String>['image_path', 'imagePath'])
          if (row[key] case final String value) value,
    };
    for (final name
        in files.entries
            .where(
              (entry) =>
                  referencedImages.contains(entry.key) ||
                  referencedImages.contains(entry.value),
            )
            .map((entry) => entry.value)
            .toSet()) {
      final entryName = 'files/$name';
      final entry = entryByName[entryName];
      if (entry == null) continue;
      if (entry.size > BackupService.maxEntryBytes) {
        throw FormatException(
          'backup entry $entryName is too large: ${entry.size} bytes '
          '(limit ${BackupService.maxEntryBytes})',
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
    // Before the first parse: a malformed row used to throw a bare TypeError
    // here, ahead of the named-row check (r100 panel).
    _checkRows('settings', settingRows, SettingRow.fromJson);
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
    _checkRows('entitlement', entitlementRows, EntitlementRow.fromJson);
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
    // A malformed row used to abort with a raw TypeError from generated
    // fromJson, with no table or row named (r99 panel).
    _checkRows('attempts', attemptRows, AttemptRow.fromJson);
    _checkRows('cards', cardRows, CardRow.fromJson);
    _checkRows('reviews', reviewRows, ReviewRow.fromJson);
    _checkRows('progress', progressRows, ProgressRow.fromJson);
    _checkRows(
      'question_attempts',
      questionAttemptRows,
      QuestionAttemptRow.fromJson,
    );
    _checkRows('test_sessions', testSessionRows, TestSessionRow.fromJson);
    _checkRows('topic_stats', topicStatRows, TopicStatRow.fromJson);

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
}
