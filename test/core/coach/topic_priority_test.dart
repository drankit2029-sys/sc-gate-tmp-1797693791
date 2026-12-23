// The researched topic-priority score: the ordering rules the coach relies
// on, pinned so a weight or normaliser edit cannot silently reshape it.

import 'package:flutter_test/flutter_test.dart';
import 'package:study_companion/core/coach/topic_priority.dart';

TopicPriorityInput topic({
  String id = 't',
  int dueCount = 0,
  double forgettingRisk = 0,
  double mastery = 0,
  double confidence = 0,
  double errorRate = 0,
  int attempts = 0,
  bool mastered = false,
  double examWeight = 0.5,
  int? daysSincePracticed,
  int? daysToExam,
  bool overridden = false,
}) => TopicPriorityInput(
  topicId: id,
  dueCount: dueCount,
  forgettingRisk: forgettingRisk,
  mastery: mastery,
  confidence: confidence,
  errorRate: errorRate,
  attempts: attempts,
  mastered: mastered,
  examWeight: examWeight,
  daysSincePracticed: daysSincePracticed,
  daysToExam: daysToExam,
  overridden: overridden,
);

void main() {
  test('the score stays inside 0..100 and is monotone in each driver', () {
    expect(topicPriority(topic()).score, inInclusiveRange(0, 100));
    final base = topicPriority(topic()).score;
    expect(topicPriority(topic(dueCount: 20)).score, greaterThan(base));
    expect(topicPriority(topic(forgettingRisk: 1)).score, greaterThan(base));
    expect(
      topicPriority(topic(mastery: 0, errorRate: 1, confidence: 1)).score,
      greaterThan(base),
    );
    expect(
      topicPriority(topic(attempts: 0, examWeight: 1)).score,
      greaterThan(topicPriority(topic(attempts: 0, examWeight: 0.2)).score),
    );
  });

  test('a due backlog outranks an untouched topic of equal weight', () {
    final due = topicPriority(topic(id: 'due', dueCount: 20));
    final fresh = topicPriority(topic(id: 'fresh'));
    expect(due.score, greaterThan(fresh.score));
    expect(due.reason, '20 due');
  });

  test('confidence damps weakness: little evidence is not proven weakness', () {
    final unsure = topicPriority(topic(mastery: 0, confidence: 0));
    final proven = topicPriority(topic(mastery: 0, confidence: 1));
    expect(proven.score, greaterThan(unsure.score));
  });

  test('coverage gap shrinks as the topic is covered', () {
    double coverage(int attempts, bool mastered, double mastery) =>
        topicPriority(
          topic(attempts: attempts, mastered: mastered, mastery: mastery),
        ).parts['coverage']!;
    expect(coverage(0, false, 0), greaterThan(coverage(5, false, 0.3)));
    expect(coverage(5, false, 0.3), greaterThan(coverage(5, false, 0.8)));
    expect(coverage(5, false, 0.8), greaterThan(coverage(5, true, 1)));
    expect(coverage(5, true, 1), 0);
  });

  test('recency penalizes stale topics and the exam boost nears the date', () {
    final fresh = topicPriority(topic(daysSincePracticed: 0)).score;
    final stale = topicPriority(topic(daysSincePracticed: 60)).score;
    expect(stale, lessThan(fresh));
    expect(
      topicPriority(topic(daysToExam: 7)).score,
      greaterThan(topicPriority(topic(daysToExam: 200)).score),
    );
  });

  test('an override halves the score instead of hiding the topic', () {
    final normal = topicPriority(topic(dueCount: 10, forgettingRisk: 0.8));
    final overridden = topicPriority(
      topic(dueCount: 10, forgettingRisk: 0.8, overridden: true),
    );
    expect(overridden.score, closeTo(normal.score / 2, 1e-9));
    expect(overridden.score, greaterThan(0));
  });

  test('ranking is best-first with a stable id tie-break', () {
    final ranked = rankTopics([
      topic(id: 'b', dueCount: 5),
      topic(id: 'a', dueCount: 5),
      topic(id: 'c', dueCount: 20),
    ]);
    expect(ranked.first.topicId, 'c');
    // Equal scores order by id, never by input order.
    expect([ranked[1].topicId, ranked[2].topicId], ['a', 'b']);
    expect(bestTopic(const <TopicPriorityInput>[]), isNull);
  });

  test('the reason names the largest weighted part', () {
    expect(
      topicPriority(topic(forgettingRisk: 1)).reason,
      'high forgetting risk',
    );
    expect(
      topicPriority(topic(attempts: 0, examWeight: 1)).reason,
      'not covered yet',
    );
  });

  test('ranking keeps the differences above the display clamp', () {
    TopicPriorityInput saturated({required String id, required int days}) =>
        topic(
          id: id,
          dueCount: 20,
          forgettingRisk: 1,
          confidence: 1,
          errorRate: 1,
          examWeight: 1,
          daysToExam: days,
        );
    final near = topicPriority(saturated(id: 'near', days: 7));
    final far = topicPriority(saturated(id: 'far', days: 60));
    // Both display as 100, but the documented formula differs (106 vs 103):
    // ranking on the clamped value tied them and fell back to id order.
    expect(near.score, 100);
    expect(far.score, 100);
    expect(near.rankScore, greaterThan(far.rankScore));
    expect(
      rankTopics([saturated(id: 'far', days: 60)]).first.rankScore,
      far.rankScore,
    );
    expect(
      rankTopics([
        saturated(id: 'far', days: 60),
        saturated(id: 'near', days: 7),
      ]).first.topicId,
      'near',
    );
  });

  test('a non-finite stored value cannot poison the score', () {
    // The scorer itself clamps, so a NaN risk cannot poison the score.
    expect(
      topicPriority(topic(forgettingRisk: double.nan)).score,
      inInclusiveRange(0, 100),
    );
  });
}
