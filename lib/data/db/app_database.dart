/// Drift schema for Study Companion v2 (FEATURE_SET §5/§6/§8.1 M2).
///
/// Shared by every platform: this file deliberately imports no `dart:io` and
/// no `drift/native.dart`. The executor is supplied by the caller (tests use
/// `NativeDatabase.memory()`, `main.dart` uses `openAppDatabase()` from
/// `db_opener.dart`), which is what lets the same schema compile for Android,
/// iOS, desktop and the web. Web persistence honesty (Drift backend detection,
/// `persist()`/`persisted()`, the export-prompt trigger) lives in
/// `web_storage_status.dart` and `db_opener_web.dart` (FEATURE_SET §5.2).
library;

import 'dart:convert';

import 'package:drift/drift.dart';

import 'database_file.dart';

part 'app_database.g.dart';

/// Premium purchase SKU is built but **disabled in v1.0** (FEATURE_SET §6).
///
// Premium SKU and the v1.0 grandfather cohort stay disabled in v1.0.
// Enable only through the dated owner O2 trigger (FEATURE_SET §9-O2 / §6);
// never flip this in a feature branch. The entitlement columns exist so a
// future enablement needs no schema migration, and the cohort column below
// uses the 'v1.0' literal directly.

/// Vault cards: mistakes, formula cards, custom cards and memory-deck cards.
///
/// [cardType] is one of `mistake`, `formula`, `custom`, `memory`. [cause] uses
/// the Vault cause taxonomy `A`/`R`/`W`/`S`/`T` and is only meaningful for
/// mistakes.
/// FSRS fields ([stability], [difficulty], [dueAt] and the scheduler state
/// below) are null/default until first review. [phase] stores a
/// `CardPhase.name` value; [step] is the learning/relearning step index (0
/// outside learning-like phases).
@DataClassName('CardRow')
class Cards extends Table {
  IntColumn get id => integer().autoIncrement()();
  TextColumn get syllabusItemId => text().nullable()();
  TextColumn get front => text()();
  TextColumn get back => text()();
  TextColumn get cardType => text()();
  TextColumn get cause => text().nullable()();
  IntColumn get sourceAttemptId => integer().nullable()();
  TextColumn get imagePath => text().nullable()();
  TextColumn get tagsJson => text().withDefault(const Constant('[]'))();
  RealColumn get stability => real().nullable()();
  RealColumn get difficulty => real().nullable()();
  DateTimeColumn get dueAt => dateTime().nullable()();
  // Persisted FSRS scheduler state so a review chain can resume after a kill.
  // Literal 'newCard' mirrors CardPhase.newCard.name without importing core.
  TextColumn get phase => text().withDefault(const Constant('newCard'))();
  IntColumn get step => integer().withDefault(const Constant(0))();
  IntColumn get scheduledDays => integer().withDefault(const Constant(0))();
  IntColumn get reps => integer().withDefault(const Constant(0))();
  IntColumn get lapses => integer().withDefault(const Constant(0))();
  DateTimeColumn get lastReview => dateTime().nullable()();
  TextColumn get algorithmVersion =>
      text().withDefault(const Constant('FSRS-6'))();
  DateTimeColumn get createdAt => dateTime()();
  DateTimeColumn get updatedAt => dateTime()();

  // The vocabularies the app writes (CardPhase.name, the Vault card types):
  // a bad row would be silently misinterpreted by the scheduler or the UI
  // (r103 panel).
  @override
  List<String> get customConstraints => const <String>[
    "CHECK (card_type IN ('mistake', 'formula', 'custom', 'memory'))",
    "CHECK (phase IN ('newCard', 'learning', 'review', 'relearning'))",
  ];
}

/// One FSRS review event per row; [rating] is the grade 1 (again) .. 4 (easy).
///
/// [cardId] cascades on card deletion: deleting a card also deletes its review
/// history (the Vault delete promise in FEATURE_SET §6).
@DataClassName('ReviewRow')
class Reviews extends Table {
  IntColumn get id => integer().autoIncrement()();
  IntColumn get cardId =>
      integer().references(Cards, #id, onDelete: KeyAction.cascade)();
  DateTimeColumn get reviewedAt => dateTime()();
  IntColumn get rating => integer()();
  IntColumn get elapsedDays => integer()();
  IntColumn get scheduledDaysBefore => integer()();
  RealColumn get stabilityAfter => real()();
  RealColumn get difficultyAfter => real()();
  TextColumn get stateAfter => text()();

  // The rating is 1..4 (again..easy) by contract; a CHECK makes a bad write
  // fail loudly instead of skewing the FSRS history (r102 panel).
  @override
  List<String> get customConstraints => const <String>[
    'CHECK (rating BETWEEN 1 AND 4)',
  ];
}

/// Syllabus progress. [stageIndex] is an app-internal stage label only (the
/// UI maps it to a stage name); the seed item id is the primary key.
@DataClassName('ProgressRow')
class Progress extends Table {
  TextColumn get syllabusItemId => text()();
  IntColumn get stageIndex => integer().withDefault(const Constant(0))();
  DateTimeColumn get updatedAt => dateTime()();

