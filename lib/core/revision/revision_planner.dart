/// Revision planner: turns FSRS card states and mistake patterns into a
/// minute-budgeted daily plan, a 7-day forecast and a per-chapter risk
/// ranking.
///
/// Pure Dart (no Flutter, no Drift) so the maths is unit-testable. The
/// forgetting curve is FSRS-6's own ([Scheduler.retrievability]); the
/// personalisation is a small logistic model trained on this device from the
/// student's own review outcomes - nothing leaves the device.
///
/// Techniques applied (brief: revision-planner-brief.md): spaced repetition
/// over the FSRS-6 forgetting curve, retrieval-practice ordering (review
/// before new drills), interleaving kept for the drill pool, and an
/// explainable on-device risk model instead of a black box.
library;

import 'dart:math' as math;

import '../fsrs/fsrs.dart';

/// One schedulable unit: an Anki-style card or a weak-topic drill question.
final class RevisionCandidate {
  const RevisionCandidate({
    required this.id,
    required this.chapterId,
    required this.stabilityDays,
    required this.lastReviewedAt,
    this.dueAt,
    this.difficulty = 5,
    this.mastery = 0,
    this.causeCounts = const <String, int>{},
    this.wrongStreak = 0,
    this.estimatedSeconds = 60,
  });

  /// Stable id (card id or question id as text).
  final String id;

  /// Syllabus item id the item belongs to.
  final String chapterId;

  /// FSRS stability in days.
  final double stabilityDays;

  /// Last review time (UTC).
  final DateTime lastReviewedAt;

  /// When the scheduler wants it again; null for unscheduled drills.
  final DateTime? dueAt;

  /// FSRS card difficulty 1-10 (a fresh card is 5). The lapse model is
  /// trained on the same `difficulty / 10` scale, so the feature means the
  /// same thing on both sides.
  final int difficulty;

  /// Chapter mastery 0-1 (EWMA from the mastery engine).
  final double mastery;

  /// Cause code -> count (A/R/W/S/T) for this chapter's mistakes.
  final Map<String, int> causeCounts;

  /// Consecutive wrong answers / lapses in the chapter.
  final int wrongStreak;

  /// Expected time for one item, in seconds.
  final int estimatedSeconds;

  bool isDue(DateTime now) => dueAt != null && !dueAt!.isAfter(now);
}

/// FSRS-6 retrievability of [candidate] at [at] (0 when never remembered).
///
/// Reuses the scheduler's own curve instead of a second copy of the formula.
double revisionRetrievability(
  RevisionCandidate candidate,
  DateTime at, {
  Scheduler? scheduler,
}) {
  final s = scheduler ?? Scheduler();
  final card = CardState(
    cardId: 0,
    phase: CardPhase.review,
    // Clamped like the scheduler's own state: stability 0 with 0 elapsed
    // days is 0/0 and a NaN would make the risk sort order-dependent
    // (r96 panel).
    stability: math.max(candidate.stabilityDays, Fsrs6.stabilityMin),
    lastReview: candidate.lastReviewedAt,
  );
  return s.retrievability(card, at);
}

/// On-device logistic model: P(lapse at the next review | features).
///
/// Features, in order (part of the serialized format):
/// 0. 1 - FSRS retrievability now
/// 1. FSRS card difficulty -> 0-1 (same `d/10` scale as training)
/// 2. elapsed days since the last review -> 0-1
///
/// Version 1 also trained on chapter mastery, wrong streak and application
/// share, but those were CURRENT snapshots applied to every historical
/// review - the model learned from information that did not exist at the
/// labelled event - so a temporal split could not validate it (r95 panel).
/// v2 uses only what the review history itself records; older stored
/// weights are rejected and retrained.
///
/// Trained by full-batch gradient descent on the student's own stored
/// reviews; question attempts are NOT samples yet (the brief wants them,
/// r102 panel - backlogged until the attempt model exposes marks per
/// candidate). Weights live in Settings JSON. With fewer than
/// [minSamples] examples [isReady] is false and callers fall back to the
/// FSRS curve alone - no pretend ML.
final class ForgetRiskModel {
  ForgetRiskModel({required List<double> weights, required this.samples})
    : weights = List<double>.unmodifiable(weights);

