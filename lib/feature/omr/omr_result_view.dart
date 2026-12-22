/// Post-attempt result surface for the digital OMR (M5a).
///
/// Shows the raw score with the honest "not a percentile" framing
/// (FEATURE_SET §8-M5: raw-score + disclaimer, never rank prediction), the
/// correct/wrong/unattempted counts, the per-chapter breakdown and, for the
/// burst drill, a per-question set review (FEATURE_SET §3-A3).
library;

import 'package:material_ui/material_ui.dart';

import '../../core/import/paper_import.dart';
import '../common/feature_colors.dart';
import '../common/feature_metrics.dart';
import '../common/semantics_text.dart';
import '../common/omr_timer.dart';
import '../common/scroll_end_hint.dart';
import 'omr_engine.dart';
import 'omr_mode.dart';

/// Read-only result screen; the parent owns re-attempt/done navigation.
class OmrResultView extends StatelessWidget {
  const OmrResultView({
    super.key,
    required this.result,
    required this.paper,
    required this.mode,
    this.timeSpent = const <int, Duration>{},
    required this.onReattempt,
    required this.onDone,
    this.saveError,
    this.draftSaved = true,
    this.showPerQuestionReview,
    this.onAddWrongAnswersToVault,
    this.chapterTitles = const <String, String>{},
  });

  final OmrResult result;
  final PaperImport paper;
  final OmrMode mode;

  /// Live per-question times from the run; empty reads the times stored in
  /// [result] (a resumed or historical attempt).
  final Map<int, Duration> timeSpent;
  final VoidCallback onReattempt;
  final VoidCallback onDone;

  /// Set when persisting the attempt to the Attempts table failed.
  final String? saveError;

  /// Whether the fallback draft write succeeded after [saveError]; the
  /// reassurance below must not promise a draft that is not on disk.
  final bool draftSaved;

  /// Forces the per-question review on or off; null shows it (the M5a
  /// burst-drill-only rule was later widened to every surface).
  final bool? showPerQuestionReview;

  /// Syllabus id -> chapter title; an unknown id is shown as-is.
  final Map<String, String> chapterTitles;

  /// Bulk "add every wrong answer to the Vault" action; null hides it (the
  /// attempt was not saved, or the surface has no Vault access).
  final Future<void> Function(List<QuestionResult> wrong)?
  onAddWrongAnswersToVault;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final isJee =
        paper.examConfig == ExamConfigs.jeeMain ||
        paper.examConfig == ExamConfigs.jeeAdvanced;
    final isJeeAdvanced = paper.examConfig == ExamConfigs.jeeAdvanced;
    // The section is collapsed by default, so it costs nothing to offer it
    // everywhere: a full mock used to hide the per-question review while the
    // JEE screen always passed true.
    final review = showPerQuestionReview ?? true;
    final chapters = result.chapterBreakdown.values.toList()
      ..sort((a, b) => b.marks.compareTo(a.marks));
    final subjects = result.subjectBreakdown.values.toList()
      ..sort((a, b) => b.marks.compareTo(a.marks));

