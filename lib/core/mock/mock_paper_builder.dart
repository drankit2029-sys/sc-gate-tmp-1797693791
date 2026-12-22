/// Builds full exam-pattern mock papers from the local question bank.
///
/// Pure Dart: sampling, seeded determinism and the honesty of short sections
/// are unit-testable without Flutter. The paper is then handed to the existing
/// OMR/JEE attempt engine - this file never grades or persists.
///
/// Technique (brief: full-mock-brief.md): retrieval practice under exam
/// conditions (full timing, negative marking), the strongest testing-effect
/// evidence the app can produce.
library;

import 'dart:math';

import '../import/paper_import.dart' show ExamConfigs;
import '../question/question.dart';
import 'exam_weights.dart';

/// Whether a bank question labelled [questionSubject] serves a section
/// asking for [sectionSubject].
///
/// Biology is stored under three labels (BIOLOGY, BOTANY, ZOOLOGY): the
/// sampler and the pre-start coverage tally must apply the same mapping, or
/// a section reads 0/short for rows labelled BIOLOGY and Start is disabled
/// with a false "no questions" message (r100 panel).
bool subjectServesSection(String questionSubject, String sectionSubject) =>
    questionSubject == sectionSubject ||
    (questionSubject == 'BIOLOGY' &&
        (sectionSubject == 'BOTANY' || sectionSubject == 'ZOOLOGY'));

/// One section of a mock paper (e.g. NEET Physics, 45 questions).
final class MockSectionSpec {
  const MockSectionSpec({
    required this.name,
    required this.subject,
    required this.count,
    this.types,
  });

  final String name;

  /// Syllabus subject code the section draws from ('PHYSICS', ...).
  final String subject;
  final int count;

  /// Allowed question types; null accepts every type.
  final Set<QuestionType>? types;
}

/// A full paper shape (counts, timing, marking).
final class MockPattern {
  const MockPattern({
    required this.id,
    required this.label,
    required this.examConfig,
    required this.duration,
    required this.sections,
  });

  final String id;
  final String label;

  /// Exam config id the attempt engine already knows.
  final String examConfig;
  final Duration duration;
  final List<MockSectionSpec> sections;
}

/// NEET (UG) asks single-correct MCQs only - assertion-reason is asked in
/// that same single-correct shape, while multi-correct and matrix-match are
/// JEE Advanced formats it never uses (r89 product-completeness panel).
const Set<QuestionType> neetMcqTypes = {
  QuestionType.mcqSingle,
  QuestionType.assertionReason,
};

/// JEE Main asks single-correct MCQs (its other section is numeric).
const Set<QuestionType> jeeMainMcqTypes = {QuestionType.mcqSingle};

/// NEET (UG): 180 questions, 720 marks, 180 minutes, four 45-question
/// sections, all MCQ.
///
/// Duration from the NEET (UG) 2026 Information Bulletin ("Duration of
/// Examination: 180 minutes (03 hours)"): the 200-minute figure was wrong.
const MockPattern neetPattern = MockPattern(
  id: 'mock-neet-2025',
  label: 'NEET full mock',
  examConfig: 'neet-2025/26',
  duration: Duration(minutes: 180),
  sections: [
    MockSectionSpec(
      name: 'Physics',
      subject: 'PHYSICS',
      count: 45,
      types: neetMcqTypes,
    ),
    MockSectionSpec(
      name: 'Chemistry',
      subject: 'CHEMISTRY',
      count: 45,
      types: neetMcqTypes,
    ),
    MockSectionSpec(
      name: 'Botany',
      subject: 'BOTANY',
      count: 45,
      types: neetMcqTypes,
    ),
    MockSectionSpec(
      name: 'Zoology',
      subject: 'ZOOLOGY',
      count: 45,
      types: neetMcqTypes,
    ),
  ],
);

