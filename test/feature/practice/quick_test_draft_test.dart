// R3-16 draft model: round-trip, corrupt payloads and the dead-time debit.

import 'package:flutter_test/flutter_test.dart';
import 'package:study_companion/feature/practice/quick_test_draft.dart';

QuickTestDraft _draft({
  int remainingMs = 600000,
  DateTime? savedAt,
  int? durationMs = 900000,
}) =>
    QuickTestDraft(
      sessionId: 'quick-1',
      questionIds: const ['q1', 'q2', 'q3'],
      index: 1,
      mcq: const {
        0: ['A', 'C'],
      },
      numeric: const {2: '42'},
      matrix: const {
        1: {
          'P': ['1', '2'],
        },
      },
      elapsed: const {0: 1500, 1: 2000},
      startedAt: DateTime.utc(2026, 1, 2, 3),
      savedAt: savedAt ?? DateTime.now().toUtc(),
      remainingMs: remainingMs,
      durationMs: durationMs,
    );

void main() {
  test('round-trips through encode/parse', () {
    final draft = _draft();
    final parsed = QuickTestDraft.parse(draft.encode())!;
    expect(parsed.sessionId, 'quick-1');
    expect(parsed.questionIds, ['q1', 'q2', 'q3']);
    expect(parsed.index, 1);
    expect(parsed.mcq[0], ['A', 'C']);
    expect(parsed.numeric[2], '42');
    expect(parsed.matrix[1], {
      'P': ['1', '2'],
    });
    expect(parsed.remainingMs, 600000);
    // The sitting's duration travels with the draft, so resume can refuse to
    // run a longer clock inside a shorter test setup (r96 panel).
    expect(parsed.durationMs, 900000);
    // Solve times survive a resume instead of restarting at zero.
    expect(parsed.elapsed, {0: 1500, 1: 2000});
  });

  test('statement marks and typed text round-trip', () {
    final draft = QuickTestDraft(
      sessionId: 'quick-2',
      questionIds: const ['q1', 'q2'],
      index: 0,
      mcq: const {},
      numeric: const {},
      statements: const {
        0: {'A': true, 'B': false},
      },
      texts: const {1: 'newton'},
      startedAt: DateTime.utc(2026, 1, 2, 3),
      savedAt: DateTime.now().toUtc(),
      remainingMs: 600000,
    );
    final parsed = QuickTestDraft.parse(draft.encode())!;
    expect(parsed.statements[0], {'A': true, 'B': false});
    expect(parsed.texts[1], 'newton');
  });

  test('an old draft without statement/text fields still parses', () {
    final parsed = QuickTestDraft.parse(
      '{"questionIds":["q1"],"index":0,"mcq":{},"numeric":{},'
      '"startedAt":"2026-01-02T03:00:00Z","savedAt":"2026-01-02T03:00:00Z",'
      '"remainingMs":600000}',
    );
    expect(parsed, isNotNull);
    expect(parsed!.statements, isEmpty);
    expect(parsed.texts, isEmpty);
    expect(parsed.elapsed, isEmpty);
    // No duration stored: resume keeps the current setup's clock.
    expect(parsed.durationMs, isNull);
  });

  test('a corrupt payload is no draft, never a crash', () {
    expect(QuickTestDraft.parse(null), isNull);
    expect(QuickTestDraft.parse('{not json'), isNull);
    expect(QuickTestDraft.parse('{"questionIds": "nope"}'), isNull);
    expect(QuickTestDraft.parse('{"questionIds": []}'), isNull);
    // Wrong field types inside a well-formed document are tolerated.
    final parsed = QuickTestDraft.parse(
      '{"questionIds": ["q1"], "index": "x", "mcq": {"0": "A"}}',
    );
    expect(parsed, isNotNull);
    expect(parsed!.index, 0);
    expect(parsed.mcq, isEmpty);
  });

  test('dead time is debited from the clock, clamped at zero', () {
    final saved = DateTime.now().toUtc().subtract(const Duration(minutes: 2));
    final draft = _draft(remainingMs: 600000, savedAt: saved);
    // 118 s, not 119: a loaded runner (or a clock with second precision) can
    // shave a second off the elapsed time.
    expect(draft.deadMs, greaterThanOrEqualTo(118000));
    expect(draft.liveRemainingMs, lessThanOrEqualTo(482000));
    expect(draft.isExpired, isFalse);
  });

  test('a draft with no time left is expired', () {
    final saved = DateTime.now().toUtc().subtract(const Duration(minutes: 30));
    final draft = _draft(remainingMs: 600000, savedAt: saved);
    expect(draft.isExpired, isTrue);
  });

  test('an untimed draft never expires', () {
    // durationMs 0 means the sitting had no clock: zero remaining is not
    // expiry, in memory and after the parse normalises it to null (r101).
    final saved = DateTime.now().toUtc().subtract(const Duration(hours: 2));
    final draft = _draft(remainingMs: 0, savedAt: saved, durationMs: 0);
    expect(draft.isExpired, isFalse);
    expect(QuickTestDraft.parse(draft.encode())!.isExpired, isFalse);
  });

  test('a future savedAt (clock skew) credits no extra time', () {
    final future = DateTime.now().toUtc().add(const Duration(hours: 1));
    final draft = _draft(remainingMs: 600000, savedAt: future);
    expect(draft.deadMs, 0);
    expect(draft.liveRemainingMs, 600000);
  });
}