  @override
  Set<Column<Object>> get primaryKey => {syllabusItemId};
}

/// Paper/CBT attempts and quick-log tally entries.
///
/// [examConfig] is `neet-2025/26` or `jee-main`; [kind] is `in-app`,
/// `imported-paper` or `quick-log`. [resultsJson] holds per-question results
/// for graded attempts, [summaryJson] holds quick-log rows.
@DataClassName('AttemptRow')
class Attempts extends Table {
  IntColumn get id => integer().autoIncrement()();
  TextColumn get examConfig => text()();
  TextColumn get sourceLabel => text()();
  TextColumn get sittingLabel => text()();
  TextColumn get kind => text()();
  IntColumn get durationMin => integer()();
  IntColumn get windowMin => integer().nullable()();
  DateTimeColumn get startedAt => dateTime()();
  DateTimeColumn get finishedAt => dateTime().nullable()();
  RealColumn get rawScore => real().nullable()();
  RealColumn get maxScore => real()();
  TextColumn get resultsJson => text().nullable()();
  TextColumn get summaryJson => text().nullable()();
  DateTimeColumn get createdAt => dateTime()();
}

/// Key/value app settings; [valueJson] is always JSON-encoded text.
@DataClassName('SettingRow')
class Settings extends Table {
  TextColumn get key => text()();
  TextColumn get valueJson => text()();
  DateTimeColumn get updatedAt => dateTime()();

  @override
  Set<Column<Object>> get primaryKey => {key};
}

/// Entitlement singleton (always `id = 1`) plus grandfather fields.
///
/// [premiumEnabled] stays false in v1.0: the SKU is built but disabled until
/// the dated owner O2 trigger (FEATURE_SET §6/§9-O2). [firstInstallAt] and
/// [cohortFlag] are the local grandfather mechanism.
@DataClassName('EntitlementRow')
class Entitlement extends Table {
  IntColumn get id => integer()();
  BoolColumn get premiumEnabled =>
      boolean().withDefault(const Constant(false))();
  BoolColumn get oneTimeUnlockOwned =>
      boolean().withDefault(const Constant(false))();
  DateTimeColumn get firstInstallAt => dateTime()();
  // Literal so drift's generator can resolve the SQL default without
  // evaluating another constant.
  TextColumn get cohortFlag => text().withDefault(const Constant('v1.0'))();
  DateTimeColumn get updatedAt => dateTime()();

  @override
  Set<Column<Object>> get primaryKey => {id};
}

/// Question bank item (curated original or materialized generated variant).
///
/// [id] is a stable deterministic qid. [type] is one of MCQ_SINGLE, MCQ_MULTI,
/// NUM_INT, NUM_DECIMAL, MATRIX_MATCH, ASSERTION_REASON, PARAGRAPH,
/// ORDERING, STATEMENT_GRID or TEXT_ENTRY (see `QuestionType`).
/// [difficulty] is 1 (easy) .. 5 (very hard). JSON fields store structured
/// stem/options/answer/solution payloads so the renderer can handle LaTeX,
/// images and multi-part answers without schema churn.
@DataClassName('QuestionRow')
class Questions extends Table {
  TextColumn get id => text()();
  TextColumn get exam => text()();
  IntColumn get examMask => integer().withDefault(const Constant(0))();
  TextColumn get subject => text()();
  TextColumn get chapterId => text()();
  TextColumn get topicId => text().nullable()();
  TextColumn get conceptId => text().nullable()();
  TextColumn get type => text()();

  /// The named format (a `QuestionFormat` code) when the pack states one;
  /// null means the default for [type] at read time. Filters and reports
  /// need it to tell e.g. MATRIX_MATCH from PARAGRAPH.
  TextColumn get formatCode => text().nullable()();
  IntColumn get difficulty => integer()();
  TextColumn get stemJson => text()();
  TextColumn get optionsJson => text().nullable()();
  TextColumn get answerJson => text()();
  TextColumn get solutionJson => text().nullable()();
  TextColumn get explanation => text().nullable()();
  TextColumn get tagsJson => text().withDefault(const Constant('[]'))();
  TextColumn get source => text().withDefault(const Constant('original'))();
  BoolColumn get isParametric => boolean().withDefault(const Constant(false))();
  TextColumn get templateId => text().nullable()();
  TextColumn get parentId => text().nullable()();
  TextColumn get status => text().withDefault(const Constant('published'))();
  IntColumn get version => integer().withDefault(const Constant(1))();
  TextColumn get canonicalHash => text().nullable()();
  IntColumn get randomKey => integer().withDefault(const Constant(0))();
  DateTimeColumn get createdAt => dateTime()();

