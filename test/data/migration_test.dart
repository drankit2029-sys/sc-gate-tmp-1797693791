/// v1 -> v2 schema migration contract for [AppDatabase].
///
/// The v1 schema is written as raw SQL (the pre-v2 DDL implied by the
/// migration code: cards without the persisted FSRS scheduler columns and
/// reviews without `ON DELETE CASCADE`) instead of using drift's
/// `SchemaVerifier`. The verifier needs schema exports plus generated
/// migration code from `drift_dev schema generate`, and this checkout has no
/// exported schemas; a raw fixture exercises the real `onUpgrade` path without
/// adding generated files.
///
/// Native-only: uses a file-backed `NativeDatabase`, no platform channels.
library;

import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:study_companion/data/db/app_database.dart';

/// Every table's columns (type, nullability, default, pk) and every named
/// index's columns: the shape a migrated database must share with a fresh one.
///
/// Compared as data, not as CREATE statements: the incremental migration adds
/// columns with ALTER TABLE (appended at the end, different order from the
/// fresh DDL) but the resulting table must be equivalent column for column.
Future<Map<String, Object>> _schemaShape(AppDatabase db) async {
  final tables = await db
      .customSelect(
        "SELECT name FROM sqlite_master WHERE type = 'table' "
        "AND name NOT LIKE 'sqlite_%' ORDER BY name",
      )
      .get();
  final shape = <String, Object>{};
  for (final row in tables) {
    final table = row.data['name'] as String;
    final columns = await db.customSelect('PRAGMA table_info($table)').get();
    shape['table $table'] = <String, String>{
      for (final column in columns)
        column.data['name'] as String:
            '${column.data['type']}'
            ':${column.data['notnull']}'
            ':${column.data['dflt_value']}'
            ':${column.data['pk']}',
    };
    final indexes = await db.customSelect('PRAGMA index_list($table)').get();
    for (final index in indexes) {
      final name = index.data['name'] as String;
      if (name.startsWith('sqlite_autoindex')) continue;
      final columns = await db.customSelect('PRAGMA index_info($name)').get();
      shape['index $name'] = <String>[
        for (final column in columns) column.data['name'] as String,
      ];
    }
  }
  return shape;
}

/// Drift stores DateTime as Unix seconds in an INTEGER column on native.
int _seconds(DateTime value) =>
    value.toUtc().millisecondsSinceEpoch ~/ Duration.millisecondsPerSecond;

/// The v1 tables, matching the pre-v2 shapes in `AppDatabase.migration`.
///
/// Only cards and reviews changed in v2; the other tables are the v2 shape.
const List<String> _v1Ddl = <String>[
  '''
  CREATE TABLE cards (
    id INTEGER NOT NULL PRIMARY KEY AUTOINCREMENT,
    syllabus_item_id TEXT,
    front TEXT NOT NULL,
    back TEXT NOT NULL,
    card_type TEXT NOT NULL,
    cause TEXT,
    source_attempt_id INTEGER,
    image_path TEXT,
    tags_json TEXT NOT NULL DEFAULT '[]',
    stability REAL,
    difficulty REAL,
    due_at INTEGER,
    algorithm_version TEXT NOT NULL DEFAULT 'FSRS-6',
    created_at INTEGER NOT NULL,
    updated_at INTEGER NOT NULL
  )
  ''',
  '''
  CREATE TABLE reviews (
    id INTEGER NOT NULL PRIMARY KEY AUTOINCREMENT,
    card_id INTEGER NOT NULL REFERENCES cards (id),
    reviewed_at INTEGER NOT NULL,
    rating INTEGER NOT NULL,
    elapsed_days INTEGER NOT NULL,
    scheduled_days_before INTEGER NOT NULL,
    stability_after REAL NOT NULL,
    difficulty_after REAL NOT NULL,
    state_after TEXT NOT NULL
  )
  ''',
  '''
  CREATE TABLE progress (
    syllabus_item_id TEXT NOT NULL,
    stage_index INTEGER NOT NULL DEFAULT 0,
    updated_at INTEGER NOT NULL,
    PRIMARY KEY (syllabus_item_id)
  )
  ''',
  '''
  CREATE TABLE attempts (
    id INTEGER NOT NULL PRIMARY KEY AUTOINCREMENT,
    exam_config TEXT NOT NULL,
    source_label TEXT NOT NULL,
    sitting_label TEXT NOT NULL,
    kind TEXT NOT NULL,
    duration_min INTEGER NOT NULL,
    window_min INTEGER,
    started_at INTEGER NOT NULL,
    finished_at INTEGER,
    raw_score REAL,
    max_score REAL NOT NULL,
    results_json TEXT,
    summary_json TEXT,
    created_at INTEGER NOT NULL
  )
  ''',
  '''
  CREATE TABLE settings (
    key TEXT NOT NULL,
    value_json TEXT NOT NULL,
    updated_at INTEGER NOT NULL,
    PRIMARY KEY (key)
  )
  ''',
  '''
  CREATE TABLE entitlement (
    id INTEGER NOT NULL,
    premium_enabled INTEGER NOT NULL DEFAULT 0,
    one_time_unlock_owned INTEGER NOT NULL DEFAULT 0,
    first_install_at INTEGER NOT NULL,
    cohort_flag TEXT NOT NULL DEFAULT 'v1.0',
    updated_at INTEGER NOT NULL,
    PRIMARY KEY (id)
  )
  ''',
];

