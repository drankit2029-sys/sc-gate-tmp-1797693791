/// The CBT question card, keypad and bars, split out of the screen.
///
/// A part extension of the same library: the private state stays private
/// (r98 panel: god state classes).
part of 'jee_cbt_screen.dart';

extension _JeeCbtParts on _JeeCbtScreenState {
  Widget _questionCard(BuildContext context, int index) {
    final question = _questions[index];
    final answer = _run.answers[index];
    final options = question.options ?? const <String>[];
    final numeric = question.type == PaperQuestionType.numeric;
    final marked = answer?.isMarkedForReview ?? false;
    final subject = jeeSubjectFor(question.syllabusItemId);
    return AttemptQuestionCard(
      index: index,
      total: _questions.length,
      marked: marked,
      stem: question.stemText?.trim() ?? '',
      stemKey: const ValueKey('jee-stem'),
      imageAsset: question.imageAsset,
      imageCaption: question.imageCaption,
      imageAlt: question.imageAlt,
      diagramKey: const ValueKey('jee-diagram'),
      middle: [
        const SizedBox(height: FeatureMetrics.controlGap),
        Wrap(
          spacing: FeatureMetrics.omrOptionGap,
          runSpacing: 4,
          children: [
            Chip(
              key: const ValueKey('jee-subject-chip'),
              label: Text(subject.label),
              visualDensity: VisualDensity.compact,
            ),
            Chip(
              key: const ValueKey('jee-section-chip'),
              label: Text(
                // The chip names what this question actually is: Advanced
                // numericals accept two decimals (r97 panel), a multi-key
                // item is one-or-more-correct and a match-list is not an MCQ
                // (r105 panel).
                question.isMatrix
                    ? 'Match the list'
                    : numeric
                    ? (_advanced
                          ? 'Section B \u00b7 Numerical'
                          : 'Section B \u00b7 Integer')
                    : question.isMultiKey
                    ? 'One or more correct'
                    : 'Section A \u00b7 MCQ',
              ),
              visualDensity: VisualDensity.compact,
            ),
          ],
        ),
      ],
      body: [
        if (question.isMatrix)
          _matrixPanel(context, index)
        else if (numeric)
          _numericPanel(context, index)
        else
          ...attemptOptionTiles(
            index: index,
            options: options,
            answer: answer,
            onSelect: _selectOption,
            style: AttemptOptionStyle.jee,
            // A multi-key question toggles a set: the rows are not a radio
            // group then (r98 panel).
            multi: _questions[index].answerKeySet.length > 1,
          ),
        const SizedBox(height: FeatureMetrics.controlGap),
        Wrap(
          spacing: FeatureMetrics.omrOptionGap,
          runSpacing: FeatureMetrics.omrOptionGap,
          children: [
            OutlinedButton.icon(
              key: const ValueKey('jee-clear'),
              onPressed: answer == null ? null : _clearAnswer,
              style: OutlinedButton.styleFrom(
                minimumSize: const Size(0, FeatureMetrics.controlHeight),
              ),
              icon: const Icon(Icons.backspace_outlined),
              label: const Text('Clear'),
            ),
            OutlinedButton.icon(
              key: const ValueKey('jee-mark'),
              onPressed: _toggleMark,
              style: OutlinedButton.styleFrom(
                minimumSize: const Size(0, FeatureMetrics.controlHeight),
              ),
              icon: Icon(marked ? Icons.flag : Icons.flag_outlined),
              label: Text(marked ? 'Unmark' : 'Mark for review'),
            ),
          ],
        ),
      ],
    );
  }

