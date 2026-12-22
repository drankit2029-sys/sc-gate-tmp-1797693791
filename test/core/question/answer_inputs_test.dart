// The one answer dispatch both practice and the quick test now share.

import 'package:flutter_test/flutter_test.dart';
import 'package:study_companion/core/question/answer_inputs.dart';
import 'package:study_companion/core/question/question.dart';

Question _q(
  QuestionAnswer answer, {
  List<QuestionOption> options = const [
    QuestionOption(key: 'A', text: 'a'),
    QuestionOption(key: 'B', text: 'b'),
    QuestionOption(key: 'C', text: 'c'),
  ],
}) => Question(
  id: 'q',
  exam: 'NEET',
  examMask: 4,
  subject: 'PHYSICS',
  chapterId: 'phy-01',
  type: QuestionType.mcqSingle,
  difficulty: 2,
  stem: 's',
  options: options,
  answer: answer,
);

AnswerInputs _in({
  String numeric = '',
  String text = '',
  Set<String> selected = const {},
  Map<String, Set<String>> matrix = const {},
  Map<String, bool> statements = const {},
}) => (
  numeric: numeric,
  text: text,
  selected: selected,
  matrix: matrix,
  statements: statements,
);

void main() {
  test('option answers keep the key set, sorted, and need one', () {
    final q = _q(const OptionAnswer(['C', 'A']));
    final built = buildSubmittedAnswer(q, _in(selected: {'C', 'A'}))!;
    expect(built.optionKeys, <String>['A', 'C']);
    expect(isAnswerComplete(q, _in()), isFalse);
    expect(isAnswerComplete(q, _in(selected: {'B'})), isTrue);
  });

  test('ordering keeps insertion order and needs every item', () {
    final q = _q(const OrderedAnswer(['A', 'B', 'C']));
    final built = buildSubmittedAnswer(q, _in(selected: {'C', 'A'}))!;
    expect(built.order, <String>['C', 'A']);
    expect(isAnswerComplete(q, _in(selected: {'C', 'A'})), isFalse);
    expect(isAnswerComplete(q, _in(selected: {'C', 'A', 'B'})), isTrue);
  });

  test('numeric input must parse to a finite number', () {
    final q = _q(const NumericAnswer(5));
    expect(buildSubmittedAnswer(q, _in(numeric: ' 2.5 '))!.numeric, 2.5);
    for (final bad in <String>['', 'NaN', 'Infinity', 'x']) {
      expect(
        buildSubmittedAnswer(q, _in(numeric: bad)),
        isNull,
        reason: '"$bad" cannot be graded',
      );
      expect(isAnswerComplete(q, _in(numeric: bad)), isFalse);
    }
  });

  test('matrix drops empty rows and needs every key row', () {
    final q = _q(
      const MatrixAnswer({
        'A': ['B'],
      }),
      options: const [
        QuestionOption(key: 'A', text: 'a'),
        QuestionOption(key: 'B', text: 'b'),
      ],
    );
    final built = buildSubmittedAnswer(
      q,
      _in(
        matrix: {
          'A': {'B'},
          'B': <String>{},
        },
      ),
    )!;
    expect(built.mapping, <String, List<String>>{
      'A': <String>['B'],
    });
    expect(isAnswerComplete(q, _in()), isFalse);
    expect(
      isAnswerComplete(
        q,
        _in(
          matrix: {
            'A': {'B'},
          },
        ),
      ),
      isTrue,
    );

    // Two key rows: one matched row is a partial answer, not a complete
    // one (r105 panel).
    final two = _q(
      const MatrixAnswer({
        'A': ['B'],
        'B': ['A'],
      }),
      options: const [
        QuestionOption(key: 'A', text: 'a'),
        QuestionOption(key: 'B', text: 'b'),
      ],
    );
    expect(
      isAnswerComplete(
        two,
        _in(
          matrix: {
            'A': {'B'},
          },
        ),
      ),
      isFalse,
    );
    expect(
      isAnswerComplete(
        two,
        _in(
          matrix: {
            'A': {'B'},
            'B': {'A'},
          },
        ),
      ),
      isTrue,
    );
  });

  test('statement marks are copied and need every statement', () {
    final q = _q(
      const StatementGridAnswer({'A': true, 'B': false}),
      options: const [
        QuestionOption(key: 'A', text: 'a'),
        QuestionOption(key: 'B', text: 'b'),
      ],
    );
    final source = <String, bool>{'A': true};
    final built = buildSubmittedAnswer(q, _in(statements: source))!;
    source['B'] = true;
    expect(built.marks, <String, bool>{'A': true});
    expect(isAnswerComplete(q, _in(statements: {'A': true})), isFalse);
    expect(
      isAnswerComplete(q, _in(statements: {'A': true, 'B': false})),
      isTrue,
    );
  });

  test('text is passed as typed and blank is not an answer', () {
    final q = _q(const TextAnswer(['x']));
    expect(buildSubmittedAnswer(q, _in(text: '  X '))!.text, '  X ');
    expect(isAnswerComplete(q, _in(text: '   ')), isFalse);
    expect(isAnswerComplete(q, _in(text: 'x')), isTrue);
  });
}
