/// What "today" looks like, computed from real data only.
///
/// Honest engagement (brief: engagement-honest-brief.md): the goal ring
/// fills only with completed reviews, the streak counts real study days and
/// nothing here manufactures urgency or rewards checking the app.
library;

/// One day's snapshot.
final class TodaySnapshot {
  const TodaySnapshot({required this.goalTotal, required this.completed});

  /// Reviews the day aims for (fixed when the day starts, so finishing
  /// early does not shrink the goal).
  final int goalTotal;

  /// Reviews completed since local midnight.
  final int completed;

  /// Progress toward the goal, capped at 1.
  double get goalFraction {
    if (goalTotal <= 0) return completed > 0 ? 1 : 0;
    final fraction = completed / goalTotal;
    return fraction < 0 ? 0 : (fraction > 1 ? 1 : fraction);
  }

  bool get isDone => goalTotal > 0 ? completed >= goalTotal : completed > 0;

  /// One honest line, no pressure copy.
  ///
  /// Not "reviews left": the count folds reviews, practice questions and one
  /// row per finished mock (a 180-question mock counts once), so the copy
  /// names no single unit (r103 panel).
  String get headline {
    if (isDone) return 'Today\'s goal is done.';
    if (goalTotal == 0) return 'Nothing is due today.';
    final left = goalTotal - completed;
    return '$left to go today.';
  }

  /// The ring label, e.g. `12 / 20`.
  String get progressLabel => '$completed / $goalTotal';
}