  static const int featureCount = 3;
  static const int minSamples = 30;

  /// Fewest examples of each outcome (lapsed / not) before a fit is trusted.
  static const int minClassSamples = 3;
  static const int version = 4;

  /// Bias first, then one weight per feature.
  final List<double> weights;

  /// Labelled examples the model was trained on.
  final int samples;

  bool get isReady =>
      samples >= minSamples && weights.length == featureCount + 1;

  /// Student-facing names of the features, in the serialized order.
  static const List<String> featureNames = <String>[
    'cards that are nearly forgotten',
    'hard cards',
    // The absolute timescale: 1-R alone cannot tell a 100-day-old stable
    // card from a 5-day unstable one (r97 panel).
    'long gaps since the last review',
  ];

  /// The feature contributing most to a HIGHER forget-risk for [features],
  /// or null when the model is not ready or nothing raises the risk.
  ///
  /// Contribution is the signed weight x value and only positive ones are
  /// named: a large negative weight (say, high mastery lowering lapse risk)
  /// is protective, and reporting it as a driver told strong chapters
  /// "your own pattern points at a weak chapter" (r89 panel).
  String? topDriver(List<double> features) {
    if (!isReady || features.length != featureCount) return null;
    var best = -1;
    var bestContribution = 0.0;
    for (var i = 0; i < featureCount; i++) {
      final contribution = weights[i + 1] * features[i];
      if (contribution > bestContribution) {
        bestContribution = contribution;
        best = i;
      }
    }
    // A barely positive contribution is noise, not a pattern: naming it
    // turned a weakly trained weight into "your own pattern points at ..."
    // (r96 panel). The threshold is a fifth of the logit scale.
    if (best < 0 || bestContribution < minDriverContribution) return null;
    return featureNames[best];
  }

  /// Smallest weight x value that counts as a real driver (see [topDriver]).
  static const double minDriverContribution = 0.2;

  /// Distinct cards a training set needs before a fit is trusted: samples are
  /// per review, so one heavily reviewed card alone could satisfy
  /// [minSamples] (r96 panel).
  static const int minDistinctCards = 10;

  /// Fraction of the chronologically newest examples kept for the holdout.
  static const double holdoutFraction = 0.2;

  /// Fewest held-out examples before the comparison means anything.
  static const int minHoldoutSamples = 10;

  /// Whether a fit trained on the older [samples] predicts the newer holdout
  /// better than the FSRS-only baseline (1 - retrievability).
  ///
  /// [samples] must be in chronological order, oldest first. The head trains
  /// and the tail scores, so the answer is an honest out-of-sample one; a
  /// model that cannot beat the baseline must not re-rank the plan nor claim
  /// a pattern in the UI (r96 panel).
  static bool beatsBaseline(
    List<({List<double> features, bool lapsed})> samples,
  ) {
    final holdoutSize = (samples.length * holdoutFraction).round();
    if (holdoutSize < minHoldoutSamples) return false;
    final split = samples.length - holdoutSize;
    final model = train(samples.sublist(0, split));
    if (!model.isReady) return false;
    double loss(double p, bool lapsed) {
      final q = p.clamp(1e-6, 1 - 1e-6);
      return lapsed ? -math.log(q) : -math.log(1 - q);
    }

    var modelLoss = 0.0;
    var baselineLoss = 0.0;
    for (final row in samples.sublist(split)) {
      final predicted = model.tryPredict(row.features) ?? 0.5;
      modelLoss += loss(predicted, row.lapsed);
      // The FSRS-only guess is exactly the first feature: P(forget) = 1 - R.
      baselineLoss += loss(row.features[0].clamp(0.0, 1.0), row.lapsed);
    }
    // A bare `modelLoss < baselineLoss` accepts a constant predictor that
    // learned nothing (all weights ~0) and still scraped past a
    // mis-calibrated baseline - the screen then claims "your own forgetting
    // pattern" with no driver. Require learned signal and a real margin
    // (r101 panel).
    final learned = model.weights
        .skip(1)
        .fold<double>(0, (a, w) => a + w.abs());
    if (learned < minLearnedWeight) return false;
    return modelLoss < baselineLoss * (1 - minLossMargin);
  }

