/// Manual answer-key entry for an imported OMR/JEE paper.
///
/// The import format carries the key, but a student transcribing a paper
/// snapshot often has none (or a typo): the key can be corrected here instead
/// of re-importing. Pops the edited question list, or null on cancel.
library;

import 'package:material_ui/material_ui.dart';

import '../../core/import/paper_import.dart';
import '../common/feature_colors.dart';
import '../common/feature_metrics.dart';
import '../common/semantics_text.dart';

class AnswerKeyEditor extends StatefulWidget {
  const AnswerKeyEditor({super.key, required this.paper});

  final PaperImport paper;

  @override
  State<AnswerKeyEditor> createState() => _AnswerKeyEditorState();
}

class _AnswerKeyEditorState extends State<AnswerKeyEditor> {
  /// The selected key set per question: JEE Advanced marks several correct
  /// options, every other paper keeps one; for numeric questions the text
  /// field is canonical.
  late final List<Set<int>> _selected;
  late final List<TextEditingController> _numeric;
  late final List<bool> _numericValid;
  String? _error;

  List<PaperQuestion> get _questions => widget.paper.questions;

  @override
  void initState() {
    super.initState();
    _selected = [
      for (final question in _questions)
        question.hasCorrectKey ? question.answerKeySet : <int>{},
    ];
    _numeric = [
      for (final question in _questions)
        TextEditingController(
          // A missing numeric key starts empty: the field asks for a
          // number instead of showing an invalid one. A negative key is a
          // real answer (r93 panel), so presence decides, not the sign.
          text:
              question.correctKeyText ??
              (question.hasCorrectKey ? '${question.correctKey}' : ''),
        ),
    ];
    _numericValid = [for (final _ in _questions) true];
  }

  @override
  void dispose() {
    for (final controller in _numeric) {
      controller.dispose();
    }
    super.dispose();
  }

  /// JEE Advanced is the only paper with multi-correct questions; elsewhere
  /// a second chip would turn a single-answer question into a multi-key one
  /// and change its marking.
  bool get _multiKeyAllowed =>
      widget.paper.examConfig == ExamConfigs.jeeAdvanced;

  static bool _sameKeys(Set<int> selected, PaperQuestion question) {
    final stored = question.hasCorrectKey
        ? question.answerKeySet
        : const <int>{};
    return selected.length == stored.length && selected.containsAll(stored);
  }

  /// Whether anything differs from the paper as imported.
  bool get _dirty {
    for (var index = 0; index < _questions.length; index++) {
      final question = _questions[index];
      if (!_sameKeys(_selected[index], question)) return true;
      if (question.type == PaperQuestionType.numeric &&
          _numeric[index].text.trim() !=
              (question.correctKeyText ??
                  (question.hasCorrectKey ? '${question.correctKey}' : ''))) {
        return true;
      }
    }
    return false;
  }