final DateTime _createdAt = DateTime.utc(2026, 1, 2, 3, 4, 5);
final DateTime _dueAt = DateTime.utc(2026, 2, 3, 4, 5, 6);
final DateTime _firstInstallAt = DateTime.utc(2025, 12, 1);

/// Writes a v1-shaped database with one card, one review and one entitlement
/// row to [dir], then returns the file. The fixture is created by opening a
/// real [AppDatabase] (to get an executor), replacing its schema with the
/// hand-written v1 DDL and resetting `user_version` to 1.
Future<File> _writeV1Database(
  Directory dir, {
  List<String> preAppliedCardColumns = const <String>[],
  String reviewStateAfter = 'review',
  int reviewRating = 3,
  String cardType = 'mistake',
  String name = 'v1.sqlite',
}) async {
  final file = File('${dir.path}/$name');
  final db = AppDatabase(NativeDatabase(file));
  try {
    // Materialise the file; onCreate runs at the current schemaVersion.
    // (This fixture then rewinds it to look like a v1 database.)
    await db.customSelect('SELECT 1').get();

    await db.customStatement('PRAGMA foreign_keys = OFF');
    // Every table, not a hand-kept six: the leftovers from later versions
    // (questions, question_attempts, test_sessions, topic_stats,
    // pack_questions and their indexes) made the shape comparison pass even
    // if a migration block were deleted (r98 panel).
    final tables = await db
        .customSelect(
          "SELECT name FROM sqlite_master WHERE type = 'table' "
          "AND name NOT LIKE 'sqlite_%'",
        )
        .get();
    for (final row in tables) {
      await db.customStatement(
        'DROP TABLE IF EXISTS ${row.read<String>('name')}',
      );
    }
    for (final ddl in _v1Ddl) {
      await db.customStatement(ddl);
    }

    await db.customStatement(
      'INSERT INTO cards (id, syllabus_item_id, front, back, card_type, '
      'cause, image_path, stability, difficulty, due_at, created_at, '
      'updated_at) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)',
      <Object?>[
        1,
        'neet-phy-1',
        'v1 front',
        'v1 back',
        cardType,
        'A',
        '/old/device/mistake.png',
        3.5,
        4.25,
        _seconds(_dueAt),
        _seconds(_createdAt),
        _seconds(_createdAt),
      ],
    );
    await db.customStatement(
      'INSERT INTO reviews (id, card_id, reviewed_at, rating, elapsed_days, '
      'scheduled_days_before, stability_after, difficulty_after, state_after) '
      'VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)',
      <Object?>[
        1,
        1,
        _seconds(_createdAt),
        reviewRating,
        2,
        4,
        3.5,
        4.25,
        reviewStateAfter,
      ],
    );
    await db.customStatement(
      'INSERT INTO entitlement (id, premium_enabled, one_time_unlock_owned, '
      'first_install_at, cohort_flag, updated_at) '
      'VALUES (?, ?, ?, ?, ?, ?)',
      <Object?>[
        1,
        0,
        0,
        _seconds(_firstInstallAt),
        'v1.0',
        _seconds(_createdAt),
      ],
    );

    // Simulates an interrupted v2 migration: these columns are already on
    // the v1 table, but the schema version is still 1.
    for (final column in preAppliedCardColumns) {
      await db.customStatement('ALTER TABLE cards ADD COLUMN $column');
    }

    // This is what makes the next open run onUpgrade(1 -> 2).
    await db.customStatement('PRAGMA user_version = 1');

    final foreignKeys = await db
        .customSelect('PRAGMA foreign_key_list(reviews)')
        .get();
    expect(
      foreignKeys.single.data['on_delete'],
      'NO ACTION',
      reason: 'the v1 fixture must not already have the cascade',
    );
  } finally {
    await db.close();
  }
  return file;
}

