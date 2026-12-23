/// The honest weekly digest and milestone rules from the engagement brief
/// (`engagement-honest-brief.md` §2): real numbers, real thresholds, and
/// nothing that manufactures urgency.
///
/// Pure Dart so the wording and the threshold rules are unit-testable.
library;

/// The one accuracy policy shared by the report and the digest: a correct
/// answer counts 1, a partial one 0.5 (it earned some credit), anything else
/// 0, over the attempted total. Null without evidence - never a made-up 0.
///
/// Two different formulas over the same rows used to disagree on one screen
/// (a partial was 0% in one card and 50% in another - round-4 critic).
double? accuracyWithPartial({
  required int correct,
  required int partial,
  required int attempted,
}) {
  if (attempted <= 0) return null;
  return (correct + 0.5 * partial) / attempted;
}

/// One subject's slice of the week.
class SubjectDigest {
  const SubjectDigest({
    required this.subject,
    required this.attempted,
    required this.correct,
    required this.partial,
  });

  final String subject;
  final int attempted;
  final int correct;

  /// Answers that earned some but not all credit.
  final int partial;

  /// 0..1, or null without evidence (never a made-up 0%).
  double? get accuracy => accuracyWithPartial(
    correct: correct,
    partial: partial,
    attempted: attempted,
  );
}

/// Seven days of real study, ready to render.
class WeeklyDigest {
  const WeeklyDigest({
    required this.from,
    required this.to,
    required this.reviews,
    required this.attempts,
    required this.activeDays,
    required this.subjects,
    this.nextBestAction,
  });

  /// Half-open window [from, to): exactly the last seven local days.
  final DateTime from;
  final DateTime to;

  /// Reviews graded in the window.
  final int reviews;

  /// Practice attempts recorded in the window.
  final int attempts;

  /// Days with any activity (0..7).
  final int activeDays;

  /// Per-subject accuracy, strongest evidence first.
  final List<SubjectDigest> subjects;

  /// One line from the coach, or null when nothing stands out.
  final String? nextBestAction;

  /// Nothing happened: the card says so instead of a wall of zeros.
  ///
  /// Mock sittings contribute only to [activeDays], so ignoring it told a
  /// mock-only week that nothing was recorded (round-4 critic).
  bool get isEmpty => reviews == 0 && attempts == 0 && activeDays == 0;
}

/// Builds the digest from counts and aggregated attempt rows.
///
/// [attemptRows] are the practice rows recorded in the window, each carrying
/// its subject and outcome; [nextBestAction] comes from the coach plan, never
/// from a marketing rule.
WeeklyDigest buildWeeklyDigest({
  required DateTime now,
  required int reviews,
  required Iterable<({String subject, bool correct, bool partial})> attemptRows,
  required int activeDays,
  String? nextBestAction,
}) {
  final bySubject = <String, ({int attempted, int correct, int partial})>{};
  var attempts = 0;
  for (final row in attemptRows) {
    attempts++;
    final previous =
        bySubject[row.subject] ?? (attempted: 0, correct: 0, partial: 0);
    bySubject[row.subject] = (
      attempted: previous.attempted + 1,
      correct: previous.correct + (row.correct ? 1 : 0),
      partial: previous.partial + (row.partial ? 1 : 0),
    );
  }
  final subjects = <SubjectDigest>[
    for (final entry in bySubject.entries)
      SubjectDigest(
        subject: entry.key,
        attempted: entry.value.attempted,
        correct: entry.value.correct,
        partial: entry.value.partial,
      ),
  ];
  // Most evidence first, then the name: a stable order for the widget.
  subjects.sort((a, b) {
    final byCount = b.attempted.compareTo(a.attempted);
    return byCount != 0 ? byCount : a.subject.compareTo(b.subject);
  });
  final today = DateTime(now.year, now.month, now.day);
  return WeeklyDigest(
    from: today.subtract(const Duration(days: 6)),
    to: today.add(const Duration(days: 1)),
    reviews: reviews,
    attempts: attempts,
    activeDays: activeDays.clamp(0, 7),
    subjects: subjects,
    nextBestAction: nextBestAction,
  );
}

/// A milestone that is earned by real work, shown once.
enum Milestone {
  /// One hundred graded reviews.
  hundredReviews('100 reviews'),

  /// The first completed full mock.
  firstFullMock('first full mock'),

  /// Ten different chapters practised.
  tenChapters('10 chapters practised');

  const Milestone(this.label);

  final String label;
}

/// Milestones [totalReviews], [fullMocks] and [chaptersPracticed] have
/// reached, in a fixed order.
///
/// The thresholds are the brief's real ones: no confetti economy, no
/// variable rewards, and nothing a purchase can restore.
List<Milestone> reachedMilestones({
  required int totalReviews,
  required int fullMocks,
  required int chaptersPracticed,
}) => <Milestone>[
  if (totalReviews >= 100) Milestone.hundredReviews,
  if (fullMocks >= 1) Milestone.firstFullMock,
  if (chaptersPracticed >= 10) Milestone.tenChapters,
];

/// The reached milestones not shown yet, in the fixed order.
///
/// [shown] holds the persisted [Enum.name]s: each milestone is celebrated
/// once, so the card never repeats it on every open.
List<Milestone> newMilestones({
  required Iterable<Milestone> reached,
  required Set<String> shown,
}) => <Milestone>[
  for (final milestone in reached)
    if (!shown.contains(milestone.name)) milestone,
];