    return ScrollEndHint(
      child: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          Text(
            mode == OmrMode.burstDrill
                ? 'Burst drill complete'
                : 'Attempt complete',
            style: theme.textTheme.headlineSmall,
          ),
          const SizedBox(height: 4),
          Text(
            '${paper.sourceLabel} · ${paper.sittingLabel}',
            style: theme.textTheme.bodyMedium,
          ),
          const SizedBox(height: 16),
          Card(
            color: theme.colorScheme.primaryContainer,
            child: Padding(
              // One card inner inset app-wide (docs/UX_DESIGN.md §3.1: card
              // content -> 16). The old 20 put this card's content 4 px right
              // of every other card's x34 rail; the review card had the same
              // 20 and was consolidated to [FeatureMetrics.cardPadding].
              padding: const EdgeInsets.all(FeatureMetrics.cardPadding),
              child: Column(
                children: [
                  Text(
                    'Raw score',
                    style: theme.textTheme.labelLarge?.copyWith(
                      color: theme.colorScheme.onPrimaryContainer,
                    ),
                  ),
                  Text(
                    result.scoreLabel,
                    key: const ValueKey('omr-result-score'),
                    style: theme.textTheme.displaySmall?.copyWith(
                      fontWeight: FontWeight.bold,
                      color: theme.colorScheme.onPrimaryContainer,
                    ),
                  ),
                  const SizedBox(height: 6),
                  Text(
                    isJeeAdvanced
                        ? 'Raw score only. JEE (Advanced) rank is computed by the exam authority; this offline app cannot compute your rank or percentile.'
                        : isJee
                        ? 'Raw score only. JEE (Main) merit uses percentile NTA scores normalised across shifts; this offline app cannot compute your percentile.'
                        : 'Raw score only. This is not a percentile or rank prediction: NEET merit is computed by NTA and this offline app cannot compute your percentile.',
                    key: const ValueKey('omr-raw-score-disclaimer'),
                    textAlign: TextAlign.center,
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: theme.colorScheme.onPrimaryContainer,
                    ),
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(height: 12),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              _StatChip(
                // Dropped questions are awarded marks and counted as
                // correct: say so when any were, or the number reads as
                // answers the student gave (r94 panel).
                label: result.droppedAwarded > 0
                    ? 'Correct · incl. dropped'
                    : 'Correct',
                value: result.correct,
                color: theme.colorScheme.primary,
              ),
              _StatChip(
                label: 'Wrong',
                value: result.wrong,
                color: theme.colorScheme.error,
              ),
              _StatChip(
                label: 'Unattempted',
                value: result.unattempted,
                color: theme.colorScheme.onSurfaceVariant,
              ),
              if (result.partial > 0)
                _StatChip(
                  label: 'Partial',
                  value: result.partial,
                  color: theme.colorScheme.secondary,
                ),
              if (result.droppedAwarded > 0)
                _StatChip(
                  // A dropped question awards its own scheme, not a fixed
                  // +4 (a JEE Advanced single is +3) (r97 panel).
                  label: _droppedLabel(result),
                  value: result.droppedAwarded,
                  color: theme.colorScheme.tertiary,
                ),
            ],
          ),
          const SizedBox(height: 20),
          if (review) ...[
            Card(
              key: ValueKey(
                mode == OmrMode.burstDrill
                    ? 'omr-burst-review'
                    : 'omr-question-review',
              ),
              clipBehavior: Clip.antiAlias,
              child: ExpansionTile(
                leading: const Icon(Icons.fact_check_outlined),
                title: Text(
                  mode == OmrMode.burstDrill ? 'Set review' : 'Question review',
                ),
                subtitle: const Text('Answers, marks and time per question'),
                children: [
                  for (final question in result.perQuestion)
                    _reviewTile(theme, question),
                ],
              ),
            ),
            const SizedBox(height: 20),
          ],
          // Only a multi-subject paper needs it: one subject is already
          // the chapter lines below.
          if (subjects.length > 1) ...[
            Heading('Subject breakdown', style: theme.textTheme.titleMedium),
            const SizedBox(height: 8),
            Card(
              key: const ValueKey('omr-subject-breakdown'),
              child: Column(
                children: [
                  for (var i = 0; i < subjects.length; i++) ...[
                    if (i > 0) const Divider(height: 1),
                    _breakdownTile(
                      theme,
                      subjects[i],
                      subjects[i].syllabusItemId,
                    ),
                  ],
                ],
              ),
            ),
            const SizedBox(height: 20),
          ],
          Heading('Chapter breakdown', style: theme.textTheme.titleMedium),
          const SizedBox(height: 8),
          Card(
            key: const ValueKey('omr-chapter-breakdown'),
            child: Column(
              children: [
                if (chapters.isEmpty)
                  const ListTile(title: Text('No questions in this paper')),
                for (var i = 0; i < chapters.length; i++) ...[
                  if (i > 0) const Divider(height: 1),
                  _breakdownTile(
                    theme,
                    chapters[i],
                    chapterTitles[chapters[i].syllabusItemId] ??
                        chapters[i].syllabusItemId,
                  ),
                ],
              ],
            ),
          ),
          const SizedBox(height: 20),
          FilledButton.icon(
            key: const ValueKey('omr-reattempt'),
            onPressed: onReattempt,
            style: FilledButton.styleFrom(
              minimumSize: const Size.fromHeight(FeatureMetrics.controlHeight),
            ),
            icon: const Icon(Icons.refresh),
            label: const Text('Re-attempt'),
          ),
          // A partially credited answer is not a wrong answer (the history
          // and the result row treat it as positive evidence), so the bulk
          // action must not file it as a mistake (r93 panel).
          if (onAddWrongAnswersToVault != null &&
              result.perQuestion.any(
                (q) => q.correct == false && q.partial == 0,
              )) ...[
            const SizedBox(height: 8),
            OutlinedButton.icon(
              key: const ValueKey('omr-add-wrongs'),
              onPressed: () => onAddWrongAnswersToVault!(
                result.perQuestion
                    .where((q) => q.correct == false && q.partial == 0)
                    .toList(),
              ),
              style: OutlinedButton.styleFrom(
                minimumSize: const Size.fromHeight(
                  FeatureMetrics.controlHeight,
                ),
              ),
              icon: const Icon(Icons.playlist_add),
              label: const Text('Add wrong answers to Vault'),
            ),
          ],
          const SizedBox(height: 8),
          OutlinedButton(
            key: const ValueKey('omr-done'),
            onPressed: onDone,
            style: OutlinedButton.styleFrom(
              minimumSize: const Size.fromHeight(FeatureMetrics.controlHeight),
            ),
            child: const Text('Done'),
          ),
          const SizedBox(height: 12),
          if (saveError != null)
            LiveStatus(
              draftSaved
                  ? 'Attempt not saved (your answers are kept as a draft to '
                        'resume): $saveError'
                  : 'Attempt not saved, and the draft could not be written '
                        'either - your answers may be lost: $saveError',
              key: const ValueKey('omr-save-error'),
              // AA text, not the raw error fill (3.99:1 on the card - r94 panel).
              style: TextStyle(color: errorTextOn(theme)),
            )
          else
            Text(
              'Attempt saved to history.',
              key: const ValueKey('omr-saved'),
              style: theme.textTheme.bodySmall,
            ),
        ],
      ),
    );
  }

  /// One row of a breakdown card (chapter or subject): same counts and the
  /// same signed-marks colour in both.
  Widget _breakdownTile(ThemeData theme, ChapterBreakdown entry, String title) {
    return ListTile(
      dense: true,
      title: Text(title, style: theme.textTheme.bodySmall),
      subtitle: Text(
        '${entry.correct} correct · '
        '${entry.wrong} wrong · '
        '${entry.unattempted} unattempted'
        '${entry.partial > 0 ? ' · ${entry.partial} partial' : ''}'
        '${entry.dropped > 0 ? ' · ${entry.dropped} dropped' : ''}',
      ),
      trailing: Text(
        '${entry.marks}',
        style: theme.textTheme.titleMedium?.copyWith(
          fontWeight: FontWeight.w600,
          color: entry.marks > 0
              ? theme.colorScheme.primary
              : entry.marks < 0
              ? theme.colorScheme.error
              : theme.colorScheme.onSurfaceVariant,
        ),
      ),
    );
  }

  Widget _reviewTile(ThemeData theme, QuestionResult question) {
    final spent =
        timeSpent[question.index] ??
        Duration(milliseconds: question.timeSpentMs);
    // Heuristic guessed-correct flag (A3): a correct answer in under 20 s is
    // surfaced for the student to judge, never asserted as a fact.
    final fastCorrect =
        question.correct == true &&
        !question.dropped &&
        spent < const Duration(seconds: 20);
    final givenKeys = question.givenKeys;
    final expectedKeys = question.expectedKeys;
    // A decimal answer has no keys: its text is the answer.
    final givenText = question.givenText;
    final expectedText = question.expectedText;
    // Numeric (JEE Section B) answers are raw integers, not 1-based options.
    final paperQuestion = question.index < paper.questions.length
        ? paper.questions[question.index]
        : null;
    final isNumeric = paperQuestion?.type == PaperQuestionType.numeric;
    // A keyless paper question has no key to name: the -1 sentinel used to
    // render as "Key: 0" (r103 panel).
    final hasKey =
        expectedText != null || (paperQuestion?.hasCorrectKey ?? true);
    // The single-key text stays exactly as before; a multi key joins with
    // commas (one label per selected/correct option).
    String label(List<int> keys) =>
        isNumeric ? keys.join(', ') : keys.map((key) => key + 1).join(', ');
    final scheme = theme.colorScheme;
    // The seed's tertiary is not a theme-controlled token, so its contrast is
    // unpredictable; onSurface is AA on both card planes by construction
    // (16.50:1 light, 12.32:1 dark) and still reads as the neutral "dropped"
    // state, distinct from primary/error/onSurfaceVariant.
    // A partial JEE Advanced award is positive evidence, not an error: paint
    // it like the correct state and say "+n partial" (r90 panel).
    final isPartial = question.partial > 0;
    final color = question.dropped
        ? scheme.onSurface
        : question.correct == true
        ? scheme.primary
        : isPartial
        ? scheme.primary
        : givenKeys.isEmpty && givenText == null
        ? scheme.onSurfaceVariant
        : scheme.error;
    final givenLabel = givenText ?? label(givenKeys);
    final expectedLabel = expectedText ?? label(expectedKeys);
    final title = question.dropped
        ? 'Dropped · +${question.marks} awarded'
        : givenKeys.isEmpty && givenText == null
        ? 'Unattempted · 0'
        : isPartial
        ? 'Your answer: $givenLabel · Key: $expectedLabel '
              '· +${question.marks} partial'
        : 'Your answer: $givenLabel · Key: $expectedLabel';
    // Bank mocks carry the bank's explanation and worked steps; a text paper
    // usually has none.
    final explanation = paperQuestion?.explanation;
    final solutionSteps = paperQuestion?.solutionSteps ?? const <String>[];
    // The question itself, not only the mark: after 180 imported questions
    // the review used to be a bare "Your answer: X - Key: Y" with no stem
    // to recognise it by (r98 panel).
    final stem = paperQuestion?.stemText?.trim();
    final optionTexts = paperQuestion?.options;
    String withText(List<int> keys) => <String>[
      for (final key in keys)
        optionTexts != null && key >= 0 && key < optionTexts.length
            ? '${label(<int>[key])}: ${optionTexts[key]}'
            : label(<int>[key]),
    ].join(', ');

    return ListTile(
      dense: true,
      leading: CircleAvatar(
        radius: 14,
        backgroundColor: color.withValues(alpha: 0.15),
        child: Text(
          '${question.index + 1}',
          style: theme.textTheme.labelSmall?.copyWith(color: scheme.onSurface),
        ),
      ),
      title: Text(title),
      subtitle: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (stem != null && stem.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(bottom: 4),
              child: Text(stem),
            ),
          if (optionTexts != null && optionTexts.isNotEmpty) ...[
            Text(
              'Your answer: '
              '${givenText ?? (givenKeys.isEmpty ? '-' : withText(givenKeys))}',
            ),
            // Text answers (decimal numerics, matrix mappings) have no
            // option keys: they used to print an empty "Key:".
            Text(
              'Key: ${expectedText ?? (hasKey ? withText(expectedKeys) : 'no key')}',
            ),
          ],
          Text(
            '${formatMmSs(spent)} spent'
            '${fastCorrect ? ' · fast answer, possible guess' : ''}',
          ),
          if (explanation != null && explanation.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(top: 4),
              child: Text(explanation),
            ),
          for (var i = 0; i < solutionSteps.length; i++)
            Padding(
              padding: const EdgeInsets.only(top: 4),
              child: Text('${i + 1}. ${solutionSteps[i]}'),
            ),
        ],
      ),
      trailing: Text(
        '${question.marks > 0 ? '+' : ''}${question.marks}',
        style: theme.textTheme.titleMedium?.copyWith(
          color: color,
          fontWeight: FontWeight.w600,
        ),
      ),
    );
  }
}

