/// The quick test's question header and answer view, split out of it.
///
/// A part extension of the same library, on the same pattern as the practice
/// screen's (r99 panel: god state classes).
part of 'quick_test_screen.dart';

extension _QuickTestQuestionView on _QuickTestScreenState {
  /// Question counter, answered count and test progress: the header
  /// half of [_questionView], split out so neither grows past a
  /// screenful (r94 panel).
  Widget _questionHeader() {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return Padding(
      padding: const EdgeInsets.fromLTRB(
        FeatureMetrics.pageHorizontal,
        8,
        FeatureMetrics.pageHorizontal,
        0,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Expanded(
                child: Heading(
                  'Question ${_index + 1} of ${_session.length}',
                  style: theme.textTheme.labelLarge,
                ),
              ),
              Text(
                '$_answeredCount answered',
                style: theme.textTheme.labelMedium?.copyWith(
                  color: scheme.onSurfaceVariant,
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          ClipRRect(
            borderRadius: BorderRadius.circular(4),
            child: LinearProgressIndicator(
              value: (_index + 1) / _session.length,
              minHeight: 6,
              semanticsLabel: 'Test progress',
              semanticsValue: '${_index + 1}',
            ),
          ),
        ],
      ),
    );
  }

  Widget _questionView() {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final question = _current;
    final selected = _mcq[_index] ?? const <String>{};
    return Column(
      key: ValueKey('quick-test-question-${question.id}'),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _questionHeader(),
        Expanded(
          child: SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(
              FeatureMetrics.pageHorizontal,
              12,
              FeatureMetrics.pageHorizontal,
              12,
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (question.parentId != null)
                  FutureBuilder<String?>(
                    future: _passageFor(question.parentId!),
                    builder: (context, snapshot) {
                      final passage = snapshot.data;
                      if (passage == null) return const SizedBox.shrink();
                      return PassagePanel(
                        passage: passage,
                        panelKey: const ValueKey('quick-test-passage'),
                      );
                    },
                  ),
                Semantics(
                  // Same reason as Practice: Next swaps the question while
                  // focus stays put (r106 critic).
                  liveRegion: true,
                  child: Text(
                    question.stem,
                    key: const ValueKey('quick-test-stem'),
                    style: theme.textTheme.titleMedium,
                  ),
                ),
                const SizedBox(height: 16),
                if (question.imageAsset != null) ...[
                  QuestionDiagram(
                    asset: question.imageAsset!,
                    caption: question.imageCaption,
                    alt: question.imageAlt,
                    imageKey: const ValueKey('quick-test-diagram'),
                  ),
                  const SizedBox(height: 12),
                ],
                if (question.answer is OptionAnswer)
                  for (final display in displayOptions(question))
                    Padding(
                      padding: const EdgeInsets.only(bottom: 8),
                      child: _ChoiceTile(
                        option: display.option,
                        label: display.label,
                        selected: selected.contains(display.option.key),
                        onTap: () {
                          _update(() {
                            final current = _mcq.putIfAbsent(
                              _index,
                              () => <String>{},
                            );
                            if (question.type == QuestionType.mcqMulti) {
                              if (!current.remove(display.option.key)) {
                                current.add(display.option.key);
                              }
                            } else {
                              // Single-correct: a second tap replaces, never
                              // accumulates (it graded {A,B} as wrong).
                              current
                                ..clear()
                                ..add(display.option.key);
                            }
                            if (current.isEmpty) _mcq.remove(_index);
                          });
                          unawaited(_saveDraft());
                        },
                      ),
                    )
                else if (question.answer is OrderedAnswer)
                  for (final option in question.options)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 8),
                      child: _ChoiceTile(
                        option: option,
                        // Placed items show their rank.
                        label: selected.contains(option.key)
                            ? '${selected.toList().indexOf(option.key) + 1}'
                            : option.key,
                        selected: selected.contains(option.key),
                        onTap: () {
                          _update(() {
                            final current = _mcq.putIfAbsent(
                              _index,
                              () => <String>{},
                            );
                            if (!current.remove(option.key)) {
                              current.add(option.key);
                            }
                            if (current.isEmpty) _mcq.remove(_index);
                          });
                          unawaited(_saveDraft());
                        },
                      ),
                    )
                else if (question.answer is NumericAnswer)
                  TextField(
                    key: const ValueKey('quick-test-numeric'),
                    controller: _numeric,
                    keyboardType: const TextInputType.numberWithOptions(
                      decimal: true,
                      signed: true,
                    ),
                    decoration: const InputDecoration(
                      labelText: 'Your answer',
                      border: OutlineInputBorder(),
                    ),
                    onChanged: (value) {
                      _update(() => _numericAnswers[_index] = value);
                      unawaited(_saveDraft());
                    },
                  )
                else if (question.answer is MatrixAnswer)
                  MatrixInput(
                    key: const ValueKey('quick-test-matrix'),
                    question: question,
                    selected: _matrix[_index] ?? const {},
                    checked: _results != null,
                    onToggle: (row, col) {
                      _update(() {
                        final rows = _matrix.putIfAbsent(_index, () => {});
                        final cols = rows.putIfAbsent(row, () => <String>{});
                        if (cols.contains(col)) {
                          cols.remove(col);
                        } else {
                          // One column per row for MATRIX_MATCH (r105 panel).
                          cols
                            ..clear()
                            ..add(col);
                        }
                      });
                      unawaited(_saveDraft());
                    },
                  )
                else if (question.answer is StatementGridAnswer)
                  StatementGridInput(
                    question: question,
                    keyPrefix: 'quick-test',
                    marks: _statements[_index] ?? const <String, bool>{},
                    onMark: (key, mark) {
                      _update(() {
                        final marks = _statements.putIfAbsent(
                          _index,
                          () => <String, bool>{},
                        );
                        marks[key] = mark;
                      });
                      unawaited(_saveDraft());
                    },
                  )
                else if (question.answer is TextAnswer)
                  TextField(
                    key: const ValueKey('quick-test-text'),
                    controller: _text,
                    keyboardType: TextInputType.text,
                    textInputAction: TextInputAction.done,
                    decoration: const InputDecoration(
                      labelText: 'Your answer',
                      hintText: 'Type your answer',
                      border: OutlineInputBorder(),
                    ),
                    onChanged: (value) {
                      _update(() => _textAnswers[_index] = value);
                      unawaited(_saveDraft());
                    },
                  )
                else
                  Text(
                    'This type cannot be answered here; it is skipped and its '
                    'key appears in the results.',
                    style: theme.textTheme.bodyMedium?.copyWith(
                      color: scheme.onSurfaceVariant,
                    ),
                  ),
              ],
            ),
          ),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(
            FeatureMetrics.pageHorizontal,
            8,
            FeatureMetrics.pageHorizontal,
            16,
          ),
          child: Row(
            children: [
              Expanded(
                child: OutlinedButton(
                  key: const ValueKey('quick-test-prev'),
                  onPressed: _index == 0 ? null : () => _go(-1),
                  style: OutlinedButton.styleFrom(
                    minimumSize: const Size.fromHeight(
                      FeatureMetrics.controlHeight,
                    ),
                  ),
                  child: const Text('Previous'),
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: _isLast
                    ? FilledButton(
                        key: const ValueKey('quick-test-submit'),
                        onPressed: _confirmSubmit,
                        style: FilledButton.styleFrom(
                          minimumSize: const Size.fromHeight(
                            FeatureMetrics.controlHeight,
                          ),
                        ),
                        child: const Text('Submit test'),
                      )
                    : FilledButton(
                        key: const ValueKey('quick-test-next'),
                        onPressed: () => _go(1),
                        style: FilledButton.styleFrom(
                          minimumSize: const Size.fromHeight(
                            FeatureMetrics.controlHeight,
                          ),
                        ),
                        child: const Text('Next'),
                      ),
              ),
            ],
          ),
        ),
      ],
    );
  }
}