  @override
  Set<Column<Object>> get primaryKey => {id};
}

/// Which questions each bundled pack holds.
///
/// The packs are the only source of the bank, so this ledger is what lets a
/// reload notice a REMOVED question: an id that no pack references any more
/// is retired from `questions` instead of being sampled forever behind an
/// unchanged pack stamp (r97 panel). Soft by design - `question_attempts`
/// keeps its ids.
@DataClassName('PackQuestionRow')
class PackQuestions extends Table {
  TextColumn get packId => text()();
  TextColumn get questionId => text()();

  @override
  Set<Column<Object>> get primaryKey => {packId, questionId};
}

/// One question attempt event (feeds targeted practice and coach analytics).
///
/// [sessionId] and [questionId] are SOFT references on purpose: an attempt is
/// history. When the question pack or the quick-test session row is deleted,
/// the attempt keeps its ids so the counts, mastery fold and report stay
/// correct; there is deliberately no foreign key to cascade them away
/// (r93 panel).
@DataClassName('QuestionAttemptRow')
class QuestionAttempts extends Table {
  IntColumn get id => integer().autoIncrement()();
  TextColumn get sessionId => text().nullable()();
  TextColumn get questionId => text()();
  TextColumn get subject => text()();
  TextColumn get chapterId => text()();
  TextColumn get topicId => text().nullable()();
  TextColumn get conceptId => text().nullable()();
  TextColumn get type => text()();
  IntColumn get difficulty => integer()();
  TextColumn get userAnswerJson => text().nullable()();
  BoolColumn get correct => boolean()();

  /// 0.0..1.0 credit from the grader (R3-18): keeps partial credit for
  /// multi-key/matrix answers instead of collapsing to a bool.
  RealColumn get score => real().withDefault(const Constant(1))();
  BoolColumn get partialCredit =>
      boolean().withDefault(const Constant(false))();
  IntColumn get timeSpentMs => integer().withDefault(const Constant(0))();
  TextColumn get mode => text().withDefault(const Constant('practice'))();
  TextColumn get exam => text().nullable()();
  TextColumn get errorTag => text().nullable()();
  DateTimeColumn get createdAt => dateTime()();
}

/// A practice/test session (mock, sectional, drill, custom).
@DataClassName('TestSessionRow')
class TestSessions extends Table {
  TextColumn get id => text()();
  TextColumn get mode => text()();
  TextColumn get exam => text()();
  TextColumn get patternId => text().nullable()();
  TextColumn get configJson => text().withDefault(const Constant('{}'))();

  /// The paper's question ids at submission time, kept as a JSON list: a
  /// soft reference for history, not a foreign key (the bank can change).
  TextColumn get questionIdsJson => text().withDefault(const Constant('[]'))();
  TextColumn get state => text().withDefault(const Constant('created'))();
  DateTimeColumn get createdAt => dateTime()();
  DateTimeColumn get startedAt => dateTime().nullable()();
  DateTimeColumn get submittedAt => dateTime().nullable()();
  RealColumn get scoreRaw => real().nullable()();
  RealColumn get scoreMax => real().nullable()();

  @override
  Set<Column<Object>> get primaryKey => {id};
}

/// Per-topic mastery snapshot for the on-device coach.
@DataClassName('TopicStatRow')
class TopicStats extends Table {
  TextColumn get topicId => text()();
  RealColumn get mastery => real().withDefault(const Constant(0.0))();
  RealColumn get confidence => real().withDefault(const Constant(0.0))();
  IntColumn get attemptsCount => integer().withDefault(const Constant(0))();
  IntColumn get correctCount => integer().withDefault(const Constant(0))();
  IntColumn get streakCorrect => integer().withDefault(const Constant(0))();
  IntColumn get streakWrong => integer().withDefault(const Constant(0))();
  IntColumn get avgTimeMs => integer().withDefault(const Constant(0))();
  DateTimeColumn get lastSeenAt => dateTime().nullable()();
  DateTimeColumn get lastCorrectAt => dateTime().nullable()();
  RealColumn get scoreCache => real().withDefault(const Constant(0.0))();
  DateTimeColumn get updatedAt => dateTime()();

  @override
  Set<Column<Object>> get primaryKey => {topicId};
}

/// The app database.
///
/// Construct with any [QueryExecutor] (tests use `NativeDatabase.memory()`),
/// or use [AppDatabase.forFile] for a real database file on native platforms.
/// Web builds get their executor from [openAppDatabase] in `db_opener.dart`.
@DriftDatabase(
  tables: [
    Cards,
    Reviews,
    Progress,
    Attempts,
    Settings,
    Entitlement,
    Questions,
    PackQuestions,
    QuestionAttempts,
    TestSessions,
    TopicStats,
  ],
)
class AppDatabase extends _$AppDatabase {
  AppDatabase(super.e);