  /// The matrix-match grid: the same rows practice renders, over the paper's
  /// own payload.
  Widget _matrixPanel(BuildContext context, int index) {
    final question = _questions[index];
    final columns = question.matrixColumns ?? const <String>[];
    final options = question.options ?? const <String>[];
    // The label comes from the paper's own option keys, never from a
    // letter's alphabet position: a match-list row is 'R1', not 'A'
    // (r105 panel).
    String labelOf(String key) {
      final keys = question.optionKeys;
      if (keys == null) return key;
      final position = keys.indexOf(key);
      if (position < 0 || position >= options.length) return key;
      return '$key. ${options[position]}';
    }

    return MatrixMatchGrid(
      keyPrefix: 'jee-matrix',
      rows: question.matrixRows ?? const <String>[],
      // A row never matches itself; every other listed column is offered.
      columnsFor: (row) => [
        for (final column in columns)
          if (column != row) column,
      ],
      labelOf: labelOf,
      selected: <String, Set<String>>{
        for (final entry
            in (_run.answers[index]?.matrixRows ??
                    const <String, List<String>>{})
                .entries)
          entry.key: entry.value.toSet(),
      },
      onToggle: (row, col) => _toggleMatrix(index, row, col),
    );
  }

  Widget _timerHeader(BuildContext context) {
    // One shared header with the NEET OMR shell (r89 code-structure): only
    // the widget keys differ, and the shared layout is the scale-safe one.
    return ValueListenableBuilder<int>(
      valueListenable: _controller.ticker.tick,
      builder: (context, value, child) => AttemptTimerHeader(
        timer: _timer,
        mode: OmrMode.full,
        headerKey: const ValueKey('jee-timer-header'),
        clockKey: const ValueKey('jee-timer'),
      ),
    );
  }

  Widget _numericPanel(BuildContext context, int index) {
    final theme = Theme.of(context);
    final entry = _numeric.entryFor(index);
    final question = _questions[index];
    // A negative key (an imported Main paper, or a corrected key) is
    // unanswerable on a digits-only keypad: offer the sign key whenever the
    // key or the stored entry is negative, not only for Advanced (r106
    // critic).
    final needsSign =
        _advanced ||
        entry.text.startsWith('-') ||
        (question.correctKeyIsSet &&
            (question.correctKey < 0 ||
                (question.correctKeyText?.startsWith('-') ?? false)) &&
            question.type == PaperQuestionType.numeric);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Container(
          padding: const EdgeInsets.symmetric(
            horizontal: FeatureMetrics.pageHorizontal,
            vertical: FeatureMetrics.omrSectionGap,
          ),
          decoration: BoxDecoration(
            border: Border.all(color: theme.colorScheme.outline),
            borderRadius: BorderRadius.circular(FeatureMetrics.omrRadius),
          ),
          // A live region: each keypad tap changes the text, and without
          // it a screen reader announced the button but never the value
          // (r99 panel).
          child: Semantics(
            liveRegion: true,
            excludeSemantics: true,
            label: entry.isEmpty ? 'No answer entered' : 'Answer ${entry.text}',
            child: Text(
              entry.isEmpty
                  ? (entry.allowsDecimal
                        ? 'Enter a number with the keypad (up to two decimals)'
                        : 'Enter an integer with the keypad')
                  : entry.text,
              key: const ValueKey('jee-numeric-value'),
              style: entry.isEmpty
                  ? theme.textTheme.bodyMedium?.copyWith(
                      color: theme.colorScheme.onSurfaceVariant,
                    )
                  : theme.textTheme.headlineSmall,
            ),
          ),
        ),
        const SizedBox(height: FeatureMetrics.omrSectionGap),
        NumericKeypad(
          decimal: _entry.allowsDecimal,
          onDigit: (digit) => _numericAction(() => _numeric.enterDigit(digit)),
          onDot: () => _numericAction(_numeric.enterDot),
          // JEE Main Section B is normally a digits-only integer keypad
          // (NTA); Advanced numericals can be negative, and so can an
          // imported Main key.
          onSign: needsSign ? () => _numericAction(_numeric.toggleSign) : null,
          onBackspace: () => _numericAction(_numeric.backspace),
          onClear: () => _numericAction(_numeric.clearEntry),
        ),
      ],
    );
  }

  Widget _bottomBar() {
    return AttemptNavBar(
      keyPrefix: 'jee',
      isFirst: _run.index == 0,
      isLast: _run.index == _questions.length - 1,
      onPrevious: () => _goTo(_run.index - 1),
      onNext: () => _goTo(_run.index + 1),
    );
  }
}
