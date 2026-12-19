/// The JEE question palette.
///
/// Split out of `jee_cbt_screen.dart` (round 26 panel: the attempt State is a
/// god file). Pure view: navigation goes back to the screen through callbacks,
/// and the subject summary is derived from the questions alone.
library;

import 'package:material_ui/material_ui.dart';

import '../../core/import/paper_import.dart';
import '../common/feature_colors.dart';
import '../common/feature_metrics.dart';
import '../common/palette_bubble.dart';
import '../common/palette_state.dart';
import 'omr_engine.dart';

enum JeeSubject { physics, chemistry, mathematics, general }

extension JeeSubjectLabel on JeeSubject {
  String get label => switch (this) {
    JeeSubject.physics => 'Physics',
    JeeSubject.chemistry => 'Chemistry',
    JeeSubject.mathematics => 'Mathematics',
    JeeSubject.general => 'General',
  };
}

/// Tolerant subject derivation from the 119-seed syllabus id prefixes.
///
/// Unknown/absent ids fall back to [JeeSubject.general]; the UI never invents
/// a subject for them.
JeeSubject jeeSubjectFor(String syllabusItemId) {
  final id = syllabusItemId.trim().toLowerCase();
  if (id.startsWith('phy')) return JeeSubject.physics;
  if (id.startsWith('chem')) return JeeSubject.chemistry;
  if (id.startsWith('math')) return JeeSubject.mathematics;
  return JeeSubject.general;
}

class JeePaletteCard extends StatelessWidget {
  const JeePaletteCard({
    super.key,
    required this.questions,
    required this.answers,
    required this.currentIndex,
    required this.visited,
    required this.onGoTo,
  });

  final List<PaperQuestion> questions;
  final Map<int, Answer> answers;
  final int currentIndex;
  final Set<int> visited;
  final void Function(int index) onGoTo;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final subjects = <JeeSubject, int>{};
    for (final question in questions) {
      final subject = jeeSubjectFor(question.syllabusItemId);
      subjects[subject] = (subjects[subject] ?? 0) + 1;
    }
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(FeatureMetrics.omrPalettePadding),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Wrap(
              spacing: 12,
              runSpacing: 4,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                Text('Question palette', style: theme.textTheme.titleSmall),
                for (final state in const [
                  PaletteState.answered,
                  PaletteState.notAnswered,
                  PaletteState.notVisited,
                  PaletteState.marked,
                  PaletteState.answeredAndMarked,
                ])
                  paletteLegend(theme, state, _paletteColors(theme, state).$1),
              ],
            ),
            const SizedBox(height: 6),
            Text(
              [
                for (final entry in subjects.entries)
                  '${entry.key.label} ${entry.value}',
              ].join(' · '),
              key: const ValueKey('jee-subject-summary'),
              style: theme.textTheme.bodySmall,
            ),
            const SizedBox(height: FeatureMetrics.controlGap),
            SizedBox(
              // Full card width: Wrap shrink-wraps to its runs, so without
              // this the centred alignment has no slack to distribute.
              width: double.infinity,
              child: LayoutBuilder(
                builder: (context, constraints) {
                  // Whole-pixel centring, same as the NEET palette: a row is
                  // 6 * 48 + 5 * 6 = 318 px (even), so an even content width
                  // gives an integer half-slack and the 2 px current ring is
                  // fully painted instead of straddling a pixel boundary.
                  final odd = constraints.maxWidth % 2;
                  return Padding(
                    padding: EdgeInsets.only(right: odd),
                    child: Wrap(
                      key: const ValueKey('jee-palette-wrap'),
                      // Centred for the same reason as the NEET palette: six
                      // 48 px columns plus five 6 px gaps are 318 px of the
                      // content box, and start alignment pools all the slack
                      // on the right.
                      alignment: WrapAlignment.center,
                      spacing: FeatureMetrics.omrPaletteBubbleGap,
                      runSpacing: FeatureMetrics.omrPaletteBubbleGap,
                      children: [
                        for (var index = 0; index < questions.length; index++)
                          _paletteBubble(context, index),
                      ],
                    ),
                  );
                },
              ),
            ),
          ],
        ),
      ),
    );
  }

  PaletteState _paletteState(int index) {
    final answer = answers[index];
    return paletteStateOf(
      answered: answer?.isAnswered ?? false,
      marked: answer?.isMarkedForReview ?? false,
      visited: visited.contains(index),
      current: index == currentIndex,
    );
  }

  (Color, Color) _paletteColors(ThemeData theme, PaletteState state) {
    final scheme = theme.colorScheme;
    return switch (state) {
      // Not visited is the only state drawn on the nested tone; onSurface is
      // 9.43:1 there in dark mode, so the brightness-aware foreground keeps
      // the maximum headroom.
      PaletteState.notVisited => (
        scheme.surfaceContainerHighest,
        foregroundOnSurfaceHighest(theme),
      ),
      // Every other state pairs a container with its own on-colour: the old
      // green/purple/red fills put white 12px labels below AA.
      PaletteState.notAnswered => (
        scheme.errorContainer,
        scheme.onErrorContainer,
      ),
      PaletteState.answered => (
        scheme.primaryContainer,
        scheme.onPrimaryContainer,
      ),
      PaletteState.marked => (
        scheme.tertiaryContainer,
        scheme.onTertiaryContainer,
      ),
      PaletteState.answeredAndMarked => (
        scheme.secondaryContainer,
        scheme.onSecondaryContainer,
      ),
    };
  }

  Widget _paletteBubble(BuildContext context, int index) {
    final theme = Theme.of(context);
    final state = _paletteState(index);
    final (background, foreground) = _paletteColors(theme, state);
    final current = index == currentIndex;
    final spokenState = current ? '${state.spoken}, current' : state.spoken;
    return PaletteBubble(
      index: index,
      keyPrefix: 'jee',
      current: current,
      background: background,
      onTap: () => onGoTo(index),
      child: Stack(
        fit: StackFit.expand,
        children: [
          Center(
            child: FittedBox(
              fit: BoxFit.scaleDown,
              child: Text(
                '${index + 1}',
                semanticsLabel: 'Question ${index + 1}, $spokenState',
                style: TextStyle(
                  color: foreground,
                  // One-line numeral inside a 44 px bubble: 14 sp w700 is the
                  // largest that keeps two digits clear of the ring, and it
                  // matches the JEE and NEET palettes (r96: rationale).
                  fontSize: 14,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ),
          ),
          if (state == PaletteState.answeredAndMarked ||
              state == PaletteState.answered)
            Positioned(
              right: FeatureMetrics.omrMarkerInset,
              bottom: FeatureMetrics.omrMarkerInset,
              child: Icon(Icons.check, size: 13, color: foreground),
            ),
          if (state == PaletteState.answeredAndMarked ||
              state == PaletteState.marked)
            Positioned(
              right: FeatureMetrics.omrMarkerInset,
              top: FeatureMetrics.omrMarkerInset,
              child: Icon(Icons.flag, size: 11, color: foreground),
            ),
          if (state == PaletteState.notAnswered)
            Positioned(
              right: 3,
              bottom: 2,
              child: Icon(Icons.remove, size: 11, color: foreground),
            ),
        ],
      ),
    );
  }
}
