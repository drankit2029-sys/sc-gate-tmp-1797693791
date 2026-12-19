/// Real-exam topic weightage for mock papers.
///
/// The owner asked that a mock test use the question distribution of the
/// real exam per topic. The numbers come from official past papers
/// (assets/exam_weights.json carries the source and the per-exam counts),
/// not from guesses: every question of every available paper was mapped to
/// a syllabus item and counted.
///
/// Only counts are stored - a chapter with no observed question is not
/// impossible, just rarer, so every weight keeps a floor instead of being
/// zero. When no weights exist for an exam (no papers collected yet), every
/// question weighs the same and sampling is exactly the old uniform one.
library;

import 'dart:convert';
import 'dart:math';

import 'package:flutter/services.dart' show AssetBundle, rootBundle;

import '../question/question.dart';

/// Which asset carries the table; overridable in tests.
const String examWeightsAsset = 'assets/exam_weights.json';

/// One exam's observed topic counts.
final class ExamWeightTable {
  const ExamWeightTable({required this.papers, required this.counts});

  /// Number of official papers the counts come from.
  final int papers;

  /// Syllabus item id -> questions observed across all papers.
  final Map<String, int> counts;
}

/// Weight tables per exam config id (`neet-2025/26`, `jee-main`,
/// `jee-advanced` - the ids in [ExamConfigs], not the bare exam tags).
final class ExamWeights {
  const ExamWeights(this.tables);

  /// No data: every question weighs the same.
  static const ExamWeights none = ExamWeights(<String, ExamWeightTable>{});

  final Map<String, ExamWeightTable> tables;

  /// Parses the asset shape:
  /// `{"exams": {"JEE_ADV": {"papers": 20, "counts": {"phy-...": 30}}}}`.
  factory ExamWeights.fromJson(Map<String, Object?> json) {
    final exams = json['exams'];
    if (exams is! Map<String, Object?>) return none;
    final tables = <String, ExamWeightTable>{};
    for (final entry in exams.entries) {
      final table = entry.value;
      if (table is! Map<String, Object?>) continue;
      final counts = table['counts'];
      if (counts is! Map<String, Object?>) continue;
      tables[entry.key] = ExamWeightTable(
        papers: (table['papers'] as num?)?.toInt() ?? 1,
        counts: {
          for (final c in counts.entries)
            if (c.value is num) c.key: (c.value as num).toInt(),
        },
      );
    }
    return ExamWeights(tables);
  }

  /// Reads [examWeightsAsset]; a missing or unreadable asset is simply no
  /// data (the mock stays uniform) rather than an error.
  static Future<ExamWeights> load([AssetBundle? bundle]) async {
    try {
      final text = await (bundle ?? rootBundle).loadString(examWeightsAsset);
      final decoded = jsonDecode(text);
      if (decoded is Map<String, Object?>) return ExamWeights.fromJson(decoded);
    } catch (_) {
      // Fall through: no weights is a valid state.
    }
    return none;
  }

  /// Whether [examConfig] has real numbers.
  bool hasDataFor(String examConfig) => tables.containsKey(examConfig);

  /// Relative sampling weight of [chapterId] in [examConfig].
  ///
  /// A chapter's weight is its per-paper rate plus a floor of one, so a
  /// topic never observed in the collected papers is down-weighted, not
  /// impossible - the papers are a finite sample.
  double weightOf(String examConfig, String chapterId) {
    final table = tables[examConfig];
    if (table == null) return 1;
    final observed = table.counts[chapterId] ?? 0;
    return 1 + observed / table.papers;
  }
}

/// Picks up to [n] of [pool] without replacement, weighted by [weight].
///
/// Efraimidis-Spirakis: each item gets the key `u^(1/w)` (u uniform in
/// (0, 1]) and the largest keys win. Deterministic for a given [random]
/// stream and always yields distinct items in key order.
List<Question> weightedTake(
  List<Question> pool,
  int n,
  Random random,
  double Function(Question) weight,
) {
  if (n <= 0) return const <Question>[];
  if (pool.length <= n) return List<Question>.of(pool);
  final keyed = <(double, int)>[];
  for (var i = 0; i < pool.length; i++) {
    final w = weight(pool[i]);
    final u = random.nextDouble();
    // u can be exactly 0: clamp so the log stays finite.
    final key = w <= 0 ? -1.0 : log(u <= 0 ? 1e-12 : u) / w;
    keyed.add((key, i));
  }
  keyed.sort((a, b) {
    final byKey = b.$1.compareTo(a.$1);
    return byKey != 0 ? byKey : a.$2.compareTo(b.$2);
  });
  return [for (final entry in keyed.take(n)) pool[entry.$2]];
}
