part of 'omr_screen.dart';

/// Builds one bank mock: samples the bank in SQL, then assembles the paper.
///
/// Extracted from the screen state (r97 panel: one method mixed sampling, the
/// message decisions and navigation). Pure of UI: it returns the paper and
/// the notice to show, so the screen only decides how to say it.
///
/// Each pattern draws only from its own exam's questions: a JEE Main item
/// inside a JEE Advanced paper (or the reverse) measures the wrong marking
/// scheme (r93 panel). Sampling is per subject in SQL - a full paper needs at
/// most ~200 questions, and loading the whole bank first was minutes of
/// decode at a million rows - and the spread sampler tops up any chapter the
/// window missed.
/// The bank exam tag one mock pattern draws from.
///
/// Shared by the build and the pre-start coverage line, so the sheet can
/// never promise questions from a different exam than the paper draws.
String mockExamTag(MockPattern pattern) => switch (pattern.examConfig) {
  ExamConfigs.neet => 'NEET',
  ExamConfigs.jeeMain => 'JEE_MAIN',
  _ => 'JEE_ADV',
};

Future<BankMockBuild> buildBankMockPaper({
  required QuestionRepository questions,
  required MockPattern pattern,
  required ExamWeights weights,
  Future<void> Function()? ensureBankLoaded,
  SettingsRepository? settings,
  int? seed,
  int samplePerSubject = bankMockSamplePerSubject,
}) async {
  // Fresh install: Practice normally loads the bundled packs, but a mock
  // started here first used to read an empty bank and fail the build.
  try {
    if (ensureBankLoaded != null) {
      await ensureBankLoaded();
    } else {
      await ensureBundledQuestionsLoaded(
        questions,
        loader: QuestionPackLoader(repository: questions, settings: settings),
      );
    }
  } catch (_) {
    // The shortfall message stays honest if the load fails.
  }
  final examTag = mockExamTag(pattern);
  // One seed for the whole paper: the bank window and the section sampling
  // must both use it, or "Paper variant #seed" selected a different window
  // on every build and Shuffle was meaningless (r105 panel).
  final effectiveSeed =
      seed ?? (DateTime.now().millisecondsSinceEpoch & 0x7fffffff);
  // Every type some section can take, so a section is not starved by the
  // small SQL window (a section with no type restriction accepts all).
  final patternTypes = <String>{
    for (final spec in pattern.sections)
      if (spec.types != null)
        for (final type in spec.types!) type.code,
  };
  final bank = <Question>[];
  try {
    for (final subject in await questions.bankSubjects()) {
      // Filtered in SQL, not after the sample: the window is small, and a
      // subject dominated by another exam could otherwise starve this one.
      final rows = await questions.sampleQuestionsSpread(
        limit: samplePerSubject,
        seed: effectiveSeed,
        subject: subject,
        exams: <String>{examTag},
        types: patternTypes.isEmpty ? null : patternTypes,
      );
      bank.addAll([for (final row in rows) ?questionFromRow(row)]);
    }
  } catch (error) {
    return BankMockBuild(error: 'The question bank could not be read: $error');
  }
  final paper = buildMockPaper(
    bank: bank,
    pattern: pattern,
    seed: effectiveSeed,
    weights: weights,
    accepts: (question) {
      // The SQL window selected by exam MASK, so the filter must use the same
      // membership rule: a JEE_MAIN-tagged row can carry the Advanced bit
      // (163 do), and the old tag equality counted it as available in the
      // pre-start coverage and then refused it here (r106 critic).
      if (!isMockGradeable(question) ||
          (question.examMask & examMaskFor(examTag)) == 0) {
        return false;
      }
      // JEE Main's Section B keypad is digits-only: a negative key would be
      // unanswerable there (Advanced keeps them).
      final answer = question.answer;
      if (examTag == 'JEE_MAIN' && answer is NumericAnswer) {
        return answer.value >= 0;
      }
      return true;
    },
  );
  if (paper.questionCount == 0) {
    return const BankMockBuild(
      notice: 'The bank has no questions this paper can use yet.',
    );
  }
  final short = paper.shortfall;
  if (short == 0 && paper.offBand > 0) {
    return BankMockBuild(
      paper: paper,
      notice:
          'The bank is thin at this paper\'s difficulty mix: '
          '${paper.offBand} of ${paper.questionCount} questions came '
          'from other levels.',
    );
  }
  if (short > 0) {
    return BankMockBuild(
      paper: paper,
      notice:
          'The bank is short by $short question${short == 1 ? '' : 's'} '
          'for a full paper - this mock uses ${paper.questionCount}.',
    );
  }
  return BankMockBuild(paper: paper);
}

/// Questions per subject sampled for a bank mock: a full paper needs at most
/// ~200, and 400 gives the spread sampler room.
const int bankMockSamplePerSubject = 400;

/// Outcome of [buildBankMockPaper]: a paper, a notice for the student, or an
/// error to report - never a silent nothing.
class BankMockBuild {
  const BankMockBuild({this.paper, this.notice, this.error});

  final MockPaper? paper;
  final String? notice;
  final String? error;
}
