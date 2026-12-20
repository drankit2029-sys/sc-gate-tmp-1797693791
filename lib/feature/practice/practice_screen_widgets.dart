/// The screens and rows [PracticeScreen] renders, split out of it.
///
/// A part of the same library, so the private names stay private and the
/// state class can use them unchanged (r97 panel: god-class split).
part of 'practice_screen.dart';

/// A bundled diagram with its caption; a missing asset degrades to the
/// caption instead of a broken-image box.
/// Subject, chapter and difficulty of the current question.
class _MetaRow extends StatelessWidget {
  const _MetaRow({required this.question, this.chapterTitle});

  final Question question;
  final String? chapterTitle;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return Row(
      children: [
        Flexible(
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
            decoration: BoxDecoration(
              color: scheme.secondaryContainer,
              borderRadius: BorderRadius.circular(8),
            ),
            child: Text(
              _subjectLabel(question.subject),
              style: theme.textTheme.labelMedium?.copyWith(
                color: scheme.onSecondaryContainer,
              ),
              overflow: TextOverflow.ellipsis,
            ),
          ),
        ),
        const SizedBox(width: 8),
        Expanded(
          child: Text(
            chapterTitle ?? question.chapterId,
            style: theme.textTheme.labelMedium?.copyWith(
              color: scheme.onSurfaceVariant,
            ),
            overflow: TextOverflow.ellipsis,
          ),
        ),
        const SizedBox(width: 8),
        Semantics(
          label: 'Difficulty ${question.difficulty} of 5',
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              for (var i = 1; i <= 5; i++)
                Container(
                  width: 6,
                  height: 12,
                  margin: const EdgeInsets.only(left: 4),
                  decoration: BoxDecoration(
                    color: i <= question.difficulty
                        ? scheme.primary
                        : scheme.outlineVariant,
                    borderRadius: BorderRadius.circular(2),
                  ),
                ),
            ],
          ),
        ),
      ],
    );
  }
}

String _subjectLabel(String subject) {
  if (subject.isEmpty) return subject;
  final lower = subject.substring(1).toLowerCase().replaceAll('_', ' ');
  return subject[0].toUpperCase() + lower;
}

/// Student-facing label for a topic slug ("newtons-second-law" -> "Newtons
/// second law"); the bank carries no separate topic title.
String _topicLabel(String topic) {
  final label = topic
      .split(RegExp(r'[-_]'))
      .where((word) => word.isNotEmpty)
      .join(' ');
  if (label.isEmpty) return topic;
  return label[0].toUpperCase() + label.substring(1);
}

/// One answer option: the shared [OptionRow] with the practice key.
class _OptionTile extends StatelessWidget {
  const _OptionTile({
    required this.option,
    required this.label,
    required this.selected,
    required this.checked,
    required this.isCorrect,
    required this.multi,
    required this.onTap,
  });

  final QuestionOption option;

  /// Position letter (A, B, ...) shown to the student; [option].key is the
  /// authored identity used for selection and grading.
  final String label;
  final bool selected;
  final bool checked;
  final bool isCorrect;
  final bool multi;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) => OptionRow(
    rowKey: ValueKey('practice-option-${option.key}'),
    option: option,
    label: label,
    selected: selected,
    checked: checked,
    isCorrect: isCorrect,
    multi: multi,
    onTap: onTap,
  );
}

/// True/false marks for a statement-grid question, one row per statement.
///
/// After checking, each row says whether that statement's mark was right and,
/// when wrong, what the key says: the verdict banner alone would not point at
/// the statement.
/// Key and worked solution for a question type this screen cannot answer.
///
/// Matrix match now has an input ([_MatrixInput]); this fallback remains for
/// any future type without one: the key is shown up front so the student can
/// self-check, then skip. The old "the answer is shown below" claim was
/// false (r87 panel).
class _UnanswerableKey extends StatelessWidget {
  const _UnanswerableKey({required this.question});

  final Question question;

