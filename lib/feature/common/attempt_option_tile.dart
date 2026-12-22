/// The answer-option row shared by the NEET OMR and JEE CBT attempt shells.
///
/// The two shells drew the same row (animated fill, 2 px-boundary language,
/// avatar disc, tappable surface, screen-reader state) and had to be fixed
/// twice; the exam-specific colours, key label and the NEET-only chosen check
/// stay here as a [style] switch so only one skeleton exists.
library;

import 'package:material_ui/material_ui.dart';

import '../../core/attempt/answer.dart';
import 'feature_colors.dart';
import 'feature_metrics.dart';
import 'motion.dart';

/// Which shell's palette the row uses.
enum AttemptOptionStyle {
  /// NEET OMR: identity fill, outline-variant boundary, numbered disc.
  neet('omr'),

  /// JEE CBT: primary fill, no boundary (the fill is the identity), lettered
  /// disc.
  jee('jee');

  const AttemptOptionStyle(this.keyPrefix);

  /// Widget-key namespace of the owning shell.
  final String keyPrefix;
}

/// The option rows of one attempt question, with the gap BETWEEN rows only.
///
/// Both shells built this loop byte for byte; only the style and where the
/// index came from differed (r96 architecture panel).
List<Widget> attemptOptionTiles({
  required int index,
  required List<String> options,
  required Answer? answer,
  required void Function(int option) onSelect,
  required AttemptOptionStyle style,
  bool multi = false,
}) {
  final tiles = <Widget>[];
  for (var option = 0; option < options.length; option++) {
    tiles.add(
      AttemptOptionTile(
        index: index,
        option: option,
        text: options[option],
        selected: answer?.selectedOptions.contains(option) ?? false,
        onTap: () => onSelect(option),
        style: style,
        multi: multi,
      ),
    );
    // A trailing gap would stack with the footer's controlGap and push the
    // Clear/Mark pills past the viewport cut at rest.
    if (option < options.length - 1) {
      tiles.add(const SizedBox(height: FeatureMetrics.omrOptionGap));
    }
  }
  return tiles;
}

class AttemptOptionTile extends StatelessWidget {
  const AttemptOptionTile({
    super.key,
    required this.index,
    required this.option,
    required this.text,
    required this.selected,
    required this.onTap,
    required this.style,
    this.multi = false,
  });

  /// Question index (part of the widget keys, not the content).
  final int index;

  /// Zero-based option index.
  final int option;

  final String text;
  final bool selected;

  /// Null disables the row (graded).
  final VoidCallback? onTap;

  final AttemptOptionStyle style;

  /// Whether the question accepts several keys.
  ///
  /// A multi-key question is a set of checkboxes, not a radio group: a
  /// screen reader announcing "mutually exclusive" was wrong for every JEE
  /// Advanced multi-correct and NEET multi-key item (r98 panel).
  final bool multi;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final jee = style == AttemptOptionStyle.jee;
    final background = selected
        ? (jee ? scheme.primaryContainer : scheme.secondaryContainer)
        : (jee ? scheme.surfaceContainerHighest : scheme.surfaceContainerLow);
    final onBackground = selected
        ? (jee ? scheme.onPrimaryContainer : scheme.onSecondaryContainer)
        : foregroundOnSurfaceHighest(theme);
    final avatarBackground = selected
        ? (jee ? scheme.primary : scheme.onSecondaryContainer)
        : (jee ? scheme.surface : scheme.surfaceContainerHighest);
    final avatarInk = selected
        ? (jee ? scheme.onPrimary : scheme.secondaryContainer)
        : (jee ? scheme.onSurface : foregroundOnSurfaceHighest(theme));
    final prefix = style.keyPrefix;

    return AnimatedContainer(
      duration: MotionTokens.durationOf(context, MotionTokens.selection),
      curve: MotionTokens.standard,
      decoration: BoxDecoration(
        color: background,
        borderRadius: BorderRadius.circular(FeatureMetrics.omrRadius),
        // The NEET row is a control on the card, so it keeps a visible
        // boundary in every state (outlineVariant 5.54:1 light / 3.71 dark;
        // selected takes the identity on-colour, 10.49 / 9.02 on its fill).
        // The JEE row's fill already is the identity, so it has none.
        border: jee
            ? null
            : Border.all(
                color: selected
                    ? scheme.onSecondaryContainer
                    : scheme.outlineVariant,
                width: FeatureMetrics.omrOptionRowBorder,
              ),
      ),
      clipBehavior: Clip.antiAlias,
      child: Material(
        type: MaterialType.transparency,
        child: Semantics(
          // The chosen row is marked by its fill (and, on NEET, a check
          // glyph); expose the same state to assistive tech. The rows are one
          // choice group, so the state is `checked` inside a mutually
          // exclusive group with a composed label - `selected` alone carried
          // no role and read as a plain "selected" node (r97 panel).
          checked: selected,
          inMutuallyExclusiveGroup: !multi,
          label:
              'Option ${jee ? String.fromCharCode(65 + option) : option + 1}: '
              '$text${selected ? ', selected' : ''}',
          excludeSemantics: true,
          onTap: onTap,
          child: InkWell(
            key: ValueKey('$prefix-option-$index-$option'),
            onTap: onTap,
            child: ConstrainedBox(
              constraints: const BoxConstraints(
                minHeight: FeatureMetrics.omrOptionRowHeight,
              ),
              child: Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: FeatureMetrics.omrOptionPaddingH,
                  vertical: FeatureMetrics.omrOptionPaddingV,
                ),
                child: Row(
                  children: [
                    Container(
                      // The 2 px control-outline ring bounds the disc; it
                      // insets the child, so the box is 28 + 2*2 = 32 px,
                      // inside the row's 36 px content height.
                      key: ValueKey(
                        '$prefix-option-avatar-ring-$index-$option',
                      ),
                      decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        border: Border.all(color: scheme.outline, width: 2),
                      ),
                      child: CircleAvatar(
                        radius: 14,
                        backgroundColor: avatarBackground,
                        // The letter scales down at large text instead of
                        // spilling out of the disc (the shared OptionRow
                        // documents the same rule - r105 panel, WCAG 1.4.4).
                        child: FittedBox(
                          fit: BoxFit.scaleDown,
                          child: Text(
                            jee
                                ? String.fromCharCode(65 + option)
                                : '${option + 1}',
                            style: TextStyle(
                              color: avatarInk,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(width: FeatureMetrics.omrSectionGap),
                    Expanded(
                      child: Text(
                        text,
                        style: theme.textTheme.bodyLarge?.copyWith(
                          color: onBackground,
                        ),
                      ),
                    ),
                    // Non-colour carrier: only the chosen row shows it. The
                    // JEE fill alone is not a boundary (1.4:1 light / 2.1:1
                    // dark against the unselected fill), so it carries the
                    // same check (r106 critic).
                    if (selected) ...[
                      const SizedBox(width: FeatureMetrics.omrOptionGap),
                      Icon(
                        Icons.check,
                        key: ValueKey(
                          '$prefix-option-check-$index-$option',
                        ),
                        size: 18,
                        color: onBackground,
                      ),
                    ],
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
