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
import 'motion.dart';

/// Ring + fill + tap surface of one palette bubble.
///
/// [child] draws the numeral and the state markers over the fill; [onTap]
/// goes to that question. Keys are `<keyPrefix>-palette-$index` (tap) and
/// `<keyPrefix>-palette-ring-$index` (the current ring), so both palettes keep
/// their existing test hooks.
class PaletteBubble extends StatelessWidget {
  const PaletteBubble({
    super.key,
    required this.index,
    required this.keyPrefix,
    required this.current,
    required this.background,
    required this.onTap,
    required this.child,
  });

  final int index;

  /// `omr` or `jee`: the widget-key namespace of the owning palette.
  final String keyPrefix;

  /// Whether this is the question on screen (paints the ring).
  final bool current;

  /// Fill behind [child].
  final Color background;

  final VoidCallback onTap;
  final Widget child;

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
                border: Border.all(color: scheme.outline, width: 2),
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
                    child: child,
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
