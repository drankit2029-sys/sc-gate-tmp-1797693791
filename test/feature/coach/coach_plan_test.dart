/// Coach plan ordering: the priority rules documented on [buildCoachPlan].
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:study_companion/feature/coach/coach_plan.dart';
import 'package:study_companion/feature/coach/exam_profile.dart';

void main() {
  final now = DateTime(2026, 9, 1, 10);
  final profile = ExamProfile(examDate: DateTime(2026, 12, 10));

  List<CoachActionKind> kinds(List<CoachAction> actions) => [
    for (final action in actions) action.kind,
  ];

  test('countdown comes first when a date is set', () {
    final plan = buildCoachPlan(
      now: now,
      profile: profile,
      dueReviews: 5,
      streak: 3,
    );
    expect(plan.first.kind, CoachActionKind.countdown);
    expect(plan.first.title, '100 days to NEET');
  });

  test('exam day and past dates', () {
    final today = buildCoachPlan(
      now: now,
      profile: ExamProfile(examDate: DateTime(2026, 9, 1)),
      dueReviews: 0,
      streak: 1,
    );
    expect(today.first.title, 'NEET is today');
    // Exam day is a rest day: no timed mock or practice target contradicts
    // the countdown's advice.
    expect(kinds(today), isNot(contains(CoachActionKind.mock)));
    expect(kinds(today), isNot(contains(CoachActionKind.practice)));
    final todayWithDue = buildCoachPlan(
      now: now,
      profile: ExamProfile(examDate: DateTime(2026, 9, 1)),
      dueReviews: 4,
      streak: 1,
    );
    expect(kinds(todayWithDue), contains(CoachActionKind.review));
    expect(todayWithDue[1].detail, contains('Light revision only'));
    final past = buildCoachPlan(
      now: now,
      profile: ExamProfile(examDate: DateTime(2026, 8, 1)),
      dueReviews: 0,
      streak: 1,
    );
    // A past date stops counting down instead of showing negative days.
    expect(kinds(past), isNot(contains(CoachActionKind.countdown)));
  });

  test('no date, no countdown', () {
    final plan = buildCoachPlan(
      now: now,
      profile: const ExamProfile(),
      dueReviews: 2,
      streak: 1,
    );
    expect(kinds(plan), <CoachActionKind>[CoachActionKind.review]);
  });

  test('due reviews outrank practice and mock', () {
    final plan = buildCoachPlan(
      now: now,
      profile: const ExamProfile(),
      dueReviews: 7,
      streak: 1,
      weakChapterTitle: 'Thermodynamics',
    );
    expect(kinds(plan), <CoachActionKind>[CoachActionKind.review]);
    expect(plan.single.title, 'Clear 7 due reviews');
  });

  test('weak chapter practice when nothing is due', () {
    final plan = buildCoachPlan(
      now: now,
      profile: const ExamProfile(),
      dueReviews: 0,
      streak: 1,
      weakChapterTitle: 'Thermodynamics',
    );
    expect(kinds(plan), <CoachActionKind>[CoachActionKind.practice]);
    expect(plan.single.title, 'Practise Thermodynamics');
    // Without a reason the old copy stays.
    expect(plan.single.detail, contains('most costly chapter'));
  });

  test('the priority score explains why a weak chapter won', () {
    final plan = buildCoachPlan(
      now: now,
      profile: const ExamProfile(),
      dueReviews: 0,
      streak: 1,
      weakChapterTitle: 'Thermodynamics',
      weakChapterReason: 'high forgetting risk',
    );
    expect(plan.single.detail, 'Top priority: high forgetting risk.');
  });

  test('a mock when nothing is due and no weak chapter is known', () {
    final plan = buildCoachPlan(
      now: now,
      profile: const ExamProfile(),
      dueReviews: 0,
      streak: 1,
    );
    expect(kinds(plan), <CoachActionKind>[CoachActionKind.mock]);
  });

  test('the streak nudge appears only at zero', () {
    final zero = buildCoachPlan(
      now: now,
      profile: const ExamProfile(),
      dueReviews: 1,
      streak: 0,
    );
    expect(kinds(zero), <CoachActionKind>[
      CoachActionKind.review,
      CoachActionKind.streak,
    ]);
    final alive = buildCoachPlan(
      now: now,
      profile: const ExamProfile(),
      dueReviews: 1,
      streak: 1,
    );
    expect(kinds(alive), isNot(contains(CoachActionKind.streak)));
  });

  test('singular wording for one due review', () {
    final plan = buildCoachPlan(
      now: now,
      profile: const ExamProfile(),
      dueReviews: 1,
      streak: 1,
    );
    expect(plan.single.title, 'Clear 1 due review');
  });
}