  String get _keyText {
    final answer = question.answer;
    return switch (answer) {
      OptionAnswer() => answer.keys.join(', '),
      NumericAnswer() => '${answer.value}',
      MatrixAnswer() => [
        for (final entry in answer.mapping.entries)
          '${entry.key} -> ${entry.value.join(', ')}',
      ].join('; '),
      OrderedAnswer() => answer.items.join(' -> '),
      StatementGridAnswer() => [
        for (final entry in answer.marks.entries)
          '${entry.key}: ${entry.value ? 'true' : 'false'}',
      ].join('; '),
      TextAnswer() => answer.accepted.join(' / '),
    };
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: scheme.surfaceContainerHighest,
        borderRadius: BorderRadius.circular(12),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            'This type has no answer input on this screen. The key is shown '
            'so you can self-check, then skip.',
            style: theme.textTheme.bodySmall?.copyWith(
              color: scheme.onSurfaceVariant,
            ),
          ),
          const SizedBox(height: 8),
          Text(
            'Answer: $_keyText',
            key: const ValueKey('practice-unanswerable-key'),
            style: theme.textTheme.bodyMedium,
          ),
          if (question.solutionSteps.isNotEmpty) ...[
            const SizedBox(height: 8),
            for (var i = 0; i < question.solutionSteps.length; i++)
              Text(
                '${i + 1}. ${question.solutionSteps[i]}',
                style: theme.textTheme.bodySmall,
              ),
          ],
        ],
      ),
    );
  }
}

/// Result banner plus explanation and worked steps after checking.
class _Verdict extends StatelessWidget {
  const _Verdict({required this.grade, required this.question});

  final QuestionGrade grade;
  final Question question;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final correct = grade.correct;
    final partial = !correct && grade.partiallyCorrect;
    final container = correct
        ? scheme.primaryContainer
        : partial
        ? scheme.tertiaryContainer
        : scheme.errorContainer;
    final onContainer = correct
        ? scheme.onPrimaryContainer
        : partial
        ? scheme.onTertiaryContainer
        : scheme.onErrorContainer;
    final label = correct
        ? 'Correct'
        : partial
        ? 'Partly correct'
        : 'Incorrect';
    final icon = correct
        ? Icons.check_circle
        : partial
        ? Icons.remove_circle
        : Icons.cancel;
    // A numeric or matrix key is not visible anywhere else after checking.
    final answer = question.answer;
    final keyText = answerLabel(question, answer);

    return Semantics(
      // Announced when it appears: the verdict is the answer's outcome.
      liveRegion: true,
      child: Container(
        key: const ValueKey('practice-verdict'),
        padding: const EdgeInsets.all(12),
        decoration: BoxDecoration(
          color: container,
          borderRadius: BorderRadius.circular(12),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(icon, color: onContainer, size: 20),
                const SizedBox(width: 8),
                Text(
                  label,
                  style: theme.textTheme.titleSmall?.copyWith(
                    color: onContainer,
                  ),
                ),
              ],
            ),
            if (!correct && answer is! OptionAnswer) ...[
              const SizedBox(height: 8),
              Text(
                'Correct answer: $keyText',
                style: theme.textTheme.bodyMedium?.copyWith(
                  color: onContainer,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ],
            if (question.explanation != null &&
                question.explanation!.isNotEmpty) ...[
              const SizedBox(height: 8),
              Text(
                question.explanation!,
                style: theme.textTheme.bodyMedium?.copyWith(color: onContainer),
              ),
            ],
            if (question.solutionSteps.isNotEmpty) ...[
              const SizedBox(height: 8),
              for (var i = 0; i < question.solutionSteps.length; i++)
                Padding(
                  padding: const EdgeInsets.only(bottom: 4),
                  child: Text(
                    '${i + 1}. ${question.solutionSteps[i]}',
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: onContainer,
                    ),
                  ),
                ),
            ],
          ],
        ),
      ),
    );
  }
}

class _Summary extends StatelessWidget {
  const _Summary({
    super.key,
    required this.tally,
    required this.answered,
    required this.onAgain,
    this.pace,
  });

  final PracticeTally tally;
  final List<_AnsweredEntry> answered;
  final VoidCallback onAgain;

  /// Paper-average time per question for the selected exam, when known.
  final Duration? pace;

