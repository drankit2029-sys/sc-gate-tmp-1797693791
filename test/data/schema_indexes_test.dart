// The hot-query indexes exist on fresh and reopened databases.

import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:study_companion/data/db/app_database.dart';

const Set<String> _expected = {
  'idx_cards_due_at',
  'idx_cards_syllabus',
  // v14: the attempt link and the image sweep look up cards by these.
  'idx_cards_source_attempt',
  'idx_cards_image_path',
  'idx_reviews_card',
  'idx_attempts_created',
  'idx_question_attempts_question',
  'idx_question_attempts_chapter',
  'idx_question_attempts_session',
  'idx_questions_status_chapter',
  // v5: sampling and the hot order columns.
  'idx_questions_random_key',
  // v7: sampling and subject chips filter by subject/exam.
  'idx_questions_status_subject',
  'idx_questions_status_exam',
  // v8: the sampler's covering index (status, random_key, id).
  'idx_questions_status_random_key_id',
  // v9: the new-card allowance groups reviews by card.
  'idx_reviews_card_reviewed',
  'idx_cards_created_at',
  'idx_reviews_reviewed_at',
  'idx_question_attempts_created',
  'idx_attempts_finished_at',
  // v11: covering indexes for the topic/type/difficulty chips, the exam
  // mask filter and attempt history by start time.
  'idx_questions_status_topic',
  'idx_questions_status_type',
  'idx_questions_status_difficulty',
  'idx_questions_status_exam_mask',
  'idx_attempts_started_at',
  // v12: the pack ledger's reverse lookup.
  'idx_pack_questions_question',
  // v13: covering indexes for combined filters.
  'idx_questions_status_subject_chapter',
  'idx_questions_status_chapter_topic',
  'idx_questions_status_subject_exam',
  'idx_questions_status_exam_type',
  // v16: the subject/type tally's covering index (r100 panel).
  'idx_questions_status_subject_type',
  // v19: the new-card queue and the dashboard cause tally.
  'idx_cards_new_queue',
  'idx_cards_cause',
};

/// The columns each hot index actually covers.
///
/// A name-only check stays green when an index is recreated over the wrong
/// columns - the v9 -> v10 step exists solely to add `id` to two of these,
/// and reverting it must fail a test (r94 panel).
const Map<String, List<String>> _expectedColumns = {
  'idx_cards_new_queue': ['due_at', 'created_at'],
  'idx_cards_cause': ['cause'],
  'idx_questions_status_subject': ['status', 'subject', 'random_key', 'id'],
  'idx_questions_status_exam': ['status', 'exam', 'random_key', 'id'],
  'idx_questions_status_random_key_id': ['status', 'random_key', 'id'],
  'idx_questions_status_topic': ['status', 'topic_id', 'random_key', 'id'],
  'idx_questions_status_type': ['status', 'type', 'random_key', 'id'],
  'idx_questions_status_difficulty': [
    'status',
    'difficulty',
    'random_key',
    'id',
  ],
  'idx_questions_status_exam_mask': ['status', 'exam_mask', 'random_key', 'id'],
  'idx_questions_status_subject_type': ['status', 'subject', 'type'],
  'idx_reviews_card_reviewed': ['card_id', 'reviewed_at'],
};

Future<List<String>> _indexColumns(AppDatabase db, String index) async {
  final rows = await db.customSelect('PRAGMA index_info($index)').get();
  return [for (final row in rows) row.data['name'] as String];
}

Future<Set<String>> _indexNames(AppDatabase db) async {
  final rows = await db
      .customSelect(
        "SELECT name FROM sqlite_master WHERE type = 'index' "
        "AND name LIKE 'idx_%'",
      )
      .get();
  return rows.map((row) => row.read<String>('name')).toSet();
}

void main() {
  test('a fresh database carries every hot-query index', () async {
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    expect(await _indexNames(db), _expected);
  });

  test('the hot indexes cover the columns the query plans rely on', () async {
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    for (final entry in _expectedColumns.entries) {
      expect(
        await _indexColumns(db, entry.key),
        entry.value,
        reason: entry.key,
      );
    }
  });

  test('v9 -> v10 recreates the subject/exam indexes with id', () async {
    final dir = Directory.systemTemp.createTempSync('schema_v9_');
    addTearDown(() => dir.deleteSync(recursive: true));
    final file = File('${dir.path}/db.sqlite');

    final seeded = AppDatabase(NativeDatabase(file));
    await seeded.customSelect('SELECT 1').get();
    // The v9 shapes: the same indexes without the trailing id.
    await seeded.customStatement(
      'DROP INDEX IF EXISTS idx_questions_status_subject',
    );
    await seeded.customStatement(
      'DROP INDEX IF EXISTS idx_questions_status_exam',
    );
    await seeded.customStatement(
      'CREATE INDEX idx_questions_status_subject '
      'ON questions (status, subject, random_key)',
    );
    await seeded.customStatement(
      'CREATE INDEX idx_questions_status_exam '
      'ON questions (status, exam, random_key)',
    );
    await seeded.customStatement('PRAGMA user_version = 9');
    await seeded.close();

    final upgraded = AppDatabase(NativeDatabase(file));
    addTearDown(upgraded.close);
    expect(await _indexColumns(upgraded, 'idx_questions_status_subject'), [
      'status',
      'subject',
      'random_key',
      'id',
    ]);
    expect(await _indexColumns(upgraded, 'idx_questions_status_exam'), [
      'status',
      'exam',
      'random_key',
      'id',
    ]);
  });

  test('reopening an indexed database does not duplicate anything', () async {
    final dir = Directory.systemTemp.createTempSync('schema_idx_');
    addTearDown(() => dir.deleteSync(recursive: true));
    final file = File('${dir.path}/db.sqlite');

    final first = AppDatabase(NativeDatabase(file));
    await first.customSelect('SELECT 1').get();
    await first.close();

    final second = AppDatabase(NativeDatabase(file));
    addTearDown(second.close);
    expect(await _indexNames(second), _expected);
  });
}