  /// The smallest holdout-loss improvement (as a share of the FSRS
  /// baseline) that counts as learning rather than noise.
  static const double minLossMargin = 0.02;

  /// Below this summed |feature weight| the model is effectively constant.
  static const double minLearnedWeight = 0.05;

  static ForgetRiskModel untrained() =>
      ForgetRiskModel(weights: const <double>[], samples: 0);

  /// Predicted lapse probability, or null when the model is not ready.
  double? tryPredict(List<double> features) {
    if (!isReady || features.length != featureCount) return null;
    var z = weights[0];
    for (var i = 0; i < featureCount; i++) {
      z += weights[i + 1] * features[i];
    }
    return 1 / (1 + math.exp(-z));
  }

  /// Fits the model and records how many examples it saw.
  ///
  /// Deterministic full-batch gradient descent with L2, so the same data
  /// always yields the same weights (stored and explained, not magic).
  static ForgetRiskModel train(
    Iterable<({List<double> features, bool lapsed})> data, {
    int epochs = 400,
    double learningRate = 0.2,
    double l2 = 0.01,
  }) {
    final rows = data.toList(growable: false);
    // A short row used to throw a bare RangeError mid-epoch and a long one
    // was silently ignored, while tryPredict rejects both (r105 panel).
    for (final row in rows) {
      if (row.features.length != featureCount) {
        throw ArgumentError.value(
          row.features.length,
          'features',
          'every training row needs exactly $featureCount features',
        );
      }
    }
    final w = List<double>.filled(featureCount + 1, 0);
    if (rows.isEmpty) return ForgetRiskModel(weights: w, samples: 0);
    final positives = rows.where((row) => row.lapsed).length;
    final negatives = rows.length - positives;
    // One class teaches nothing: the fit would push every weight the same
    // way and invert the ranking (a fresh card scoring above a nearly
    // forgotten one). Stay not ready so callers keep the FSRS curve.
    if (positives < minClassSamples || negatives < minClassSamples) {
      return ForgetRiskModel(weights: const <double>[], samples: 0);
    }
    for (var epoch = 0; epoch < epochs; epoch++) {
      final grad = List<double>.filled(featureCount + 1, 0);
      for (final row in rows) {
        var z = w[0];
        for (var i = 0; i < featureCount; i++) {
          z += w[i + 1] * row.features[i];
        }
        final p = 1 / (1 + math.exp(-z));
        final err = p - (row.lapsed ? 1 : 0);
        grad[0] += err;
        for (var i = 0; i < featureCount; i++) {
          grad[i + 1] += err * row.features[i];
        }
      }
      final n = rows.length;
      for (var j = 0; j <= featureCount; j++) {
        w[j] -= learningRate * (grad[j] / n + l2 * w[j]);
      }
    }
    return ForgetRiskModel(weights: w, samples: rows.length);
  }

  Map<String, Object?> toJson() => <String, Object?>{
    'version': version,
    'samples': samples,
    'weights': weights,
  };

  /// Parses stored weights; null when the payload is foreign or corrupt.
  static ForgetRiskModel? fromJson(Map<String, Object?> json) {
    if (json['version'] != version) return null;
    final raw = json['weights'];
    final samples = json['samples'];
    if (raw is! List || samples is! int) return null;
    final weights = <double>[];
    for (final value in raw) {
      // jsonDecode('1e999') is Infinity: a non-finite weight would make the
      // prediction NaN and the risk sort unstable (r94 panel).
      if (value is! num || !value.isFinite) return null;
      weights.add(value.toDouble());
    }
    if (weights.length != featureCount + 1) return null;
    return ForgetRiskModel(weights: weights, samples: samples);
  }
}

