/// Loads bundled question packs into the local bank (additive, v3).
///
/// Packs ship as assets (the curated seed and the compiler-generated pack);
/// loading is idempotent because every question id is stable and written with
/// an upsert. Parsing lives in the pure-Dart core
/// (`lib/core/question/question.dart`) so invalid entries are skipped and
/// reported instead of crashing the screen. A missing pack file is recorded
/// as a per-pack error and does not stop the other packs from loading.
library;

import 'dart:convert';
import 'dart:isolate';

import 'package:drift/drift.dart' show Value;
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/services.dart' show AssetBundle, rootBundle;

import '../../core/question/question.dart';
import '../../core/question/stable_hash.dart';
import '../../data/db/app_database.dart';
import '../../data/repositories/question_repository.dart';
import '../../data/repositories/study_repository.dart';

/// Outcome of one load.
final class QuestionPackLoadResult {
  const QuestionPackLoadResult({
    required this.inserted,
    required this.errors,
    this.packErrors = const <String, String>{},
  });

  final int inserted;

  /// `asset path#entry index -> validation message` for skipped questions.
  ///
  /// Keyed by pack as well as index: four packs all start at entry 0, so a
  /// plain index map silently overwrote earlier packs' errors (r95 panel).
  final Map<String, String> errors;

  /// `asset path -> failure message` for packs that could not be read.
  final Map<String, String> packErrors;
}

/// Loads the bundled packs only when nothing is served yet.
///
/// Practice and quick test load explicitly; other entry points (a bank mock
/// started from OMR on a fresh install) used to read an empty bank. The load
/// is idempotent and skipped once any question is published. Returns null
/// when nothing was loaded.
Future<QuestionPackLoadResult?> ensureBundledQuestionsLoaded(
  QuestionRepository repository, {
  QuestionPackLoader? loader,
}) async {
  if (await repository.hasQuestions()) return null;
  return (loader ?? QuestionPackLoader(repository: repository)).load();
}

/// Packs at least this large are parsed on a worker isolate (see [load]).
const int _offThreadParseBytes = 2 * 1024 * 1024;

/// Bump when the parser's meaning changes.
///
/// The stamp below is content-only, so after an update that changes parse or
/// validation the unchanged pack would be skipped and the bank would keep
/// rows written by the old parser (r100 panel).
const int kQuestionPackParserVersion = 1;

/// Packs at least this large are stamped by length + head + tail instead of
/// a full hash (r90 panel: the 38 MB hash ran on every mount).
/// Content stamps already computed in this process, keyed by asset path and
/// length.
///
/// Hashing a 38 MB pack is done once per process, not on every screen
/// mount: bundled assets cannot change under a running process, so the
/// cached hash is exact. The old length+head+tail stamp was cheaper but a
/// same-length middle edit went unnoticed (r96 panel).
final Map<String, String> _stampCache = <String, String>{};

/// The bundled packs, in load order.
///
/// Mirrors the asset list in pubspec.yaml; the loader and the bank guard tests
/// share this one list (r94 panel: three copies that could drift).
const List<String> kQuestionPackAssets = <String>[
  'assets/question_bank/seed_questions.json',
  'assets/question_bank/generated_v1.json',
  'assets/question_bank/generated_v2.json',
  // The owner's wave pipeline (Drive): each validated wave pack adds its
  // chapters' questions without repeating ids or stems.
  'assets/question_bank/generated_wave111.json',
  'assets/question_bank/generated_wave114.json',
  'assets/question_bank/generated_wave115.json',
  'assets/question_bank/authored_v1.json',
];

/// Ledger-key prefix of packs the student imported from storage.
const String kFilePackPrefix = 'file:';

/// Settings key holding the ledger ids of imported packs (a JSON list).
///
/// The bundled-pack reconciliation retires every ledger pack not in the
/// asset list, so imported ids are kept here and added to its live set.
const String kFilePacksSetting = 'bank.filePacks';