  /// A back gesture on an edited key asks before throwing the work away
  /// (there is no draft: the editor holds the only copy).
  Future<bool> _confirmDiscard() async {
    if (!_dirty) return true;
    final discard = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Discard the key edits?'),
        content: const Text('The corrected key has not been saved.'),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: const Text('Keep editing'),
          ),
          TextButton(
            key: const ValueKey('answer-key-discard'),
            onPressed: () => Navigator.of(context).pop(true),
            child: const Text('Discard'),
          ),
        ],
      ),
    );
    return discard == true;
  }

  void _save() {
    final edited = <PaperQuestion>[];
    for (var index = 0; index < _questions.length; index++) {
      final question = _questions[index];
      if (question.type != PaperQuestionType.numeric) {
        edited.add(question.withCorrectKeys(_selected[index]));
        continue;
      }
      // Negative numbers are legitimate numeric answers (the importer
      // and the grading engine accept them); only a non-number is invalid
      // (r92 panel). A decimal is a real JEE Advanced key (0.25), so it is
      // accepted and canonicalised to two places (r96 panel).
      final text = _numeric[index].text.trim();
      if (text.isEmpty && !question.hasCorrectKey) {
        // A keyless numeric question stays keyless: an untouched field is
        // not an error, and Start already decides whether the paper can
        // begin without it (r102 panel).
        edited.add(question);
        continue;
      }
      final parsed = num.tryParse(text);
      if (parsed == null) {
        setState(() {
          _numericValid[index] = false;
          _error = 'Question ${index + 1} needs a number.';
        });
        return;
      }
      edited.add(
        parsed == parsed.truncateToDouble()
            ? question.withCorrectKey(parsed.toInt())
            : question.withCorrectKeyText(parsed.toStringAsFixed(2)),
      );
    }
    Navigator.of(context).pop(edited);
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return PopScope(
      // Only the back gesture is intercepted; _save pops directly with its
      // result.
      canPop: false,
      onPopInvokedWithResult: (didPop, result) async {
        if (didPop) return;
        // Resolve the navigator before the dialog: no context across the gap.
        final navigator = Navigator.of(context);
        final discard = await _confirmDiscard();
        if (!discard) return;
        navigator.pop();
      },
      child: Scaffold(
        appBar: AppBar(
          title: const Text('Answer key'),
          actions: [
            TextButton(
              key: const ValueKey('answer-key-save'),
              onPressed: _save,
              child: const Text('Save'),
            ),
          ],
        ),
        body: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(
                FeatureMetrics.pageHorizontal,
                FeatureMetrics.controlGap,
                FeatureMetrics.pageHorizontal,
                0,
              ),
              child: Text(
                'Fix a key before starting: tap the right option (every '
                'correct option on a JEE Advanced multi-correct question), '
                'or type the answer for integer questions.\n'
                '${_questions.length} question(s) to check - a wrong key '
                'grades a right answer wrong.',
                key: const ValueKey('answer-key-cost'),
                style: theme.textTheme.bodySmall?.copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              ),
            ),
            if (_error != null)
              Padding(
                padding: const EdgeInsets.fromLTRB(
                  FeatureMetrics.pageHorizontal,
                  FeatureMetrics.controlGap,
                  FeatureMetrics.pageHorizontal,
                  0,
                ),
                child: LiveStatus(
                  _error!,
                  key: const ValueKey('answer-key-error'),
                  style: TextStyle(color: errorTextOn(theme)),
                ),
              ),
            Expanded(
              child: ListView.separated(
                padding: const EdgeInsets.all(FeatureMetrics.pageHorizontal),
                itemCount: _questions.length,
                separatorBuilder: (_, _) => const Divider(height: 1),
                itemBuilder: (context, index) {
                  final question = _questions[index];
                  final stem = question.stemText?.trim() ?? '';
                  return ListTile(
                    contentPadding: EdgeInsets.zero,
                    title: Text(
                      'Q${index + 1}${stem.isEmpty ? '' : ' · $stem'}',
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                    ),
                    // A match-list's key is its mapping, not an option
                    // index: the chips changed nothing the grader reads
                    // (r105 panel).
                    subtitle: question.isMatrix
                        ? const Text(
                            'Key: the row-to-column mapping from the paper',
                          )
                        : question.type == PaperQuestionType.numeric
                        ? TextField(
                            key: ValueKey('answer-key-numeric-$index'),
                            controller: _numeric[index],
                            // signed AND decimal: the editor accepts
                            // negative and two-decimal keys, but Android's
                            // numeric keyboard without decimal had no dot
                            // key at all (r105 panel).
                            keyboardType: TextInputType.numberWithOptions(
                              signed: true,
                              decimal: true,
                            ),
                            decoration: InputDecoration(
                              // Without the index every field read as
                              // "Answer" while tabbing a 180-question key
                              // (r106 critic).
                              labelText: 'Q${index + 1} answer',
                              errorText: _numericValid[index]
                                  ? null
                                  : 'Number required',
                            ),
                            onChanged: (_) =>
                                setState(() => _numericValid[index] = true),
                          )
                        : Wrap(
                            spacing: FeatureMetrics.controlGap,
                            children: [
                              for (
                                var option = 0;
                                option < question.options!.length;
                                option++
                              )
                                ChoiceChip(
                                  key: ValueKey('answer-key-$index-$option'),
                                  // The index is spoken too: tabbing a
                                  // 180-question key otherwise repeated
                                  // "A, checkbox" (r106 critic).
                                  label: Text(
                                    String.fromCharCode(65 + option),
                                    semanticsLabel:
                                        'Question ${index + 1} option '
                                        '${String.fromCharCode(65 + option)}',
                                  ),
                                  selected: _selected[index].contains(option),
                                  onSelected: (on) => setState(() {
                                    final keys = _selected[index];
                                    if (!on) {
                                      keys.remove(option);
                                    } else if (_multiKeyAllowed ||
                                        keys.length > 1) {
                                      // JEE Advanced marks every correct
                                      // option - and an imported multi-key
                                      // question keeps its other keys on any
                                      // exam instead of collapsing to one
                                      // (r106 critic).
                                      keys.add(option);
                                    } else {
                                      // Anywhere else one key: a second chip
                                      // would change the question's marking.
                                      keys
                                        ..clear()
                                        ..add(option);
                                    }
                                  }),
                                ),
                            ],
                          ),
                  );
                },
              ),
            ),
          ],
        ),
      ),
    );
  }
}
