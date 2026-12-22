/// Matrix-match answer input shared by practice and the quick test (R3-12).
///
/// One row of toggle chips per row key. Columns are the union of the
/// question's option keys and the keys the answer mapping points at, so a
/// pack that only names columns in its mapping still renders. Grading stays
/// in the engine ([gradeQuestion]): this widget only records the selection.
library;

import 'package:material_ui/material_ui.dart';

import '../../core/question/question.dart';

class MatrixInput extends StatelessWidget {
  const MatrixInput({
    super.key,
    required this.question,
    required this.selected,
    required this.checked,
    required this.onToggle,
  });

  final Question question;

  /// `row key -> selected column keys`.
  final Map<String, Set<String>> selected;

  /// True after grading: chips become read-only.
  final bool checked;

  /// Null disables every chip (graded).
  final void Function(String row, String col)? onToggle;

  @override
  Widget build(BuildContext context) {
    final answer = question.answer;
    final mapping = answer is MatrixAnswer
        ? answer.mapping
        : const <String, List<String>>{};
    final optionText = <String, String>{
      for (final o in question.options) o.key: o.text,
    };
    // Row keys are options too, but a row must never be offered as a match
    // for itself - only its OWN key is excluded, so a cross-row match stays
    // enterable (r90 panel). Any key only the mapping names is a column too.
    final extraCols = <String>{for (final vals in mapping.values) ...vals};
    List<String> colsFor(String row) => <String>{
      for (final key in optionText.keys)
        if (key != row) key,
      ...extraCols,
    }.toList()..sort();
    final rows = mapping.keys.toList()..sort();
    return MatrixMatchGrid(
      rows: rows,
      columnsFor: colsFor,
      labelOf: (key) =>
          optionText[key] == null ? key : '$key. ${optionText[key]}',
      selected: selected,
      onToggle: onToggle,
    );
  }
}

/// The row-by-row match grid, data in and selection out.
///
/// Split out so the attempt shells - which hold a PaperQuestion, not a core
/// Question - render the same rows practice does (r104 panel).
class MatrixMatchGrid extends StatelessWidget {
  const MatrixMatchGrid({
    super.key,
    required this.rows,
    required this.columnsFor,
    required this.labelOf,
    required this.selected,
    required this.onToggle,
    this.keyPrefix = 'matrix',
  });

  final List<String> rows;
  final List<String> Function(String row) columnsFor;
  final String Function(String key) labelOf;

  /// `row key -> selected column keys`.
  final Map<String, Set<String>> selected;

  /// Null disables every chip (graded).
  final void Function(String row, String col)? onToggle;

  /// Prefix of each chip's widget key ('matrix-A-B', 'jee-matrix-A-B').
  final String keyPrefix;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        for (final row in rows)
          Padding(
            padding: const EdgeInsets.only(bottom: 12),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(labelOf(row), style: theme.textTheme.titleSmall),
                const SizedBox(height: 4),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    for (final col in columnsFor(row))
                      FilterChip(
                        key: ValueKey('$keyPrefix-$row-$col'),
                        // The visible label is the column only; the row is
                        // named for assistive tech, or every row's chips
                        // sound identical (r105 panel, like StatementGrid).
                        label: Text(
                          labelOf(col),
                          semanticsLabel:
                              '${labelOf(row)}: ${labelOf(col)}',
                        ),
                        selected: selected[row]?.contains(col) ?? false,
                        onSelected: onToggle == null
                            ? null
                            : (_) => onToggle!(row, col),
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
