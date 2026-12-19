part of 'study_repository.dart';

/// Entitlement singleton and grandfather fields.
class EntitlementRepository {
  EntitlementRepository(this._db);

  final AppDatabase _db;

  /// Creates the singleton row if it does not exist; idempotent.
  ///
  /// [firstInstallAt] is the local grandfather anchor (FEATURE_SET §6).
  Future<void> ensureSingleton(DateTime firstInstallAt) async {
    // One atomic upsert instead of read-then-insert: two tabs on a fresh web
    // install both used to read null, and the loser crashed the launch on the
    // primary-key conflict (r90 panel).
    await _db
        .into(_db.entitlement)
        .insert(
          EntitlementCompanion.insert(
            id: const Value(1),
            firstInstallAt: firstInstallAt.toUtc(),
            updatedAt: DateTime.now().toUtc(),
          ),
          mode: InsertMode.insertOrIgnore,
        );
  }

  /// Premium is disabled in v1.0: enabling it requires the dated owner O2
  /// trigger (FEATURE_SET §6/§9-O2), so `true` is rejected here rather than
  /// silently persisted. `false` is always allowed (e.g. backup import).
  Future<void> setPremiumEnabled(bool enabled) async {
    if (enabled) {
      throw StateError(
        'Premium is disabled in v1.0 (premium SKU off): enable only via the '
        'dated owner O2 trigger (FEATURE_SET §6/§9-O2).',
      );
    }
    await (_db.update(_db.entitlement)..where((t) => t.id.equals(1))).write(
      EntitlementCompanion(
        premiumEnabled: const Value(false),
        updatedAt: Value(DateTime.now().toUtc()),
      ),
    );
  }
}
