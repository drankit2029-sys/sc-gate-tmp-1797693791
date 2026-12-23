/// Files a wrong practice answer as a Vault card.
///
/// Shared by every Practice entry point so the mistake enters the FSRS queue
/// instead of dying with the practice session - the dashboard coach practice
/// had this from the start, the chapter practice opened from a lesson did not
/// (r94 panel).
library;

import '../../core/question/option_order.dart';
import '../../core/question/question.dart';
import '../../data/repositories/study_repository.dart';
import 'answer_label.dart';

Future<void> filePracticeMistake(
  CardRepository cards,
  Question question,
) async {
  // The card must be re-attemptable as the original question: keeping only
  // the stem dropped the options and the answer (r93 panel).
  // Display order and letters, the same the attempt showed and the answer
  // line below names: the authored order could list "A. newton" while the
  // back said "Answer: D: newton" (r97 panel).
  final options = question.options.isEmpty
      ? ''
      : '\n\n${[for (final display in displayOptions(question)) '${display.label}. ${display.option.text}'].join('\n')}';
  // The shared formatter: a partial switch here dropped the key of every
  // matrix, ordering, statement-grid and text answer (r95 panel).
  final key = answerLabel(question, question.answer);
  final back = [
    'Answer: $key',
    if (question.explanation != null && question.explanation!.isNotEmpty)
      question.explanation!,
    ...question.solutionSteps,
  ].join('\n\n');
  // The diagram is a bundled asset, not a file the Vault can show, but the
  // card without its caption drops the context that made the question
  // answerable ("as shown in the figure" with no figure - r105 panel).
  final diagram = question.imageAsset == null
      ? ''
      : '\n\n[Diagram${question.imageCaption == null ? '' : ': ${question.imageCaption}'}'
            '${question.imageAlt == null ? '' : ' - ${question.imageAlt}'}]';
  final front = '${question.stem}$options$diagram';
  // One card per mistake: the same wrong question from a later sitting
  // would otherwise file a duplicate (r103 panel). Atomic, so two overlapping
  // filings cannot both insert (r106 critic).
  await cards.insertCardIfAbsent(
    front: front,
    back: back.isEmpty ? 'Practised as ${question.id}' : back,
    syllabusItemId: question.chapterId,
    tags: const ['practice'],
  );
}