/// Reads JSON question packs and upserts them into the bank.
class QuestionPackLoader {
  QuestionPackLoader({
    required this.repository,
    AssetBundle? bundle,
    List<String>? assetPaths,
    this.settings,
  }) : _bundle = bundle ?? rootBundle,
       assetPaths = assetPaths ?? kQuestionPackAssets;

  final QuestionRepository repository;
  final AssetBundle _bundle;
  final List<String> assetPaths;

  /// Per-process pack stamps: the 38 MB text is hashed once per launch, not
  /// on every Practice/Quick-test mount. A bundled asset cannot change while
  /// the process lives, so a cached stamp that still matches the stored one
  /// lets the load skip reading the asset at all (r93 panel).
  ///
  /// Keyed by bundle identity as well as path: in production there is one
  /// [rootBundle], but tests drive several fake bundles in one process and a
  /// changed pack must still be read.
  static final Map<String, String> _sessionStamps = <String, String>{};

  /// Optional stamp store. With it, a pack whose content already loaded
  /// unchanged is skipped instead of re-parsed and re-upserted on every
  /// screen mount; without it every load runs, as before.
  final SettingsRepository? settings;

  Future<QuestionPackLoadResult> load() async {
    final result = await _loadPacks(assetPaths);
    // Imported packs are live too: a bundled-pack reconciliation must not
    // retire what the student added from storage.
    final live = <String>{...assetPaths};
    try {
      live.addAll(await _importedPackIds());
    } catch (_) {
      // An unreadable ledger must not delete imported packs: retire
      // nothing this run (r106 critic - the catch used to fall through to
      // the retire with only the bundled paths live).
      return result;
    }
    // A pack removed from the bundle must not stay in the bank: its ledger
    // rows are reconciled against an empty list (shared ids survive). The
    // asset list is the source of truth, so a pack whose asset merely failed
    // to READ is still live and untouched.
    try {
      await repository.retirePacksNotIn(live);
    } catch (_) {
      // Upkeep; the packs above already loaded.
    }
    return result;
  }

  /// Loads one pack the student picked from storage.
  ///
  /// Additive and remembered (see [kFilePacksSetting]): the bundled-pack
  /// reconciliation keeps it. Re-importing changed content under the same
  /// [packId] reconciles the questions it dropped away.
  /// Largest pack accepted from storage: a full latest-per-chapter bank is
  /// ~200 MB of JSON, and the whole text is decoded in memory.
  static const int maxFilePackBytes = 256 * 1024 * 1024;

  Future<QuestionPackLoadResult> loadFile({
    required String packId,
    required String raw,
  }) async {
    if (raw.length > maxFilePackBytes) {
      return QuestionPackLoadResult(
        inserted: 0,
        errors: const <String, String>{},
        packErrors: <String, String>{
          packId:
              'pack is larger than '
              '${maxFilePackBytes ~/ (1024 * 1024)} MB',
        },
      );
    }
    final key = packId.startsWith(kFilePackPrefix)
        ? packId
        : '$kFilePackPrefix$packId';
    // Remember the pack BEFORE its questions land: the questions are
    // upserted and stamped first, so a kill (or a failed settings write)
    // between the two used to let the next reconciliation delete the whole
    // import (r106 critic).
    try {
      final ids = await _importedPackIds();
      if (!ids.contains(key)) {
        ids
          ..add(key)
          ..sort();
        await settings?.setJson(kFilePacksSetting, jsonEncode(ids));
      }
    } catch (_) {
      // No ledger, no retirement protection - but the load below is still
      // the student's request, so it runs.
    }
    final result = await _loadPacks(
      <String>[key],
      readers: <String, Future<String> Function()>{key: () async => raw},
      cacheKeys: <String, String>{
        key: 'file:$key:${raw.length}:${raw.hashCode}',
      },
    );
    if (result.packErrors.isNotEmpty) {
      // Nothing landed: the id must not keep a pack that never imported.
      try {
        final ids = await _importedPackIds();
        if (ids.remove(key)) {
          await settings?.setJson(kFilePacksSetting, jsonEncode(ids));
        }
      } catch (_) {
        // A stale id only keeps an absent pack live.
      }
    }
    return result;
  }