  /// Real measured pace of this run against the paper's, so a student can
  /// see whether they are fast enough, not just whether they were right.
  String get _timeLine {
    if (answered.isEmpty) return '';
    final totalMs = answered.fold<int>(0, (sum, e) => sum + e.timeSpentMs);
    final averageSeconds = (totalMs / answered.length / 1000).round();
    final target = pace;
    if (target == null) return 'Average $averageSeconds s/question';
    return 'Average $averageSeconds s/question · '
        'paper pace ${target.inSeconds} s';
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return ListView(
      padding: const EdgeInsets.all(FeatureMetrics.pageHorizontal),
      children: [
        const SizedBox(height: 24),
        Icon(Icons.flag_outlined, size: 40, color: scheme.primary),
        const SizedBox(height: 12),
        Text(
          'Session complete',
          textAlign: TextAlign.center,
          style: theme.textTheme.titleLarge,
        ),
        const SizedBox(height: 4),
        Text(
          '${tally.correct} of ${tally.attempted} correct '
          '(${tally.accuracyPercent}%)',
          textAlign: TextAlign.center,
          style: theme.textTheme.bodyLarge?.copyWith(
            color: scheme.onSurfaceVariant,
          ),
        ),
        if (tally.partiallyCorrect > 0) ...[
          const SizedBox(height: 4),
          Text(
            '${tally.partiallyCorrect} partly correct',
            textAlign: TextAlign.center,
            style: theme.textTheme.bodySmall?.copyWith(
              color: scheme.onSurfaceVariant,
            ),
          ),
        ],
        const SizedBox(height: 24),
        if (answered.isNotEmpty) ...[
          Text(
            _timeLine,
            key: const ValueKey('practice-time-summary'),
            textAlign: TextAlign.center,
            style: theme.textTheme.bodySmall?.copyWith(
              color: scheme.onSurfaceVariant,
            ),
          ),
          const SizedBox(height: 8),
        ],
        FilledButton(
          key: const ValueKey('practice-again'),
          onPressed: onAgain,
          style: FilledButton.styleFrom(
            minimumSize: const Size.fromHeight(FeatureMetrics.controlHeight),
          ),
          child: const Text('Practice again'),
        ),
        const SizedBox(height: 8),
        TextButton(
          onPressed: () => Navigator.of(context).maybePop(),
          child: const Text('Done'),
        ),
        if (answered.isNotEmpty) ...[
          const SizedBox(height: 16),
          Heading('This run', style: theme.textTheme.titleMedium),
          const SizedBox(height: 8),
          for (final entry in answered)
            Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Icon(
                    entry.grade.correct
                        ? Icons.check_circle
                        : entry.grade.partiallyCorrect
                        ? Icons.remove_circle
                        : Icons.cancel,
                    size: 18,
                    color: entry.grade.correct
                        ? scheme.primary
                        : entry.grade.partiallyCorrect
                        ? scheme.tertiary
                        : scheme.error,
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      entry.question.stem,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.bodyMedium,
                    ),
                  ),
                ],
              ),
            ),
        ],
      ],
    );
  }
}

/// One checked question of the run, kept for the end-of-run review list.
final class _AnsweredEntry {
  const _AnsweredEntry(this.question, this.grade, this.timeSpentMs);

  final Question question;
  final QuestionGrade grade;
  final int timeSpentMs;
}

class _EmptyState extends StatelessWidget {
  const _EmptyState({super.key, required this.message, this.onClearFilters});

  final String message;

  /// Shown when a filter (not an empty bank) is the reason nothing matches.
  final VoidCallback? onClearFilters;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(FeatureMetrics.pageHorizontal),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              Icons.quiz_outlined,
              size: 40,
              color: theme.colorScheme.onSurfaceVariant,
            ),
            const SizedBox(height: 12),
            Heading('No questions yet', style: theme.textTheme.titleMedium),
            const SizedBox(height: 4),
            Text(
              message,
              textAlign: TextAlign.center,
              style: theme.textTheme.bodyMedium?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
            if (onClearFilters != null) ...[
              const SizedBox(height: 12),
              OutlinedButton(
                key: const ValueKey('practice-clear-filters'),
                onPressed: onClearFilters,
                child: const Text('Clear filters'),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

class _ErrorState extends StatelessWidget {
  const _ErrorState({super.key, required this.onRetry});

  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(FeatureMetrics.pageHorizontal),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.error_outline, size: 40, color: theme.colorScheme.error),
            const SizedBox(height: 12),
            Text(
              'Could not load the question bank.',
              textAlign: TextAlign.center,
              style: theme.textTheme.titleMedium,
            ),
            const SizedBox(height: 12),
            OutlinedButton(
              key: const ValueKey('practice-retry'),
              onPressed: onRetry,
              style: OutlinedButton.styleFrom(
                minimumSize: const Size.fromHeight(
                  FeatureMetrics.controlHeight,
                ),
              ),
              child: const Text('Try again'),
            ),
          ],
        ),
      ),
    );
  }
}

