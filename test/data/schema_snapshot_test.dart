// The schema shape is a compatibility contract with every installed version.
//
// A migration must reach the current shape from every older one, so an
// accidental rename, drop, type, nullability or default change here fails
// loudly and forces a deliberate version bump plus a migration step. The
// indexes have their own guard in schema_indexes_test.dart.
//
// The shape is PRAGMA table_info per table ('type:notnull:default:pk'), the
// same data migration_test compares between a migrated and a fresh database:
// column names alone let a TEXT->INTEGER or NOT NULL->nullable change through
// (r106 critic). Regenerate with `dart run tool/print_schema_shape.dart`.

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:study_companion/data/db/app_database.dart';

/// Bump together with `schemaVersion` and a migration step.
const int _version = 19;

const Map<String, Map<String, String>> _columnShape = {
  'attempts': <String, String>{
    'id': 'INTEGER:1:null:1',
    'exam_config': 'TEXT:1:null:0',
    'source_label': 'TEXT:1:null:0',
    'sitting_label': 'TEXT:1:null:0',
    'kind': 'TEXT:1:null:0',
    'duration_min': 'INTEGER:1:null:0',
    'window_min': 'INTEGER:0:null:0',
    'started_at': 'INTEGER:1:null:0',
    'finished_at': 'INTEGER:0:null:0',
    'raw_score': 'REAL:0:null:0',
    'max_score': 'REAL:1:null:0',
    'results_json': 'TEXT:0:null:0',
    'summary_json': 'TEXT:0:null:0',
    'created_at': 'INTEGER:1:null:0',
  },
  'cards': <String, String>{
    'id': 'INTEGER:1:null:1',
    'syllabus_item_id': 'TEXT:0:null:0',
    'front': 'TEXT:1:null:0',
    'back': 'TEXT:1:null:0',
    'card_type': 'TEXT:1:null:0',
    'cause': 'TEXT:0:null:0',
    'source_attempt_id': 'INTEGER:0:null:0',
    'image_path': 'TEXT:0:null:0',
    'tags_json': 'TEXT:1:\'[]\':0',
    'stability': 'REAL:0:null:0',
    'difficulty': 'REAL:0:null:0',
    'due_at': 'INTEGER:0:null:0',
    'phase': 'TEXT:1:\'newCard\':0',
    'step': 'INTEGER:1:0:0',
    'scheduled_days': 'INTEGER:1:0:0',
    'reps': 'INTEGER:1:0:0',
    'lapses': 'INTEGER:1:0:0',
    'last_review': 'INTEGER:0:null:0',
    'algorithm_version': 'TEXT:1:\'FSRS-6\':0',
    'created_at': 'INTEGER:1:null:0',
    'updated_at': 'INTEGER:1:null:0',
  },
  'entitlement': <String, String>{
    'id': 'INTEGER:1:null:1',
    'premium_enabled': 'INTEGER:1:0:0',
    'one_time_unlock_owned': 'INTEGER:1:0:0',
    'first_install_at': 'INTEGER:1:null:0',
    'cohort_flag': 'TEXT:1:\'v1.0\':0',
    'updated_at': 'INTEGER:1:null:0',
  },
  'pack_questions': <String, String>{
    'pack_id': 'TEXT:1:null:1',
    'question_id': 'TEXT:1:null:2',
  },
  'progress': <String, String>{
    'syllabus_item_id': 'TEXT:1:null:1',
    'stage_index': 'INTEGER:1:0:0',
    'updated_at': 'INTEGER:1:null:0',
  },
  'question_attempts': <String, String>{
    'id': 'INTEGER:1:null:1',
    'session_id': 'TEXT:0:null:0',
    'question_id': 'TEXT:1:null:0',
    'subject': 'TEXT:1:null:0',
    'chapter_id': 'TEXT:1:null:0',
    'topic_id': 'TEXT:0:null:0',
    'concept_id': 'TEXT:0:null:0',
    'type': 'TEXT:1:null:0',
    'difficulty': 'INTEGER:1:null:0',
    'user_answer_json': 'TEXT:0:null:0',
    'correct': 'INTEGER:1:null:0',
    'score': 'REAL:1:1.0:0',
    'partial_credit': 'INTEGER:1:0:0',
    'time_spent_ms': 'INTEGER:1:0:0',
    'mode': 'TEXT:1:\'practice\':0',
    'exam': 'TEXT:0:null:0',
    'error_tag': 'TEXT:0:null:0',
    'created_at': 'INTEGER:1:null:0',
  },
  'questions': <String, String>{
    'id': 'TEXT:1:null:1',
    'exam': 'TEXT:1:null:0',
    'exam_mask': 'INTEGER:1:0:0',
    'subject': 'TEXT:1:null:0',
    'chapter_id': 'TEXT:1:null:0',
    'topic_id': 'TEXT:0:null:0',
    'concept_id': 'TEXT:0:null:0',
    'type': 'TEXT:1:null:0',
    'format_code': 'TEXT:0:null:0',
    'difficulty': 'INTEGER:1:null:0',
    'stem_json': 'TEXT:1:null:0',
    'options_json': 'TEXT:0:null:0',
    'answer_json': 'TEXT:1:null:0',
    'solution_json': 'TEXT:0:null:0',
    'explanation': 'TEXT:0:null:0',
    'tags_json': 'TEXT:1:\'[]\':0',
    'source': 'TEXT:1:\'original\':0',
    'is_parametric': 'INTEGER:1:0:0',
    'template_id': 'TEXT:0:null:0',
    'parent_id': 'TEXT:0:null:0',
    'status': 'TEXT:1:\'published\':0',
    'version': 'INTEGER:1:1:0',
    'canonical_hash': 'TEXT:0:null:0',
    'random_key': 'INTEGER:1:0:0',
    'created_at': 'INTEGER:1:null:0',
  },
  'reviews': <String, String>{
    'id': 'INTEGER:1:null:1',
    'card_id': 'INTEGER:1:null:0',
    'reviewed_at': 'INTEGER:1:null:0',
    'rating': 'INTEGER:1:null:0',
    'elapsed_days': 'INTEGER:1:null:0',
    'scheduled_days_before': 'INTEGER:1:null:0',
    'stability_after': 'REAL:1:null:0',
    'difficulty_after': 'REAL:1:null:0',
    'state_after': 'TEXT:1:null:0',
  },
  'settings': <String, String>{
    'key': 'TEXT:1:null:1',
    'value_json': 'TEXT:1:null:0',
    'updated_at': 'INTEGER:1:null:0',
  },
  'test_sessions': <String, String>{
    'id': 'TEXT:1:null:1',
    'mode': 'TEXT:1:null:0',
    'exam': 'TEXT:1:null:0',
    'pattern_id': 'TEXT:0:null:0',
    'config_json': 'TEXT:1:\'{}\':0',
    'question_ids_json': 'TEXT:1:\'[]\':0',
    'state': 'TEXT:1:\'created\':0',
    'created_at': 'INTEGER:1:null:0',
    'started_at': 'INTEGER:0:null:0',
    'submitted_at': 'INTEGER:0:null:0',
    'score_raw': 'REAL:0:null:0',
    'score_max': 'REAL:0:null:0',
  },
  'topic_stats': <String, String>{
    'topic_id': 'TEXT:1:null:1',
    'mastery': 'REAL:1:0.0:0',
    'confidence': 'REAL:1:0.0:0',
    'attempts_count': 'INTEGER:1:0:0',
    'correct_count': 'INTEGER:1:0:0',
    'streak_correct': 'INTEGER:1:0:0',
    'streak_wrong': 'INTEGER:1:0:0',
    'avg_time_ms': 'INTEGER:1:0:0',
    'last_seen_at': 'INTEGER:0:null:0',
    'last_correct_at': 'INTEGER:0:null:0',
    'score_cache': 'REAL:1:0.0:0',
    'updated_at': 'INTEGER:1:null:0',
  },
};

void main() {
  test('the schema matches the recorded shape', () async {
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    expect(db.schemaVersion, _version);
    final actual = <String, Map<String, String>>{};
    for (final table in db.allTables) {
      final name = table.actualTableName;
      final columns = await db.customSelect('PRAGMA table_info($name)').get();
      actual[name] = <String, String>{
        for (final column in columns)
          column.data['name'] as String:
              '${column.data['type']}:${column.data['notnull']}:'
              '${column.data['dflt_value']}:${column.data['pk']}',
      };
    }
    expect(actual, _columnShape);
  });
}