/// The model's input vector for one candidate at [now].
List<double> revisionFeatures(
  RevisionCandidate candidate,
  DateTime now, {
  Scheduler? scheduler,
}) {
  final r = revisionRetrievability(candidate, now, scheduler: scheduler);
  final elapsedDays =
      now.difference(candidate.lastReviewedAt).inMinutes / (60 * 24);
  return <double>[
    (1 - r).clamp(0.0, 1.0),
    (candidate.difficulty / 10).clamp(0.0, 1.0),
    // Capped at a month: beyond that the gap is "long" and the effect
    // saturates (the same 0..1 scale as the others).
    (elapsedDays / 30).clamp(0.0, 1.0),
  ];
}

/// P(lapse) from the model when it is ready, else the FSRS forgetting risk.
double revisionRisk(
  RevisionCandidate candidate,
  DateTime now, {
  Scheduler? scheduler,
  ForgetRiskModel? model,
}) {
  final predicted = model?.tryPredict(
    revisionFeatures(candidate, now, scheduler: scheduler),
  );
  if (predicted != null) return predicted;
  return 1 - revisionRetrievability(candidate, now, scheduler: scheduler);
}

/// What a plan entry is for.
enum RevisionKind { review, drill }

/// One item in today's plan.
final class RevisionPlanEntry {
  const RevisionPlanEntry({
    required this.candidate,
    required this.kind,
    required this.risk,
    required this.minutes,
  });

  final RevisionCandidate candidate;
  final RevisionKind kind;

  /// Lapse probability used to order it.
  final double risk;

  final int minutes;
}

/// A budgeted plan plus what it costs to stop early.
final class RevisionPlan {
  const RevisionPlan({
    required this.entries,
    required this.drillCount,
    required this.expectedRecallAfter,
    required this.leftOut,
  });

  final List<RevisionPlanEntry> entries;
  final int drillCount;

  /// Mean FSRS retrievability of the due items left out of the plan: what
  /// stopping now costs. Items that are not due today are not counted.
  final double expectedRecallAfter;

  /// Due items the budget did not fit (0 when the plan clears the backlog).
  final int leftOut;

  int get totalMinutes => entries.fold(0, (sum, e) => sum + e.minutes);
  bool get isEmpty => entries.isEmpty;
}

/// How early a drill may pull a scheduled card forward with no other evidence.
const Duration drillBand = Duration(days: 1);

/// Below this FSRS retrievability a card is fair drill material whatever its
/// due date: the curve already expects the student to have forgotten it.
const double drillRetrievabilityCap = 0.5;

/// Greedy risk-density plan: due reviews first (retrieval practice), then
/// interleaved weak-topic drills, all inside [budgetMinutes].
///
/// A drill may pull a card forward by at most [drillBand] (it is nearly due),
/// or from any distance when the FSRS curve says it is more likely forgotten
/// than not ([drillRetrievabilityCap]): serving a healthy card 30 days early
/// would silently cut its interval and inflate its review count.
RevisionPlan buildRevisionPlan({
  required List<RevisionCandidate> candidates,
  required DateTime now,
  required int budgetMinutes,
  Scheduler? scheduler,
  ForgetRiskModel? model,
  int maxDrills = 5,
}) {
  final s = scheduler ?? Scheduler();
  final due = <({RevisionCandidate c, double risk, double density})>[];
  final drills = <({RevisionCandidate c, double risk, double density})>[];
  for (final c in candidates) {
    final risk = revisionRisk(c, now, scheduler: s, model: model);
    final minutes = math.max(1, (c.estimatedSeconds / 60).ceil());
    // Weak chapters are worth more: value in [1, 2].
    final value = 1 + (1 - c.mastery.clamp(0.0, 1.0));
    final density = risk * value / minutes;
    final row = (c: c, risk: risk, density: density);
    if (c.isDue(now)) {
      due.add(row);
      continue;
    }
    if (c.dueAt != null) {
      final withinBand = c.dueAt!.difference(now) <= drillBand;
      final forgetting =
          revisionRetrievability(c, now, scheduler: s) < drillRetrievabilityCap;
      if (!withinBand && !forgetting) continue;
    }
    drills.add(row);
  }
  due.sort((a, b) => b.density.compareTo(a.density));
  drills.sort((a, b) => b.density.compareTo(a.density));
  // Interleave chapters: with a plain density sort two drills of one chapter
  // could sit adjacent while another chapter waited. Retrieval practice is
  // stronger when topics alternate, and the header always claimed it.
  final interleaved = _interleaveByChapter(drills);

  var remaining = budgetMinutes;
  final entries = <RevisionPlanEntry>[];
  void take(
    List<({RevisionCandidate c, double risk, double density})> rows,
    RevisionKind kind, {
    int? limit,
  }) {
    var taken = 0;
    for (final row in rows) {
      if (limit != null && taken >= limit) break;
      final minutes = math.max(1, (row.c.estimatedSeconds / 60).ceil());
      if (minutes > remaining) continue;
      remaining -= minutes;
      taken++;
      entries.add(
        RevisionPlanEntry(
          candidate: row.c,
          kind: kind,
          risk: row.risk,
          minutes: minutes,
        ),
      );
    }
  }

  take(due, RevisionKind.review);
  take(interleaved, RevisionKind.drill, limit: maxDrills);

  final planned = entries.map((e) => e.candidate.id).toSet();
  // Only the DUE backlog that the budget did not fit: averaging over every
  // unplanned candidate diluted the figure with far-future cards (near 100%
  // retrievability), so "if you stop now" stopped warning (r93 panel).
  final left = due
      .where((row) => !planned.contains(row.c.id))
      .map((row) => row.c)
      .toList();
  final expectedRecallAfter = left.isEmpty
      ? 1.0
      : left
                .map((c) => revisionRetrievability(c, now, scheduler: s))
                .reduce((a, b) => a + b) /
            left.length;

  return RevisionPlan(
    entries: List<RevisionPlanEntry>.unmodifiable(entries),
    drillCount: entries.where((e) => e.kind == RevisionKind.drill).length,
    expectedRecallAfter: expectedRecallAfter,
    leftOut: left.length,
  );
}

