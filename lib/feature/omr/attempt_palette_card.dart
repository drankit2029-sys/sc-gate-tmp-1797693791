/// The question palette above an attempt.
///
/// Split out of `omr_screen.dart` (round 26 panel: the attempt State is a god
/// file). Pure view: navigation goes back to the screen through callbacks.
library;

import 'package:material_ui/material_ui.dart';

import '../../core/import/paper_import.dart';
import '../common/feature_colors.dart';
import '../common/palette_state.dart';
import '../common/feature_metrics.dart';
import '../common/palette_bubble.dart';
import '../common/scroll_end_hint.dart';
import 'omr_engine.dart';

class AttemptPaletteCard extends StatelessWidget {
  const AttemptPaletteCard({
    super.key,
    required this.questions,
    required this.answers,
    required this.currentIndex,
    this.visited = const <int>{},
    required this.paletteScroll,
    required this.paletteKeys,
    required this.onGoTo,
  });

  final List<PaperQuestion> questions;
  final Map<int, Answer> answers;
  final int currentIndex;

  /// Questions seen so far: separates "not answered" from "not visited".
  final Set<int> visited;
  final ScrollController paletteScroll;
  final Map<int, GlobalKey> paletteKeys;
  final void Function(int index) onGoTo;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(FeatureMetrics.omrPalettePadding),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Wrap(
              spacing: FeatureMetrics.omrSectionGap,
              runSpacing: 4,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                Text('Question palette', style: theme.textTheme.titleSmall),
                // Every state the bubbles can show, the same set the JEE
                // legend draws: a NEET student saw the dash and the
                // check+flag bubble with no legend entry (r93 panel).
                for (final state in PaletteState.values)
                  paletteLegend(theme, state, switch (state) {
                    PaletteState.answered => scheme.secondaryContainer,
                    PaletteState.marked ||
                    PaletteState.answeredAndMarked => scheme.tertiaryContainer,
                    PaletteState.notVisited ||
                    PaletteState.notAnswered => scheme.surfaceContainerHighest,
                  }),
              ],
            ),
            const SizedBox(height: FeatureMetrics.controlGap),
            // The viewport shows whole bubble rows: 4 * 48 + 3 * 6 + ring
            // room (ring + gap on each side) = 218. A 200 px viewport cut the
            // fourth row at 38 of 48 px.
            SizedBox(
              key: const ValueKey('omr-palette-grid'),
              // Full content width for the fade band. The scroll view below
              // needs its own tight-width box as well: ScrollEdgeFade is a
              // Stack, and a Stack loosens its non-positioned child, so a
              // vertical scroll view shrink-wraps its cross axis to the 318 px
              // bubble row. That put the Wrap at the left edge (10 px from the
              // card fill, 47 px dead on the right) and clipped the ring's
              // left stroke at the viewport edge. The inner SizedBox restores
              // the 355 px content width, so the centred Wrap has slack on
              // both sides and the whole 56 px ring is inside the viewport.
              width: double.infinity,
              height: FeatureMetrics.omrPaletteViewportHeight,
              // The viewport shows 4 whole rows of 30, so 156 bubbles are
              // below the fold; since round 63 a persistent scrollbar thumb
              // advertises that, and the bottom fade appears only
              // while the palette still has content below (the same
              // extentAfter test as the horizontal chip fades), and it fades
              // to the card fill so it reads as depth, not a new surface. The
              // current-bubble auto-scroll ([_revealPaletteBubble]) is
              // untouched: it moves the same controller and the fade follows
              // its scroll notifications.
              child: ScrollEdgeFade(
                key: const ValueKey('omr-palette-fade'),
                axis: Axis.vertical,
                color: theme.cardTheme.color ?? theme.cardColor,
                child: SizedBox(
                  width: double.infinity,
                  child: ScrollbarTheme(
                    // Round 65: the M3 default thumb (#BCBCBC) is only
                    // 1.83:1 on the card, under the 3:1 non-text floor; the
                    // outline token is 7.09 light / 4.02 dark there.
                    data: ScrollbarThemeData(
                      thumbColor: WidgetStatePropertyAll(scheme.outline),
                    ),
                    child: Scrollbar(
                      // Round 63: a persistent thumb advertises that the
                      // 218 px viewport holds 4 of 30 rows - otherwise the
                      // grid reads as a complete 24-bubble palette.
                      controller: paletteScroll,
                      thumbVisibility: true,
                      child: SingleChildScrollView(
                        controller: paletteScroll,
                        padding: const EdgeInsets.symmetric(
                          vertical:
                              FeatureMetrics.omrPaletteRing +
                              FeatureMetrics.omrPaletteRingGap,
                        ),
                        child: LayoutBuilder(
                          builder: (context, constraints) {
                            // Whole-pixel centring. One bubble row is
                            // 6 * 48 + 5 * 6 = 318 px (even), so an even content
                            // width splits the slack on a whole pixel. The 411
                            // golden's content box is 355 (odd) - the Card's 2 px
                            // side does not inset its child, so it is the 379 px box
                            // minus 2 * omrPalettePadding, not the 375 px fill minus
                            // 24 (the 351 this comment carried before round 47; the
                            // header ink spans x28-381 and the ring box is x42-97,
                            // which only the 355 box produces). 37 px of slack ->
                            // 18.5 each, and the 2 px current ring at a half-pixel
                            // offset would paint one exact column plus two 50 % AA
                            // columns - the "1 px partial bracket" a blind report
                            // measured before (225 exact px). Reserving the odd
                            // pixel on the right makes every row start on a whole
                            // pixel at any width: the row is 18 px from each side of
                            // the 354 px wrap, and the ring is a full 266 px at
                            // x42-97.
                            final odd = constraints.maxWidth % 2;
                            return Padding(
                              padding: EdgeInsets.only(right: odd),
                              child: Wrap(
                                key: const ValueKey('omr-palette-wrap'),
                                // Centred: the six 48 px columns plus five 6 px
                                // gaps are 318 of the 350 px the wrap gets (351
                                // minus the reserved odd pixel), so start alignment
                                // pooled all 32 px on the right. Centring splits
                                // that slack evenly and keeps the 54 px pitch.
                                alignment: WrapAlignment.center,
                                spacing: FeatureMetrics.omrPaletteBubbleGap,
                                runSpacing: FeatureMetrics.omrPaletteBubbleGap,
                                children: [
                                  for (
                                    var index = 0;
                                    index < questions.length;
                                    index++
                                  )
                                    _paletteBubble(context, index),
                                ],
                              ),
                            );
                          },
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _paletteBubble(BuildContext context, int index) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final answer = answers[index];
    final answered = answer?.isAnswered ?? false;
    final marked = answer?.isMarkedForReview ?? false;
    final current = index == currentIndex;
    // The same state model as the legend below the grid (and the JEE card):
    // before this, the NEET grid had no visited state at all, so the legend
    // taught a dash the bubbles could never show (r94 panel).
    final state = paletteStateOf(
      answered: answered,
      marked: marked,
      visited: visited.contains(index),
      current: current,
    );
    // Spoken state for the bubble: the ring is the visual current marker, but
    // a screen reader only hears the number unless the state is in the label.
    final stateLabel = <String>[
      state.spoken,
      if (current) 'current',
    ].join(', ');
    final background = switch (state) {
      PaletteState.answered => scheme.secondaryContainer,
      PaletteState.marked ||
      PaletteState.answeredAndMarked => scheme.tertiaryContainer,
      PaletteState.notVisited ||
      PaletteState.notAnswered => scheme.surfaceContainerHighest,
    };
    final foreground = switch (state) {
      PaletteState.answered => scheme.onSecondaryContainer,
      PaletteState.marked ||
      PaletteState.answeredAndMarked => scheme.onTertiaryContainer,
      PaletteState.notVisited ||
      PaletteState.notAnswered => foregroundOnSurfaceHighest(theme),
    };
    return PaletteBubble(
      // The attempt scrolls the palette to this key when the question
      // changes; the bubble must carry it (r93 regression).
      key: paletteKeys.putIfAbsent(index, () => GlobalKey()),
      index: index,
      keyPrefix: 'omr',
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
                semanticsLabel: stateLabel.isEmpty
                    ? 'Question ${index + 1}'
                    : 'Question ${index + 1}, $stateLabel',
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
          // Non-colour carriers: the dark scheme collapses the three
          // container fills to one tone, so the marker (not the fill)
          // separates answered from marked there.
          if (state == PaletteState.notAnswered)
            Positioned(
              right: 3,
              bottom: 2,
              child: Icon(Icons.remove, size: 11, color: foreground),
            ),
          if (answered)
            Positioned(
              right: FeatureMetrics.omrMarkerInset,
              bottom: FeatureMetrics.omrMarkerInset,
              child: Icon(Icons.check, size: 13, color: foreground),
            ),
          if (marked)
            Positioned(
              right: FeatureMetrics.omrMarkerInset,
              top: FeatureMetrics.omrMarkerInset,
              child: Icon(Icons.flag, size: 11, color: foreground),
            ),
        ],
      ),
    );
  }
}

/// The current-question marker for the answer panel.
///
/// The palette ring marks the current question in the grid, but the answer
/// panel below it carries no state of its own: in `omr_attempt` the four
/// option rows are pixel-identical because none is chosen, and a ring in the
/// palette is the only hint of which question they answer. This paints a
/// [FeatureMetrics.omrCurrentRail]-wide primary edge down the card's left
/// side, inset [FeatureMetrics.omrRadius] top and bottom so it begins and
/// ends on the card's straight edge (a full-height square rail would paint
/// outside the 12 px rounded silhouette).
///
/// Round-42 exact counts (omr_attempt/omr_answered, both themes): the palette
/// current marker is a COMPLETE 56 x 56 ring at x42-97 / y144-199 - 266 exact
/// primary px, four sides of 58 exact px (top y144-145, bottom y198-199, left
/// x42-43, right x96-97; the corners are AA). It is not a "34 x 3 underline":
/// 34 is the top side's inner row and the vertical sides are 2 x 58 runs.
///
/// The rail is the theme primary: 6.40:1 on the light card (#4F598F on
/// #FBFAFF) and 8.25:1 on the dark one (#DCE1FF on #3C3E46), far above the
/// 3:1 non-text floor, and it is a shape (a full-height edge) rather than a
/// colour-only dot.
///
/// Round-45 census of the two markers together (omr_attempt, 411x891): ring
/// 266 exact primary px (above) and rail 1,700 px = 4 x 425 down the card's
/// left edge. Light paints both #4F598F, dark both #DCE1FF. A sample that
/// takes only the ring's horizontal sides sees two 34 x 2 runs and can read
/// them as a one-row underline (or miss the marker); the two vertical sides
/// are the other 116 px.
///
/// Round-59: the rail is [FeatureMetrics.omrCurrentRail] = 3 px, so the same
/// span is 1,263 exact px (3 x 421 in the measured band) instead of 1,684.
/// The ring's 56 x 56 box and 266 px are unchanged - the two markers share no
/// size token.
///
/// The rail's 425 px is the card height minus both 12 px corner insets. At
/// scroll offset 0 the list viewport ends at y822 (the bottom bar is
/// y823-890), so the golden paints the card's fill only to y822 and no bottom
/// outline: the rail's bottom inset lands on the cut, and the list scrolls
/// the rest into view.
///
/// Round-50 census of what the cut crosses: the two footer pills (Clear/Mark,
/// 48 px stadiums at x32-130 / x139-237, centres y801.5, boxes y777.5-825.5)
/// lose their bottom ~3 px plus the card's 2 px bottom stroke at offset 0.
/// Round-51 re-measure: the visible band is exactly 45 rows (y778-822) of the
/// 48 px box - the "45 px chip" is the viewport cut, not a short control.
/// That is the mid-scroll clip of LIST content, not a pinned bar - the pinned
/// bar is Previous/Next at y823-890, and the ListView's 16 px bottom padding
/// is part of the scroll extent, so the pills are complete 48 px boxes when
/// scrolled into view (asserted in omr_screen_test).
class CurrentQuestionMarker extends StatelessWidget {
  const CurrentQuestionMarker({
    super.key,
    required this.index,
    required this.child,
  });

  final int index;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final primary = Theme.of(context).colorScheme.primary;
    return Stack(
      children: [
        child,
        PositionedDirectional(
          start: 0,
          top: FeatureMetrics.omrRadius,
          bottom: FeatureMetrics.omrRadius,
          child: IgnorePointer(
            child: Container(
              key: ValueKey('omr-current-rail-$index'),
              width: FeatureMetrics.omrCurrentRail,
              color: primary,
            ),
          ),
        ),
      ],
    );
  }
}
