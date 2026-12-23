/// Chapter-wise mastery heatmap for the progress report.
///
/// The Progress surface is where the coaching vision puts the mastery
/// heatmap (PLAN-coaching-replacement-v2.md §1, P7): one cell per chapter
/// with real evidence, weakest first, so the map answers "what should I work
/// on" at a glance instead of decorating the page.
///
/// Design: colour is never the only signal - every cell carries a spoken
/// label and the legend names each band in words. All colours come from the
/// theme's roles.
library;

import 'package:material_ui/material_ui.dart';

import '../common/feature_metrics.dart';

/// One chapter's mastery evidence.
typedef MasteryCell = ({
  String chapterId,
  String title,
  double mastery,
  int attempts,
});

/// The five mastery bands, weakest first.
///
/// The cut points mirror [MasteryState.isWeak]'s 0.55 line so the map and the
/// coach's weak-topic flag cannot disagree.
enum MasteryBand {
  starting('0-25%'),
  shaky('25-45%'),
  developing('45-55%'),
  solid('55-75%'),
  strong('75-100%');

  const MasteryBand(this.label);

  /// Range shown in the legend.
  final String label;

  static MasteryBand of(double mastery) {
    if (mastery < 0.25) return starting;
    if (mastery < 0.45) return shaky;
    if (mastery < 0.55) return developing;
    if (mastery < 0.75) return solid;
    return strong;
  }

  /// The band's fill for a scheme.
  ///
  /// One hue at increasing strength for the top three bands, the error role
  /// for the two below the weak line - a student should see at once that the
  /// red end is the one worth practising. Every fill is pushed to the 3:1
  /// non-text contrast of WCAG 1.4.11 against the card: the container roles
  /// are made to carry text on top, not to stand alone as 18 px data marks
  /// (errorContainer was 1.24:1 - r100 panel).
  Color color(ColorScheme scheme) => _readable(
    switch (this) {
      starting => scheme.error,
      // Mixed toward the card first: the dark scheme's errorContainer is
      // the SAME #FFB4AB as its error, so a plain role switch made two
      // bands (and two legend swatches) indistinguishable (r104 panel).
      // _readable below lifts the softened tone back to 3:1.
      shaky => Color.lerp(
        scheme.errorContainer,
        scheme.surfaceContainerLow,
        0.45,
      )!,
      developing => scheme.tertiaryContainer,
      solid => scheme.secondaryContainer,
      strong => scheme.primary,
    },
    scheme.surfaceContainerLow,
    scheme.onSurface,
  );
}

/// WCAG contrast ratio between two opaque colours.
double _contrast(Color a, Color b) {
  final la = a.computeLuminance();
  final lb = b.computeLuminance();
  final hi = la > lb ? la : lb;
  final lo = la > lb ? lb : la;
  return (hi + 0.05) / (lo + 0.05);
}

/// [base] darkened toward [ink] until it reaches [minRatio] against
/// [background].
///
/// Deterministic and theme-aware; the heatmap's contrast test holds the
/// result to the bar in both themes.
Color _readable(
  Color base,
  Color background,
  Color ink, {
  double minRatio = 3,
}) {
  var result = base;
  for (
    var step = 0;
    step < 10 && _contrast(result, background) < minRatio;
    step++
  ) {
    result = Color.lerp(result, ink, 0.12)!;
  }
  return result;
}

/// A wrapped grid of chapter cells plus its legend.
class MasteryHeatmap extends StatelessWidget {
  const MasteryHeatmap({super.key, required this.cells, this.onPractise});

  /// Chapters with evidence; the widget sorts them weakest first.
  final List<MasteryCell> cells;

  /// Opens practice for a chapter; null keeps the map read-only.
  ///
  /// The cells themselves stay 18 px data marks (a 48 dp target per cell would
  /// triple the map's height), so the action is one full-size button naming
  /// the weakest chapter.
  final void Function(String chapterId, String title)? onPractise;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final sorted = cells.toList()
      ..sort((a, b) {
        final byMastery = a.mastery.compareTo(b.mastery);
        return byMastery != 0 ? byMastery : a.chapterId.compareTo(b.chapterId);
      });
    return Card(
      key: const ValueKey('mastery-heatmap'),
      child: Padding(
        padding: const EdgeInsets.all(FeatureMetrics.cardPadding),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Expanded(
                  child: Text(
                    'Chapter mastery',
                    style: theme.textTheme.titleMedium,
                  ),
                ),
                if (onPractise != null && sorted.isNotEmpty)
                  TextButton(
                    key: const ValueKey('heatmap-practise'),
                    onPressed: () =>
                        onPractise!(sorted.first.chapterId, sorted.first.title),
                    child: const Text('Practise weakest'),
                  ),
              ],
            ),
            const SizedBox(height: 4),
            Text(
              'Every chapter you have practised, weakest first.',
              style: theme.textTheme.bodySmall?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
            const SizedBox(height: FeatureMetrics.controlGap),
            Wrap(
              spacing: 4,
              runSpacing: 4,
              children: [for (final cell in sorted) _MasterySquare(cell: cell)],
            ),
            const SizedBox(height: FeatureMetrics.controlGap),
            Wrap(
              spacing: 12,
              runSpacing: 4,
              children: [
                for (final band in MasteryBand.values)
                  Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      ExcludeSemantics(
                        child: Container(
                          width: 10,
                          height: 10,
                          decoration: BoxDecoration(
                            color: band.color(theme.colorScheme),
                            borderRadius: BorderRadius.circular(2),
                          ),
                        ),
                      ),
                      const SizedBox(width: 4),
                      Text(band.label, style: theme.textTheme.labelSmall),
                    ],
                  ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

/// One chapter: a filled square whose meaning is spoken, not only shown.
class _MasterySquare extends StatelessWidget {
  const _MasterySquare({required this.cell});

  final MasteryCell cell;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final band = MasteryBand.of(cell.mastery);
    final percent = (cell.mastery * 100).round();
    return Tooltip(
      message:
          '${cell.title}: $percent% mastery over ${cell.attempts} '
          'attempt${cell.attempts == 1 ? '' : 's'}',
      child: Semantics(
        label:
            '${cell.title}: $percent percent mastery, ${band.label} band, '
            '${cell.attempts} attempt${cell.attempts == 1 ? '' : 's'}',
        child: Container(
          key: ValueKey('mastery-${cell.chapterId}'),
          width: 18,
          height: 18,
          decoration: BoxDecoration(
            color: band.color(theme.colorScheme),
            borderRadius: BorderRadius.circular(3),
          ),
        ),
      ),
    );
  }
}
