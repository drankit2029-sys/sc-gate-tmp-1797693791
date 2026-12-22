// Mock paper builder: exact counts, seeded determinism, honest shortfall.

import 'package:flutter_test/flutter_test.dart';
import 'package:study_companion/core/import/paper_import.dart' show ExamConfigs;
import 'package:study_companion/core/mock/mock_paper_builder.dart';
import 'package:study_companion/core/mock/mock_paper_import.dart';
import 'package:study_companion/core/question/question.dart';

Question _q(
  String id, {
  String subject = 'PHYSICS',
  String exam = 'NEET',
  QuestionType type = QuestionType.mcqSingle,
  int difficulty = 3,
  String? templateId,
  String? parentId,
}) => Question(
  id: id,
  exam: exam,
  examMask: 4,
  subject: subject,
  chapterId: 'P-11-02',
  type: type,
  difficulty: difficulty,
  stem: 'stem $id',
  options: const [
    QuestionOption(key: 'A', text: 'a'),
    QuestionOption(key: 'B', text: 'b'),
    QuestionOption(key: 'C', text: 'c'),
    QuestionOption(key: 'D', text: 'd'),
  ],
  answer: switch (type) {
    QuestionType.numInt => const NumericAnswer(42, tolerance: 0),
    QuestionType.mcqMulti => const OptionAnswer(['A', 'B']),
    QuestionType.matrixMatch => const MatrixAnswer({
      'A': ['B'],
      'B': ['A'],
    }),
    _ => const OptionAnswer(['A']),
  },
  templateId: templateId,
  parentId: parentId,
);

List<Question> _bank({
  int perSubject = 60,
  int numericsPerSubject = 10,
  int multiPerSubject = 0,
  int matrixPerSubject = 0,
  int paragraphPerSubject = 0,
  String exam = 'NEET',
}) => [
  // All five subjects: the JEE pattern has a Mathematics section.
  for (final subject in [
    'PHYSICS',
    'CHEMISTRY',
    'BOTANY',
    'ZOOLOGY',
    'MATHEMATICS',
  ])
    for (var i = 0; i < perSubject; i++)
      _q(
        '$subject-$i',
        subject: subject,
        exam: exam,
        difficulty: 1 + (i % 5),
        type: i < numericsPerSubject
            ? QuestionType.numInt
            : i < numericsPerSubject + multiPerSubject
            ? QuestionType.mcqMulti
            : i < numericsPerSubject + multiPerSubject + matrixPerSubject
            ? QuestionType.matrixMatch
            : i <
                  numericsPerSubject +
                      multiPerSubject +
                      matrixPerSubject +
                      paragraphPerSubject
            ? QuestionType.paragraph
            : QuestionType.mcqSingle,
      ),
];