  /// Ledger ids of the packs imported from storage.
  Future<List<String>> _importedPackIds() async {
    final store = settings;
    if (store == null) return <String>[];
    final raw = await store.getJson(kFilePacksSetting);
    if (raw == null) return <String>[];
    final decoded = jsonDecode(raw);
    return decoded is List
        ? <String>[
            for (final id in decoded)
              if (id is String && id.isNotEmpty) id,
          ]
        : <String>[];
  }

  Future<QuestionPackLoadResult> _loadPacks(
    List<String> packIds, {
    Map<String, Future<String> Function()> readers =
        const <String, Future<String> Function()>{},
    Map<String, String> cacheKeys = const <String, String>{},
  }) async {
    var inserted = 0;
    final errors = <String, String>{};
    final packErrors = <String, String>{};
    final now = DateTime.now().toUtc();
    // An upgraded install has a full bank but an empty pack ledger: ignore
    // the stamps for ONE run so every pack records its ids before any
    // reconciliation trusts the ledger (r97 panel).
    var needsBackfill = false;
    try {
      needsBackfill =
          !await repository.hasPackQuestions() &&
          await repository.hasQuestions();
    } catch (_) {
      // A failed probe only costs the backfill this run.
    }
    for (final packId in packIds) {
      final stampKey = 'bank.pack.$packId';
      // The session-stamp fast path assumes the content cannot change in
      // this process - true for bundled assets, false for a re-imported
      // file, so a file pack passes a content-derived key.
      final cacheKey =
          cacheKeys[packId] ?? '${identityHashCode(_bundle)}:$packId';
      final cachedStamp = _sessionStamps[cacheKey];
      if (!needsBackfill && cachedStamp != null && settings != null) {
        try {
          if (await settings!.getJson(stampKey) == jsonEncode(cachedStamp) &&
              await repository.hasQuestions()) {
            continue;
          }
        } catch (_) {
          // A broken stamp store only costs the skip.
        }
      }
      final String raw;
      try {
        // cache: false - the 38 MB pack text must not stay in the
        // bundle's string cache for the process lifetime (r92 panel).
        final read = readers[packId];
        raw = read == null
            ? await _bundle.loadString(packId, cache: false)
            : await read();
      } catch (_) {
        packErrors[packId] = 'pack could not be read';
        continue;
      }
      // The bank upsert is idempotent but not free: at a million questions a
      // re-parse and re-write on every screen mount is the jank. A stamp of
      // the content lets an unchanged bundled pack be skipped. The full hash
      // is computed once per process (see [_stampCache]); a sampled stamp
      // was cheaper but missed a same-length middle edit (r96 panel).
      // Bundle identity is part of the key: two same-length packs from
      // different bundles in one process must not share a stamp (r97 panel).
      // Keyed like the session stamp (bundle identity, or the content key a
      // file import passes): path + length alone let a same-length re-import
      // reuse the old hash and skip the new content (r106 critic).
      final stampKeyInCache = '$cacheKey:${raw.length}';
      var stamp = _stampCache[stampKeyInCache];
      if (stamp == null) {
        // Hashing 38 MB is the same seconds-long UI-isolate stall parsing
        // was: a large pack hashes off-thread too (r102 panel). Small packs
        // keep the inline path for widget tests' fake-async zone.
        final hash = !kIsWeb && raw.length >= _offThreadParseBytes
            ? await Isolate.run(() => stableHash(raw))
            : stableHash(raw);
        stamp = '$kQuestionPackParserVersion:${raw.length}:$hash';
        _stampCache[stampKeyInCache] = stamp;
      }
      // Settings values are JSON-encoded text; compare like with like.
      final storedStamp = jsonEncode(stamp);
      try {
        final unchanged = await settings?.getJson(stampKey) == storedStamp;
        // The stamp is cache, not data: a restored backup carries it even
        // though the questions table is rebuilt from assets, so an empty
        // bank must never be skipped.
        // The ledger must still list this pack: a stamp alone can outlive
        // its rows (interrupted backfill, removed-then-readded pack), and
        // skipping would leave its questions out of the bank (r100 panel).
        if (!needsBackfill &&
            unchanged &&
            await repository.hasQuestions() &&
            await repository.isPackRecorded(packId)) {
          continue;
        }
      } catch (_) {
        // An unreadable stamp just means a reload.
      }
      // 38 MB of JSON at 31k questions is seconds of work: parsing it on
      // the UI isolate froze the first Practice/OMR open (r89 panel). Only
      // large packs pay the isolate cost (the web target has none at all),
      // so small packs - and widget tests, whose fake-async zone cannot
      // complete a real isolate - keep parsing inline.
      final parsed = !kIsWeb && raw.length >= _offThreadParseBytes
          ? await Isolate.run(() => parseQuestionPack(raw))
          : parseQuestionPack(raw);
      errors.addAll(<String, String>{
        for (final entry in parsed.errors.entries)
          '$packId#${entry.key}': entry.value,
      });
      // Written in chunks of parsed questions: a single 31k-row batch held
      // every companion at once on a low-end phone (r89 panel). Each chunk
      // is its own batch, so a kill mid-pack leaves a partial pack - the
      // stamp below is written only after the whole loop, so the next start
      // reloads it (idempotent upsert).
      const chunk = 2000;
      for (var start = 0; start < parsed.questions.length; start += chunk) {
        final end = start + chunk > parsed.questions.length
            ? parsed.questions.length
            : start + chunk;
        final entries = [
          for (final q in parsed.questions.sublist(start, end))
            QuestionsCompanion.insert(
              id: q.id,
              exam: q.exam,
              examMask: Value(q.examMask),
              subject: q.subject,
              chapterId: q.chapterId,
              topicId: Value(q.topicId),
              conceptId: Value(q.conceptId),
              type: q.type.code,
              formatCode: Value(q.formatCode),
              difficulty: q.difficulty,
              stemJson: jsonEncode({
                'text': q.stem,
                if (q.imageAsset != null) 'image': q.imageAsset,
                if (q.imageCaption != null) 'caption': q.imageCaption,
                if (q.imageAlt != null) 'alt': q.imageAlt,
              }),
              optionsJson: Value(
                q.options.isEmpty
                    ? null
                    : jsonEncode([for (final o in q.options) o.toJson()]),
              ),
              answerJson: jsonEncode(q.answer.toJson()),
              solutionJson: Value(
                q.solutionSteps.isEmpty
                    ? null
                    : jsonEncode({'steps': q.solutionSteps}),
              ),
              explanation: Value(q.explanation),
              tagsJson: Value(jsonEncode(q.tags)),
              source: Value(q.source),
              isParametric: Value(q.isParametric),
              templateId: Value(q.templateId),
              parentId: Value(q.parentId),
              status: Value(q.status),
              version: Value(q.version),
              canonicalHash: Value(q.canonicalHash),
              randomKey: Value(stableHash(q.id) & 0x7fffffff),
              createdAt: now,
            ),
        ];
        await repository.upsertQuestions(entries);
        inserted += entries.length;
      }
      // The ledger follows the pack, but only a CLEAN parse may retire: an
      // unreadable entry must never count as removed (r97 panel). A clean
      // parse with zero questions is a real empty pack, so it reconciles.
      var ledgerClean = true;
      try {
        final ids = [for (final q in parsed.questions) q.id];
        if (parsed.errors.isEmpty) {
          await repository.reconcilePackQuestions(packId, ids);
        } else if (ids.isNotEmpty) {
          await repository.recordPackQuestions(packId, ids);
        }
      } catch (_) {
        // Reconciliation is upkeep; the upsert above already happened. But
        // the stamp must NOT be written: it would skip the pack forever and
        // its removed questions would never be retired (r104 panel).
        ledgerClean = false;
      }
      if (ledgerClean) {
        _sessionStamps[cacheKey] = stamp;
        try {
          await settings?.setJson(stampKey, storedStamp);
        } catch (_) {
          // The load happened; only the next skip is lost.
        }
      }
    }
    return QuestionPackLoadResult(
      inserted: inserted,
      errors: errors,
      packErrors: packErrors,
    );
  }
}
