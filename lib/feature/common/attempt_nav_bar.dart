/// Previous/Next bar shared by the NEET OMR and JEE CBT attempt shells.
///
/// Both screens drew the same bar (and the OMR one carried a long style
/// override with it); the shells are the two copies r93's structure panel
/// flagged, so the bar lives here once. Only the key prefix and the
/// disabled-outline override differ between them, and both are parameters.
library;

import 'package:material_ui/material_ui.dart';

import 'feature_metrics.dart';

class AttemptNavBar extends StatelessWidget {
  const AttemptNavBar({
    super.key,
    required this.keyPrefix,
    required this.isFirst,
    required this.isLast,
    required this.onPrevious,
    required this.onNext,
    this.overrideDisabledOutline = false,
  });

  /// `omr` or `jee`: keeps each shell's existing widget keys.
  final String keyPrefix;

  final bool isFirst;
  final bool isLast;
  final VoidCallback onPrevious;
  final VoidCallback onNext;

  /// Whether to repaint the disabled Previous side with the M3 disabled
  /// outline (the OMR shell does; the JEE shell has always used the theme).
  final bool overrideDisabledOutline;

  @override
  Widget build(BuildContext context) {
    return SafeArea(
      top: false,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(
          FeatureMetrics.pageHorizontal,
          FeatureMetrics.controlGap,
          FeatureMetrics.pageHorizontal,
          FeatureMetrics.omrBottomBarBottom,
        ),
        child: Row(
          children: [
            Expanded(
              child: OutlinedButton(
                key: ValueKey('$keyPrefix-prev'),
                onPressed: isFirst ? null : onPrevious,
                style: attemptOutlinedActionStyle(
                  context,
                  overrideDisabledOutline: overrideDisabledOutline,
                ),
                child: const Text('Previous'),
              ),
            ),
            const SizedBox(width: FeatureMetrics.omrBottomBarGap),
            Expanded(
              child: FilledButton(
                key: ValueKey('$keyPrefix-next'),
                onPressed: isLast ? null : onNext,
                style: FilledButton.styleFrom(
                  minimumSize: const Size(0, FeatureMetrics.controlHeight),
                ),
                child: const Text('Next'),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// The 48 px floor plus, when asked, the M3 disabled outline.
///
/// The theme keeps the full 2 px control outline on disabled outlined
/// buttons so the control stays findable. On the OMR screen that left
/// disabled Previous/Clear looking enabled: round-52 exact census gave the
/// Previous side the enabled token while its label was the disabled one.
/// Only the disabled branch is overridden, with the M3 disabled outline
/// (onSurface 12%); every other state resolves to the theme's own side, so
/// enabled rendering is byte-identical. Disabled controls are exempt from
/// the non-text contrast floor, and the label still identifies the button.
ButtonStyle attemptOutlinedActionStyle(
  BuildContext context, {
  bool overrideDisabledOutline = false,
}) {
  final theme = Theme.of(context);
  final base = OutlinedButton.styleFrom(
    minimumSize: const Size(0, FeatureMetrics.controlHeight),
  );
  if (!overrideDisabledOutline) return base;
  final themeSide = theme.outlinedButtonTheme.style?.side;
  return base.copyWith(
    side: WidgetStateProperty.resolveWith<BorderSide?>((states) {
      if (!states.contains(WidgetState.disabled)) {
        return themeSide?.resolve(states) ??
            BorderSide(color: theme.colorScheme.outline, width: 2);
      }
      return BorderSide(
        color: theme.colorScheme.onSurface.withValues(alpha: 0.12),
        width: 2,
      );
    }),
  );
}
