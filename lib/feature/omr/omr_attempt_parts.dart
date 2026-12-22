/// The attempt screen's question card and bottom bar, split out of it.
///
/// A part of the same library as the screen, so the private state stays
/// private (r98 panel: god state classes).
part of 'omr_screen.dart';

extension _OmrAttemptParts on _OmrAttemptViewState {
  /// The matrix-match grid over the paper's own payload: the same widget
  /// practice and the JEE shell render.
  Widget _matrixPanel(BuildContext context) {
    final question = _questions[_run.index];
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
      keyPrefix: 'omr-matrix',
      rows: question.matrixRows ?? const <String>[],
      columnsFor: (row) => [
        for (final column in columns)
          if (column != row) column,
      ],
      labelOf: labelOf,
      selected: <String, Set<String>>{
        for (final entry
            in (_run.answers[_run.index]?.matrixRows ??
                    const <String, List<String>>{})
                .entries)
          entry.key: entry.value.toSet(),
      },
      onToggle: (row, col) => _toggleMatrix(_run.index, row, col),
    );
  }

  /// Numeric entry for a question with no options: the shared keypad, the
  /// same one the JEE shell renders.
  Widget _numericPanel(BuildContext context) {
    final theme = Theme.of(context);
    final entry = _numeric.entryFor(_run.index);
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
          // A live region: each keypad tap changes the text, and without it
          // a screen reader announced the button but never the value.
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
              key: const ValueKey('omr-numeric-value'),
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
          keyPrefix: 'omr',
          decimal: entry.allowsDecimal,
          onDigit: (digit) => _numericAction(() => _numeric.enterDigit(digit)),
          onDot: () => _numericAction(_numeric.enterDot),
          onSign: () => _numericAction(_numeric.toggleSign),
          onBackspace: () => _numericAction(_numeric.backspace),
          onClear: () => _numericAction(_numeric.clearEntry),
        ),
      ],
    );
  }

  Widget _questionCard(BuildContext context, PaperQuestion question) {
    final answer = _run.answers[_run.index];
    final options = question.options ?? const <String>[];
    final marked = answer?.isMarkedForReview ?? false;
    return AttemptQuestionCard(
      index: _run.index,
      total: _questions.length,
      marked: marked,
      stem: question.stemText?.trim() ?? '',
      stemKey: const ValueKey('omr-stem'),
      imageAsset: question.imageAsset,
      imageCaption: question.imageCaption,
      imageAlt: question.imageAlt,
      diagramKey: const ValueKey('omr-diagram'),
      body: [
        if (question.isMatrix)
          _matrixPanel(context)
        else if (options.isEmpty)
          _numericPanel(context)
        else
          ...attemptOptionTiles(
            index: _run.index,
            options: options,
            answer: answer,
            onSelect: _selectOption,
            style: AttemptOptionStyle.neet,
            // A multi-key question toggles a set: the rows are not a radio
            // group then (r98 panel).
            multi: _questions[_run.index].answerKeySet.length > 1,
          ),
        const SizedBox(height: FeatureMetrics.controlGap),
        Wrap(
          spacing: FeatureMetrics.omrOptionGap,
          runSpacing: FeatureMetrics.omrOptionGap,
          children: [
            // Round-58 re-check of the "disabled Clear icon keeps the M3
            // 38% wash" report (light omr_attempt/answered goldens): the
            // icon follows the button foreground in both states. Exact
            // counts in the 24 px icon box (x45-75, y795-818): disabled
            // core #55555F 21 px, AA fringe #8A8A92 30 px; enabled core
            // #444E7C 21 px, fringe #7F85A6 30 px. #8A8A92 is a ~67%
            // coverage blend of #55555F over the card, not the 38%
            // onSurface wash (#A6A5AB): the backspace stroke is thin, so
            // its fringe outnumbers its core. No IconTheme override is
            // needed; a regression test asserts the icon ink equals the
            // resolved foreground in both states.
            OutlinedButton.icon(
              key: const ValueKey('omr-clear'),
              onPressed: answer == null ? null : _clearAnswer,
              style: attemptOutlinedActionStyle(
                context,
                overrideDisabledOutline: true,
              ),
              icon: const Icon(Icons.backspace_outlined),
              label: const Text('Clear'),
            ),
            OutlinedButton.icon(
              key: const ValueKey('omr-mark'),
              onPressed: _toggleMark,
              style: OutlinedButton.styleFrom(
                minimumSize: const Size(0, FeatureMetrics.controlHeight),
              ),
              icon: Icon(marked ? Icons.flag : Icons.flag_outlined),
              label: Text(marked ? 'Unmark' : 'Mark'),
            ),
          ],
        ),
      ],
    );
  }

  Widget _bottomBar(BuildContext context) {
    return AttemptNavBar(
      keyPrefix: 'omr',
      isFirst: _run.index == 0,
      isLast: _run.index == _questions.length - 1,
      onPrevious: () => _goTo(_run.index - 1),
      onNext: () => _goTo(_run.index + 1),
      // The OMR screen repaints the disabled side; the JEE shell has
      // always used the theme's own outline.
      overrideDisabledOutline: true,
    );
  }
}
