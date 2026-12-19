/// The paragraph passage shown above a child question.
///
/// Practice and the quick test had verbatim copies of this panel (only the
/// widget key differed), so a styling or semantics fix had to land twice
/// (r95 panel).
library;

import 'package:material_ui/material_ui.dart';

class PassagePanel extends StatelessWidget {
  const PassagePanel({
    super.key,
    required this.passage,
    this.panelKey,
    this.bottomGap = 12,
  });

  /// The parent question's passage text.
  final String passage;

  /// Key of the panel itself, so each screen's tests keep their own name.
  final Key? panelKey;

  /// Space below the panel; the quick test keeps its own rhythm.
  final double bottomGap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Padding(
      padding: EdgeInsets.only(bottom: bottomGap),
      child: Container(
        key: panelKey,
        padding: const EdgeInsets.all(12),
        decoration: BoxDecoration(
          color: theme.colorScheme.surfaceContainerHighest,
          borderRadius: BorderRadius.circular(12),
        ),
        child: Text(passage, style: theme.textTheme.bodyMedium),
      ),
    );
  }
}