  /// Opens (or creates) the native SQLite database stored at [file].
  ///
  /// [DatabaseFile] is `File` on native platforms. On the web it is `Object`
  /// and this throws [UnsupportedError]; use `openAppDatabase()` there.
  factory AppDatabase.forFile(DatabaseFile file) =>
      AppDatabase(openDatabaseFile(file));

  @override
  int get schemaVersion => 19;

  /// Indexes for the queries every screen runs (review queue, Vault,
  /// attempt history, mastery, bank filtering).
  ///
  /// `IF NOT EXISTS` keeps this idempotent: safe in onCreate, in the
  /// v3->v4 upgrade and after an interrupted migration.
  Future<void> _createIndexes() async {
    const statements = <String>[
      // The review queue and due counts scan by due time.
      'CREATE INDEX IF NOT EXISTS idx_cards_due_at ON cards (due_at)',
      // Vault filters and chapter joins.
      'CREATE INDEX IF NOT EXISTS idx_cards_syllabus '
          'ON cards (syllabus_item_id)',
      // The attempt link and the image sweep look up cards by these columns;
      // without an index each is a full card scan (r99 panel).
      'CREATE INDEX IF NOT EXISTS idx_cards_source_attempt '
          'ON cards (source_attempt_id)',
      'CREATE INDEX IF NOT EXISTS idx_cards_image_path '
          'ON cards (image_path)',
      // Per-card review history (also speeds cascade deletes).
      'CREATE INDEX IF NOT EXISTS idx_reviews_card ON reviews (card_id)',
      // The daily new-card allowance groups reviews by card and takes the
      // first reviewed_at: this covering index keeps that scan index-only
      // instead of walking the whole table every queue tick (r92 panel).
      'CREATE INDEX IF NOT EXISTS idx_reviews_card_reviewed '
          'ON reviews (card_id, reviewed_at)',
      // Attempt history is newest-first.
      'CREATE INDEX IF NOT EXISTS idx_attempts_created '
          'ON attempts (created_at)',
      // Per-question and per-chapter analytics.
      'CREATE INDEX IF NOT EXISTS idx_question_attempts_question '
          'ON question_attempts (question_id)',
      'CREATE INDEX IF NOT EXISTS idx_question_attempts_chapter '
          'ON question_attempts (chapter_id)',
      'CREATE INDEX IF NOT EXISTS idx_question_attempts_session '
          'ON question_attempts (session_id)',
      // The bank list filters published rows and orders chapter/difficulty.
      'CREATE INDEX IF NOT EXISTS idx_questions_status_chapter '
          'ON questions (status, chapter_id, difficulty)',
      // Random sampling walks this index around a pivot instead of sorting
      // the whole bank.
      'CREATE INDEX IF NOT EXISTS idx_questions_random_key '
          'ON questions (random_key)',
      // Sampling and the subject chips filter by subject/exam and order by
      // random_key: without these leads the walk tests every row of the
      // bank outside the index (r89 panel, performance 2-3).
      'CREATE INDEX IF NOT EXISTS idx_questions_status_subject '
          'ON questions (status, subject, random_key, id)',
      'CREATE INDEX IF NOT EXISTS idx_questions_status_exam '
          'ON questions (status, exam, random_key, id)',
      // The other filter chips (topic, type, difficulty) and the exam MASK
      // filter: each selector is a full bank scan without its own covering
      // lead - measured 2.6-10.8 s COUNTs at 1M rows (r97 panel).
      'CREATE INDEX IF NOT EXISTS idx_questions_status_topic '
          'ON questions (status, topic_id, random_key, id)',
      'CREATE INDEX IF NOT EXISTS idx_questions_status_type '
          'ON questions (status, type, random_key, id)',
      'CREATE INDEX IF NOT EXISTS idx_questions_status_difficulty '
          'ON questions (status, difficulty, random_key, id)',
      'CREATE INDEX IF NOT EXISTS idx_questions_status_exam_mask '
          'ON questions (status, exam_mask, random_key, id)',
      // The sampler orders by (random_key, id): without id in the index the
      // plan falls back to a full sort of the filtered bank (r91 panel:
      // 19.5-27.6 s per slice at 1M rows, 46-100 ms with this index).
      'CREATE INDEX IF NOT EXISTS idx_questions_status_random_key_id '
          'ON questions (status, random_key, id)',
      // Hot order columns of the Vault, the activity query and attempt lists.
      'CREATE INDEX IF NOT EXISTS idx_cards_created_at '
          'ON cards (created_at)',
      'CREATE INDEX IF NOT EXISTS idx_reviews_reviewed_at '
          'ON reviews (reviewed_at)',
      'CREATE INDEX IF NOT EXISTS idx_question_attempts_created '
          'ON question_attempts (created_at)',
      // Attempt history orders and the streak filters by finish time.
      'CREATE INDEX IF NOT EXISTS idx_attempts_finished_at '
          'ON attempts (finished_at)',
      // The history list and the progress report order by start time too.
      'CREATE INDEX IF NOT EXISTS idx_attempts_started_at '
          'ON attempts (started_at)',
      // v13: combined filters. Each single-chip index above leaves the
      // other filter columns outside the index, so a subject+chapter
      // DISTINCT or an exam-mask+type COUNT did a table lookup per row -
      // measured 2.1-7.5 s at 1M rows, 3-72 ms with these (r98 panel).
      'CREATE INDEX IF NOT EXISTS idx_questions_status_subject_chapter '
          'ON questions (status, subject, chapter_id)',
      'CREATE INDEX IF NOT EXISTS idx_questions_status_chapter_topic '
          'ON questions (status, chapter_id, topic_id)',
      'CREATE INDEX IF NOT EXISTS idx_questions_status_subject_exam '
          'ON questions (status, subject, exam_mask, random_key, id)',
      'CREATE INDEX IF NOT EXISTS idx_questions_status_exam_type '
          'ON questions (status, exam_mask, type, subject)',
      // v16: the subject/type tally groups by both columns. The
      // (status, subject, exam_mask, random_key, id) index left `type`
      // outside, so SQLite did one table lookup per row (r100 panel:
      // 7.8 s at 1M rows, 1.3 s with this covering index).
      'CREATE INDEX IF NOT EXISTS idx_questions_status_subject_type '
          'ON questions (status, subject, type)',
      // v19: the new-card queue is WHERE due_at IS NULL ORDER BY created_at.
      // Leading with due_at lets SQLite treat IS NULL as an equality and read
      // the created_at order straight off the index; a partial index on
      // created_at alone is never chosen (the planner estimates the due_at
      // equality at a handful of rows and sorts them), so it would only add
      // write cost. Neither existing card index serves both columns, and the
      // created_at plan walks every older scheduled card first (r106 critic).
      'CREATE INDEX IF NOT EXISTS idx_cards_new_queue '
          'ON cards (due_at, created_at)',
      // v19: the dashboard's cause tally groups cards by cause on every
      // card write; without an index it rescans the whole table.
      'CREATE INDEX IF NOT EXISTS idx_cards_cause '
          'ON cards (cause) WHERE cause IS NOT NULL',
    ];
    for (final statement in statements) {
      await customStatement(statement);
    }
  }