/// Round-robin over chapters: highest density first within each, and never
/// two drills of one chapter while another still has one left.
List<({RevisionCandidate c, double risk, double density})> _interleaveByChapter(
  List<({RevisionCandidate c, double risk, double density})> rows,
) {
  final byChapter =
      <String, List<({RevisionCandidate c, double risk, double density})>>{};
  for (final row in rows) {
    byChapter.putIfAbsent(row.c.chapterId, () => []).add(row);
  }
  final ordered = <({RevisionCandidate c, double risk, double density})>[];
  String? last;
  while (ordered.length < rows.length) {
    MapEntry<
      String,
      List<({RevisionCandidate c, double risk, double density})>
    >?
    best;
    for (final entry in byChapter.entries) {
      if (entry.value.isEmpty || entry.key == last) continue;
      if (best == null ||
          entry.value.first.density > best.value.first.density) {
        best = entry;
      }
    }
    // Only the last chapter is left: alternating is no longer possible.
    best ??= byChapter.entries.firstWhere((entry) => entry.value.isNotEmpty);
    ordered.add(best.value.removeAt(0));
    last = best.key;
  }
  return ordered;
}

/// One future day of load and risk.
final class ForecastDay {
  const ForecastDay({
    required this.day,
    required this.dueCount,
    required this.expectedForgetting,
    required this.estimatedMinutes,
  });

  /// End of the forecasted day: the next local midnight, as that instant.
  final DateTime day;
  final int dueCount;

  /// Expected number of those items forgotten by the end of this day if
  /// nothing is reviewed (sum of 1 - retrievability).
  final double expectedForgetting;

  final int estimatedMinutes;
}