void main() {
  late Directory tempDir;

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp(
      'study_companion_migration_',
    );
  });

  tearDown(() async {
    if (tempDir.existsSync()) {
      await tempDir.delete(recursive: true);
    }
  });

  test(
    'a v1 review with an out-of-range rating is clamped, then checked',
    () async {
      final file = await _writeV1Database(tempDir, reviewRating: 9);
      final db = AppDatabase(NativeDatabase(file));
      addTearDown(db.close);

      // The v17 rebuild clamped the legacy row instead of aborting...
      expect((await db.select(db.reviews).get()).single.rating, 4);
      // ...and the CHECK now rejects a bad write.
      await expectLater(
        db
            .into(db.reviews)
            .insert(
              ReviewsCompanion.insert(
                cardId: 1,
                reviewedAt: _createdAt,
                rating: 5,
                elapsedDays: 1,
                scheduledDaysBefore: 1,
                stabilityAfter: 1,
                difficultyAfter: 1,
                stateAfter: 'review',
              ),
            ),
        throwsA(isA<Exception>()),
      );
    },
  );

  test('the v1 -> v2 backfill counts only post-graduation lapses', () async {
    // A lapse is Again AFTER graduation. v1 stored state_after as a JSON
    // snapshot (both spellings occur), and matching only the bare phase name
    // left every real v1 lapse uncounted (round-4 panel).
    const cases = <(int rating, String stateAfter, int lapses)>[
      (1, '{"phase":"relearning","step":0}', 1),
      (1, '{"phase": "relearning", "step": 0}', 1),
      (1, 'relearning', 1),
      (1, 'learning', 0), // Again while learning is not a lapse
      (3, 'relearning', 0), // not an Again at all
    ];
    for (var i = 0; i < cases.length; i++) {
      final (rating, stateAfter, expected) = cases[i];
      final file = await _writeV1Database(
        tempDir,
        name: 'lapse-$i.sqlite',
        reviewRating: rating,
        reviewStateAfter: stateAfter,
      );
      final db = AppDatabase(NativeDatabase(file));
      final card = await db.select(db.cards).getSingle();
      expect(card.lapses, expected, reason: 'case $i: $stateAfter');
      expect(card.reps, 1, reason: 'case $i');
      await db.close();
    }
  });

  test('a v1 card with an unknown type is mapped, then checked', () async {
    final file = await _writeV1Database(tempDir, cardType: 'bogus');
    final db = AppDatabase(NativeDatabase(file));
    addTearDown(db.close);

    // The v18 pre-pass mapped the legacy value instead of aborting the
    // migration...
    expect((await db.select(db.cards).getSingle()).cardType, 'custom');
    // ...and the CHECK now rejects a bad write.
    await expectLater(
      db
          .into(db.cards)
          .insert(
            CardsCompanion.insert(
              front: 'f',
              back: 'b',
              cardType: 'bogus',
              createdAt: _createdAt,
              updatedAt: _createdAt,
            ),
          ),
      throwsA(isA<Exception>()),
    );
  });

  test('v2 -> v3 adds the question bank tables and keeps old rows', () async {
    final file = File('${tempDir.path}/v2.sqlite');
    final seeded = AppDatabase(NativeDatabase(file));
    await seeded.customSelect('SELECT 1').get();
    // Give the file a v2 face: no v3 tables, version 2, one card and one
    // setting that must survive.
    for (final table in const [
      'question_attempts',
      'test_sessions',
      'topic_stats',
      'questions',
    ]) {
      await seeded.customStatement('DROP TABLE IF EXISTS $table');
    }
    await seeded
        .into(seeded.cards)
        .insert(
          CardsCompanion.insert(
            front: 'v2 front',
            back: 'v2 back',
            cardType: 'mistake',
            createdAt: _createdAt,
            updatedAt: _createdAt,
          ),
        );
    await seeded
        .into(seeded.settings)
        .insert(
          SettingsCompanion.insert(
            key: 'draft.1',
            valueJson: '{}',
            updatedAt: _createdAt,
          ),
        );
    await seeded.customStatement('PRAGMA user_version = 2');
    await seeded.close();

    final upgraded = AppDatabase(NativeDatabase(file));
    addTearDown(upgraded.close);

    // Old rows survived the upgrade...
    expect(await upgraded.select(upgraded.cards).get(), hasLength(1));
    expect(await upgraded.select(upgraded.settings).get(), hasLength(1));
    // ...and the v3 tables exist and are queryable (a missing createTable
    // would throw "no such table" right here).
    expect(await upgraded.select(upgraded.questions).get(), isEmpty);
    expect(await upgraded.select(upgraded.questionAttempts).get(), isEmpty);
    expect(await upgraded.select(upgraded.testSessions).get(), isEmpty);
    expect(await upgraded.select(upgraded.topicStats).get(), isEmpty);
    // ...and the v5 indexes were created on the upgraded file (the v4 step
    // ran for a v2 source, so the v5-only guard must not skip them).
    final indexes = await upgraded
        .customSelect(
          "SELECT name FROM sqlite_master WHERE type = 'index' "
          "AND name = 'idx_questions_random_key'",
        )
        .get();
    expect(indexes, hasLength(1));
  });

  test('v5 -> v6 adds the attempt score columns', () async {
    final file = File('${tempDir.path}/v5.sqlite');
    final seeded = AppDatabase(NativeDatabase(file));
    await seeded.customSelect('SELECT 1').get();
    // Pre-v6 rows: a right and a wrong answer, written while the columns
    // still exist.
    await seeded.customStatement(
      "INSERT INTO question_attempts (question_id, subject, chapter_id, "
      "type, difficulty, correct, created_at) VALUES "
      "('q1', 'PHYSICS', 'ch', 'MCQ_SINGLE', 2, 1, 0), "
      "('q2', 'PHYSICS', 'ch', 'MCQ_SINGLE', 2, 0, 0)",
    );
    // Give the file a v5 face: the two v6 columns absent, version 5. This is
    // exactly the shape of a database created before R3-18.
    await seeded.customStatement(
      'ALTER TABLE question_attempts DROP COLUMN score',
    );
    await seeded.customStatement(
      'ALTER TABLE question_attempts DROP COLUMN partial_credit',
    );
    await seeded.customStatement('PRAGMA user_version = 5');
    await seeded.close();

    final upgraded = AppDatabase(NativeDatabase(file));
    addTearDown(upgraded.close);

    final info = await upgraded
        .customSelect('PRAGMA table_info(question_attempts)')
        .get();
    final names = {for (final row in info) row.read<String>('name')};
    expect(names, containsAll(<String>['score', 'partial_credit']));
    // The read that failed without the columns now works, and the backfill
    // did not mark the wrong answer as fully right (the column default is 1
    // - r97 panel).
    final rows = await upgraded.select(upgraded.questionAttempts).get();
    final byQuestion = {for (final row in rows) row.questionId: row};
    expect(byQuestion['q1']!.score, 1);
    expect(byQuestion['q2']!.score, 0);
  });

  test('v14 -> v15 adds the questions format_code column', () async {
    // The guarded ALTER branch: the v1-chain fixture creates questions with
    // the current definition (column already present), so only a v14-shaped
    // file exercises the ADD COLUMN (round-4 panel).
    final file = File('${tempDir.path}/v14.sqlite');
    final seeded = AppDatabase(NativeDatabase(file));
    await seeded.customSelect('SELECT 1').get();
    await seeded.customStatement(
      'ALTER TABLE questions DROP COLUMN format_code',
    );
    await seeded.customStatement('PRAGMA user_version = 14');
    await seeded.close();

    final upgraded = AppDatabase(NativeDatabase(file));
    addTearDown(upgraded.close);

    final info = await upgraded
        .customSelect('PRAGMA table_info(questions)')
        .get();
    final names = {for (final row in info) row.read<String>('name')};
    expect(names, contains('format_code'));
  });

  test('v6 -> v7 adds the bank sampling indexes', () async {
    final file = File('${tempDir.path}/v6.sqlite');
    final seeded = AppDatabase(NativeDatabase(file));
    await seeded.customSelect('SELECT 1').get();
    // Give the file a v6 face: the v7 indexes dropped, version 6.
    await seeded.customStatement(
      'DROP INDEX IF EXISTS idx_questions_status_subject',
    );
    await seeded.customStatement(
      'DROP INDEX IF EXISTS idx_questions_status_exam',
    );
    await seeded.customStatement('PRAGMA user_version = 6');
    await seeded.close();

    final upgraded = AppDatabase(NativeDatabase(file));
    addTearDown(upgraded.close);

    final indexes = await upgraded
        .customSelect(
          "SELECT name FROM sqlite_master WHERE type = 'index' "
          "AND name IN ('idx_questions_status_subject', "
          "'idx_questions_status_exam')",
        )
        .get();
    expect(indexes, hasLength(2));
  });

  test('v7 -> v8 adds the sampler covering index', () async {
    final file = File('${tempDir.path}/v7.sqlite');
    final seeded = AppDatabase(NativeDatabase(file));
    await seeded.customSelect('SELECT 1').get();
    await seeded.customStatement(
      'DROP INDEX IF EXISTS idx_questions_status_random_key_id',
    );
    await seeded.customStatement('PRAGMA user_version = 7');
    await seeded.close();

    final upgraded = AppDatabase(NativeDatabase(file));
    addTearDown(upgraded.close);

    final indexes = await upgraded
        .customSelect(
          "SELECT name FROM sqlite_master WHERE type = 'index' "
          "AND name = 'idx_questions_status_random_key_id'",
        )
        .get();
    expect(indexes, hasLength(1));
  });

  for (final from in const [3, 4]) {
    test('v$from -> v6 also gets the attempt score columns', () async {
      // The v6 step is guarded by `from < 6`, not `from == 5`: a database
      // stopped at v3 or v4 must still receive score/partial_credit (the
      // v5-only guard silently skipped them and the first attempt read
      // failed with "no such column: score").
      final file = File('${tempDir.path}/v$from.sqlite');
      final seeded = AppDatabase(NativeDatabase(file));
      await seeded.customSelect('SELECT 1').get();
      await seeded.customStatement(
        'ALTER TABLE question_attempts DROP COLUMN score',
      );
      await seeded.customStatement(
        'ALTER TABLE question_attempts DROP COLUMN partial_credit',
      );
      await seeded.customStatement('PRAGMA user_version = $from');
      await seeded.close();

      final upgraded = AppDatabase(NativeDatabase(file));
      addTearDown(upgraded.close);

      final info = await upgraded
          .customSelect('PRAGMA table_info(question_attempts)')
          .get();
      final names = {for (final row in info) row.read<String>('name')};
      expect(names, containsAll(<String>['score', 'partial_credit']));
      expect(await upgraded.select(upgraded.questionAttempts).get(), isEmpty);
    });
  }

  test(
    'a migrated database has the same schema shape as a fresh one',
    () async {
      // The migration is incremental (ALTER/CREATE per version), so it can
      // drift from the fresh createAll schema without any row-level test
      // noticing - a missing index or column default would only show up as
      // slowness or a constraint difference in production (r94 panel).
      final fresh = AppDatabase(NativeDatabase.memory());
      addTearDown(fresh.close);
      final freshShape = await _schemaShape(fresh);

      final file = await _writeV1Database(tempDir);
      final migrated = AppDatabase.forFile(file);
      addTearDown(migrated.close);
      final migratedShape = await _schemaShape(migrated);

      expect(migratedShape.keys.toSet(), freshShape.keys.toSet());
      for (final key in freshShape.keys) {
        expect(migratedShape[key], freshShape[key], reason: key);
      }
    },
  );

  test('v1 -> v2 keeps rows, backfills the scheduler columns from the review '
      'and adds the review cascade', () async {
    final file = await _writeV1Database(tempDir);
    final db = AppDatabase.forFile(file);
    try {
      // The migration ran on open: v1 rows survive.
      final card = await db.select(db.cards).getSingle();
      expect(card.id, 1);
      expect(card.syllabusItemId, 'neet-phy-1');
      expect(card.front, 'v1 front');
      expect(card.back, 'v1 back');
      expect(card.cardType, 'mistake');
      expect(card.cause, 'A');
      expect(card.imagePath, '/old/device/mistake.png');
      expect(card.stability, 3.5);
      expect(card.difficulty, 4.25);
      expect(card.dueAt!.toUtc(), _dueAt);
      expect(card.algorithmVersion, 'FSRS-6');
      expect(card.createdAt.toUtc(), _createdAt);
      expect(card.updatedAt.toUtc(), _createdAt);

      // The v2 scheduler columns are backfilled from the existing review
      // instead of their SQL defaults: R is computed from lastReview, so a
      // null there would make the first post-upgrade review use R = 0.
      expect(card.phase, 'review');
      expect(card.step, 0);
      // The fallback is the interval the LAST review actually scheduled:
      // due date minus review date (32 days), not the review row's
      // scheduled_days_before (4), which describes the review before it.
      expect(card.scheduledDays, 32);
      expect(card.reps, 1);
      expect(card.lapses, 0);
      expect(card.lastReview!.toUtc(), _createdAt);

      final review = await db.select(db.reviews).getSingle();
      expect(review.id, 1);
      expect(review.cardId, 1);
      expect(review.rating, 3);
      expect(review.elapsedDays, 2);
      expect(review.scheduledDaysBefore, 4);
      expect(review.stabilityAfter, 3.5);
      expect(review.difficultyAfter, 4.25);
      expect(review.stateAfter, 'review');

      final entitlement = await db.select(db.entitlement).getSingle();
      expect(entitlement.id, 1);
      expect(entitlement.firstInstallAt.toUtc(), _firstInstallAt);
      expect(entitlement.cohortFlag, 'v1.0');

      // The recreated reviews table now cascades, and the copy left no
      // foreign-key violations behind.
      final foreignKeys = await db
          .customSelect('PRAGMA foreign_key_list(reviews)')
          .get();
      expect(foreignKeys.single.data['on_delete'], 'CASCADE');
      expect(await db.customSelect('PRAGMA foreign_key_check').get(), isEmpty);

      await (db.delete(db.cards)..where((t) => t.id.equals(1))).go();
      expect(await db.select(db.cards).get(), isEmpty);
      expect(
        await db.select(db.reviews).get(),
        isEmpty,
        reason: 'deleting a card must cascade its reviews after v2',
      );
    } finally {
      await db.close();
    }
  });

  test('a partially applied v1 -> v2 migration resumes instead of failing on a '
      'duplicate column', () async {
    // A kill between the raw ALTER statements leaves some v2 columns on a
    // table whose schema version is still 1.
    final file = await _writeV1Database(
      tempDir,
      preAppliedCardColumns: <String>[
        "phase TEXT NOT NULL DEFAULT 'newCard'",
        'step INTEGER NOT NULL DEFAULT 0',
      ],
    );
    final db = AppDatabase.forFile(file);
    try {
      final card = await db.select(db.cards).getSingle();
      expect(card.front, 'v1 front');
      // The pre-applied columns are re-derived from the review, not trusted.
      expect(card.phase, 'review');
      expect(card.step, 0);
      // The remaining v2 columns were added by the resumed migration; the
      // interval is due date minus review date (32 days), see the test above.
      expect(card.scheduledDays, 32);
      expect(card.reps, 1);
      expect(card.lapses, 0);
      expect(card.lastReview!.toUtc(), _createdAt);

      final foreignKeys = await db
          .customSelect('PRAGMA foreign_key_list(reviews)')
          .get();
      expect(foreignKeys.single.data['on_delete'], 'CASCADE');
    } finally {
      await db.close();
    }
  });

  test('v1 -> v2 replays the JSON review snapshot written by v1', () async {
    // v1's ReviewRepository stored a JSON snapshot, not the bare phase name.
    final file = await _writeV1Database(
      tempDir,
      reviewStateAfter:
          '{"phase":"relearning","step":1,"scheduledDays":7,'
          '"reps":5,"lapses":2}',
    );
    final db = AppDatabase.forFile(file);
    try {
      final card = await db.select(db.cards).getSingle();
      expect(card.phase, 'relearning');
      expect(card.step, 1);
      expect(card.scheduledDays, 7);
      expect(card.reps, 5);
      expect(card.lapses, 2);
      expect(card.lastReview!.toUtc(), _createdAt);
    } finally {
      await db.close();
    }
  });

  test('a database from a newer build is refused, not downgraded', () async {
    final file = File('${tempDir.path}/newer.sqlite');
    final seeded = AppDatabase(NativeDatabase(file));
    await seeded.customSelect('SELECT 1').get();
    await seeded.customStatement('PRAGMA user_version = 99');
    await seeded.close();

    final newer = AppDatabase(NativeDatabase(file));
    addTearDown(newer.close);
    // Without the guard drift would stamp the version back down and the
    // next upgrade would re-run applied steps (r101 panel).
    await expectLater(
      newer.customSelect('SELECT 1').get(),
      throwsA(isA<StateError>()),
    );
  });
}
