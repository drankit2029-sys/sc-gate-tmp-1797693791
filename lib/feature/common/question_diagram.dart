/// A question's bundled diagram, with its caption and alt text.
///
/// Four screens had their own copy and three of them silently shrank on a
/// missing asset while Practice showed an error - a student just saw the
/// figure vanish (r95 panel). One implementation keeps the semantics, the
/// caption and the failure message identical everywhere.
library;

import 'package:material_ui/material_ui.dart';

class QuestionDiagram extends StatelessWidget {
  const QuestionDiagram({
    super.key,
    required this.asset,
    this.caption,
    this.alt,
    this.imageKey,
    this.radius = 12,
  });

  final String asset;

  /// Shown under the figure and read as its fallback description.
  final String? caption;

  /// Screen-reader description of the figure.
  final String? alt;

  /// Key of the inner image, so each screen's tests keep their own name.
  final Key? imageKey;

  /// Corner radius: the attempt shells use their own metrics token.
  final double radius;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Semantics(
          label: alt ?? caption ?? 'Diagram',
          image: true,
          child: ClipRRect(
            borderRadius: BorderRadius.circular(radius),
            // The bundled diagrams are authored on opaque white, so the
            // frame stays light in both themes: a dark frame showed a white
            // square in dark mode (r102 panel). The border keeps it a
            // deliberate figure card rather than a pasted image.
            child: DecoratedBox(
              decoration: BoxDecoration(
                color: const Color(0xFFFDFCFF),
                border: Border.all(color: scheme.outlineVariant),
              ),
              child: Image.asset(
                asset,
                key: imageKey,
                fit: BoxFit.contain,
                // The Semantics wrapper above already speaks the label;
                // the image's own label announced it twice (r105 panel).
                excludeFromSemantics: true,
                errorBuilder: (context, error, stack) => Padding(
                  padding: const EdgeInsets.all(12),
                  child: Row(
                    children: [
                      Icon(
                        Icons.image_not_supported_outlined,
                        color: scheme.onSurfaceVariant,
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          'The diagram could not be shown.',
                          style: theme.textTheme.bodySmall?.copyWith(
                            color: scheme.onSurfaceVariant,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
        if (caption != null)
          Padding(
            padding: const EdgeInsets.only(top: 4),
            child: Text(
              caption!,
              style: theme.textTheme.bodySmall?.copyWith(
                color: scheme.onSurfaceVariant,
              ),
            ),
          ),
      ],
    );
  }
}
