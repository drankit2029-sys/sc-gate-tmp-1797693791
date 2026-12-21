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
                // Advanced numericals accept two decimals: the chip must not
                // promise an integer-only keypad (r97 panel).
                numeric
                    ? (_advanced
                          ? 'Section B \u00b7 Numerical'
                          : 'Section B \u00b7 Integer')
                    : 'Section A \u00b7 MCQ',
              ),
              visualDensity: VisualDensity.compact,
            ),
          ],
        ),
      ],
      body: [
        if (numeric)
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
    final entry = _numeric[index] ?? _emptyEntryFor(index);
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
        _keypad(),
      ],
    );
  }

  Widget _keypad() {
    const rows = <List<int>>[
      <int>[1, 2, 3],
      <int>[4, 5, 6],
      <int>[7, 8, 9],
    ];
    return Column(
      children: [
        for (final row in rows)
          Row(
            children: [
              for (final digit in row)
                Expanded(
                  child: Padding(
                    padding: const EdgeInsets.all(4),
                    child: _keypadButton(
                      key: ValueKey('jee-key-$digit'),
                      label: '$digit',
                      onTap: () => _enterDigit(digit),
                    ),
                  ),
                ),
            ],
          ),
        Row(
          children: [
            Expanded(
              child: Padding(
                padding: const EdgeInsets.all(4),
                child: _keypadButton(
                  key: const ValueKey('jee-key-0'),
                  label: '0',
                  onTap: () => _enterDigit(0),
                ),
              ),
            ),
            if (_entry.allowsDecimal)
              Expanded(
                child: Padding(
                  padding: const EdgeInsets.all(4),
                  child: _keypadButton(
                    key: const ValueKey('jee-key-dot'),
                    label: '.',
                    semanticsLabel: 'Decimal point',
                    onTap: _enterDot,
                  ),
                ),
              ),
            Expanded(
              child: Padding(
                padding: const EdgeInsets.all(4),
                child: _keypadButton(
                  key: const ValueKey('jee-key-sign'),
                  label: '±',
                  semanticsLabel: 'Toggle sign',
                  onTap: _toggleSign,
                ),
              ),
            ),
            Expanded(
              child: Padding(
                padding: const EdgeInsets.all(4),
                child: _keypadButton(
                  key: const ValueKey('jee-key-backspace'),
                  label: '⌫',
                  semanticsLabel: 'Backspace',
                  onTap: _backspace,
                ),
              ),
            ),
          ],
        ),
        Row(
          children: [
            Expanded(
              child: Padding(
                padding: const EdgeInsets.all(4),
                child: _keypadButton(
                  key: const ValueKey('jee-key-clear'),
                  label: 'Clear',
                  onTap: _clearNumeric,
                ),
              ),
            ),
          ],
        ),
      ],
    );
  }

  Widget _keypadButton({
    required Key key,
    required String label,
    String? semanticsLabel,
    required VoidCallback onTap,
  }) {
    return OutlinedButton(
      key: key,
      onPressed: onTap,
      style: OutlinedButton.styleFrom(
        minimumSize: const Size.fromHeight(FeatureMetrics.controlHeight),
      ),
      // A screen reader would otherwise read the glyph itself ("±", "⌫").
      child: Text(label, semanticsLabel: semanticsLabel),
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