  /// The pack ledger's reverse index.
  ///
  /// Kept out of [_createIndexes] on purpose: that list runs in every
  /// `from < N` step, and `pack_questions` only exists from v12. A real v1
  /// database hit "no such table" on the first pre-v12 step - the old
  /// migration fixture never noticed because it left the current table
  /// behind (r98 panel).
  Future<void> _createLedgerIndex() async {
    await customStatement(
      'CREATE INDEX IF NOT EXISTS idx_pack_questions_question '
      'ON pack_questions (question_id)',
    );
  }

  @override
  MigrationStrategy get migration => MigrationStrategy(
    onCreate: (m) async {
      await m.createAll();
      await _createIndexes();
      await _createLedgerIndex();
    },
    onUpgrade: (m, from, to) async {
      if (from < 18) {
        // Sanitize BEFORE any rebuild (the v17 lesson): every alterTable
        // recreates a table from the CURRENT definition, so the v18 CHECKs
        // apply to the v2 rebuild of an old database too. Guarded by column
        // presence: a v1 cards table has card_type but no phase yet.
        final columns = await customSelect('PRAGMA table_info(cards)').get();
        final names = columns.map((row) => row.read<String>('name')).toSet();
        if (names.contains('card_type')) {
          await customStatement(
            "UPDATE cards SET card_type = 'custom' "
            "WHERE card_type NOT IN ('mistake', 'formula', 'custom', 'memory')",
          );
        }
        if (names.contains('phase')) {
          await customStatement(
            "UPDATE cards SET phase = 'newCard' WHERE phase NOT IN "
            "('newCard', 'learning', 'review', 'relearning')",
          );
        }
      }
      if (from < 17) {
        // Sanitize BEFORE any rebuild: alterTable recreates a table from the
        // CURRENT definition, so the v17 rating CHECK already applies to the
        // v2 rebuild of an old database (r102 panel). Without this, one
        // legacy out-of-range rating aborted the whole migration.
        final hasReviews = await customSelect(
          "SELECT name FROM sqlite_master WHERE type = 'table' "
          "AND name = 'reviews'",
        ).getSingleOrNull();
        if (hasReviews != null) {
          await customStatement(
            'UPDATE reviews SET rating = MAX(1, MIN(4, rating)) '
            'WHERE rating < 1 OR rating > 4',
          );
        }
      }
      if (from < 2) {
        // v1 -> v2.
        //
        // Cards gained the persisted FSRS scheduler state. Every added column
        // is nullable or has a SQL default, so plain `ALTER TABLE ... ADD
        // COLUMN` keeps existing rows. The statements are raw SQL (rather than
        // `m.addColumn(cards, cards.phase)`) so this file does not reference
        // generated members that only exist after the codegen run this change
        // triggers. Names follow Drift's snake_case mapping.
        //
        // The migration is not wrapped in a transaction by drift, so a
        // process kill between statements would re-run an already applied
        // ALTER on the next launch and fail with "duplicate column name"
        // forever. Each column is therefore added only when `PRAGMA
        // table_info` does not list it.
        //
        // Reviews.card_id now cascades on delete, which SQLite can only change
        // by recreating the table; `alterTable` performs the documented
        // 12-step copy (in its own transaction). Foreign keys must be off for
        // that recreate, and the pragma has no effect inside a transaction, so
        // this callback deliberately does not open one. `beforeOpen`
        // re-enables them.
        Future<void> addCardColumn(String name, String definition) async {
          final info = await customSelect('PRAGMA table_info(cards)').get();
          if (info.any((row) => row.read<String>('name') == name)) return;
          await customStatement(
            'ALTER TABLE cards ADD COLUMN $name $definition',
          );
        }

        await customStatement('PRAGMA foreign_keys = OFF');
        await addCardColumn('phase', "TEXT NOT NULL DEFAULT 'newCard'");
        await addCardColumn('step', 'INTEGER NOT NULL DEFAULT 0');
        await addCardColumn('scheduled_days', 'INTEGER NOT NULL DEFAULT 0');
        await addCardColumn('reps', 'INTEGER NOT NULL DEFAULT 0');
        await addCardColumn('lapses', 'INTEGER NOT NULL DEFAULT 0');
        await addCardColumn('last_review', 'INTEGER');
        await m.alterTable(TableMigration(reviews));
        // The columns above are defaulted by SQL; replay the v1 review
        // snapshots so an upgraded card keeps its real scheduler state.
        // One transaction: the loop issues an UPDATE per reviewed card and
        // would otherwise fsync each row.
        //
        // Its correlated subqueries probe reviews per card, and a v1
        // database has no index at all: each probe was a full scan
        // (r101 panel). Created here, before the loop; the later
        // _createIndexes steps stay idempotent. Not the full list: the
        // v3 tables do not exist yet.
        await customStatement(
          'CREATE INDEX IF NOT EXISTS idx_reviews_card ON reviews (card_id)',
        );
        await customStatement(
          'CREATE INDEX IF NOT EXISTS idx_reviews_card_reviewed '
          'ON reviews (card_id, reviewed_at)',
        );
        await transaction(_backfillSchedulerState);
      }
      if (from < 3) {
        // v2 -> v3: question bank + practice/test analytics (additive).
        await m.createTable(questions);
        await m.createTable(questionAttempts);
        await m.createTable(testSessions);
        await m.createTable(topicStats);
      }
      if (from < 4) {
        // v3 -> v4: indexes for the hot queries (additive, idempotent).
        await _createIndexes();
      }
      if (from >= 4 && from < 5) {
        // v4 -> v5: new indexes only (sampling, hot order columns). A v<4
        // database already got every index from the v4 step above.
        await _createIndexes();
      }
      if (from < 6) {
        // v5 -> v6: per-attempt score and partial credit (R3-18). `from < 6`
        // (not `from == 5`): a v3/v4 database must get these columns too.
        // Guarded by PRAGMA table_info like the v2 columns, so a kill between
        // statements cannot leave a failing "duplicate column" migration, and
        // a v1/v2 source whose v3 step already created the table fresh is a
        // no-op.
        final info = await customSelect('PRAGMA table_info(question_attempts)')
            .get();
        final names = {for (final row in info) row.read<String>('name')};
        if (!names.contains('score')) {
          await customStatement(
            'ALTER TABLE question_attempts ADD COLUMN score REAL '
            'NOT NULL DEFAULT 1',
          );
          // Older rows had no partial credit: a right answer scored 1 and
          // everything else 0. The column default of 1 would otherwise mark
          // every pre-v6 wrong attempt as fully right (r97 panel).
          await customStatement(
            'UPDATE question_attempts SET score = CASE WHEN correct THEN 1 '
            'ELSE 0 END',
          );
        }
        if (!names.contains('partial_credit')) {
          await customStatement(
            'ALTER TABLE question_attempts ADD COLUMN partial_credit '
            'BOOLEAN NOT NULL DEFAULT 0',
          );
        }
      }
      if (from < 7) {
        // v6 -> v7: covering indexes for bank sampling and the subject
        // chips (r89 panel). Idempotent like every earlier index step.
        await _createIndexes();
      }
      if (from < 8) {
        // v7 -> v8: the sampler's (status, random_key, id) covering index
        // (r91 panel). Idempotent like every earlier index step.
        await _createIndexes();
      }
      if (from < 9) {
        // v8 -> v9: the new-card allowance's covering index on reviews
        // (r92 panel). Idempotent like every earlier index step.
        await _createIndexes();
      }
      if (from < 10) {
        // v9 -> v10: the sampler's subject/exam indexes gain id so the
        // filtered COUNT and slice stay inside one index - measured at 1M
        // rows 350 -> 23 ms and 760 -> 18 ms (r93 panel). The old forms are
        // dropped first because CREATE INDEX IF NOT EXISTS keeps them.
        await customStatement(
          'DROP INDEX IF EXISTS idx_questions_status_subject',
        );
        await customStatement('DROP INDEX IF EXISTS idx_questions_status_exam');
        await _createIndexes();
      }
      if (from < 11) {
        // v10 -> v11: covering indexes for the topic/type/difficulty chips
        // and the exam mask filter (r97 panel). Idempotent like every
        // earlier index step.
        await _createIndexes();
      }
      if (from < 12) {
        // v11 -> v12: the per-pack question ledger (retiring removed
        // questions). An upgrade starts with it empty; the loader then does
        // one full reload so it can record every pack before trusting it.
        await m.createTable(packQuestions);
        await _createLedgerIndex();
        await _createIndexes();
      }
      if (from < 13) {
        // v12 -> v13: covering indexes for combined filters (r98 panel).
        // Idempotent like every earlier index step.
        await _createIndexes();
      }
      if (from < 14) {
        // v13 -> v14: two card lookups (attempt link, image sweep) had no
        // index and scanned the whole table (r99 panel).
        await _createIndexes();
      }
      if (from < 15) {
        // v14 -> v15: the named question format (nullable: absent means the
        // default for the stored type at read time). Guarded by PRAGMA
        // table_info like the earlier columns: a source older than v3 gets
        // the questions table created with the CURRENT definition, which
        // already has the column, and a killed migration must not leave a
        // permanent "duplicate column" error.
        final info = await customSelect('PRAGMA table_info(questions)').get();
        if (!info.any((row) => row.read<String>('name') == 'format_code')) {
          await customStatement(
            'ALTER TABLE questions ADD COLUMN format_code TEXT',
          );
        }
      }
      if (from < 16) {
        // v15 -> v16: the subject/type tally's covering index (r100 panel).
        // Idempotent like every earlier index step.
        await _createIndexes();
      }
      if (from < 17) {
        // v16 -> v17: the rating CHECK. The table is rebuilt; a legacy row
        // outside 1..4 is clamped instead of aborting the whole migration
        // (an old build or a hand-edited backup could carry one).
        await m.alterTable(
          TableMigration(
            reviews,
            columnTransformer: {
              reviews.rating: const CustomExpression<int>(
                'MAX(1, MIN(4, rating))',
              ),
            },
          ),
        );
      }
      if (from < 18) {
        // v17 -> v18: the card vocabulary CHECKs; the pre-pass above already
        // mapped every legacy value.
        await m.alterTable(TableMigration(cards));
      }
      if (from < 19) {
        // v18 -> v19: the new-card queue and cause-tally indexes. LAST:
        // _createIndexes touches columns that the steps above add, so it
        // cannot run against an old schema (a v1 database failed on it).
        // Idempotent like every earlier index step.
        await _createIndexes();
      }
    },
    beforeOpen: (details) async {
      // A file written by a newer build must be refused, not stamped back
      // down: drift only runs onUpgrade when versionBefore < versionNow, so
      // the newer schema would be silently downgraded and the next upgrade
      // would re-run already-applied steps (r101 panel). The startup failure
      // screen keeps the file and offers a retry.
      if ((details.versionBefore ?? 0) > schemaVersion) {
        throw StateError(
          'This data was written by a newer version of Study Companion '
          '(schema ${details.versionBefore}); this build reads '
          '$schemaVersion. Update the app to open it.',
        );
      }
      // SQLite does not enforce foreign keys unless asked to.
      await customStatement('PRAGMA foreign_keys = ON');
    },
  );