/// JEE Main: 75 questions, 300 marks, 180 minutes; per subject 20 MCQ +
/// 5 numerical-value.
const MockPattern jeeMainPattern = MockPattern(
  id: 'mock-jee-main-2025',
  label: 'JEE Main full mock',
  examConfig: ExamConfigs.jeeMain,
  duration: Duration(minutes: 180),
  sections: [
    MockSectionSpec(
      name: 'Physics MCQ',
      subject: 'PHYSICS',
      count: 20,
      types: jeeMainMcqTypes,
    ),
    MockSectionSpec(
      name: 'Physics numeric',
      subject: 'PHYSICS',
      count: 5,
      types: {QuestionType.numInt, QuestionType.numDecimal},
    ),
    MockSectionSpec(
      name: 'Chemistry MCQ',
      subject: 'CHEMISTRY',
      count: 20,
      types: jeeMainMcqTypes,
    ),
    MockSectionSpec(
      name: 'Chemistry numeric',
      subject: 'CHEMISTRY',
      count: 5,
      types: {QuestionType.numInt, QuestionType.numDecimal},
    ),
    MockSectionSpec(
      name: 'Maths MCQ',
      subject: 'MATHEMATICS',
      count: 20,
      types: jeeMainMcqTypes,
    ),
    MockSectionSpec(
      name: 'Maths numeric',
      subject: 'MATHEMATICS',
      count: 5,
      types: {QuestionType.numInt, QuestionType.numDecimal},
    ),
  ],
);

/// JEE Advanced practice mock.
///
/// The official Advanced pattern changes every year (research brief §1), so
/// this is deliberately an APPROXIMATE practice shape, clearly labelled as
/// such: per subject a single-correct, a multi-correct, a numeric and a
/// second multi-correct set, a match-the-list and a paragraph section.
/// Multi-correct items are graded by the official partial-marking scheme in
/// the attempt engine; a match-list is all-or-nothing (+4/0).
const MockPattern jeeAdvancedPattern = MockPattern(
  id: 'mock-jee-advanced-practice',
  label: 'JEE Advanced practice mock (approximate pattern)',
  examConfig: ExamConfigs.jeeAdvanced,
  duration: Duration(minutes: 180),
  sections: [
    MockSectionSpec(
      name: 'Physics single',
      subject: 'PHYSICS',
      count: 8,
      types: {QuestionType.mcqSingle},
    ),
    MockSectionSpec(
      name: 'Physics multi',
      subject: 'PHYSICS',
      count: 4,
      types: {QuestionType.mcqMulti},
    ),
    MockSectionSpec(
      name: 'Physics numeric',
      subject: 'PHYSICS',
      count: 4,
      types: {QuestionType.numInt, QuestionType.numDecimal},
    ),
    MockSectionSpec(
      name: 'Physics multi set',
      subject: 'PHYSICS',
      count: 3,
      types: {QuestionType.mcqMulti},
    ),
    MockSectionSpec(
      name: 'Physics match list',
      subject: 'PHYSICS',
      count: 2,
      types: {QuestionType.matrixMatch},
    ),
    MockSectionSpec(
      name: 'Physics paragraph',
      subject: 'PHYSICS',
      count: 2,
      types: {QuestionType.paragraph},
    ),
    MockSectionSpec(
      name: 'Chemistry single',
      subject: 'CHEMISTRY',
      count: 8,
      types: {QuestionType.mcqSingle},
    ),
    MockSectionSpec(
      name: 'Chemistry multi',
      subject: 'CHEMISTRY',
      count: 4,
      types: {QuestionType.mcqMulti},
    ),
    MockSectionSpec(
      name: 'Chemistry numeric',
      subject: 'CHEMISTRY',
      count: 4,
      types: {QuestionType.numInt, QuestionType.numDecimal},
    ),
    MockSectionSpec(
      name: 'Chemistry multi set',
      subject: 'CHEMISTRY',
      count: 3,
      types: {QuestionType.mcqMulti},
    ),
    MockSectionSpec(
      name: 'Chemistry match list',
      subject: 'CHEMISTRY',
      count: 2,
      types: {QuestionType.matrixMatch},
    ),
    MockSectionSpec(
      name: 'Chemistry paragraph',
      subject: 'CHEMISTRY',
      count: 2,
      types: {QuestionType.paragraph},
    ),
    MockSectionSpec(
      name: 'Maths single',
      subject: 'MATHEMATICS',
      count: 8,
      types: {QuestionType.mcqSingle},
    ),
    MockSectionSpec(
      name: 'Maths multi',
      subject: 'MATHEMATICS',
      count: 4,
      types: {QuestionType.mcqMulti},
    ),
    MockSectionSpec(
      name: 'Maths numeric',
      subject: 'MATHEMATICS',
      count: 4,
      types: {QuestionType.numInt, QuestionType.numDecimal},
    ),
    MockSectionSpec(
      name: 'Maths multi set',
      subject: 'MATHEMATICS',
      count: 3,
      types: {QuestionType.mcqMulti},
    ),
    MockSectionSpec(
      name: 'Maths match list',
      subject: 'MATHEMATICS',
      count: 2,
      types: {QuestionType.matrixMatch},
    ),
    MockSectionSpec(
      name: 'Maths paragraph',
      subject: 'MATHEMATICS',
      count: 2,
      types: {QuestionType.paragraph},
    ),
  ],
);

