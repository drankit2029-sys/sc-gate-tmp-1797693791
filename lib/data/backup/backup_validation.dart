part of 'backup_service.dart';

// Row-shape validation and small normalizers shared by export and
// import. Top-level (not static members) so the service file stays a
// readable size while every call site keeps its unqualified name
// (r96 architecture panel).

List<Map<String, dynamic>> _rows(Map<String, dynamic> tables, String name) {
  final value = tables[name];
  if (value == null) {
    // Every table the export writes must be present. An absent key is a
    // truncated/hand-edited backup, not an empty table: treating it as []
    // would let the import transaction delete that table locally.
    throw FormatException('backup data.json is missing "tables.$name"');
  }
  if (value is! List) {
    throw FormatException('backup tables.$name must be a list');
  }
  final rows = <Map<String, dynamic>>[];
  for (final row in value) {
    if (rows.length >= BackupService.maxTableRows) {
      throw FormatException(
        'backup table $name has more than $BackupService.maxTableRows rows',
      );
    }
    if (row is! Map<String, dynamic>) {
      throw FormatException('backup tables.$name entries must be objects');
    }
    rows.add(row);
  }
  return rows;
}

/// Rejects card rows a scheduler or the UI cannot safely consume.
///
/// The database enforces only a few CHECK constraints, and backup rows are
/// inserted verbatim, so this is the boundary that keeps a negative [Cards.step]
/// (RangeError in the step table), an unknown [Cards.phase] (silent
/// demotion to a new card while keeping S/D/due) or a non-finite
/// stability/difficulty out of the store.
void _validateCard(CardRow card) {
  // 'memory' is the Anki-style deck card: without it here, adding one
  // memory card made the user's own backup unrestorable.
  const validCardTypes = <String>{'mistake', 'formula', 'custom', 'memory'};
  if (!validCardTypes.contains(card.cardType)) {
    throw FormatException(
      'backup card ${card.id} has unknown cardType "${card.cardType}"',
    );
  }
  const validCauses = <String>{'A', 'R', 'W', 'S', 'T'};
  final cause = card.cause;
  if (cause != null && !validCauses.contains(cause)) {
    throw FormatException('backup card ${card.id} has unknown cause "$cause"');
  }
  if (!CardPhase.values.any((phase) => phase.name == card.phase)) {
    throw FormatException(
      'backup card ${card.id} has unknown phase "${card.phase}"',
    );
  }
  if (card.step < 0) {
    throw FormatException('backup card ${card.id} has negative step');
  }
  // The Vault decodes this later and only catches FormatException: a
  // deep or non-list value must be refused here, not abort the list.
  try {
    final tags = _decodeNestedJson(card.tagsJson);
    if (tags is! List) throw const FormatException('not a list');
  } on FormatException {
    throw FormatException('backup card ${card.id} has invalid tags');
  }
  if (card.scheduledDays < 0 || card.reps < 0 || card.lapses < 0) {
    throw FormatException(
      'backup card ${card.id} has a negative scheduler counter',
    );
  }
  final stability = card.stability;
  if (stability != null &&
      (!stability.isFinite || stability < Fsrs6.stabilityMin)) {
    throw FormatException(
      'backup card ${card.id} has invalid stability $stability',
    );
  }
  final difficulty = card.difficulty;
  if (difficulty != null &&
      (!difficulty.isFinite ||
          difficulty < Fsrs6.minDifficulty ||
          difficulty > Fsrs6.maxDifficulty)) {
    throw FormatException(
      'backup card ${card.id} has invalid difficulty $difficulty',
    );
  }
  if (card.dueAt == null &&
      (card.phase != CardPhase.newCard.name ||
          card.step != 0 ||
          card.stability != null ||
          card.difficulty != null)) {
    // The queue classifies "new" solely by a null due date, so this row
    // would be reviewed as a fresh card and its stored memory state
    // silently discarded (round 31 panel).
    throw FormatException(
      'backup card ${card.id} has no due date but scheduling state '
      '(phase "${card.phase}", step ${card.step})',
    );
  }
  if (card.phase != CardPhase.newCard.name &&
      (card.stability == null || card.difficulty == null)) {
    // A scheduled-phase card without memory state would be graded from a
    // made-up initial state (round 33 panel).
    throw FormatException(
      'backup card ${card.id} is in phase "${card.phase}" without memory '
      'state',
    );
  }
  if (card.phase != CardPhase.newCard.name && card.lastReview == null) {
    // Retrievability is computed from lastReview: a missing one reads as
    // zero and over-inflates the next stability enormously (round 35
    // panel). New cards may carry initial memory state - the repository
    // seeds it - so only a scheduled phase without a review is rejected.
    throw FormatException(
      'backup card ${card.id} is in phase "${card.phase}" without '
      'lastReview',
    );
  }
  // A dangling sourceAttemptId is not validated here: the caller already
  // ran [_withoutDanglingAttempt], which drops the link and keeps the
  // card (the documented policy). A second check here could never fire
  // (r94 panel).
}

