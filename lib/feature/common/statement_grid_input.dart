/// The True/False chips for a statement-grid question, shared by Practice and
/// the quick test.
///
/// Both screens had their own copy (one with the graded outcomes, one
/// without), which is exactly the drift r93's code-structure panel flagged.
library;

import 'package:material_ui/material_ui.dart';

import '../../core/question/question.dart';
import 'feature_colors.dart';

/// One statement's True/False choice, optionally with its graded outcome.
class StatementGridInput extends StatelessWidget {
  const StatementGridInput({
    super.key,
    required this.question,
    required this.marks,
    required this.onMark,
    this.keyPrefix = 'practice',
    this.checked = false,
  });

  final Question question;

  /// Statement option key -> the mark the student chose.
  final Map<String, bool> marks;

  /// Null disables every chip (graded).
  final void Function(String key, bool mark)? onMark;

  /// Widget-key prefix, so each screen's tests keep their own names.
  final String keyPrefix;

  /// True after grading: outcomes are shown next to each statement.
  final bool checked;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final answer = question.answer;
    final correctMarks = answer is StatementGridAnswer
        ? answer.marks
        : const <String, bool>{};
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (final option in question.options)
          Padding(
            padding: const EdgeInsets.only(bottom: 12),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                // The key is part of the statement: the graded answer
                // names it ("A: true") and the row must show it, or the
                // feedback refers to letters the student never saw
                // (r94 panel).
                Text(
                  '${option.key}. ${option.text}',
                  style: theme.textTheme.bodyMedium,
                ),
                const SizedBox(height: 4),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    ChoiceChip(
                      key: ValueKey('$keyPrefix-statement-${option.key}-true'),
                      // The visible label is just True/False: by control the
                      // statement it grades was unspoken (r99 panel).
                      label: Text(
                        'True',
                        semanticsLabel: 'Statement ${option.key}: true',
                      ),
                      selected: marks[option.key] == true,
                      onSelected: onMark == null
                          ? null
                          : (_) => onMark!(option.key, true),
                    ),
                    ChoiceChip(
                      key: ValueKey('$keyPrefix-statement-${option.key}-false'),
                      label: Text(
                        'False',
                        semanticsLabel: 'Statement ${option.key}: false',
                      ),
                      selected: marks[option.key] == false,
                      onSelected: onMark == null
                          ? null
                          : (_) => onMark!(option.key, false),
                    ),
                    if (checked && correctMarks.containsKey(option.key))
                      _StatementOutcome(
                        given: marks[option.key],
                        expected: correctMarks[option.key]!,
                      ),
                  ],
                ),
              ],
            ),
          ),
      ],
    );
  }
}

/// Icon + word for one statement after checking (never colour alone).
class _StatementOutcome extends StatelessWidget {
  const _StatementOutcome({required this.given, required this.expected});

  final bool? given;
  final bool expected;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final right = given == expected;
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Icon(
          right ? Icons.check_circle : Icons.cancel,
          size: 18,
          color: right ? scheme.primary : scheme.error,
        ),
        const SizedBox(width: 4),
        Text(
          right ? 'Right' : 'Answer: ${expected ? 'True' : 'False'}',
          style: theme.textTheme.labelMedium?.copyWith(
            color: right ? scheme.primary : errorTextOn(theme),
          ),
        ),
      ],
    );
  }
}