/// One filled section.
final class MockSection {
  const MockSection({
    required this.spec,
    required this.questions,
    this.offBand = 0,
  });

  final MockSectionSpec spec;
  final List<Question> questions;

  /// How many questions came from the fill step because a difficulty band
  /// was exhausted: the section is full but its mix is easier or harder
  /// than the exam's. A complete paper can still report this.
  final int offBand;

  /// How many the pattern wanted but the bank could not supply.
  int get shortfall => spec.count - questions.length;
  bool get isComplete => shortfall == 0;

  /// Whether this section's difficulty mix is the intended one.
  bool get hasIntendedSpread => offBand == 0;
}

/// A built paper.
final class MockPaper {
  const MockPaper({
    required this.pattern,
    required this.seed,
    required this.sections,
  });

  final MockPattern pattern;
  final int seed;
  final List<MockSection> sections;

  int get questionCount =>
      sections.fold(0, (sum, section) => sum + section.questions.length);

  int get shortfall =>
      sections.fold(0, (sum, section) => sum + section.shortfall);

  /// Questions that missed their difficulty band across the paper.
  int get offBand => sections.fold(0, (sum, section) => sum + section.offBand);

  bool get isComplete => shortfall == 0;

  /// The paper has the exam's difficulty mix (see [offBand]).
  bool get hasIntendedSpread => offBand == 0;

  /// Every question in paper order (section by section).
  List<Question> get questions => [
    for (final section in sections) ...section.questions,
  ];
}

/// Difficulty bands the sampler spreads: easy 1-2, medium 3, hard 4-5.
const List<double> mockDifficultyMix = [0.3, 0.5, 0.2];

/// Builds a paper of [pattern] from [bank], deterministically for [seed].
///
/// Sampling is without replacement across the whole paper. A section the bank
/// cannot fill is returned short (with [MockSection.shortfall] > 0) - it is
/// never padded with another subject and a question never appears twice.
/// At most this many variants of one parametric template per paper.
const int mockPerTemplate = 2;

