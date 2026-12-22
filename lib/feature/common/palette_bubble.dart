/// The shared bubble of a question palette (NEET OMR and JEE CBT).
///
/// Both palettes drew the same bubble: a 48 px box, the current-question ring
/// painted OUTSIDE the fill with a card-coloured gap, one 2 px control side in
/// every state, an animated fill and a tappable surface. They were two copies
/// that had to be fixed twice; only the fill colours, markers and key prefix
/// differ, so those stay with each card and this file owns the chrome.
///
/// Geometry notes kept from the censuses:
/// - The ring sits on the card tone, where primary stays visible in both
///   themes (adjacent to the answered fill it would be 1.32:1 dark).
/// - The 2 px side is painted in EVERY state: dropping it let container fills
///   run to the full 48 box while the unselected fill stopped at 44, so the
///   bubble visibly grew on answering.
/// - The numeral is 14 sp w700 inside a scaleDown FittedBox: at 200% text
///   scale a 3-digit numeral used to clip out of the 44 px fill (WCAG 1.4.4).
library;

import 'package:material_ui/material_ui.dart';

import 'feature_metrics.dart';
import 'palette_state.dart';
import 'motion.dart';

/// Ring + fill + tap surface of one palette bubble.
///
/// Draws the numeral and the state markers itself: the two cards had
/// near-identical copies of that content (one keyed on booleans, one on the
/// state enum) that had to be fixed twice. [onTap] goes to that question.
/// Keys are `<keyPrefix>-palette-$index` (tap) and
/// `<keyPrefix>-palette-ring-$index` (the current ring), so both palettes keep
/// their existing test hooks.
class PaletteBubble extends StatelessWidget {
  const PaletteBubble({
    super.key,
    required this.index,
    required this.keyPrefix,
    required this.current,
    required this.background,
    required this.foreground,
    required this.state,
    required this.onTap,
  });

  final int index;

  /// `omr` or `jee`: the widget-key namespace of the owning palette.
  final String keyPrefix;

  /// Whether this is the question on screen (paints the ring).
  final bool current;

  /// Fill behind the numeral and markers.
  final Color background;

  /// Numeral and marker colour on [background].
  final Color foreground;

  /// What the bubble shows; the markers are derived from it.
  final PaletteState state;

  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final ringRoom =
        FeatureMetrics.omrPaletteRing + FeatureMetrics.omrPaletteRingGap;
    return SizedBox(
      width: FeatureMetrics.omrPaletteBubble,
      height: FeatureMetrics.omrPaletteBubble,
      child: Stack(
        clipBehavior: Clip.none,
        children: [
          if (current)
            Positioned(
              left: -ringRoom,
              top: -ringRoom,
              right: -ringRoom,
              bottom: -ringRoom,
              child: IgnorePointer(
                child: DecoratedBox(
                  key: ValueKey('$keyPrefix-palette-ring-$index'),
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(
                      FeatureMetrics.omrRadius + ringRoom,
                    ),
                    border: Border.all(
                      color: scheme.primary,
                      width: FeatureMetrics.omrPaletteRing,
                    ),
                  ),
                ),
              ),
            ),
          Positioned.fill(
            child: AnimatedContainer(
              duration: MotionTokens.durationOf(
                context,
                MotionTokens.selection,
              ),
              curve: MotionTokens.standard,
              padding: EdgeInsets.zero,
              decoration: BoxDecoration(
                color: background,
                // The theme's 12 px card step, shared with the option rows.
                borderRadius: BorderRadius.circular(FeatureMetrics.omrRadius),
              ),
              // The border paints OVER the content instead of insetting it:
              // the visible fill stays 44 px, but the tap target is the full
              // 48 box the design system promises (r105 panel - the InkWell
              // inside the border measured 44).
              foregroundDecoration: BoxDecoration(
                borderRadius: BorderRadius.circular(FeatureMetrics.omrRadius),
                border: Border.all(
                  color: scheme.outline,
                  width: FeatureMetrics.omrPaletteSide,
                ),
              ),
              clipBehavior: Clip.antiAlias,
              child: Material(
                type: MaterialType.transparency,
                child: Semantics(
                  // Same fact as the ring, exposed as state, not colour.
                  button: true,
                  selected: current,
                  child: InkWell(
                    key: ValueKey('$keyPrefix-palette-$index'),
                    onTap: onTap,
                    // The 2 px side is painted over the child now, so
                    // the content box is inset by hand: the glyph and
                    // markers keep their exact 44 px fill geometry while
                    // the InkWell's tap target is the full 48 (r105 panel).
                    child: Padding(
                      padding: const EdgeInsets.all(
                        FeatureMetrics.omrPaletteSide,
                      ),
                      child: Stack(
                        fit: StackFit.expand,
                        children: [
                          Center(
                            child: FittedBox(
                              fit: BoxFit.scaleDown,
                              child: Text(
                                '${index + 1}',
                                semanticsLabel: <String>[
                                  'Question ${index + 1}',
                                  state.spoken,
                                  if (current) 'current',
                                ].join(', '),
                                style: TextStyle(
                                  color: foreground,
                                  // One-line numeral inside a 44 px bubble:
                                  // 14 sp w700 is the largest that keeps two
                                  // digits clear of the ring (r96 rationale).
                                  fontSize: 14,
                                  fontWeight: FontWeight.w700,
                                ),
                              ),
                            ),
                          ),
                          // Non-colour carriers: the dark scheme collapses the
                          // three container fills to one tone, so the marker
                          // (not the fill) separates answered from marked.
                          if (state == PaletteState.notAnswered)
                            Positioned(
                              right: 3,
                              bottom: 2,
                              child: Icon(
                                Icons.remove,
                                size: 11,
                                color: foreground,
                              ),
                            ),
                          if (state == PaletteState.answered ||
                              state == PaletteState.answeredAndMarked)
                            Positioned(
                              right: FeatureMetrics.omrMarkerInset,
                              bottom: FeatureMetrics.omrMarkerInset,
                              child: Icon(
                                Icons.check,
                                size: 13,
                                color: foreground,
                              ),
                            ),
                          if (state == PaletteState.marked ||
                              state == PaletteState.answeredAndMarked)
                            Positioned(
                              right: FeatureMetrics.omrMarkerInset,
                              top: FeatureMetrics.omrMarkerInset,
                              child: Icon(
                                Icons.flag,
                                size: 11,
                                color: foreground,
                              ),
                            ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}
