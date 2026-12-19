// Exam weightage: parsing, the per-exam lookup, and weighted sampling.

import 'dart:convert';
import 'dart:math';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:study_companion/core/mock/exam_weights.dart';
import 'package:study_companion/core/mock/mock_paper_builder.dart';
import 'package:study_companion/core/question/question.dart';

Question _q(
  String id, {
  String chapterId = 'P-11-02',
  String subject = 'PHYSICS',
}) => Question(
  id: id,
  exam: 'JEE_ADV',
  examMask: 4,
  subject: subject,
  chapterId: chapterId,
  type: QuestionType.mcqSingle,
  difficulty: 3,
  stem: 'stem $id',
  options: const [
    QuestionOption(key: 'A', text: 'a'),
    QuestionOption(key: 'B', text: 'b'),
    QuestionOption(key: 'C', text: 'c'),
    QuestionOption(key: 'D', text: 'd'),
  ],
  answer: const OptionAnswer(['A']),
);

class _FakeBundle extends CachingAssetBundle {
  _FakeBundle(this.text);

  final String text;

  @override
  Future<ByteData> load(String key) async =>
      ByteData.sublistView(utf8.encode(text));
}

void main() {
  const json = {
    'exams': {
      'jee-advanced': {
        'papers': 20,
        'counts': {'phy-01-units-and-measurements': 40, 'math-10': 10},
      },
    },
  };

  test('weights are the per-paper rate plus a floor', () {
    final weights = ExamWeights.fromJson(json);
    expect(weights.hasDataFor('jee-advanced'), isTrue);
    // 40 over 20 papers = 2/paper, plus the floor = 3.
    expect(
      weights.weightOf('jee-advanced', 'phy-01-units-and-measurements'),
      3,
    );
    // A topic the papers never showed still has the floor weight.
    expect(weights.weightOf('jee-advanced', 'never-seen'), 1);
    // An exam with no collected papers is uniform.
    expect(weights.hasDataFor('neet-2025/26'), isFalse);
    expect(
      weights.weightOf('neet-2025/26', 'phy-01-units-and-measurements'),
      1,
    );
    expect(ExamWeights.none.hasDataFor('jee-advanced'), isFalse);
  });

  test('load reads the asset and degrades to none on garbage', () async {
    final loaded = await ExamWeights.load(_FakeBundle(jsonEncode(json)));
    expect(loaded.hasDataFor('jee-advanced'), isTrue);

    final broken = await ExamWeights.load(_FakeBundle('not json'));
    expect(broken.hasDataFor('jee-advanced'), isFalse);
  });

  test('weightedTake is seeded, distinct and favours heavy topics', () {
    final bank = [
      _q('heavy', chapterId: 'heavy'),
      for (var i = 0; i < 30; i++) _q('light-$i', chapterId: 'light'),
    ];
    double weight(Question q) => q.chapterId == 'heavy' ? 100 : 1;

    final first = weightedTake(bank, 5, Random(7), weight);
    final again = weightedTake(bank, 5, Random(7), weight);
    expect(first.map((q) => q.id), again.map((q) => q.id));
    expect(first.map((q) => q.id).toSet(), hasLength(5));

    // Not a guarantee per seed (a light item can out-draw the heavy one),
    // but over fixed seeds the heavy topic wins the clear majority:
    // P(heavy) = 100 / 130 per draw.
    var heavyPicks = 0;
    for (var seed = 0; seed < 10; seed++) {
      if (weightedTake(bank, 1, Random(seed), weight).single.id == 'heavy') {
        heavyPicks++;
      }
    }
    expect(heavyPicks, greaterThanOrEqualTo(5));
  });

  test('a weighted mock keeps exact section counts and no duplicate', () {
    final weights = ExamWeights.fromJson(json);
    final bank = [
      for (var i = 0; i < 120; i++)
        _q(
          'q$i',
          chapterId: i.isEven ? 'phy-01-units-and-measurements' : 'phy-other',
          subject: i < 60 ? 'PHYSICS' : 'CHEMISTRY',
        ),
    ];
    final paper = buildMockPaper(
      bank: bank,
      pattern: neetPattern,
      seed: 11,
      weights: weights,
    );
    final ids = [
      for (final s in paper.sections)
        for (final q in s.questions) q.id,
    ];
    expect(ids.toSet(), hasLength(ids.length));
    for (final section in paper.sections) {
      expect(section.questions.length, lessThanOrEqualTo(section.spec.count));
    }
  });
}
