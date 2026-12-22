/// The rows and result cards [QuickTestScreen] renders, split out of it.
///
/// A part of the same library: private names stay private and the state class
/// uses them unchanged (r97 panel: god-class split).
part of 'quick_test_screen.dart';

/// Countdown label; turns to the error role under one minute.
class _TimerLabel extends StatelessWidget {
  const _TimerLabel({required this.remaining, required this.total});

  final Duration remaining;
  final Duration total;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    // An untimed sitting has no clock: 00:00 in the error role read as
    // "time is up" when nothing was counting (r97 panel).
    if (total == Duration.zero) {
      return Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(
            Icons.timer_off_outlined,
            size: 18,
            color: scheme.onSurfaceVariant,
          ),
          const SizedBox(width: 4),
          Text(
            'Untimed',
            key: const ValueKey('quick-test-timer'),
            style: theme.textTheme.titleSmall?.copyWith(
              color: scheme.onSurface,
            ),
          ),
        ],
      );
    }
    final low = remaining.inSeconds < 60;
    // One mm:ss formatter with the OMR timer, not a second copy.
    final clock = formatMmSs(remaining);
    final minutes = remaining.inMinutes;
    final seconds = remaining.inSeconds % 60;
    return Semantics(
      label: 'Time remaining',
      value: '$minutes minutes $seconds seconds',
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(
            Icons.timer_outlined,
            size: 18,
            color: low ? scheme.error : scheme.onSurfaceVariant,
          ),
          const SizedBox(width: 4),
          // The wrapper already speaks label + value: without this the
          // merged node also carried the bare "05:00" (r106 critic).
          ExcludeSemantics(
            child: Text(
              clock,
              key: const ValueKey('quick-test-timer'),
              style: theme.textTheme.titleSmall?.copyWith(
                color: low ? errorTextOn(theme) : scheme.onSurface,
                fontFeatures: const [FontFeature.tabularFigures()],
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// Unchecked option row (no feedback during the test).
class _ChoiceTile extends StatelessWidget {
  const _ChoiceTile({
    required this.option,
    required this.label,
    required this.selected,
    required this.onTap,
  });

  final QuestionOption option;

  /// Position letter shown to the student; [option].key stays the identity.
  final String label;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => OptionRow(
    rowKey: ValueKey('quick-test-option-${option.key}'),
    option: option,
    label: label,
    selected: selected,
    onTap: onTap,
  );
}

/// True/false marks for a statement-grid question, one row per statement.
/// Reviewed result of the run.
class _Results extends StatelessWidget {
  const _Results({required this.results, this.onAddMistakes});

  final List<QuickTestResult> results;

  /// Files the wrong answers as Vault cards; null hides the action.
  final VoidCallback? onAddMistakes;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final raw = results.fold<int>(0, (sum, r) => sum + r.marks);
    final maxScore = maxMarksFor(results.map((r) => r.question));
    final correct = results.where((r) => r.grade.correct).length;
    // The same buckets the rows show: an unanswered partial is "skipped",
    // not "partial" (the summary used to disagree with the row - r96 panel).
    bool isPartial(QuickTestResult r) =>
        r.answered && !r.grade.correct && r.grade.partiallyCorrect;
    // Skipped means unanswered. An answered question that scored 0 is
    // wrong, not skipped - a zero-penalty wrong (a JEE Advanced numeric)
    // used to land in the skipped bucket (r101 panel).
    bool isSkipped(QuickTestResult r) => !r.answered;
    final partial = results.where(isPartial).length;
    final skipped = results.where(isSkipped).length;
    final wrong = results
        .where((r) => !r.grade.correct && !isPartial(r) && !isSkipped(r))
        .length;

    return ListView(
      key: const ValueKey('quick-test-results'),
      padding: const EdgeInsets.all(FeatureMetrics.pageHorizontal),
      children: [
        Heading('Result', style: theme.textTheme.titleLarge),
        const SizedBox(height: 8),
        Container(
          padding: const EdgeInsets.all(12),
          decoration: BoxDecoration(
            color: scheme.surfaceContainerHighest,
            borderRadius: BorderRadius.circular(12),
          ),
          child: Row(
            children: [
              Text(
                '$raw / $maxScore',
                key: const ValueKey('quick-test-score'),
                style: theme.textTheme.headlineMedium?.copyWith(
                  color: raw >= 0 ? scheme.onSurface : errorTextOn(theme),
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Text(
                  '$correct correct · $partial partial · $wrong wrong · '
                  '$skipped skipped\n'
                  'Marking: follows each question\'s exam',
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: scheme.onSurfaceVariant,
                  ),
                ),
              ),
            ],
          ),
        ),
        // The action files every answered non-correct result, partials
        // included, so it is offered for partials too and counts them
        // (it used to say 2 while filing 5 - r105 panel).
        if (wrong + partial > 0 && onAddMistakes != null) ...[
          const SizedBox(height: 12),
          OutlinedButton.icon(
            key: const ValueKey('quick-test-add-mistakes'),
            onPressed: onAddMistakes,
            icon: const Icon(Icons.add_circle_outline),
            label: Text(
              'Add ${wrong + partial} '
              'answer${wrong + partial == 1 ? '' : 's'} to the Vault',
            ),
          ),
        ],
        const SizedBox(height: 16),
        for (var i = 0; i < results.length; i++) ...[
          _ResultRow(index: i, result: results[i]),
          const SizedBox(height: 8),
        ],
      ],
    );
  }
}

class _ResultRow extends StatelessWidget {
  const _ResultRow({required this.index, required this.result});

  final int index;
  final QuickTestResult result;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final correct = result.grade.correct;
    final partial = result.answered && result.grade.partiallyCorrect;
    // Unanswered only: an answered zero-mark question is wrong (r101).
    final skipped = !result.answered;
    final icon = correct
        ? Icons.check_circle
        : partial
        ? Icons.adjust
        : skipped
        ? Icons.remove_circle_outline
        : Icons.cancel;
    final color = correct
        ? scheme.primary
        : skipped || partial
        ? scheme.onSurfaceVariant
        : errorTextOn(theme);
    final label = correct
        ? 'correct'
        : partial
        ? 'partial'
        : skipped
        ? 'skipped'
        : 'wrong';

    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: scheme.outlineVariant),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Icon(icon, size: 18, color: color),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  '${index + 1}. ${result.question.stem}',
                  style: theme.textTheme.bodyMedium,
                ),
              ),
              const SizedBox(width: 8),
              Text(
                '${result.marks >= 0 ? '+' : ''}${result.marks} · $label',
                style: theme.textTheme.labelMedium?.copyWith(color: color),
              ),
            ],
          ),
          const SizedBox(height: 4),
          Text(
            'Correct answer: ${answerLabel(result.question, result.question.answer)}',
            style: theme.textTheme.bodySmall?.copyWith(
              color: scheme.onSurfaceVariant,
            ),
          ),
          // A review without the student's own answer cannot explain the
          // mistake (r102 panel); skipped rows have nothing to show.
          if (result.answered)
            Text(
              'Your answer: ${submittedAnswerLabel(result.question, result.submitted)}',
              style: theme.textTheme.bodySmall?.copyWith(
                color: scheme.onSurfaceVariant,
              ),
            ),
          if (result.question.explanation != null &&
              result.question.explanation!.isNotEmpty) ...[
            const SizedBox(height: 4),
            Text(
              result.question.explanation!,
              style: theme.textTheme.bodySmall,
            ),
          ],
          // The key for an unsupported answer shape lives in the steps: the
          // row used to promise "see the worked solution" and show nothing.
          if (result.question.solutionSteps.isNotEmpty) ...[
            const SizedBox(height: 4),
            for (final step in result.question.solutionSteps)
              Text(
                step,
                style: theme.textTheme.bodySmall?.copyWith(
                  color: scheme.onSurfaceVariant,
                ),
              ),
          ],
        ],
      ),
    );
  }
}