/// The dropped chip's label: a single scheme is named, mixed schemes are
/// not - "+N each" from the first question mislabelled the rest (r103).
String _droppedLabel(OmrResult result) {
  final schemes = result.perQuestion
      .where((q) => q.dropped)
      .map((q) => q.maxMarks)
      .toSet();
  return schemes.length == 1 ? 'Dropped · +${schemes.single} each' : 'Dropped';
}

class _StatChip extends StatelessWidget {
  const _StatChip({
    required this.label,
    required this.value,
    required this.color,
  });

  final String label;
  final int value;
  final Color color;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
      decoration: BoxDecoration(
        // §3.3 saturation budget: a read-only count is a neutral chip with the
        // semantic hue as a small dot, never a filled tint. The old 12% tint
        // repeated the word beside it and made four counts read like four
        // selected filters. The card tone (not the Highest tone) keeps every
        // dot >= 3:1 in both themes - the light tertiary dot is 2.89:1 on
        // surfaceContainerHighest but 4.98:1 here - and the 2 px outlineVariant
        // side is the app's documented boundary on the page (3.94 light /
        // 6.67 dark).
        color: scheme.surfaceContainerLow,
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: scheme.outlineVariant, width: 2),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          // The semantic hue stays as a small dot: coloured *text* on the
          // tint failed AA (green/red/orange are 2-3.8:1 on the dark card).
          Container(
            width: 8,
            height: 8,
            decoration: BoxDecoration(color: color, shape: BoxShape.circle),
          ),
          const SizedBox(width: 6),
          Text(
            '$value',
            style: theme.textTheme.titleMedium?.copyWith(
              color: scheme.onSurface,
              fontWeight: FontWeight.bold,
            ),
          ),
          const SizedBox(width: 6),
          Text(
            label,
            style: theme.textTheme.labelMedium?.copyWith(
              color: scheme.onSurfaceVariant,
            ),
          ),
        ],
      ),
    );
  }
}