MockPaper buildMockPaper({
  required List<Question> bank,
  required MockPattern pattern,
  required int seed,
  bool Function(Question)? accepts,
  ExamWeights? weights,
}) {
  final random = Random(seed);
  // Real-exam topic weightage, when the exam has collected papers. Without
  // data every question weighs the same and the sampler keeps its old
  // uniform path exactly.
  final weighted = weights != null && weights.hasDataFor(pattern.examConfig);
  double weightOf(Question q) =>
      weighted ? weights.weightOf(pattern.examConfig, q.chapterId) : 1;
  final used = <String>{};
  final sections = <MockSection>[];
  // Template de-dup across the WHOLE paper: the generated bank holds
  // thousands of variants of one archetype, and a paper of near-identical
  // twins measures nothing (r89 product-completeness panel). Per section
  // would let a 4-section paper show 8 variants of one template (r92 panel).
  final perTemplate = <String, int>{};

  for (final spec in pattern.sections) {
    final pool = bank.where((question) {
      if (used.contains(question.id)) return false;
      // A paragraph child stores only its parentId, and PaperQuestion has no
      // passage field: sampled into a mock it would be unanswerable. The
      // parent row is itself an answerable question, so the mock keeps the
      // passage family out of the pool entirely (r91 panel).
      if (question.parentId != null) return false;
      if (!subjectServesSection(question.subject, spec.subject)) return false;
      final types = spec.types;
      if (types != null && !types.contains(question.type)) return false;
      if (accepts != null && !accepts(question)) return false;
      return true;
    }).toList();

    // Seeded shuffle first, then a stable sort into the difficulty bands so
    // the spread is real while ties stay seed-dependent.
    pool.shuffle(random);
    // At most [mockPerTemplate] variants of one template in the POOL (just
    // to bound it): the paper-wide cap is counted on what is actually
    // picked below, because retaining a candidate the bands skip used to
    // burn the template's budget for every later section (r96 panel).
    final retained = <String, int>{};
    pool.retainWhere((question) {
      final template = question.templateId;
      if (template == null) return true;
      final seen = retained[template] ?? 0;
      if (seen >= mockPerTemplate) return false;
      retained[template] = seen + 1;
      return true;
    });
    final bands = <List<Question>>[[], [], []];
    for (final question in pool) {
      final band = question.difficulty <= 2
          ? 0
          : question.difficulty == 3
          ? 1
          : 2;
      bands[band].add(question);
    }
    final picked = <Question>[];
    // How many band slots the bank could not supply. The floor targets sum
    // to one less than the count most of the time, so the fill step's
    // remainder slot is by design and is not a miss.
    var deficit = 0;
    for (var band = 0; band < bands.length; band++) {
      // Floor: rounded targets can sum above the section count (45 -> 46),
      // which would overfill the section. The fill step tops up any gap.
      final target = (spec.count * mockDifficultyMix[band]).floor();
      final taken = weighted
          ? weightedTake(bands[band], target, random, weightOf)
          : bands[band].take(target);
      deficit += target - taken.length;
      picked.addAll(taken);
    }
    // Belt and braces: never exceed the pattern's count.
    if (picked.length > spec.count) {
      picked.removeRange(spec.count, picked.length);
    }
    // The paper-wide template cap, on what the bands actually picked.
    picked.retainWhere((question) {
      final template = question.templateId;
      if (template == null) return true;
      final seen = perTemplate[template] ?? 0;
      if (seen >= mockPerTemplate) return false;
      perTemplate[template] = seen + 1;
      return true;
    });
    final inBand = picked.length;
    // Fill whatever the bands could not supply (or short sections) from the
    // remaining pool in shuffled order.
    if (picked.length < spec.count) {
      final chosen = picked.map((q) => q.id).toSet();
      // Room left under the cap per template, so neither fill path can
      // exceed it.
      final roomInPool = <String, int>{};
      final remaining = <Question>[];
      for (final question in pool) {
        if (chosen.contains(question.id)) continue;
        final template = question.templateId;
        if (template == null) {
          remaining.add(question);
          continue;
        }
        final room =
            mockPerTemplate -
            (perTemplate[template] ?? 0) -
            (roomInPool[template] ?? 0);
        if (room <= 0) continue;
        roomInPool[template] = (roomInPool[template] ?? 0) + 1;
        remaining.add(question);
      }
      final filled = weighted
          ? weightedTake(
              remaining,
              spec.count - picked.length,
              random,
              weightOf,
            )
          : remaining.take(spec.count - picked.length);
      for (final question in filled) {
        final template = question.templateId;
        if (template != null) {
          perTemplate[template] = (perTemplate[template] ?? 0) + 1;
        }
      }
      picked.addAll(filled);
    }
    // Only filled slots that replaced an exhausted band count; a genuine
    // shortfall is counted by [MockSection.shortfall], not here.
    final offBand = deficit < picked.length - inBand
        ? deficit
        : picked.length - inBand;
    // The paper order is shuffled so a section is not sorted easy-to-hard.
    picked.shuffle(random);
    used.addAll(picked.map((q) => q.id));
    sections.add(
      MockSection(
        spec: spec,
        questions: List<Question>.unmodifiable(picked),
        offBand: offBand,
      ),
    );
  }

  return MockPaper(
    pattern: pattern,
    seed: seed,
    sections: List<MockSection>.unmodifiable(sections),
  );
}
