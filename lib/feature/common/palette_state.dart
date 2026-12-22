/// One vocabulary for the question-palette states shared by the OMR (NEET)
/// and JEE CBT attempt screens.
///
/// Both palettes draw the same five concepts; before this file each card had
/// its own private enum (JEE) or raw booleans (NEET), and the two legends
/// already disagreed on wording ('Unseen' vs 'Not visited') and markers.
/// Colours and bubble layout stay per card - only the state model, labels,
/// markers and the legend row live here.
library;

import 'package:material_ui/material_ui.dart';

import 'feature_colors.dart';

/// How one question bubble in an attempt palette is shown.
enum PaletteState {
  notVisited,
  notAnswered,
  answered,
  marked,
  answeredAndMarked,
}

/// The state of one question, derived from what the attempt knows about it.
///
/// Marked wins over answered (the bubble is a review marker first), answered
/// over visited, and a question is "not answered" once it was visited or is
/// the one on screen.
PaletteState paletteStateOf({
  required bool answered,
  required bool marked,
  bool visited = false,
  bool current = false,
}) {
  if (marked) {
    return answered ? PaletteState.answeredAndMarked : PaletteState.marked;
  }
  if (answered) return PaletteState.answered;
  if (visited || current) return PaletteState.notAnswered;
  return PaletteState.notVisited;
}

extension PaletteStateLabels on PaletteState {
  /// Legend and screen-reader label.
  String get label => switch (this) {
    PaletteState.notVisited => 'Not visited',
    PaletteState.notAnswered => 'Not answered',
    PaletteState.answered => 'Answered',
    PaletteState.marked => 'Marked',
    PaletteState.answeredAndMarked => 'Answered & marked',
  };

  /// Stable key fragment (`omr-legend-<slug>`). Derived from the label, so
  /// the widget keys move only when the wording does.
  String get slug => label.toLowerCase().replaceAll(' ', '-');

  /// Spoken state for a bubble's semantics label.
  String get spoken => switch (this) {
    PaletteState.notVisited => 'not visited',
    PaletteState.notAnswered => 'not answered',
    PaletteState.answered => 'answered',
    PaletteState.marked => 'marked for review',
    PaletteState.answeredAndMarked => 'answered, marked for review',
  };

  /// Non-colour carriers drawn next to a swatch or bubble. The dark scheme
  /// collapses several container fills to one tone, so the markers (not the
  /// fill) separate those states there.
  List<IconData> get markers => switch (this) {
    PaletteState.notVisited => const <IconData>[],
    PaletteState.notAnswered => const <IconData>[Icons.remove],
    PaletteState.answered => const <IconData>[Icons.check],
    PaletteState.marked => const <IconData>[Icons.flag],
    PaletteState.answeredAndMarked => const <IconData>[Icons.check, Icons.flag],
  };
}

/// The one state -> colour mapping both palettes draw.
///
/// Each card had its own private switch, already drifted (r103 panel). The
/// two shells still differ on purpose: a palette bubble matches the option
/// row of ITS shell (NEET's identity pair is secondary, JEE's is primary),
/// and the JEE set follows the NTA convention (red not answered). One
/// function keeps the two switches from drifting further; [jee] is the only
/// difference and a future design pass can drop it by unifying the option
/// rows too.
({Color background, Color foreground}) paletteStateColors(
  ThemeData theme,
  PaletteState state, {
  required bool jee,
}) {
  final scheme = theme.colorScheme;
  return switch (state) {
    // Not visited is the only state drawn on the nested tone; onSurface is
    // 9.43:1 there in dark mode, so the brightness-aware foreground keeps
    // the maximum headroom.
    PaletteState.notVisited => (
      background: scheme.surfaceContainerHighest,
      foreground: foregroundOnSurfaceHighest(theme),
    ),
    PaletteState.notAnswered =>
      jee
          ? (
              background: scheme.errorContainer,
              foreground: scheme.onErrorContainer,
            )
          : (
              background: scheme.surfaceContainerHighest,
              foreground: foregroundOnSurfaceHighest(theme),
            ),
    PaletteState.answered =>
      jee
          ? (
              background: scheme.primaryContainer,
              foreground: scheme.onPrimaryContainer,
            )
          : (
              background: scheme.secondaryContainer,
              foreground: scheme.onSecondaryContainer,
            ),
    PaletteState.marked => (
      background: scheme.tertiaryContainer,
      foreground: scheme.onTertiaryContainer,
    ),
    PaletteState.answeredAndMarked =>
      jee
          ? (
              background: scheme.secondaryContainer,
              foreground: scheme.onSecondaryContainer,
            )
          : (
              background: scheme.tertiaryContainer,
              foreground: scheme.onTertiaryContainer,
            ),
  };
}

/// The legend row both palettes draw: a 10 px swatch with the bubbles' 2 px
/// control side, the state's marker icons, and its label.
Widget paletteLegend(ThemeData theme, PaletteState state, Color color) {
  final scheme = theme.colorScheme;
  return Row(
    key: ValueKey('omr-legend-${state.slug}'),
    mainAxisSize: MainAxisSize.min,
    children: [
      Container(
        key: ValueKey('omr-legend-swatch-${state.slug}'),
        width: 10,
        height: 10,
        decoration: BoxDecoration(
          color: color,
          shape: BoxShape.circle,
          border: Border.all(color: scheme.outline, width: 2),
        ),
      ),
      for (final marker in state.markers)
        Padding(
          padding: const EdgeInsets.only(left: 2),
          child: Icon(marker, size: 12, color: scheme.onSurface),
        ),
      const SizedBox(width: 4),
      // Flexible: at 2x text the longest legend ("answered & marked") is
      // wider than the wrap line and overflowed (r105 panel).
      Flexible(
        child: Text(
          state.label,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: theme.textTheme.labelSmall,
        ),
      ),
    ],
  );
}
