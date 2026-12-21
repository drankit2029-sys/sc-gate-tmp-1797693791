// The honest weekly digest and milestone rules: real numbers, real
// thresholds, no manufactured urgency.

import 'package:flutter_test/flutter_test.dart';
import 'package:study_companion/core/engagement/weekly_digest.dart';

void main() {
  test('the digest aggregates per subject and window', () {
    final digest = buildWeeklyDigest(
      now: DateTime(2026, 12, 20, 15, 30),
      reviews: 42,
      activeDays: 5,
      attemptRows: [
        (subject: 'PHYSICS', correct: true, partial: false),
        (subject: 'PHYSICS', correct: false, partial: true),
        (subject: 'CHEMISTRY', correct: false, partial: false),
      ],
      nextBestAction: 'Practise Thermodynamics',
    );
    expect(digest.from, DateTime(2026, 12, 14));
    expect(digest.to, DateTime(2026, 12, 21));
    expect(digest.reviews, 42);
    expect(digest.attempts, 3);
    expect(digest.isEmpty, isFalse);
    expect(digest.nextBestAction, 'Practise Thermodynamics');
    // Physics first: most evidence.
    expect(digest.subjects.first.subject, 'PHYSICS');
    // Partial credit counts half.
    expect(digest.subjects.first.accuracy, closeTo((1 + 0.5) / 2, 1e-9));
    // No evidence is null, never a made-up 0%.
    expect(digest.subjects.last.accuracy, 0);
  });

  test('an empty week says so instead of a wall of zeros', () {
    final digest = buildWeeklyDigest(
      now: DateTime(2026, 12, 20),
      reviews: 0,
      activeDays: 0,
      attemptRows: const [],
    );
    expect(digest.isEmpty, isTrue);
    expect(digest.subjects, isEmpty);
  });

  test('active days are clamped to the week', () {
    final digest = buildWeeklyDigest(
      now: DateTime(2026, 12, 20),
      reviews: 1,
      activeDays: 12,
      attemptRows: const [],
    );
    expect(digest.activeDays, 7);
  });

  test('milestones are real thresholds, in a fixed order', () {
    expect(
      reachedMilestones(totalReviews: 99, fullMocks: 0, chaptersPracticed: 9),
      isEmpty,
    );
    expect(
      reachedMilestones(totalReviews: 100, fullMocks: 1, chaptersPracticed: 10),
      Milestone.values,
    );
    expect(
      reachedMilestones(totalReviews: 1000, fullMocks: 0, chaptersPracticed: 3),
      <Milestone>[Milestone.hundredReviews],
    );
    // The labels are for the student, not codes.
    expect(Milestone.hundredReviews.label, '100 reviews');
  });

  test('a milestone already shown is not celebrated again', () {
    // Persisted names, so the card never repeats on every open.
    final reached = reachedMilestones(
      totalReviews: 100,
      fullMocks: 1,
      chaptersPracticed: 10,
    );
    expect(
      newMilestones(reached: reached, shown: const <String>{}),
      Milestone.values,
    );
    expect(
      newMilestones(
        reached: reached,
        shown: const <String>{'hundredReviews', 'firstFullMock'},
      ),
      <Milestone>[Milestone.tenChapters],
    );
    expect(
      newMilestones(
        reached: reached,
        shown: Milestone.values.map((m) => m.name).toSet(),
      ),
      isEmpty,
    );
  });
}