/// Seven-day load forecast from the FSRS curve.
List<ForecastDay> forecastRevision({
  required List<RevisionCandidate> candidates,
  required DateTime now,
  int days = 7,
  Scheduler? scheduler,
}) {
  final s = scheduler ?? Scheduler();
  final result = <ForecastDay>[];
  for (var d = 0; d < days; d++) {
    // Local calendar midnights, not start + exact 24 h Durations: in a DST
    // timezone the durations drift an hour from local days even though the
    // rest of the app groups by local days (r96 panel). DateTime normalises
    // an out-of-range day, so day + d crosses months.
    final dayStart = DateTime(now.year, now.month, now.day + d);
    final end = DateTime(now.year, now.month, now.day + d + 1);
    var due = 0;
    var forgetting = 0.0;
    var seconds = 0;
    for (final c in candidates) {
      final dueAt = c.dueAt;
      if (dueAt == null || !dueAt.isBefore(end)) continue;
      // Per-day buckets, half-open [dayStart, end): day 0 also holds the
      // overdue backlog, later days only their own share. The old cumulative
      // count was monotone by construction and could not warn before a spike.
      if (d > 0 && dueAt.isBefore(dayStart)) continue;
      due++;
      forgetting += 1 - revisionRetrievability(c, end, scheduler: s);
      seconds += c.estimatedSeconds;
    }
    result.add(
      ForecastDay(
        day: end,
        dueCount: due,
        expectedForgetting: forgetting,
        estimatedMinutes: (seconds / 60).ceil(),
      ),
    );
  }
  return result;
}

/// Per-chapter risk for the "Weak spots" section.
final class ChapterRevisionRisk {
  const ChapterRevisionRisk({
    required this.chapterId,
    required this.itemCount,
    required this.dueCount,
    required this.averageRetrievability,
    required this.worstWrongStreak,
    required this.causes,
    required this.riskScore,
    required this.topDriver,
  });

  final String chapterId;
  final int itemCount;
  final int dueCount;
  final double averageRetrievability;
  final int worstWrongStreak;
  final Map<String, int> causes;

  /// Mean lapse probability (model when ready, FSRS risk otherwise).
  final double riskScore;

  /// The trained model's strongest reason for this chapter's riskiest card,
  /// or null when the model is not ready.
  final String? topDriver;
}

/// Chapters ranked by risk, strongest first (stable on chapter id).
///
/// The rank is the mean predicted lapse probability, not the "lost marks and
/// cause mix" the brief sketches for this surface: the cause mix is shown as
/// text and marks lost needs per-question maxima the planner does not carry.
/// A deliberate, documented deviation (r97 panel); revisit when the attempt
/// model exposes effective marks per candidate.
List<ChapterRevisionRisk> rankChapterRisks({
  required List<RevisionCandidate> candidates,
  required DateTime now,
  Scheduler? scheduler,
  ForgetRiskModel? model,
}) {
  final s = scheduler ?? Scheduler();
  final byChapter = <String, List<RevisionCandidate>>{};
  for (final c in candidates) {
    byChapter.putIfAbsent(c.chapterId, () => <RevisionCandidate>[]).add(c);
  }
  final rows = <ChapterRevisionRisk>[];
  for (final entry in byChapter.entries) {
    final list = entry.value;
    var risk = 0.0;
    var retrievability = 0.0;
    var due = 0;
    var streak = 0;
    RevisionCandidate? worst;
    var worstRisk = -1.0;
    final causes = <String, int>{};
    for (final c in list) {
      final cardRisk = revisionRisk(c, now, scheduler: s, model: model);
      risk += cardRisk;
      if (cardRisk > worstRisk) {
        worstRisk = cardRisk;
        worst = c;
      }
      retrievability += revisionRetrievability(c, now, scheduler: s);
      if (c.isDue(now)) due++;
      streak = math.max(streak, c.wrongStreak);
      for (final cause in c.causeCounts.entries) {
        // Every card carries the chapter-level map (the bank has no
        // per-card causes), so summing multiplied each count by the card
        // count; the largest count per cause is the honest aggregate.
        final seen = causes[cause.key] ?? 0;
        if (cause.value > seen) causes[cause.key] = cause.value;
      }
    }
    rows.add(
      ChapterRevisionRisk(
        chapterId: entry.key,
        itemCount: list.length,
        dueCount: due,
        averageRetrievability: retrievability / list.length,
        worstWrongStreak: streak,
        causes: Map<String, int>.unmodifiable(causes),
        riskScore: risk / list.length,
        topDriver: worst == null || model == null
            ? null
            : model.topDriver(revisionFeatures(worst, now, scheduler: s)),
      ),
    );
  }
  rows.sort((a, b) {
    final byRisk = b.riskScore.compareTo(a.riskScore);
    if (byRisk != 0) return byRisk;
    return a.chapterId.compareTo(b.chapterId);
  });
  return rows;
}
