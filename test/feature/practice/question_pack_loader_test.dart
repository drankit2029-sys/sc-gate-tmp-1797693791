import 'dart:convert';

import 'package:drift/native.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:study_companion/data/db/app_database.dart';
import 'package:study_companion/data/repositories/question_repository.dart';
import 'package:study_companion/data/repositories/study_repository.dart';
import 'package:study_companion/feature/practice/question_pack_loader.dart';

import 'practice_fixtures.dart';

/// Serves path -> content, for tests that need more than one pack.
class _MapBundle extends AssetBundle {
  _MapBundle(this.files);

  final Map<String, String> files;

  @override
  Future<ByteData> load(String key) async =>
      throw UnimplementedError('binary assets are not used by the loader');

  @override
  Future<String> loadString(String key, {bool cache = true}) async {
    final content = files[key];
    if (content == null) throw Exception('asset missing: $key');
    return content;
  }
}

void main() {
  late AppDatabase db;
  late QuestionRepository repo;

  setUp(() {
    db = AppDatabase(NativeDatabase.memory());
    repo = QuestionRepository(db);
  });

  tearDown(() async {
    await db.close();
  });

  test('retiring a dropped pack keeps questions a live pack shares', () async {
    final shared = jsonDecode(testPackJson) as Map<String, Object?>;
    final packA = jsonEncode(shared);
    final packB = jsonEncode(<String, Object?>{
      ...shared,
      'pack_id': 'other_v1',
    });
    await QuestionPackLoader(
      repository: repo,
      bundle: _MapBundle(<String, String>{'a.json': packA, 'b.json': packB}),
      assetPaths: const <String>['a.json', 'b.json'],
    ).load();
    expect(await repo.countQuestions(), 2);

    // Only pack b is bundled now: pack a's ledger rows retire, but every
    // question it listed is still shared by b and must survive.
    await QuestionPackLoader(
      repository: repo,
      bundle: _MapBundle(<String, String>{'b.json': packB}),
      assetPaths: const <String>['b.json'],
    ).load();
    expect(await repo.countQuestions(), 2);
  });

  test('an imported pack is kept by the bundled reconciliation', () async {
    final settings = SettingsRepository(db);
    final loader = QuestionPackLoader(
      repository: repo,
      bundle: _MapBundle(<String, String>{'bundled.json': testPackJson}),
      assetPaths: const <String>['bundled.json'],
      settings: settings,
    );
    await loader.load();
    expect(await repo.countQuestions(), 2);

    final imported = jsonDecode(testPackJson) as Map<String, Object?>;
    final questions = imported['questions'] as List<Object?>;
    (questions.first as Map<String, Object?>)['id'] = 't_file_mcq_1';
    final raw = jsonEncode(imported);
    await loader.loadFile(packId: 'picked.json', raw: raw);
    expect(await repo.countQuestions(), 3);
    expect(await repo.isPackRecorded('file:picked.json'), isTrue);

    // The next bundled load retires every ledger pack not in the asset
    // list - the imported one must survive.
    await loader.load();
    expect(await repo.countQuestions(), 3);

    // Re-importing under the same id with less content reconciles the
    // dropped question away.
    imported['questions'] = <Object?>[questions[1]];
    await loader.loadFile(packId: 'picked.json', raw: jsonEncode(imported));
    expect(await repo.countQuestions(), 2);
  });

  test('a pack dropped from the bundle is retired from the bank', () async {
    await QuestionPackLoader(repository: repo, bundle: FakePackBundle()).load();
    expect(await repo.countQuestions(), 2);

    // The pack is no longer in the asset list: its ledger rows and its
    // questions must not survive (r98/r99 panel).
    await QuestionPackLoader(
      repository: repo,
      bundle: FakePackBundle(),
      assetPaths: const <String>[],
    ).load();
    expect(await repo.countQuestions(), 0);
  });

  test('load inserts valid entries and reports invalid ones', () async {
    final loader = QuestionPackLoader(
      repository: repo,
      bundle: FakePackBundle(),
    );
    final result = await loader.load();
    expect(result.inserted, 2);
    expect(result.errors.keys, ['assets/question_bank/seed_questions.json#2']);
    expect(await repo.countQuestions(), 2);

    final mcq = await repo.getQuestion('t_phy_mcq_1');
    expect(mcq, isNotNull);
    expect(mcq!.type, 'MCQ_SINGLE');
    expect(mcq.subject, 'PHYSICS');
    expect(mcq.randomKey, isNot(0));
  });

  test('the named format is stored with the question', () async {
    final named = testPackJson.replaceFirst(
      '"type": "MCQ_SINGLE"',
      '"type": "MCQ_SINGLE", "formatCode": "ASSERTION_REASON"',
    );
    await QuestionPackLoader(
      repository: repo,
      bundle: FakePackBundle(content: named),
    ).load();
    final mcq = await repo.getQuestion('t_phy_mcq_1');
    expect(mcq!.formatCode, 'ASSERTION_REASON');
  });

  test(
    'an unchanged pack is not re-upserted when a stamp store is given',
    () async {
      final settings = SettingsRepository(db);
      final loader = QuestionPackLoader(
        repository: repo,
        bundle: FakePackBundle(),
        settings: settings,
      );

      expect((await loader.load()).inserted, 2);

      // Same content: the seed pack is skipped, so nothing is inserted.
      expect((await loader.load()).inserted, 0);

      // A restored backup carries the stamp while the bank is rebuilt from
      // assets: an empty bank must never be skipped.
      await db.delete(db.questions).go();
      expect((await loader.load()).inserted, 2);

      // A stamp without ledger rows (an interrupted v12 backfill) must not
      // skip: the pack's questions may be gone from the bank (r100 panel).
      await db.delete(db.packQuestions).go();
      expect((await loader.load()).inserted, 2);

      // A changed pack body is loaded again.
      final changed = QuestionPackLoader(
        repository: repo,
        bundle: FakePackBundle(
          content: testPackJson.replaceAll('newton', 'joule'),
        ),
        settings: settings,
      );
      expect((await changed.load()).inserted, 2);
    },
  );

  test('ensure loads only when the bank is empty', () async {
    final loader = QuestionPackLoader(
      repository: repo,
      bundle: FakePackBundle(),
    );
    final first = await ensureBundledQuestionsLoaded(repo, loader: loader);
    expect(first, isNotNull);
    expect(first!.inserted, 2);
    // Idempotent guard: nothing is re-read once rows are served.
    final second = await ensureBundledQuestionsLoaded(repo, loader: loader);
    expect(second, isNull);
    expect(await repo.countQuestions(), 2);
  });

  test('a missing pack asset is reported per pack, not thrown', () async {
    final loader = QuestionPackLoader(
      repository: repo,
      bundle: FakePackBundle(),
    );
    final result = await loader.load();
    expect(result.inserted, 2);
    // Only the seed pack is served in this test: every other default pack is
    // recorded as unreadable, and the seed still loads.
    expect(
      result.packErrors.keys,
      isNot(contains('assets/question_bank/seed_questions.json')),
    );
    expect(result.packErrors, isNotEmpty);
    expect(await repo.countQuestions(), 2);
  });

  test('a question removed from a pack is retired from the bank', () async {
    // A valid-only pack: reconciliation never runs on a pack with parse
    // errors (a broken asset must not retire what it could not read).
    final pack = {
      'pack_id': 'retire_v1',
      'version': 1,
      'questions': [
        for (final id in <String>['keep_1', 'drop_1'])
          {
            'id': id,
            'exam': 'JEE_MAIN',
            'examMask': 1,
            'subject': 'PHYSICS',
            'chapterId': 'P-11-02',
            'type': 'MCQ_SINGLE',
            'difficulty': 2,
            'stemJson': {'text': 'Stem $id'},
            'optionsJson': [
              {'key': 'A', 'text': 'a'},
              {'key': 'B', 'text': 'b'},
              {'key': 'C', 'text': 'c'},
              {'key': 'D', 'text': 'd'},
            ],
            'answerJson': {'correct': 'A'},
          },
      ],
    };
    String encode(List<String> ids) {
      final copy = Map<String, Object?>.from(pack);
      copy['questions'] = [
        for (final q in pack['questions']! as List<Map<String, Object>>)
          if (ids.contains(q['id'])) q,
      ];
      return jsonEncode(copy);
    }

    final settings = SettingsRepository(db);
    QuestionPackLoader loaderFor(String content) => QuestionPackLoader(
      repository: repo,
      assetPaths: const ['assets/question_bank/seed_questions.json'],
      bundle: FakePackBundle(content: content),
      settings: settings,
    );

    expect(
      (await loaderFor(encode(<String>['keep_1', 'drop_1'])).load()).inserted,
      2,
    );
    expect(await repo.countQuestions(), 2);

    // The next version of the pack drops one id: it must leave the bank,
    // or it would be sampled forever behind the new stamp.
    expect((await loaderFor(encode(<String>['keep_1'])).load()).inserted, 1);
    expect(await repo.getQuestion('drop_1'), isNull);
    expect(await repo.getQuestion('keep_1'), isNotNull);
  });

  test('a question still held by another pack survives a removal', () async {
    const shared = {
      'pack_id': 'shared_v1',
      'version': 1,
      'questions': [
        {
          'id': 'shared_1',
          'exam': 'JEE_MAIN',
          'examMask': 1,
          'subject': 'PHYSICS',
          'chapterId': 'P-11-02',
          'type': 'MCQ_SINGLE',
          'difficulty': 2,
          'stemJson': {'text': 'Shared'},
          'optionsJson': [
            {'key': 'A', 'text': 'a'},
            {'key': 'B', 'text': 'b'},
            {'key': 'C', 'text': 'c'},
            {'key': 'D', 'text': 'd'},
          ],
          'answerJson': {'correct': 'A'},
        },
      ],
    };
    final settings = SettingsRepository(db);
    QuestionPackLoader pair(String a, String b) => QuestionPackLoader(
      repository: repo,
      assetPaths: const ['assets/a.json', 'assets/b.json'],
      bundle: _MapBundle({'assets/a.json': a, 'assets/b.json': b}),
      settings: settings,
    );
    expect(
      (await pair(jsonEncode(shared), jsonEncode(shared)).load()).inserted,
      2,
    );
    // Pack a drops it; pack b still lists it: the row stays.
    final empty = jsonEncode({...shared, 'questions': <Object>[]});
    await pair(empty, jsonEncode(shared)).load();
    expect(await repo.getQuestion('shared_1'), isNotNull);
    // Pack b drops it too: now it is gone.
    await pair(empty, empty).load();
    expect(await repo.getQuestion('shared_1'), isNull);
  });

  test('reload is idempotent (upsert, no duplicates)', () async {
    final loader = QuestionPackLoader(
      repository: repo,
      bundle: FakePackBundle(),
    );
    await loader.load();
    await loader.load();
    expect(await repo.countQuestions(), 2);
  });
}