/// Type/difficulty selection returned by the more-filters sheet.
final class _MoreFilters {
  const _MoreFilters(this.types, this.difficulties);

  final Set<QuestionType> types;
  final Set<int> difficulties;
}

/// Multi-select question type and difficulty filters.
///
/// Both exams draw on many types and difficulty bands, but each exam's paper
/// mixes them differently (NEET: single-correct MCQs; JEE Main: MCQ + numeric;
/// JEE Advanced: multi-correct, matrix, paragraph, the hardest bands), so the
/// student narrows the run to the pattern they are preparing for.
class _MoreFiltersSheet extends StatefulWidget {
  const _MoreFiltersSheet({required this.types, required this.difficulties});

  final Set<QuestionType> types;
  final Set<int> difficulties;

  @override
  State<_MoreFiltersSheet> createState() => _MoreFiltersSheetState();
}

class _MoreFiltersSheetState extends State<_MoreFiltersSheet> {
  late Set<QuestionType> _types = {...widget.types};
  late Set<int> _difficulties = {...widget.difficulties};

  /// Short student-facing labels; the enum codes are internal.
  static const Map<QuestionType, String> _typeLabels = {
    QuestionType.mcqSingle: 'MCQ',
    QuestionType.mcqMulti: 'MCQ multi',
    QuestionType.numInt: 'Numeric',
    QuestionType.numDecimal: 'Decimal',
    QuestionType.matrixMatch: 'Matrix',
    QuestionType.assertionReason: 'A/R',
    QuestionType.paragraph: 'Paragraph',
    QuestionType.ordering: 'Ordering',
    QuestionType.statementGrid: 'Statements',
    QuestionType.textEntry: 'Text',
  };

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return SafeArea(
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(
          FeatureMetrics.pageHorizontal,
          12,
          FeatureMetrics.pageHorizontal,
          12,
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Heading('Question type', style: theme.textTheme.titleMedium),
            const SizedBox(height: 8),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                for (final type in QuestionType.values)
                  FilterChip(
                    key: ValueKey('practice-type-${type.code}'),
                    label: Text(_typeLabels[type] ?? type.code),
                    selected: _types.contains(type),
                    onSelected: (selected) => setState(() {
                      if (selected) {
                        _types.add(type);
                      } else {
                        _types.remove(type);
                      }
                    }),
                  ),
              ],
            ),
            const SizedBox(height: 16),
            Heading('Difficulty', style: theme.textTheme.titleMedium),
            const SizedBox(height: 8),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                for (var d = kMinDifficulty; d <= kMaxDifficulty; d++)
                  FilterChip(
                    key: ValueKey('practice-difficulty-$d'),
                    label: Text('D$d'),
                    selected: _difficulties.contains(d),
                    onSelected: (selected) => setState(() {
                      if (selected) {
                        _difficulties.add(d);
                      } else {
                        _difficulties.remove(d);
                      }
                    }),
                  ),
              ],
            ),
            const SizedBox(height: 16),
            Row(
              children: [
                TextButton(
                  key: const ValueKey('practice-filters-clear'),
                  onPressed: () => setState(() {
                    _types = <QuestionType>{};
                    _difficulties = <int>{};
                  }),
                  child: const Text('Clear all'),
                ),
                const Spacer(),
                FilledButton(
                  key: const ValueKey('practice-filters-apply'),
                  onPressed: () =>
                      Navigator.of(context)
                          .pop(_MoreFilters(_types, _difficulties)),
                  child: const Text('Apply'),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}