void main() {
  test('a NEET paper has four 45-question sections and no duplicate', () {
    final paper = buildMockPaper(
      bank: _bank(),
      pattern: neetPattern,
      seed: 7,
      accepts: (q) => q.exam == 'NEET',
    );
    expect(paper.sections, hasLength(4));
    expect(paper.sections.every((s) => s.questions.length == 45), isTrue);
    expect(paper.questionCount, 180);
    expect(paper.isComplete, isTrue);
    expect(paper.questions.map((q) => q.id).toSet(), hasLength(180));
  });

  test('the same seed rebuilds the same paper, a new seed does not', () {
    List<String> ids(int seed) => buildMockPaper(
      bank: _bank(),
      pattern: neetPattern,
      seed: seed,
    ).questions.map((q) => q.id).toList();
    expect(ids(11), ids(11));
    expect(ids(11), isNot(ids(12)));
  });

  test('a short bank is reported, never padded with another subject', () {
    final paper = buildMockPaper(
      bank: [
        for (var i = 0; i < 10; i++) _q('PHY-$i', subject: 'PHYSICS'),
        for (var i = 0; i < 5; i++) _q('CHEM-$i', subject: 'CHEMISTRY'),
      ],
      pattern: neetPattern,
      seed: 3,
    );
    expect(paper.sections[0].questions, hasLength(10));
    expect(paper.sections[0].shortfall, 35);
    expect(paper.sections[1].questions, hasLength(5));
    expect(paper.sections[2].questions, isEmpty);
    expect(paper.isComplete, isFalse);
    expect(paper.shortfall, 165);
    // Every physics slot holds a physics question.
    expect(
      paper.sections[0].questions.every((q) => q.subject == 'PHYSICS'),
      isTrue,
    );
  });

  test('the difficulty mix is spread, not whatever sorted first', () {
    // Enough items in every band that the exact targets are reachable (a
    // short band is topped up from the pool, which shifts the counts).
    final paper = buildMockPaper(
      bank: _bank(perSubject: 200),
      pattern: neetPattern,
      seed: 5,
    );
    final section = paper.sections.first.questions;
    final easy = section.where((q) => q.difficulty <= 2).length;
    final medium = section.where((q) => q.difficulty == 3).length;
    final hard = section.where((q) => q.difficulty >= 4).length;
    // Targets are floored (13/22/9 = 44) and the last slot is filled from
    // the pool, so every band sits within one of its share.
    expect(easy, inInclusiveRange(13, 14));
    expect(medium, inInclusiveRange(22, 24));
    expect(hard, inInclusiveRange(9, 10));
    expect(easy + medium + hard, 45);
  });

  test('a paper whose bands are exhausted reports the off-band fill', () {
    // Only easy items, all subjects: every section is full but nothing is
    // medium or hard.
    final bank = [
      for (final subject in [
        'PHYSICS',
        'CHEMISTRY',
        'BOTANY',
        'ZOOLOGY',
        'MATHEMATICS',
      ])
        for (var i = 0; i < 80; i++)
          _q('$subject-$i', subject: subject, difficulty: 1),
    ];
    final paper = buildMockPaper(bank: bank, pattern: neetPattern, seed: 5);
    expect(paper.isComplete, isTrue);
    expect(paper.hasIntendedSpread, isFalse);
    // The medium and hard targets (22 + 9) are exhausted; the one
    // remainder slot is by design, so 31, not 32.
    expect(paper.sections.first.offBand, 22 + 9);

    // A rich bank keeps the intended mix and reports nothing.
    final rich = buildMockPaper(
      bank: _bank(perSubject: 200),
      pattern: neetPattern,
      seed: 5,
    );
    expect(rich.hasIntendedSpread, isTrue);
    expect(rich.offBand, 0);
  });

  test('JEE numeric sections only hold numeric-value types', () {
    // The saved attempt stores this config and a resume re-imports it: it
    // must be the id the import validator knows.
    expect(ExamConfigs.isKnown(jeeMainPattern.examConfig), isTrue);
    expect(jeeMainPattern.examConfig, ExamConfigs.jeeMain);
    final paper = buildMockPaper(
      bank: _bank(perSubject: 80, numericsPerSubject: 20, exam: 'JEE_MAIN'),
      pattern: jeeMainPattern,
      seed: 9,
      accepts: (q) => q.exam == 'JEE_MAIN' || q.exam == 'JEE_ADV',
    );
    expect(paper.sections, hasLength(6));
    for (final section in paper.sections.where(
      (s) => s.spec.name.endsWith('numeric'),
    )) {
      expect(section.questions, hasLength(5));
      expect(
        section.questions.every(
          (q) =>
              q.type == QuestionType.numInt ||
              q.type == QuestionType.numDecimal,
        ),
        isTrue,
      );
    }
    // MCQ sections only take single-correct MCQs, like the real paper.
    for (final section in paper.sections.where(
      (s) => s.spec.types == jeeMainMcqTypes,
    )) {
      expect(
        section.questions.every((q) => q.type == QuestionType.mcqSingle),
        isTrue,
      );
    }
    expect(paper.questionCount, 75);
  });

  test('a paper keeps at most two variants of one template', () {
    final bank = <Question>[
      for (var i = 0; i < 10; i++)
        _q('tpl-$i', templateId: 'tpl_one', difficulty: 1 + (i % 5)),
    ];
    final paper = buildMockPaper(bank: bank, pattern: neetPattern, seed: 3);
    final ids = [
      for (final section in paper.sections)
        for (final question in section.questions) question.templateId,
    ];
    expect(ids.where((t) => t == 'tpl_one').length, mockPerTemplate);
  });

  test('a template is not burned by retained-but-unpicked candidates', () {
    // Section 1 has count 1: it retains two variants but picks one. The old
    // cap counted both at retain time, so section 2 saw the template as used
    // up and got nothing (r96 panel) - the paper used one variant, not two.
    const pattern = MockPattern(
      id: 'cap-two-sections',
      label: 'Cap',
      examConfig: 'neet-2025/26',
      duration: Duration(minutes: 10),
      sections: [
        MockSectionSpec(
          name: 'A',
          subject: 'PHYSICS',
          count: 1,
          types: neetMcqTypes,
        ),
        MockSectionSpec(
          name: 'B',
          subject: 'PHYSICS',
          count: 1,
          types: neetMcqTypes,
        ),
      ],
    );
    final bank = <Question>[
      for (var i = 0; i < 10; i++)
        _q('tpl-$i', templateId: 'tpl_one', difficulty: 1 + (i % 5)),
    ];
    final paper = buildMockPaper(bank: bank, pattern: pattern, seed: 3);
    final used = [for (final section in paper.sections) ...section.questions];
    expect(used.where((q) => q.templateId == 'tpl_one').length, 2);
  });

  test('the JEE Advanced practice pattern fills and imports completely', () {
    expect(ExamConfigs.isKnown(jeeAdvancedPattern.examConfig), isTrue);
    final paper = buildMockPaper(
      bank: _bank(
        multiPerSubject: 20,
        // The match-list and paragraph sections need their types in the
        // bank too (r104 panel).
        matrixPerSubject: 10,
        paragraphPerSubject: 10,
      ),
      pattern: jeeAdvancedPattern,
      seed: 5,
    );
    expect(paper.sections, hasLength(jeeAdvancedPattern.sections.length));
    // Every requested section must actually fill: a section asking for a
    // type the attempt engine cannot grade is a paper that is always short
    // (r91 panel - the matching sections could never fill).
    for (final section in paper.sections) {
      expect(section.shortfall, 0, reason: section.spec.name);
    }
    // And the built paper must import into the attempt engine.
    final import = mockPaperToImport(paper);
    expect(import.questions, hasLength(paper.questionCount));
  });

  test('paragraph children never enter a mock', () {
    // A child stores only its parentId and PaperQuestion has no passage
    // field, so a sampled child would be unanswerable (r91 panel).
    final bank = <Question>[
      for (var i = 0; i < 40; i++) _q('parent-$i', subject: 'PHYSICS'),
      for (var i = 0; i < 40; i++)
        _q('child-$i', subject: 'PHYSICS', parentId: 'parent-$i'),
    ];
    final paper = buildMockPaper(bank: bank, pattern: neetPattern, seed: 9);
    expect(paper.questions.where((q) => q.id.startsWith('child-')), isEmpty);
  });

  test('BIOLOGY rows are eligible for NEET Botany/Zoology sections', () {
    final bank = <Question>[
      for (var i = 0; i < 60; i++)
        _q('p$i', subject: 'PHYSICS', difficulty: 1 + (i % 5)),
      for (var i = 0; i < 60; i++)
        _q('c$i', subject: 'CHEMISTRY', difficulty: 1 + (i % 5)),
      for (var i = 0; i < 60; i++)
        _q('b$i', subject: 'BIOLOGY', difficulty: 1 + (i % 5)),
    ];
    final paper = buildMockPaper(bank: bank, pattern: neetPattern, seed: 7);
    final botany = paper.sections.firstWhere((s) => s.spec.name == 'Botany');
    final zoology = paper.sections.firstWhere((s) => s.spec.name == 'Zoology');
    expect(botany.questions, isNotEmpty);
    expect(zoology.questions, isNotEmpty);
    final ids = <String>{
      for (final section in paper.sections)
        for (final q in section.questions) q.id,
    };
    expect(ids.length, paper.questionCount);
  });
}
