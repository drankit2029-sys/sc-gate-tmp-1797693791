/// The question card shared by the NEET OMR and JEE CBT attempt shells.
///
/// Both shells drew the same card (progress header, marked-for-review chip,
/// stem, optional diagram) and had to be fixed twice; the exam-specific
/// middle (the JEE subject/section chips) and body (option tiles, the JEE
/// numeric panel, the Clear/Mark pills) stay with the shells so only one
/// card skeleton exists (r96 architecture panel).
library;

import 'package:material_ui/material_ui.dart';

import 'feature_metrics.dart';
import 'semantics_text.dart';
import 'question_diagram.dart';

class AttemptQuestionCard extends StatelessWidget {
  const AttemptQuestionCard({
    super.key,
    required this.index,
    required this.total,
    required this.marked,
    required this.stem,
    required this.stemKey,
    this.imageAsset,
    this.imageCaption,
    this.imageAlt,
    this.diagramKey,
    this.middle = const <Widget>[],
    required this.body,
  });

  /// Zero-based position of the question in the paper.
  final int index;

  /// Papers run to a fixed total; the header reads "Question N of M".
  final int total;

  /// Whether the answer is flagged for review (header chip).
  final bool marked;

  /// Trimmed stem text; empty shows the no-stem fallback copy.
  final String stem;

  /// Key of the stem text (per-shell widget tests/goldens).
  final ValueKey<String> stemKey;

  final String? imageAsset;
  final String? imageCaption;
  final String? imageAlt;

  /// Key of the diagram image when one is shown.
  final Key? diagramKey;

  /// Exam-specific rows between the header and the stem (JEE chips).
  final List<Widget> middle;

  /// Everything below the stem gap: option tiles or the numeric panel,
  /// then the shell's own action pills.
  final List<Widget> body;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(FeatureMetrics.cardPadding),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                // Flexible on both sides: at 2x text the counter and the
                // pill together overflowed the card (r105 panel).
                Expanded(
                  child: Heading(
                    'Question ${index + 1} of $total',
                    style: theme.textTheme.labelLarge,
                  ),
                ),
                if (marked)
                  Flexible(
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: FeatureMetrics.controlGap,
                        vertical: 4,
                      ),
                      decoration: BoxDecoration(
                        color: theme.colorScheme.tertiaryContainer,
                        borderRadius: BorderRadius.circular(
                          FeatureMetrics.omrRadius,
                        ),
                      ),
                      child: Text(
                        'Marked for review',
                        style: theme.textTheme.labelSmall?.copyWith(
                          color: theme.colorScheme.onTertiaryContainer,
                        ),
                      ),
                    ),
                  ),
              ],
            ),
            ...middle,
            const SizedBox(height: FeatureMetrics.omrSectionGap),
            Semantics(
              // The switcher swaps the question silently: a screen reader
              // stayed on the old node (r96 panel).
              liveRegion: true,
              child: Text(
                stem.isEmpty
                    ? 'Question ${index + 1} (no stem text in this imported paper)'
                    : stem,
                key: stemKey,
                // Hierarchy: the stem is the question, the rows below are its
                // answers. Both are 16 sp, and the option label sits on the
                // darker row fill while the stem sits on the card, so contrast
                // alone ranks the answers above the question. One weight step
                // (w600 over bodyLarge w400) restores the reading order
                // without changing size, line box or the option rows.
                style: theme.textTheme.titleMedium?.copyWith(
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
            if (imageAsset != null) ...[
              const SizedBox(height: FeatureMetrics.controlGap),
              QuestionDiagram(
                asset: imageAsset!,
                caption: imageCaption,
                alt: imageAlt,
                imageKey: diagramKey,
                radius: FeatureMetrics.omrRadius,
              ),
            ],
            const SizedBox(height: FeatureMetrics.pageGap),
            ...body,
          ],
        ),
      ),
    );
  }
}
