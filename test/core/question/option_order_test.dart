// Option display order: stable per id, spread across ids, grading untouched.

import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:study_companion/core/question/option_order.dart';
import 'package:study_companion/core/question/question.dart';

Question _question(
  String id, {
  int optionCount = 4,
  List<String> steps = const ['step'],
  String? explanation,
}) => parseQuestionPack(
  jsonEncode({
    'pack_id': 'p',
    'version': 1,
    'questions': [
      {
        'id': id,
        'exam': 'JEE_MAIN',
        'examMask': 3,
        'subject': 'PHYSICS',
        'chapterId': 'P-11-02',
        'type': 'MCQ_SINGLE',
        'difficulty': 2,
        'stemJson': {'text': 'stem'},
        'optionsJson': [
          for (var i = 0; i < optionCount; i++)
            {'key': String.fromCharCode(65 + i), 'text': 'opt $i'},
        ],
        'answerJson': {'correct': 'A'},
        'solutionJson': {'steps': steps},
        if (explanation != null) 'explanation': explanation,
        'tagsJson': <String>[],
        'source': 'original',
      },
    ],
  }),
).questions.single;

void main() {
  test('rotation is a stable permutation of the same options', () {
    final first = displayOptions(_question('q1'))
        .map((o) => o.option.key)
        .toList();
    expect(first.toSet(), {'A', 'B', 'C', 'D'});
    expect(
      displayOptions(_question('q1')).map((o) => o.option.key).toList(),
      first,
      reason: 'the same question must always show the same order',
    );
  });

  test('different ids spread across every starting key', () {
    final starts = {
      for (var i = 0; i < 40; i++)
        displayOptions(_question('question-$i')).first.option.key,
    };
    // The authored pack is A-biased; rotation must put every key first
    // somewhere, or the bias would survive display.
    expect(starts, {'A', 'B', 'C', 'D'});
  });

  test('counter-suffixed ids still spread the correct key evenly', () {
    // The generated pack's ids end in a counter and its key cycles with it;
    // weak low-bit mixing displayed the correct answer at B/D ~99% of the
    // time (r92 panel). Every display position must be roughly a quarter.
    final positions = <int, int>{0: 0, 1: 0, 2: 0, 3: 0};
    const keys = ['A', 'B', 'C', 'D'];
    for (var i = 1; i <= 400; i++) {
      final key = keys[i % 4];
      final question = parseQuestionPack(
        jsonEncode({
          'pack_id': 'p',
          'version': 1,
          'questions': [
            {
              'id': 'tpl_math_ap_nth-$i',
              'exam': 'JEE_MAIN',
              'examMask': 3,
              'subject': 'MATHEMATICS',
              'chapterId': 'M-01-01',
              'type': 'MCQ_SINGLE',
              'difficulty': 2,
              'stemJson': {'text': 'stem'},
              'optionsJson': [
                for (final k in keys) {'key': k, 'text': 'opt $k'},
              ],
              'answerJson': {'correct': key},
              'solutionJson': {
                'steps': ['step'],
              },
              'tagsJson': <String>[],
              'source': 'original',
            },
          ],
        }),
      ).questions.single;
      final shown = displayOptions(question)
          .indexWhere((o) => o.option.key == key);
      positions[shown] = positions[shown]! + 1;
    }
    for (var position = 0; position < 4; position++) {
      final share = positions[position]! / 400;
      expect(
        share,
        inInclusiveRange(0.15, 0.35),
        reason: 'position $position shown $share of the time',
      );
    }
  });

  test('a single option is never rotated', () {
    // The parser rejects a one-option MCQ, so exercise the guard on a
    // hand-built question (the function must stay total for odd data).
    const question = Question(
      id: 'q1',
      exam: 'JEE_MAIN',
      examMask: 3,
      subject: 'PHYSICS',
      chapterId: 'P-11-02',
      type: QuestionType.mcqSingle,
      difficulty: 2,
      stem: 'stem',
      options: [QuestionOption(key: 'A', text: 'only')],
      answer: OptionAnswer(['A']),
    );
    expect(displayOptions(question).single.option.key, 'A');
  });

  test('a solution that names option letters keeps the stored order', () {
    // Rotating would make "Option B" point at a different option (r96
    // panel): the text was written against the stored order.
    final question = _question('q1', steps: ['Option B is the saturated one.']);
    final options = displayOptions(question);
    expect(options.map((o) => o.option.key).toList(), ['A', 'B', 'C', 'D']);
    expect(options.map((o) => o.label).toList(), ['A', 'B', 'C', 'D']);
  });

  test('only standalone uppercase letters count as option references', () {
    expect(
      referencesOptionLetters(_question('q1', steps: ['4 ATP are produced'])),
      isFalse,
      reason: 'letters inside words are prose',
    );
    expect(
      referencesOptionLetters(_question('q1', steps: ['Option B holds'])),
      isTrue,
    );
    expect(
      referencesOptionLetters(_question('q1', explanation: 'Only A, C.')),
      isTrue,
    );
  });

  test('labels follow the display position, not the authored key', () {
    final options = displayOptions(_question('q1'));
    expect(options.map((o) => o.label).toList(), ['A', 'B', 'C', 'D']);
    // The underlying identity is unchanged: grading still sees authored keys.
    expect(options.map((o) => o.option.key).toSet(), {'A', 'B', 'C', 'D'});
  });
}
