/// CardRepository.watchVaultCards: the Vault's filtering happens in SQL.
library;

import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:study_companion/data/db/app_database.dart';
import 'package:study_companion/data/repositories/study_repository.dart';

void main() {
  late AppDatabase db;
  late CardRepository cards;

  setUp(() {
    db = AppDatabase(NativeDatabase.memory());
    cards = CardRepository(db);
  });

  tearDown(() => db.close());

  Future<void> insert({
    required String front,
    String back = '',
    String tagsJson = '[]',
    String? cause,
    String cardType = 'mistake',
    DateTime? createdAt,
  }) async {
    final when = createdAt ?? DateTime(2026, 1, 1);
    await db
        .into(db.cards)
        .insert(
          CardsCompanion.insert(
            front: front,
            back: back,
            cardType: cardType,
            cause: Value(cause),
            tagsJson: Value(tagsJson),
            createdAt: when,
            updatedAt: when,
          ),
        );
  }

  test('matches front, back and tags case-insensitively', () async {
    await insert(
      front: 'Sign flip',
      back: 'forgot the negative',
      tagsJson: '["kinematics"]',
      cause: 'A',
    );
    await insert(front: 'Units mismatch', back: 'cm vs m', tagsJson: '["SI"]');
    await insert(front: 'Misread question', tagsJson: '["time"]');

    Future<List<String>> matches(String query) async => [
      for (final card in await cards.watchVaultCards(query: query).first)
        card.front,
    ];

    expect(await matches('SIGN'), ['Sign flip']);
    expect(await matches('CM VS'), ['Units mismatch']);
    expect(await matches('KINEMATICS'), ['Sign flip']);
    expect(await matches('time'), ['Misread question']);
    expect(await matches('   '), hasLength(3));
  });

  test('cause is exact and combines with the query', () async {
    await insert(front: 'Sign flip', cause: 'A');
    await insert(front: 'Units mismatch', cause: 'S');

    Future<List<String>> matches({String query = '', String? cause}) async => [
      for (final card
          in await cards.watchVaultCards(query: query, cause: cause).first)
        card.front,
    ];

    expect(await matches(cause: 'A'), ['Sign flip']);
    expect(await matches(cause: 'S'), ['Units mismatch']);
    expect(await matches(cause: 'S', query: 'units'), ['Units mismatch']);
    expect(await matches(cause: 'S', query: 'sign'), isEmpty);
  });

  test('is newest first with the id as tie-breaker', () async {
    await insert(front: 'old', createdAt: DateTime(2026, 1, 1));
    await insert(front: 'same day a', createdAt: DateTime(2026, 1, 2));
    await insert(front: 'same day b', createdAt: DateTime(2026, 1, 2));

    final rows = await cards.watchVaultCards().first;
    expect(rows.map((c) => c.front), ['same day b', 'same day a', 'old']);
  });

  test('memory decks are excluded from the Vault', () async {
    await insert(front: 'mistake');
    await insert(front: 'deck card', cardType: 'memory');

    final rows = await cards.watchVaultCards().first;
    expect(rows.map((c) => c.front), ['mistake']);

    // memoryOnly flips the list: the deck cards are manageable there while
    // the mistakes stay out of it.
    final memory = await cards.watchVaultCards(memoryOnly: true).first;
    expect(memory.map((c) => c.front), ['deck card']);
  });

  test('overlapping filings insert one card', () async {
    // Check-then-insert across two calls let both see "absent" (r106
    // critic); the repository now does it in one transaction.
    final ids = await Future.wait(<Future<int?>>[
      cards.insertCardIfAbsent(front: 'same', back: 'a'),
      cards.insertCardIfAbsent(front: 'same', back: 'b'),
    ]);
    expect(ids.whereType<int>(), hasLength(1));
    expect(await db.select(db.cards).get(), hasLength(1));
  });

  test('memory deck cards are removable as a unit', () async {
    await insert(front: 'Newton law', cardType: 'memory');
    await insert(front: 'Newton law');
    await insert(front: 'Ohm law', cardType: 'memory');

    expect(await cards.memoryCardFronts(), {'Newton law', 'Ohm law'});

    // Only the memory rows go: the mistake with the same front survives.
    final removed = await cards.deleteMemoryCardsByFronts({'Newton law'});
    expect(removed, 1);
    expect(await cards.memoryCardFronts(), {'Ohm law'});
    final mistakes = await cards.watchVaultCards().first;
    expect(mistakes.map((c) => c.front), ['Newton law']);
  });

  test('the limit bounds the stream, newest kept', () async {
    for (var i = 0; i < 5; i++) {
      await insert(front: 'card $i', createdAt: DateTime(2026, 1, 1 + i));
    }

    final rows = await cards.watchVaultCards(limit: 2).first;
    expect(rows.map((c) => c.front), ['card 4', 'card 3']);
  });

  test('LIKE wildcards in the query are literal', () async {
    await insert(front: '100% done');
    await insert(front: 'a_b');
    await insert(front: 'axb');

    Future<List<String>> matches(String query) async => [
      for (final card in await cards.watchVaultCards(query: query).first)
        card.front,
    ];

    expect(await matches('%'), ['100% done']);
    expect(await matches('_'), ['a_b']);
  });
}
