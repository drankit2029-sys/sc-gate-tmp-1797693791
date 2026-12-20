part of 'study_repository.dart';

/// Vault read queries, split from CardRepository.
///
/// The card aggregates (vault listing, due queue, review queue, CRUD) lived
/// in one 560-line class; this is the first slice, on the same pattern as
/// the question repository split (r97 panel).
extension VaultQueries on CardRepository {
  /// All cards, oldest id first.
  Stream<List<CardRow>> watchAllCards() =>
      (_db.select(_db.cards)..orderBy([(t) => OrderingTerm.asc(t.id)])).watch();
}
