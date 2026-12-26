// Stored answer-key edits: the raw paper JSON a resumed attempt re-imports
// does not contain them, so they are persisted separately.

import 'package:flutter_test/flutter_test.dart';
import 'package:study_companion/core/import/paper_import.dart';
import 'package:study_companion/feature/omr/attempt_draft.dart';
import 'package:study_companion/feature/omr/paper_keys.dart';

const PaperImport _paper = PaperImport(
  paperId: 'p',
  sourceLabel: 'S',
  examConfig: 'neet-2025/26',
  sittingLabel: 'S',
  durationMin: 10,
  marks: Marks.standard,
  questions: [
    PaperQuestion(correctKey: 0, syllabusItemId: 'phy-04-laws-of-motion'),
    PaperQuestion(correctKey: -1, syllabusItemId: 'chem-06-equilibrium'),
  ],
);

List<int> _keys(PaperImport paper) => [
  for (final question in paper.questions) question.correctKey,
];

void main() {
  test('round-trips every key, including a missing one', () {
    expect(_keys(applyPaperKeys(_paper, encodePaperKeys(_paper))), [0, -1]);
  });

  test('a corrected key replaces the imported one', () {
    expect(_keys(applyPaperKeys(_paper, '[2, 1]')), [2, 1]);
  });

  test('anything unreadable or mismatched is ignored', () {
    for (final stored in <String?>[
      '[1]',
      '{not json',
      '["a"]',
      '[1, 2, 3]',
      null,
    ]) {
      expect(_keys(applyPaperKeys(_paper, stored)), [0, -1], reason: '$stored');
    }
  });

  test('keys stored for a different paper body are ignored', () {
    // Same paper id, corrected questions: applying the old keys by index
    // would grade the new questions wrong.
    final changed = _paper.withQuestions(<PaperQuestion>[
      _paper.questions.first,
      const PaperQuestion(correctKey: 3, syllabusItemId: 'chem-06-equilibrium'),
    ]);
    final stored = encodePaperKeys(_paper);
    expect(_keys(applyPaperKeys(changed, stored)), [0, 3]);
  });

  test('an edit stored against the pre-edit identity still applies', () {
    // The editor has the paper WITH earlier edits applied; the identity it
    // stores must still describe the raw body a resume re-imports, or the
    // edits (and the attempt draft keyed on the edited paper) are dropped on
    // resume (r96 panel).
    final edited = _paper.withQuestions(<PaperQuestion>[
      _paper.questions.first.withCorrectKeys(<int>{2}),
      _paper.questions.last,
    ]);
    final stored = encodePaperKeys(
      edited,
      identity: paperContentFingerprint(_paper),
    );
    expect(_keys(applyPaperKeys(_paper, stored)), [2, -1]);
  });

  test('a decimal key edit survives the store', () {
    // JEE Advanced numericals can be decimal (0.25): the int list could not
    // hold it, so the edit was lost on resume (r96 panel).
    final edited = _paper.withQuestions(<PaperQuestion>[
      _paper.questions.first.withCorrectKeyText('0.25'),
      _paper.questions.last,
    ]);
    final stored = encodePaperKeys(
      edited,
      identity: paperContentFingerprint(_paper),
    );
    final restored = applyPaperKeys(_paper, stored);
    expect(restored.questions.first.correctKeyText, '0.25');
    expect(restored.questions.first.hasCorrectKey, isTrue);
  });

  test('a multi-correct key set survives the round trip', () {
    // JEE Advanced: the first key and the extras are stored and restored
    // together (keeping only the first made the extras uncorrectable -
    // r94 panel).
    const multi = PaperImport(
      paperId: 'm',
      sourceLabel: 'S',
      examConfig: 'jee-advanced',
      sittingLabel: 'S',
      durationMin: 10,
      marks: Marks.standard,
      questions: [
        PaperQuestion(
          correctKey: 0,
          extraCorrectKeys: <int>[2, 3],
          syllabusItemId: 'phy-04-laws-of-motion',
        ),
      ],
    );
    final restored = applyPaperKeys(multi, encodePaperKeys(multi));
    expect(restored.questions.single.answerKeys, <int>[0, 2, 3]);
    expect(restored.questions.single.isMultiKey, isTrue);
  });

  test('a -1 key in the fingerprinted form is a real answer', () {
    // The map form stores null for keyless, so a stored -1 there is a
    // corrected numerical key, not the legacy "missing" marker (r102).
    const keyless = PaperImport(
      paperId: 'n',
      sourceLabel: 'S',
      examConfig: 'jee-main',
      sittingLabel: 'S',
      durationMin: 10,
      marks: Marks.standard,
      questions: [
        PaperQuestion(
          correctKey: -1,
          correctKeyIsSet: false,
          syllabusItemId: 'math-2',
        ),
      ],
    );
    final edited = keyless.withQuestions([
      keyless.questions.single.withCorrectKeys(<int>{-1}),
    ]);
    final stored = encodePaperKeys(
      edited,
      identity: paperContentFingerprint(keyless),
    );
    final restored = applyPaperKeys(keyless, stored);
    expect(restored.questions.single.answerKeys, <int>[-1]);
    expect(restored.questions.single.hasCorrectKey, isTrue);
  });

  test('reapplying the same multi-key set keeps per-question marks (Advanced resume)', () {
    const paper = PaperImport(
      paperId: 'adv',
      sourceLabel: 'S',
      examConfig: 'jee-advanced',
      sittingLabel: 'S',
      durationMin: 180,
      marks: Marks.standard,
      questions: [
        PaperQuestion(
          correctKey: 0,
          extraCorrectKeys: <int>[2],
          marks: Marks(correct: 4, wrong: -2, unattempted: 0),
          syllabusItemId: 'phy-04-laws-of-motion',
        ),
      ],
    );
    final stored = encodePaperKeys(paper);
    final restored = applyPaperKeys(paper, stored);
    // The key set is unchanged, so the question must not be rebuilt:
    // rebuilding a multi-key question through withCorrectKeys nulls its
    // per-question marks, which changes the draft fingerprint and makes an
    // Advanced resume look like a different paper (round-4 panel).
    expect(
      identical(restored.questions.single, paper.questions.single),
      isTrue,
    );
    expect(
      restored.questions.single.marks,
      const Marks(correct: 4, wrong: -2, unattempted: 0),
    );
    expect(restored.questions.single.answerKeys, <int>[0, 2]);
    expect(paperContentFingerprint(restored), paperContentFingerprint(paper));
  });

  test('the settings key is per paper', () {
    expect(paperKeysSetting('p1'), isNot(paperKeysSetting('p2')));
  });
}
