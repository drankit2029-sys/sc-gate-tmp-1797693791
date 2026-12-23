/// The daily coach plan: what to do next, computed from real local state.
///
/// Pure Dart so the ordering is unit-testable. It only proposes actions the
/// app can already do (review, practice, mock) plus the exam countdown; no
/// marks are estimated.
library;

import 'exam_profile.dart';

/// What kind of action a plan item proposes.
enum CoachActionKind { countdown, review, practice, mock, streak }

/// One item of the daily plan.
class CoachAction {
  const CoachAction({
    required this.kind,
    required this.title,
    required this.detail,
  });

  final CoachActionKind kind;
  final String title;
  final String detail;
}

/// Builds today's plan, most important first.
///
/// The order is a decision, not an accident:
/// 1. the exam countdown (context for everything below),
/// 2. due reviews - spaced repetition decays when skipped,
/// 3. a timed mock when nothing is due - exam-day practice,
/// 4. the streak nudge when today has no activity yet.
///
/// [weakChapterTitle] is an optional named weak chapter; when given and
/// nothing is due, targeted practice outranks a mock.
List<CoachAction> buildCoachPlan({
  required DateTime now,
  required ExamProfile profile,
  required int dueReviews,
  required int streak,
  String? weakChapterTitle,
  String? weakChapterReason,
}) {
  final actions = <CoachAction>[];
  final daysLeft = profile.daysLeft(now);
  // Exam day is a rest day: the countdown says so, so the plan must not
  // contradict it with a timed mock or a fresh practice target (round-4
  // critic).
  final examDay = daysLeft == 0;
  if (daysLeft != null && daysLeft >= 0) {
    actions.add(
      CoachAction(
        kind: CoachActionKind.countdown,
        title: daysLeft == 0
            ? '${profile.track.label} is today'
            : '$daysLeft day${daysLeft == 1 ? '' : 's'} to '
                  '${profile.track.label}',
        detail: daysLeft == 0
            ? 'Sit one final light revision set, then rest.'
            : 'Aim for ${profile.dailyQuestionGoal} questions today.',
      ),
    );
  }
  if (dueReviews > 0) {
    actions.add(
      CoachAction(
        kind: CoachActionKind.review,
        title: 'Clear $dueReviews due review${dueReviews == 1 ? '' : 's'}',
        detail: examDay
            ? 'Light revision only - stop early and rest before the paper.'
            : 'The FSRS queue decays fastest when a day is skipped.',
      ),
    );
  }
  final weak = weakChapterTitle;
  if (!examDay && dueReviews == 0 && weak != null && weak.isNotEmpty) {
    actions.add(
      CoachAction(
        kind: CoachActionKind.practice,
        title: 'Practise $weak',
        // The priority score's own reason: a coach that cannot explain why
        // is not trusted (PLAN-coaching-replacement-v2 §4).
        detail: weakChapterReason == null
            ? 'Your most costly chapter in recent attempts.'
            : 'Top priority: $weakChapterReason.',
      ),
    );
  } else if (!examDay && dueReviews == 0 && (weak == null || weak.isEmpty)) {
    actions.add(
      const CoachAction(
        kind: CoachActionKind.mock,
        title: 'Sit a timed mock',
        detail: 'Nothing is due: practise under the real clock instead.',
      ),
    );
  }
  if (streak == 0) {
    actions.add(
      const CoachAction(
        kind: CoachActionKind.streak,
        title: 'Start today\'s streak',
        detail: 'One graded review, practice set or mock keeps it alive.',
      ),
    );
  }
  return actions;
}
