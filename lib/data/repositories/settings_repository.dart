part of 'study_repository.dart';

/// Key/value settings, including desired retention.
class SettingsRepository {
  SettingsRepository(this._db);

  final AppDatabase _db;

  /// Key under which [getDesiredRetention]/[setDesiredRetention] store the
  /// JSON-encoded retention target.
  static const String desiredRetentionKey = 'desiredRetention';

  /// Key under which the student's appearance choice (a ThemeMode name) is
  /// stored.
  static const String themeModeKey = 'themeMode';

  /// FSRS-6 default desired retention (single source: [Fsrs6]).
  static const double defaultDesiredRetention = Fsrs6.defaultDesiredRetention;

  /// Bounds tracked by the FSRS-6 scheduler (FEATURE_SET §2 row 2).
  static const double minDesiredRetention = Fsrs6.minDesiredRetention;
  static const double maxDesiredRetention = Fsrs6.maxDesiredRetention;

  Future<String?> getJson(String key) async {
    final row = await (_db.select(
      _db.settings,
    )..where((t) => t.key.equals(key))).getSingleOrNull();
    return row?.valueJson;
  }

  Future<void> setJson(String key, String valueJson) async {
    await _db
        .into(_db.settings)
        .insertOnConflictUpdate(
          SettingsCompanion.insert(
            key: key,
            valueJson: valueJson,
            updatedAt: DateTime.now().toUtc(),
          ),
        );
  }

  /// Keys starting with [prefix].
  ///
  /// Prefixes are our own constants ('omr.paper.', 'omr.draft.'), so no LIKE
  /// wildcard can appear in them.
  Future<List<String>> keysWithPrefix(String prefix) async {
    final rows = await (_db.select(
      _db.settings,
    )..where((t) => t.key.like('$prefix%'))).get();
    return <String>[for (final row in rows) row.key];
  }

  /// Rewrites stale path references in the editor drafts after a folder
  /// migration: a draft holding an old capture path would point the editor at
  /// a file the sweep may delete (r91/r96 panels).
  Future<void> rewriteDraftPaths(Map<String, String> moved) async {
    if (moved.isEmpty) return;
    final drafts = (await _db.select(_db.settings).get()).where(
      (row) => row.key.startsWith(draftSettingPrefix),
    );
    for (final row in drafts) {
      // Decode, rewrite only the imagePath value, re-encode: a raw string
      // replace missed any path JSON escapes (a Windows backslash path), and
      // the migrated photo was then swept as unreferenced (r105 panel).
      Object? decoded;
      try {
        decoded = jsonDecode(row.valueJson);
      } on FormatException {
        // A corrupt draft is handled where it is read.
        continue;
      }
      if (decoded is! Map) continue;
      final imagePath = decoded['imagePath'];
      final replacement = imagePath is String ? moved[imagePath] : null;
      if (replacement == null) continue;
      final updated = Map<String, Object?>.from(decoded)
        ..['imagePath'] = replacement;
      await setJson(row.key, jsonEncode(updated));
    }
  }

  /// Removes a stored JSON value (drafts, cleared choices).
  Future<void> removeJson(String key) async {
    await (_db.delete(_db.settings)..where((t) => t.key.equals(key))).go();
  }

  /// Desired retention, defaulting to [defaultDesiredRetention] when unset or
  /// malformed, always clamped to the scheduler bounds.
  Future<double> getDesiredRetention() async {
    final raw = await getJson(desiredRetentionKey);
    if (raw == null) return defaultDesiredRetention;
    try {
      final decoded = jsonDecode(raw);
      if (decoded is num) return _clampRetention(decoded.toDouble());
    } on FormatException {
      // Fall through to the default for corrupt stored JSON.
    }
    return defaultDesiredRetention;
  }

  /// Stores [retention] after clamping it to
  /// [minDesiredRetention]..[maxDesiredRetention]. Clamping lives here (not in
  /// the UI caller) so no caller can persist an out-of-range target; returns
  /// the value actually stored. NaN falls back to the default.
  Future<double> setDesiredRetention(double retention) async {
    final clamped = _clampRetention(retention);
    await setJson(desiredRetentionKey, jsonEncode(clamped));
    return clamped;
  }

  /// Key under which [getFsrsPreset]/[setFsrsPreset] store the read-only
  /// parameter preset (a JSON weight list).
  static const String fsrsPresetKey = 'fsrsPreset';

  /// The stored parameter preset, or null when there is none or it is not a
  /// known count.
  ///
  /// Read-only by design: a preset from another FSRS version is displayed
  /// with its "scheduling not in this build" notice and never scheduled
  /// (FEATURE_SET §2 row 2).
  Future<FsrsParameterSet?> getFsrsPreset() async {
    final raw = await getJson(fsrsPresetKey);
    if (raw == null) return null;
    try {
      final decoded = jsonDecode(raw);
      if (decoded is List) return FsrsParameterSet.parse(decoded);
    } on FormatException {
      // Corrupt stored JSON reads as "no preset".
    }
    return null;
  }

  /// Stores [weights] as the preset; null (and nothing written) when the
  /// list is not a known parameter count.
  Future<FsrsParameterSet?> setFsrsPreset(List<Object?> weights) async {
    final preset = FsrsParameterSet.parse(weights);
    if (preset == null) return null;
    await setJson(fsrsPresetKey, jsonEncode(preset.weights));
    return preset;
  }

  static double _clampRetention(double value) {
    if (value.isNaN) return defaultDesiredRetention;
    if (value < minDesiredRetention) return minDesiredRetention;
    if (value > maxDesiredRetention) return maxDesiredRetention;
    return value;
  }
}
