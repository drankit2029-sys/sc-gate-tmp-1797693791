/// The researched topic-priority score the coach ranks by.
///
/// Pure Dart so the ordering is unit-testable: the weights come from
/// PLAN-coaching-replacement-v2 §4 - a 0-100 score over due urgency,
/// forgetting risk, confidence-damped weakness, coverage gap (exam-weighted),
/// a recency penalty and an exam-mode boost - and every score carries the
/// reason it won, because a coach that cannot explain itself is not trusted.
library;

/// Everything the score reads about one topic at one moment.
///
/// All ratios are 0..1; a caller without a value leaves the neutral default
/// rather than inventing one.
class TopicPriorityInput {
  const TopicPriorityInput({
    required this.topicId,
    this.dueCount = 0,
    this.dueCap = 20,
    this.forgettingRisk = 0,
    this.mastery = 0,
    this.confidence = 0,
    this.errorRate = 0,
    this.attempts = 0,
    this.mastered = false,
    this.examWeight = 0.5,
    this.daysSincePracticed,
    this.daysToExam,
    this.overridden = false,
  });

  final String topicId;

  /// Cards due in this topic, and the count that reads as "fully urgent".
  final int dueCount;
  final int dueCap;

  /// Mean predicted lapse probability (0..1) from the revision model.
  final double forgettingRisk;

  /// Topic mastery and how much evidence backs it (0..1 each).
  final double mastery;
  final double confidence;

  /// Recent wrong share (0..1).
  final double errorRate;

  /// Questions practised in this topic.
  final int attempts;

  /// The topic's whole syllabus is mastered (coverage flag).
  final bool mastered;

  /// How much this topic counts for the chosen exam (0..1).
  final double examWeight;

  /// Days since the last practice; null when never practised.
  final int? daysSincePracticed;

  /// Days to the exam; null without a date.
  final int? daysToExam;

  /// The student overrode the coach's suggestion for this topic: recorded and
  /// soft-downweighted, never silently dropped.
  final bool overridden;
}

/// One topic's score, its reason and the weighted parts behind it.
class TopicPriority {
  const TopicPriority({
    required this.topicId,
    required this.score,
    required this.rankScore,
    required this.reason,
    required this.parts,
  });

  final String topicId;

  /// 0..100, clamped for display.
  final double score;

  /// The unclamped value ranking uses.
  ///
  /// The documented formula can exceed 100 (the top inputs sum to 106) and
  /// the recency penalty can push it below 0. Ranking on the clamped value
  /// made every saturated topic tie and fall back to id order, erasing both
  /// the differences above 100 and the recency penalty (round-4 critic).
  final double rankScore;

  /// Short student-facing reason for the top driver.
  final String reason;

  /// Weighted contribution per named part, for tests and debugging.
  final Map<String, double> parts;
}

/// The weights, in one place (PLAN-coaching-replacement-v2 §4).
const double topicWeightDue = 0.30;
const double topicWeightForget = 0.25;
const double topicWeightWeak = 0.20;
const double topicWeightCoverage = 0.15;
const double topicWeightExam = 0.10;

/// Scores one topic 0..100.
///
/// `score = 100*(0.30*DueUrgency + 0.25*ForgettingRisk
///   + 0.20*WeakAdj*(0.4+0.6*W) + 0.15*CoverageGap*W + 0.10*W)
///   - 12*RecencyPenalty + ExamModeBoost`
///
/// with W the exam weight (an absent weight is a neutral 0.5, never 0 - a
/// topic would otherwise vanish from the coach), WeakAdj the confidence-
/// damped weakness, CoverageGap {1 not started, .6 in progress, .2 done-but-
/// weak, 0 mastered} and ExamModeBoost consolidating near the exam. An
/// overridden topic keeps its score at half weight instead of disappearing.
TopicPriority topicPriority(TopicPriorityInput input) {
  final dueUrgency = input.dueCap <= 0
      ? 0.0
      : (input.dueCount / input.dueCap).clamp(0.0, 1.0);
  final forgetting = input.forgettingRisk.clamp(0.0, 1.0);
  final weakness =
      0.5 * (1 - input.mastery.clamp(0.0, 1.0)) +
      0.5 * input.errorRate.clamp(0.0, 1.0);
  // Confidence damps: little evidence must not read as proven weakness.
  final weakAdj = weakness * (0.5 + 0.5 * input.confidence.clamp(0.0, 1.0));
  final coverageGap = input.mastered
      ? 0.0
      : input.attempts <= 0
      ? 1.0
      : input.mastery >= 0.7
      ? 0.2
      : 0.6;
  final weight = input.examWeight.clamp(0.0, 1.0);
  final days = input.daysSincePracticed;
  final recencyPenalty = days == null ? 0.0 : (days / 30).clamp(0.0, 1.0);
  final daysToExam = input.daysToExam;
  final examBoost = daysToExam == null || daysToExam < 0
      ? 0.0
      : daysToExam <= 14
      ? 6.0
      : daysToExam <= 45
      ? 3.0
      : 0.0;

  final parts = <String, double>{
    'due': 100 * topicWeightDue * dueUrgency,
    'forgetting': 100 * topicWeightForget * forgetting,
    'weakness': 100 * topicWeightWeak * weakAdj * (0.4 + 0.6 * weight),
    'coverage': 100 * topicWeightCoverage * coverageGap * weight,
    'exam': 100 * topicWeightExam * weight,
    'recency': -12 * recencyPenalty,
    'examBoost': examBoost,
  };
  var raw = parts.values.fold<double>(0, (sum, value) => sum + value);
  if (input.overridden) raw *= 0.5;
  // Rank on the real value; clamp only what is shown.
  final rankScore = raw;
  final score = raw.clamp(0.0, 100.0);

  // The reason names the largest positive part: the honest explanation of
  // why this topic won.
  var top = 'due';
  var topValue = 0.0;
  for (final entry in parts.entries) {
    if (entry.value > topValue) {
      top = entry.key;
      topValue = entry.value;
    }
  }
  final reason = switch (top) {
    'due' =>
      input.dueCount > 0 ? '${input.dueCount} due' : 'nothing else stands out',
    'forgetting' => 'high forgetting risk',
    'weakness' => 'weak topic',
    'coverage' => 'not covered yet',
    'exam' => 'counts for your exam',
    _ => 'balanced',
  };
  return TopicPriority(
    topicId: input.topicId,
    score: score,
    rankScore: rankScore,
    reason: reason,
    parts: Map<String, double>.unmodifiable(parts),
  );
}

/// The topics ranked best-first; ties keep the input order.
List<TopicPriority> rankTopics(Iterable<TopicPriorityInput> topics) {
  final scored = [for (final topic in topics) topicPriority(topic)];
  // List.sort is not stable: tie-break on the id so the coach never flips
  // between two equal topics from one rebuild to the next.
  scored.sort((a, b) {
    final byScore = b.rankScore.compareTo(a.rankScore);
    return byScore != 0 ? byScore : a.topicId.compareTo(b.topicId);
  });
  return scored;
}

/// The best topic, or null when [topics] is empty.
TopicPriority? bestTopic(Iterable<TopicPriorityInput> topics) {
  final ranked = rankTopics(topics);
  return ranked.isEmpty ? null : ranked.first;
}
