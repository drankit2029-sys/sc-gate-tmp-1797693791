/// Attempt drafts survive corrupt payloads and skewed clocks (round 30).
library;

import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:study_companion/core/import/paper_import.dart';
import 'package:study_companion/feature/common/omr_timer.dart';
import 'package:study_companion/feature/omr/attempt_draft.dart';
import 'package:study_companion/feature/omr/attempt_draft_autosave.dart';
import 'package:study_companion/feature/omr/omr_engine.dart';

/// A two-question paper; the parameters make one content edit at a time.
PaperImport _paper({String firstStem = 'Q1', int firstKey = 1}) => PaperImport(
  paperId: 'paper-1',
  sourceLabel: 'test',
  examConfig: ExamConfigs.neet,
  sittingLabel: 'mock',
  durationMin: 180,
  questions: <PaperQuestion>[
    PaperQuestion(
      correctKey: firstKey,
      syllabusItemId: 'ch-1',
      stemText: firstStem,
      options: const <String>['a', 'b', 'c', 'd'],
    ),
    const PaperQuestion(
      correctKey: 3,
      syllabusItemId: 'ch-2',
      stemText: 'Q2',
      options: <String>['a', 'b', 'c', 'd'],
    ),
  ],
  marks: Marks.standard,
);

void main() {
  test('the shared draft builder keeps the window only before a submit', () {
    final now = DateTime(2026, 1, 1, 9);
    final timer =
        OmrTimer(
            answeringDuration: const Duration(minutes: 10),
            windowDuration: const Duration(minutes: 12),
            clock: () => now,
          )
          ..startWindow()
          ..start();

    AttemptDraft build({required bool submitted}) => buildAttemptDraft(
      paperId: 'paper-1',
      index: 2,
      startedAt: now,
      timer: timer,
      submitted: submitted,
      answers: const <int, Answer>{},
      visited: const <int>[1, 2],
      paperFingerprint: null,
    );

    // The exam window is part of a live draft: a resumed sitting must not
    // get a full window back.
    expect(build(submitted: false).windowMs, isNotNull);
    // After a submit the draft is only the rescue copy of a failed insert:
    // it keeps the clock but no window.
    final rescue = build(submitted: true);
    expect(rescue.windowMs, isNull);
    expect(rescue.remainingMs, timer.remaining.inMilliseconds);
    expect(rescue.visited, <int>[1, 2]);
  });

  test('a JSON round-trip keeps the stored fields', () {
    final draft = AttemptDraft(
      paperId: 'paper-1',
      mode: 'neet',
      index: 3,
      startedAt: DateTime.utc(2026, 1, 2, 10),
      savedAt: DateTime.utc(2026, 1, 2, 10, 5),
      remainingMs: 1800000,
      windowMs: 2000000,
      answers: const [
        {'q': 0, 'o': 2},
        {'q': 4, 'm': true},
      ],
      visited: const [0, 4],
      numeric: const {7: '42'},
      timeSpentMs: const {0: 40000, 4: 5000},
      paperFingerprint: 'abc123',
    );

    final restored = AttemptDraft.parse(jsonEncode(draft.toJson()));

    expect(restored, isNotNull);
    expect(restored!.paperId, 'paper-1');
    expect(restored.mode, 'neet');
    expect(restored.index, 3);
    expect(restored.remainingMs, 1800000);
    expect(restored.windowMs, 2000000);
    expect(restored.answers, hasLength(2));
    expect(restored.visited, [0, 4]);
    expect(restored.numeric, {7: '42'});
    expect(restored.timeSpentMs, {0: 40000, 4: 5000});
    expect(restored.paperFingerprint, 'abc123');
  });

  test('the paper fingerprint follows the exact content', () {
    // Same id and body: same identity.
    expect(
      paperContentFingerprint(_paper()),
      paperContentFingerprint(_paper()),
    );
    // Same paper id, one key edited.
    expect(
      paperContentFingerprint(_paper()),
      isNot(paperContentFingerprint(_paper(firstKey: 2))),
    );
    // Same paper id, one stem edited (the original R2-9 scenario).
    expect(
      paperContentFingerprint(_paper()),
      isNot(paperContentFingerprint(_paper(firstStem: 'Q1 edited'))),
    );
    // A matrix question's key is its mapping: editing only that must change
    // the identity, or stored answers land on a different key (r105 panel).
    PaperImport matrix(String column) => PaperImport(
      paperId: 'paper-1',
      sourceLabel: 'test',
      examConfig: ExamConfigs.jeeAdvanced,
      sittingLabel: 'mock',
      durationMin: 180,
      marks: Marks.standard,
      questions: <PaperQuestion>[
        PaperQuestion(
          correctKey: -1,
          correctKeyIsSet: false,
          syllabusItemId: 'ch-1',
          stemText: 'Match',
          options: const <String>['a', 'b'],
          matrixRows: const <String>['A'],
          matrixColumns: const <String>['B', 'C'],
          matrixMapping: <String, List<String>>{
            'A': <String>[column],
          },
        ),
      ],
    );
    expect(
      paperContentFingerprint(matrix('B')),
      isNot(paperContentFingerprint(matrix('C'))),
    );
    // Per-question marks grade differently under the same key.
    expect(
      paperContentFingerprint(_paper()),
      isNot(
        paperContentFingerprint(
          PaperImport(
            paperId: 'paper-1',
            sourceLabel: 'test',
            examConfig: ExamConfigs.neet,
            sittingLabel: 'mock',
            durationMin: 180,
            marks: Marks.standard,
            questions: <PaperQuestion>[
              PaperQuestion(
                correctKey: 1,
                syllabusItemId: 'ch-1',
                stemText: 'Q1',
                options: const <String>['a', 'b', 'c', 'd'],
                marks: const Marks(correct: 2, wrong: 0, unattempted: 0),
              ),
            ],
          ),
        ),
      ),
    );
  });

  test('matrix mapping column order does not change the fingerprint', () {
    PaperImport matrix(List<String> cols) => PaperImport(
      paperId: 'paper-1',
      sourceLabel: 'test',
      examConfig: ExamConfigs.jeeAdvanced,
      sittingLabel: 'mock',
      durationMin: 180,
      marks: Marks.standard,
      questions: <PaperQuestion>[
        PaperQuestion(
          correctKey: -1,
          correctKeyIsSet: false,
          syllabusItemId: 'ch-1',
          stemText: 'Match',
          options: const <String>['a', 'b'],
          matrixRows: const <String>['A', 'B'],
          matrixColumns: const <String>['P', 'Q', 'R'],
          matrixMapping: <String, List<String>>{
            'A': cols,
            'B': const <String>['Q'],
          },
        ),
      ],
    );

    // Same mapping, different column order / duplicates: the engine grades
    // by set membership, so the fingerprint must not change (round-4 panel).
    expect(
      paperContentFingerprint(matrix(const <String>['R', 'P'])),
      paperContentFingerprint(matrix(const <String>['P', 'R'])),
    );
    expect(
      paperContentFingerprint(matrix(const <String>['P', 'R', 'P'])),
      paperContentFingerprint(matrix(const <String>['P', 'R'])),
    );
  });

  test('a draft belongs only to the exact paper content it was saved for', () {
    AttemptDraft draftFor(PaperImport paper) => AttemptDraft(
      paperId: paper.paperId,
      mode: 'full',
      index: 0,
      startedAt: DateTime.utc(2026, 1, 2, 10),
      savedAt: DateTime.utc(2026, 1, 2, 10, 5),
      remainingMs: 60000,
      answers: const [],
      paperFingerprint: paperContentFingerprint(paper),
    );

    final original = _paper();
    expect(draftFor(original).belongsTo(original, mode: 'full'), isTrue);
    // Same id, edited key: the stored answers are for different questions.
    expect(
      draftFor(original).belongsTo(_paper(firstKey: 2), mode: 'full'),
      isFalse,
    );
    // A draft from an older build carries no fingerprint: never apply it.
    final legacy = AttemptDraft(
      paperId: original.paperId,
      mode: 'full',
      index: 0,
      startedAt: DateTime.utc(2026, 1, 2, 10),
      savedAt: DateTime.utc(2026, 1, 2, 10, 5),
      remainingMs: 60000,
      answers: const [],
    );
    expect(legacy.belongsTo(original, mode: 'full'), isFalse);
  });

  test('a well-formed payload with wrong field types reads as absent', () {
    // Each of these used to throw a TypeError past the jsonDecode-only guard.
    expect(AttemptDraft.parse('{"answers":"nope"}'), isNull);
    expect(AttemptDraft.parse('{"remainingMs":"soon"}'), isNull);
    expect(AttemptDraft.parse('{"visited":7}'), isNull);
    expect(AttemptDraft.parse('{"numeric":{"q":1}}'), isNull);
    expect(AttemptDraft.parse('{"timeSpent":7}'), isNull);
    expect(AttemptDraft.parse('[1,2,3]'), isNull);
    expect(AttemptDraft.parse('not json'), isNull);
    expect(AttemptDraft.parse(null), isNull);
  });

  test('a multi selection round-trips as a list and decodes to a set', () {
    final encoded = AttemptDraft.encodeAnswers(<int, Answer>{
      0: Answer.multi(<int>[2, 0]),
      1: Answer.multi(<int>[1, 3], markedForReview: true),
    });

    // A real set is stored as a sorted list; the mark stays on its own field.
    expect(encoded[0]['o'], <int>[0, 2]);
    expect(encoded[1]['o'], <int>[1, 3]);
    expect(encoded[1]['m'], isTrue);

    final draft = AttemptDraft(
      paperId: 'paper-1',
      index: 0,
      startedAt: DateTime.utc(2026, 1, 2, 10),
      savedAt: DateTime.utc(2026, 1, 2, 10, 5),
      remainingMs: 600000,
      answers: encoded,
    );
    final decoded = draft.decodeAnswers(2);

    expect(decoded[0]!.selectedOptions, <int>{0, 2});
    expect(decoded[0]!.isMarkedForReview, isFalse);
    expect(decoded[1]!.selectedOptions, <int>{1, 3});
    expect(decoded[1]!.isMarkedForReview, isTrue);
  });

  test('a legacy single o still decodes', () {
    final draft = AttemptDraft(
      paperId: 'paper-1',
      index: 0,
      startedAt: DateTime.utc(2026, 1, 2, 10),
      savedAt: DateTime.utc(2026, 1, 2, 10, 5),
      remainingMs: 600000,
      answers: const <Map<String, Object?>>[
        <String, Object?>{'q': 0, 'o': 2},
        <String, Object?>{'q': 1, 'o': 3, 'm': true},
      ],
    );

    final decoded = draft.decodeAnswers(2);

    expect(decoded[0], Answer.mcq(2));
    expect(decoded[0]!.selectedOptions, <int>{2});
    expect(decoded[1]!.isMarkedForReview, isTrue);
    expect(decoded[1]!.option, 3);
  });

  test('a negative numeric answer keeps its type across a draft', () {
    final encoded = AttemptDraft.encodeAnswers(<int, Answer>{
      0: const Answer.numeric(-5),
      1: const Answer.markedForReview(option: -2),
    });
    final draft = AttemptDraft(
      paperId: 'paper-1',
      index: 0,
      startedAt: DateTime.utc(2026, 1, 2, 10),
      savedAt: DateTime.utc(2026, 1, 2, 10, 5),
      remainingMs: 60000,
      answers: encoded,
    );

    final decoded = draft.decodeAnswers(2);

    // Never an option bubble: a negative int is a numeric entry.
    expect(decoded[0], const Answer.numeric(-5));
    expect(decoded[1]!.option, -2);
    expect(decoded[1]!.isMarkedForReview, isTrue);
  });

  test('a stored answer row with wrong field types is skipped', () {
    // Import copies stored settings verbatim, so the resume path can see
    // any JSON: it must decode a bad row as absent instead of throwing
    // (round 35 panel).
    final draft = AttemptDraft.parse(
      jsonEncode(<String, Object?>{
        'paperId': 'paper-1',
        'index': 0,
        'startedAt': DateTime.utc(2026, 1, 2, 10).toIso8601String(),
        'savedAt': DateTime.utc(2026, 1, 2, 10, 5).toIso8601String(),
        'remainingMs': 60000,
        'answers': <Map<String, Object?>>[
          {'q': '3', 'o': 1},
          // A string is a decimal answer now, not a wrong type.
          {'q': 4, 'o': '0.25', 'm': true},
          {'q': 1, 'o': true},
          {'q': 9, 'o': 1},
          {'q': 2, 'o': 1, 'm': true},
        ],
      }),
    );

    expect(draft, isNotNull);
    final decoded = draft!.decodeAnswers(5);
    expect(decoded.keys, unorderedEquals(<int>[2, 4]));
    expect(decoded[2]!.isMarkedForReview, isTrue);
    // The review mark rides with the decimal text.
    expect(decoded[4]!.numericText, '0.25');
    expect(decoded[4]!.isMarkedForReview, isTrue);
  });

  test('a save time in the future never credits extra time', () {
    final draft = AttemptDraft(
      paperId: 'paper-1',
      mode: null,
      index: 0,
      startedAt: DateTime.now().toUtc(),
      savedAt: DateTime.now().toUtc().add(const Duration(hours: 2)),
      remainingMs: null,
      windowMs: null,
      answers: const [],
      visited: const [],
      numeric: const {},
    );

    expect(draft.deadMs, 0);
  });

  test('a draft whose clock ran out while dead is expired', () {
    AttemptDraft draft({required int remainingMs, required Duration dead}) =>
        AttemptDraft(
          paperId: 'paper-1',
          index: 0,
          startedAt: DateTime.now().toUtc(),
          savedAt: DateTime.now().toUtc().subtract(dead),
          remainingMs: remainingMs,
          answers: const [],
        );

    // No time left after the dead time: resuming would auto-submit.
    expect(
      draft(remainingMs: 60 * 1000, dead: const Duration(minutes: 5)).isExpired,
      isTrue,
    );
    // Time left: resumable.
    expect(
      draft(
        remainingMs: 60 * 60 * 1000,
        dead: const Duration(minutes: 5),
      ).isExpired,
      isFalse,
    );
    // Zero remaining is expired too: there is nothing to attempt.
    expect(draft(remainingMs: 0, dead: Duration.zero).isExpired, isTrue);
  });

  test('the resume timer debits the dead time from both clocks', () {
    final now = DateTime.now().toUtc();
    final savedAt = now.subtract(const Duration(minutes: 5));
    final draft = AttemptDraft(
      paperId: 'paper-1',
      mode: 'full',
      index: 0,
      startedAt: savedAt.subtract(const Duration(minutes: 10)),
      savedAt: savedAt,
      remainingMs: 30 * 60 * 1000,
      windowMs: 45 * 60 * 1000,
      answers: const [],
      paperFingerprint: 'abc',
    );
    final timer = resumeTimerFromDraft(draft);
    // Both clocks lose the five dead minutes (a couple of seconds of slack
    // for the assertion itself), never the full wall-clock time.
    expect(
      timer.answeringDuration.inSeconds,
      inInclusiveRange(24 * 60 + 55, 25 * 60),
    );
    expect(
      timer.windowDuration!.inSeconds,
      inInclusiveRange(39 * 60 + 55, 40 * 60),
    );
  });
}