/// Editor drafts are ephemeral state: their image handle belongs to the
/// exporting device, so it is stripped on import.
///
/// Without this, a crafted backup's `draft.*` row points `imagePath` at any
/// file the app can read - the editor adopts it into a new card, which then
/// reads it as an image and DELETES it on card delete (round 23 panel).
/// Unparseable draft JSON becomes `null` (the store's "no draft" value).
SettingRow? _sanitizedSetting(Map<String, Object?> row) {
  final setting = SettingRow.fromJson(row);
  // Device-local permission memory is stripped on export and must be
  // refused here too: a crafted backup would otherwise claim this install
  // already asked for the camera or refused reminders, and the OS dialog
  // would never appear (round 35 panel).
  if (_isDeviceLocalSetting(setting.key)) return null;
  Object? decoded;
  try {
    decoded = _decodeNestedJson(setting.valueJson);
  } on FormatException {
    // The column is JSON by contract (every write is jsonEncode), so a
    // value that cannot parse would crash its consumer later. A corrupt
    // draft just means "no draft"; anything else is dropped.
    return setting.key.startsWith(draftSettingPrefix)
        ? setting.copyWith(valueJson: 'null')
        : null;
  }
  if (setting.key.startsWith(draftSettingPrefix) && decoded is Map) {
    final cleaned = Map<String, Object?>.from(decoded)..remove('imagePath');
    return setting.copyWith(valueJson: jsonEncode(cleaned));
  }
  return setting;
}

/// Settings that describe THIS device's permission history, not the
/// student's data.
///
/// `capture.cameraAsked` (CameraPermissionMemory) and
/// `reminder.deniedBefore` (ReminderSettingsStore) are keyed to the OS
/// dialogs this install has shown. Restoring them on a new device would
/// claim the camera or notifications were already refused there - the
/// first ask becomes a Settings-only dialog (round 35 panel). The keys are
/// spelled out because the data layer may not import the feature layer.
/// Settings that describe THIS install, not the student's data: they are
/// neither exported nor erased by an import.
bool _isDeviceLocalSetting(String key) =>
    key == 'capture.cameraAsked' ||
    key == 'reminder.deniedBefore' ||
    // When this device last backed up is a local fact, not profile data.
    key == 'ux.lastBackupAt' ||
    // Pack stamps are a cache of what this install already parsed: the
    // questions table is not backed up, so a restored stamp would make the
    // loader skip a pack whose rows do not exist (practice opens empty).
    key.startsWith('bank.pack.') ||
    // The imported-pack ledger describes the local bank, which is not in the
    // zip. Restored from another device it claims packs whose rows were never
    // imported, and the next loader retire deletes the packs this device did
    // import (round-4 panel). Device-local like the stamps.
    key == 'bank.filePacks';

/// A settings row as exported: draft image handles are stripped (they point
/// at the exporting device and the import discards them anyway).
Map<String, Object?> _exportedSetting(SettingRow row) {
  final json = row.toJson();
  if (!row.key.startsWith(draftSettingPrefix)) return json;
  try {
    final decoded = jsonDecode(row.valueJson);
    if (decoded is Map) {
      final cleaned = Map<String, Object?>.from(decoded)..remove('imagePath');
      json['valueJson'] = jsonEncode(cleaned);
    }
  } catch (_) {
    // Keep the row as-is: the import decides what a corrupt draft means.
  }
  return json;
}

/// A card whose source attempt is absent keeps its content and loses only
/// the link - the same policy as a dangling image path, so one deleted
/// attempt cannot make an archive unrestorable.
/// A card whose scheduler state this build can actually use.
///
/// A backup from a build running another algorithm (FSRS-7's parameter
/// reading compat, or a hand-edited zip) carries stability/difficulty and a
/// phase computed by formulas this build does not have. Scheduling it with
/// FSRS-6 would silently rewrite months of history from mismatched state,
/// so the content is kept and the scheduling starts fresh: the card is a
/// new card again.
CardRow _schedulableCard(CardRow card) {
  if (card.algorithmVersion == Fsrs6.algorithmVersion) return card;
  return card.copyWith(
    algorithmVersion: Fsrs6.algorithmVersion,
    phase: CardPhase.newCard.name,
    step: 0,
    scheduledDays: 0,
    reps: 0,
    lapses: 0,
    stability: const Value(null),
    difficulty: const Value(null),
    dueAt: const Value(null),
    lastReview: const Value(null),
  );
}

CardRow _withoutDanglingAttempt(CardRow card, Set<int> attemptIds) {
  final id = card.sourceAttemptId;
  return id != null && !attemptIds.contains(id)
      ? card.copyWith(sourceAttemptId: const Value(null))
      : card;
}

String _basename(String path) {
  final normalized = path.replaceAll('\\', '/');
  final index = normalized.lastIndexOf('/');
  return index < 0 ? normalized : normalized.substring(index + 1);
}
