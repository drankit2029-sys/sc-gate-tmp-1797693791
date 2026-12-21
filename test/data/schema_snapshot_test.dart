// The schema shape is a compatibility contract with every installed version.
//
// A migration must reach the current shape from every older one, so an
// accidental rename, drop or type change here fails loudly and forces a
// deliberate version bump plus a migration step. The indexes have their own
// guard in schema_indexes_test.dart; this pins the tables and columns.

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:study_companion/data/db/app_database.dart';

/// Bump together with `schemaVersion` and a migration step.
const int _version = 16;

/// Table -> sorted SQL column names.
const Map<String, List<String>> _shape = {
  'attempts': <String>[
    'created_at',
    'duration_min',
    'exam_config',
    'finished_at',
    'id',
    'kind',
    'max_score',
    'raw_score',
    'results_json',
    'sitting_label',
    'source_label',
    'started_at',
    'summary_json',
    'window_min',
  ],
  'cards': <String>[
    'algorithm_version',
    'back',
    'card_type',
    'cause',
    'created_at',
    'difficulty',
    'due_at',
    'front',
    'id',
    'image_path',
    'lapses',
    'last_review',
    'phase',
    'reps',
    'scheduled_days',
    'source_attempt_id',
    'stability',
    'step',
    'syllabus_item_id',
    'tags_json',
    'updated_at',
  ],
  'entitlement': <String>[
    'cohort_flag',
    'first_install_at',
    'id',
    'one_time_unlock_owned',
    'premium_enabled',
    'updated_at',
  ],
  'pack_questions': <String>['pack_id', 'question_id'],
  'progress': <String>['stage_index', 'syllabus_item_id', 'updated_at'],
  'question_attempts': <String>[
    'chapter_id',
    'concept_id',
    'correct',
    'created_at',
    'difficulty',
    'error_tag',
    'exam',
    'id',
    'mode',
    'partial_credit',
    'question_id',
    'score',
    'session_id',
    'subject',
    'time_spent_ms',
    'topic_id',
    'type',
    'user_answer_json',
  ],
  'questions': <String>[
    'answer_json',
    'canonical_hash',
    'chapter_id',
    'concept_id',
    'created_at',
    'difficulty',
    'exam',
    'exam_mask',
    'explanation',
    'format_code',
    'id',
    'is_parametric',
    'options_json',
    'parent_id',
    'random_key',
    'solution_json',
    'source',
    'status',
    'stem_json',
    'subject',
    'tags_json',
    'template_id',
    'topic_id',
    'type',
    'version',
  ],
  'reviews': <String>[
    'card_id',
    'difficulty_after',
    'elapsed_days',
    'id',
    'rating',
    'reviewed_at',
    'scheduled_days_before',
    'stability_after',
    'state_after',
  ],
  'settings': <String>['key', 'updated_at', 'value_json'],
  'test_sessions': <String>[
    'config_json',
    'created_at',
    'exam',
    'id',
    'mode',
    'pattern_id',
    'question_ids_json',
    'score_max',
    'score_raw',
    'started_at',
    'state',
    'submitted_at',
  ],
  'topic_stats': <String>[
    'attempts_count',
    'avg_time_ms',
    'confidence',
    'correct_count',
    'last_correct_at',
    'last_seen_at',
    'mastery',
    'score_cache',
    'streak_correct',
    'streak_wrong',
    'topic_id',
    'updated_at',
  ],
};

void main() {
  test('the schema matches the recorded shape', () async {
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    expect(db.schemaVersion, _version);
    final actual = <String, List<String>>{
      for (final table in db.allTables)
        table.actualTableName:
            table.$columns.map((column) => column.name).toList()..sort(),
    };
    expect(actual, _shape);
  });
}