  /// `CardPhase.name` values, mirrored locally so the schema file stays
  /// independent of the FSRS core (the same reason `phase`'s default is a
  /// literal).
  static const Set<String> _cardPhaseNames = <String>{
    'newCard',
    'learning',
    'review',
    'relearning',
  };

  /// Fills the v2 scheduler columns for cards that were reviewed under v1.
  ///
  /// A v1 card already had stability/difficulty/dueAt, and each of its
  /// reviews carries a JSON state snapshot (`phase`, `step`,
  /// `scheduledDays`, `reps`, `lapses`). Leaving the added columns at their
  /// SQL defaults would make the next review compute retrievability from a
  /// null lastReview (R = 0) and restart the review counter, distorting the
  /// FSRS update. The newest snapshot is replayed instead, with the review
  /// rows as the fallback. Every value is re-derived from `reviews`, so a
  /// re-run after an interrupted migration is idempotent.
  Future<void> _backfillSchedulerState() async {
    final reviewed = await customSelect(
      'SELECT c.id AS card_id, '
      '(SELECT r.reviewed_at FROM reviews r WHERE r.card_id = c.id '
      ' ORDER BY r.reviewed_at DESC, r.id DESC LIMIT 1) AS last_reviewed_at, '
      '(SELECT r.state_after FROM reviews r WHERE r.card_id = c.id '
      ' ORDER BY r.reviewed_at DESC, r.id DESC LIMIT 1) AS state_after, '
      'c.due_at AS due_at, '
      '(SELECT COUNT(*) FROM reviews r WHERE r.card_id = c.id) '
      ' AS review_count, '
      // A lapse is an Again AFTER graduation (phase review/relearning),
      // the same rule the scheduler uses; an Again while learning is not
      // one. state_after is the post-review phase, so a lapsed card is
      // the one that landed in relearning (r93 panel).
      '(SELECT COUNT(*) FROM reviews r WHERE r.card_id = c.id '
      ' AND r.rating = 1 AND (r.state_after = \'relearning\' OR '
      // v1 stored state_after as a JSON snapshot ({"phase":"relearning",...}):
      // matching only the bare name left every real v1 lapse uncounted.
      ' r.state_after LIKE \'%"phase":"relearning"%\' OR '
      ' r.state_after LIKE \'%"phase": "relearning"%\')) AS lapse_count '
      'FROM cards c '
      'WHERE EXISTS (SELECT 1 FROM reviews r WHERE r.card_id = c.id)',
    ).get();

    // One round trip to the database isolate per UPDATE made a large vault
    // wait minutes before the first frame (r95 panel): the statements are
    // collected and sent in chunks. Values are still re-derived per card.
    const updateSql =
        'UPDATE cards SET phase = ?, step = ?, scheduled_days = ?, '
        'reps = ?, lapses = ?, last_review = ? WHERE id = ?';
    final pending = <List<Object?>>[];
    Future<void> flush() async {
      if (pending.isEmpty) return;
      final slice = <List<Object?>>[...pending];
      pending.clear();
      await batch((b) {
        for (final args in slice) {
          b.customStatement(updateSql, args);
        }
      });
    }

    for (final row in reviewed) {
      var phase = 'review';
      var step = 0;
      // Fallback only when the stored state carries no interval: the days
      // between the last review and the card's due date is the interval that
      // review scheduled. `scheduled_days_before` is the interval from the
      // review BEFORE last, so it is the wrong fallback (round 37 panel).
      // Drift stores DateTime as whole unix SECONDS by default.
      final lastReviewedAtSeconds = row.read<int?>('last_reviewed_at');
      final dueAtSeconds = row.read<int?>('due_at');
      var scheduledDays = 0;
      if (lastReviewedAtSeconds != null && dueAtSeconds != null) {
        final interval = Duration(seconds: dueAtSeconds - lastReviewedAtSeconds)
            .inDays;
        scheduledDays = interval < 0 ? 0 : interval;
      }
      var reps = row.read<int>('review_count');
      var lapses = row.read<int>('lapse_count');

      final rawState = row.read<String?>('state_after');
      if (rawState != null && rawState.isNotEmpty) {
        Object? decoded;
        try {
          decoded = jsonDecode(rawState);
        } on FormatException {
          decoded = null;
        }
        if (decoded is Map<String, dynamic>) {
          final storedPhase = decoded['phase'];
          if (storedPhase is String && _cardPhaseNames.contains(storedPhase)) {
            phase = storedPhase;
          }
          final storedStep = decoded['step'];
          if (storedStep is int && storedStep >= 0) step = storedStep;
          final storedScheduled = decoded['scheduledDays'];
          if (storedScheduled is int && storedScheduled >= 0) {
            scheduledDays = storedScheduled;
          }
          final storedReps = decoded['reps'];
          if (storedReps is int && storedReps >= 0) reps = storedReps;
          final storedLapses = decoded['lapses'];
          if (storedLapses is int && storedLapses >= 0) lapses = storedLapses;
        } else {
          // Older or hand-written fixtures stored the bare phase name.
          final plain = decoded is String ? decoded : rawState;
          if (_cardPhaseNames.contains(plain)) phase = plain;
        }
      }

      pending.add(<Object?>[
        phase,
        step,
        scheduledDays,
        reps,
        lapses,
        row.read<int?>('last_reviewed_at'),
        row.read<int>('card_id'),
      ]);
      if (pending.length >= 500) await flush();
    }
    await flush();
  }
}
