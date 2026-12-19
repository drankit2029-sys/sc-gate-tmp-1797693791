# Coach plan

What to do next, from real local state - the first slice of the
coaching-replacement direction.

## Research basis

- **Spaced repetition first.** FSRS schedules each card for its next review;
  skipping a day lowers retention non-linearly, so due reviews always outrank
  new work in the plan.
- **Retrieval practice beats re-reading.** Practice and mock actions point at
  answering questions, never at reading lessons.
- **Exam countdown anchors effort.** A visible days-left number turns an
  abstract syllabus into a weekly cadence; coaching apps put the exam date at
  the centre of onboarding for this reason.
- **Streaks work because they are visible and cheap to keep.** The plan asks
  for the smallest honest action ("one graded review or practice set") rather
  than a full session.
- **Weak-topic targeting** uses the chapter-cause breakdown already computed
  from graded attempts (`attempt_insights.dart`), not a separate model.

## Implementation

- `lib/feature/coach/exam_profile.dart` - exam track (NEET / JEE Main /
  JEE Advanced), exam date and daily question goal, persisted in the settings
  key/value table (so it survives restarts and rides along in backups).
- `lib/feature/coach/coach_plan.dart` - pure planner. Priority order:
  countdown, due reviews, weak-chapter practice (when nothing is due), a timed
  mock (when nothing is due and no weak chapter is known), streak nudge (only
  at zero).
- The dashboard card (`_CoachCard` in `dashboard_screen.dart`) edits the
  profile in place and renders the plan; its actions reuse the existing
  review / OMR / practice routes.

## Deliberately not here yet

- A full onboarding flow (first-run wizard) - the card edits the same profile,
  so the storage is ready for it.
- Push-style daily reminders tied to the plan - the reminder stack already
  exists and can carry the plan text later.
- Per-subject goals or target scores - one daily question goal keeps the
  profile honest until there is data to tune it.
