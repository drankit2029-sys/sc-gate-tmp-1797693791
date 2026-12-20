/// The attempt screen's question card and bottom bar, split out of it.
///
/// A part of the same library as the screen, so the private state stays
/// private (r98 panel: god state classes).
part of 'omr_screen.dart';

extension _OmrAttemptParts on _OmrAttemptViewState {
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
        if (options.isEmpty)
          Text(
            'This question has no options (numeric). NEET bubbling expects '
            'four options, so it grades as unattempted here.',
            style: Theme.of(context).textTheme.bodySmall,
          ),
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
