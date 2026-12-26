/// Shared on-disk format for an unfinished OMR/JEE attempt draft.
///
/// Both attempt screens used near-verbatim copies of this encode/decode
/// (round 25 panel: any lifecycle fix had to be made twice and would drift).
/// The payload now carries a [paperFingerprint]: a draft written for an
/// edited paper (or by a build before the fingerprint) is discarded instead
/// of being restored onto different questions. The screens keep their own
/// extras (OMR's mode check, JEE's numeric entries) - this type only owns the
/// common payload.
library;

import 'dart:convert';

import 'package:material_ui/material_ui.dart';

import '../../core/drafts/draft_clock.dart';
import '../../core/import/paper_import.dart';
import '../../core/question/stable_hash.dart';
import '../../data/repositories/study_repository.dart';
import '../common/omr_timer.dart';
import 'omr_engine.dart';

/// Draft identity: the paper content minus its answer keys.
///
/// A key correction does not change question identity and the stored answers
/// are option indexes, so it must not discard an unfinished bubbling (r106
/// critic). The stored key edits have their own identity check
/// (`paper_keys.dart`), which still uses the full fingerprint.
String paperDraftFingerprint(PaperImport paper) =>
    paperContentFingerprint(paper, includeKeys: false);

/// Stable identity of the exact paper content a draft was written against.
///
/// A paper id alone is not identity: re-importing an edited body under the
/// same id restored answers, marks and numeric entries by index onto
/// different questions. Every question's stem, options, key and syllabus
/// item participate, in order, so any edit changes the fingerprint.
String paperContentFingerprint(PaperImport paper, {bool includeKeys = true}) {
  final buffer = StringBuffer(paper.paperId)
    // Paper-level identity too: the exam decides the shell and marking, the
    // duration and window the clock - an edited paper under the same id used
    // to restore its old answers into the new shell (r95 panel).
    ..write('\u0003')
    ..write(paper.examConfig)
    ..write('\u0003')
    ..write(paper.durationMin)
    ..write('\u0003')
    ..write(paper.windowMin ?? '')
    ..write('\u0003')
    ..write(
      '${paper.marks.correct}/${paper.marks.wrong}/${paper.marks.unattempted}',
    );
  for (final question in paper.questions) {
    buffer
      ..write('\u0000')
      ..write(question.stemText ?? '')
      ..write('\u0001')
      ..write(question.options?.join('\u0002') ?? '')
      ..write('\u0001');
    if (includeKeys) {
      // The full key set: a single key joins to the same text as before, so
      // existing drafts keep their fingerprint.
      buffer
        ..write(question.answerKeys.join(','))
        // A decimal key is text, and answerKeys is empty for it: without
        // this two versions differing only in a decimal key shared identity
        // and stored key edits could land on a different key (r97 panel).
        // An integer-keyed question writes nothing, so stored drafts keep
        // their fingerprint.
        ..write(
          question.correctKeyText == null ? '' : '/${question.correctKeyText}',
        );
    }
    buffer
      ..write('\u0001')
      ..write(question.syllabusItemId)
      // Per-question marks and the dropped flag change grading: a paper
      // re-imported with only those edited must not restore its old
      // answers. Absent values write nothing, so ordinary drafts keep
      // their fingerprint.
      ..write('\u0001')
      ..write(
        question.marks == null
            ? ''
            : '${question.marks!.correct}/${question.marks!.wrong}/'
                  '${question.marks!.unattempted}',
      )
      ..write(question.droppedOrMultiCorrect ? 'd' : '');
    if (question.matrixMapping case final mapping?) {
      // The mapping IS a matrix question's key: without it a re-import that
      // changed only the key kept the same fingerprint (r105 panel).
      final rows = mapping.keys.toList()..sort();
      buffer
        ..write('\u0001')
        ..write(question.matrixRows?.join(',') ?? '')
        ..write('\u0002')
        ..write(question.matrixColumns?.join(',') ?? '')
        ..write('\u0002')
        ..write(
          [
            for (final row in rows)
              // Column order is not semantic (grading sorts both sides):
              // normalize so a JSON round trip that sorts/dedupes the
              // parser side keeps the same fingerprint (round-4 panel).
              '$row:${(mapping[row]!.toSet().toList()..sort()).join('+')}',
          ].join(','),
        );
    }
  }
  return stableHash(buffer.toString()).toRadixString(16);
}

/// One parsed draft. Null fields mean "the draft did not carry it".
class AttemptDraft with DraftClock {
  const AttemptDraft({
    required this.paperId,
    this.mode,
    required this.index,
    required this.startedAt,
    required this.savedAt,
    required this.remainingMs,
    this.windowMs,
    required this.answers,
    this.visited = const <int>[],
    this.numeric = const <int, String>{},
    this.timeSpentMs = const <int, int>{},
    this.paperFingerprint,
  });

  final String paperId;

  /// OMR mode name; null for JEE drafts (they never stored one).
  final String? mode;

  /// Content identity of the paper this draft was written against
  /// ([paperContentFingerprint]); null in drafts from older builds.
  final String? paperFingerprint;

  final int index;
  final DateTime startedAt;

  @override
  final DateTime savedAt;

  /// Milliseconds left when saved; null means the draft had no clock state.
  @override
  final int? remainingMs;
  final int? windowMs;

  /// Raw stored answer rows (`q`, `o`, `m`).
  final List<Map<String, Object?>> answers;

  /// JEE only: question indices seen so far.
  final List<int> visited;

  /// JEE only: raw numeric-entry text per question.
  final Map<int, String> numeric;

  /// Per-question time already spent, in milliseconds (both exams).
  ///
  /// Missing in drafts written by older builds: resume then simply starts
  /// the per-question clocks at zero, as it did before.
  final Map<int, int> timeSpentMs;

  int get answeredCount => answers.length;

  /// Whether this draft provably belongs to [paper] (and [mode], if given).
  ///
  /// A draft without a fingerprint predates content identity: it cannot be
  /// proven to fit this paper, so it never matches and is discarded instead
  /// of being applied blindly.
  bool belongsTo(PaperImport paper, {String? mode}) =>
      paperId == paper.paperId &&
      this.mode == mode &&
      paperFingerprint != null &&
      // Drafts from before the key split stored the full identity: they
      // still belong when nothing but the key changed.
      (paperFingerprint == paperDraftFingerprint(paper) ||
          paperFingerprint == paperContentFingerprint(paper));

  /// Reads and parses the draft at [key]; null when absent or corrupt.
  static Future<AttemptDraft?> read(
    SettingsRepository settings,
    String key,
  ) async {
    String? raw;
    try {
      raw = await settings.getJson(key);
    } catch (_) {
      return null;
    }
    return parse(raw);
  }

  /// Parses [raw]; a corrupt payload is treated as "no draft".
  ///
  /// The whole decode runs under one catch: a well-formed JSON document with
  /// a wrong field type (a string where a list belongs) used to throw a
  /// TypeError past the jsonDecode-only guard and crash the attempt screen.
  static AttemptDraft? parse(String? raw) {
    if (raw == null) return null;
    try {
      final map = (jsonDecode(raw) as Map).cast<String, Object?>();
      return AttemptDraft(
        paperId: map['paperId'] as String? ?? '',
        mode: map['mode'] as String?,
        index: map['index'] as int? ?? 0,
        startedAt:
            DateTime.tryParse(map['startedAt'] as String? ?? '') ??
            DateTime.now(),
        savedAt:
            DateTime.tryParse(map['savedAt'] as String? ?? '') ??
            DateTime.now(),
        remainingMs: map['remainingMs'] as int?,
        windowMs: map['windowMs'] as int?,
        answers: <Map<String, Object?>>[
          for (final entry in map['answers'] as List? ?? const <Object?>[])
            if (entry is Map) entry.cast<String, Object?>(),
        ],
        visited: (map['visited'] as List? ?? const <Object?>[])
            .whereType<int>()
            .toList(),
        numeric: <int, String>{
          for (final entry in map['numeric'] as List? ?? const <Object?>[])
            if (entry is Map &&
                entry['q'] is int &&
                entry['v'] is String &&
                (entry['v'] as String).isNotEmpty)
              entry['q'] as int: entry['v'] as String,
        },
        timeSpentMs: <int, int>{
          for (final entry in map['timeSpent'] as List? ?? const <Object?>[])
            if (entry is Map &&
                entry['q'] is int &&
                entry['ms'] is int &&
                (entry['ms'] as int) >= 0)
              entry['q'] as int: entry['ms'] as int,
        },
        paperFingerprint: map['paperFingerprint'] as String?,
      );
    } catch (_) {
      return null;
    }
  }

  /// The serialized form. Keys match the pre-codec draft exactly.
  Map<String, Object?> toJson() => <String, Object?>{
    'paperId': paperId,
    'mode': mode,
    'index': index,
    'startedAt': startedAt.toIso8601String(),
    'savedAt': savedAt.toIso8601String(),
    'remainingMs': remainingMs,
    'windowMs': windowMs,
    'answers': answers,
    'visited': visited,
    'numeric': <Map<String, Object?>>[
      for (final entry in numeric.entries)
        <String, Object?>{'q': entry.key, 'v': entry.value},
    ],
    'timeSpent': <Map<String, Object?>>[
      for (final entry in timeSpentMs.entries)
        <String, Object?>{'q': entry.key, 'ms': entry.value},
    ],
    'paperFingerprint': paperFingerprint,
  };

  /// Stores only answered or marked questions, in the shared shape.
  ///
  /// `o` stays the legacy int for a single choice; a multi-correct selection
  /// is stored as the full sorted list so nothing is lost on resume.
  static List<Map<String, Object?>> encodeAnswers(Map<int, Answer> answers) =>
      <Map<String, Object?>>[
        for (final entry in answers.entries)
          if (entry.value.isAnswered || entry.value.isMarkedForReview)
            <String, Object?>{
              'q': entry.key,
              // A decimal entry is stored as its text; the int paths keep
              // the legacy shape.
              'o':
                  entry.value.numericText ??
                  (entry.value.extraOptions.isEmpty
                      ? entry.value.option
                      : (entry.value.selectedOptions.toList()..sort())),
              // Matrix rows travel beside 'o': they are neither an option
              // index nor numeric text.
              if (entry.value.matrixRows case final matrix?)
                'mx': <String, List<String>>{
                  for (final row in matrix.entries) row.key: row.value,
                },
              'm': entry.value.isMarkedForReview,
            },
      ];

  /// Restores the stored answers, skipping rows outside the paper.
  ///
  /// `o` may be the legacy single int or a list (a multi-correct set); both
  /// rebuild the same [Answer] model.
  Map<int, Answer> decodeAnswers(int questionCount) {
    final restored = <int, Answer>{};
    for (final map in answers) {
      // Import copies stored settings verbatim, so a draft can carry any
      // JSON at all: every field is type-checked and a bad row is skipped
      // instead of throwing inside the resume path (round 35 panel).
      final index = map['q'];
      if (index is! int || index < 0 || index >= questionCount) continue;
      final rawOption = map['o'];
      if (rawOption is String) {
        // A decimal numeric entry, canonical text; the review mark rides
        // along or re-marking after a resume would drop the value (r97).
        restored[index] = map['m'] == true
            ? Answer.markedForReview(numericText: rawOption)
            : Answer.numericText(rawOption);
        continue;
      }
      final rawMatrix = map['mx'];
      if (rawMatrix is Map) {
        final rows = <String, List<String>>{};
        for (final row in rawMatrix.entries) {
          final key = row.key;
          final columns = row.value;
          if (key is! String || columns is! List) continue;
          final keys = <String>[
            for (final column in columns)
              if (column is String && column.isNotEmpty) column,
          ];
          if (keys.isNotEmpty) rows[key] = keys;
        }
        if (rows.isNotEmpty) {
          restored[index] = Answer.matrix(
            rows,
            markedForReview: map['m'] == true,
          );
          continue;
        }
      }
      final options = <int>[];
      if (rawOption is int) {
        if (rawOption < 0) {
          // A numeric answer shares the option field; a negative value is
          // never an option index, so it stays a numeric (r105 panel).
          restored[index] = map['m'] == true
              ? Answer.markedForReview(option: rawOption)
              : Answer.numeric(rawOption);
          continue;
        }
        options.add(rawOption);
      } else if (rawOption is List) {
        for (final item in rawOption) {
          if (item is int && item >= 0) options.add(item);
        }
      }
      final marked = map['m'] == true;
      if (options.isEmpty) {
        if (marked) restored[index] = const Answer.markedForReview();
        continue;
      }
      if (options.length == 1) {
        restored[index] = marked
            ? Answer.markedForReview(option: options.single)
            : Answer.mcq(options.single);
      } else {
        restored[index] = Answer.multi(options, markedForReview: marked);
      }
    }
    return restored;
  }
}

/// Restores the common draft payload into an attempt shell.
///
/// Answers, the clamped cursor and the resumed timer (started, with the
/// stored per-question time and the cursor's question entered) were
/// near-verbatim copies in the OMR and JEE shells - r95 measured ~40 % of the
/// OMR sitting State matching the JEE one. The shell keeps only what is its
/// own: numeric entries and palette reveal on OMR, numeric entries on JEE.
({Map<int, Answer> answers, int index, OmrTimer? timer}) restoreAttemptDraft(
  AttemptDraft draft, {
  required int questionCount,
  DateTime Function()? clock,
}) {
  final answers = draft.decodeAnswers(questionCount);
  final index = draft.index.clamp(
    0,
    questionCount == 0 ? 0 : questionCount - 1,
  );
  final remainingMs = draft.remainingMs;
  if (remainingMs == null) return (answers: answers, index: index, timer: null);
  final timer = resumeTimerFromDraft(draft, clock: clock)..start();
  timer.restoreQuestionTime(<int, Duration>{
    for (final entry in draft.timeSpentMs.entries)
      entry.key: Duration(milliseconds: entry.value),
  });
  timer.enterQuestion(index);
  return (answers: answers, index: index, timer: timer);
}

/// The shared "Resume this attempt?" prompt.
///
/// [prefix] keeps each screen's widget-test keys stable
/// (`omr-draft-resume`, `jee-draft-resume`). Returns null when dismissed.
Future<bool?> showAttemptResumeDialog(
  BuildContext context, {
  required int answered,
  required String prefix,
}) {
  return showDialog<bool>(
    context: context,
    // A barrier tap used to leave the fresh session running over the stored
    // draft: the next answer change overwrote it, so "dismissed" silently
    // became "discard" (r96 panel). The student must choose.
    barrierDismissible: false,
    // The system back button must not dismiss it either: a null answer
    // leaves the stored draft in place while the screen keeps running, and
    // the next edit overwrites it (r98 panel).
    builder: (context) => PopScope(
      canPop: false,
      child: AlertDialog(
        title: const Text('Resume this attempt?'),
        content: Text(
          'An unfinished attempt with $answered answered or marked '
          'question${answered == 1 ? '' : 's'} was found.',
        ),
        actions: [
          TextButton(
            key: ValueKey('$prefix-draft-start-over'),
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Start over'),
          ),
          FilledButton(
            key: ValueKey('$prefix-draft-resume'),
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Resume'),
          ),
        ],
      ),
    ),
  );
}

/// The resume timer rebuilt from a stored draft: the stored remaining time
/// minus the time the attempt spent dead, debited from both the answering
/// clock and the exam window. A kill is never a free pause, and the wall
/// clock alone is never trusted.
///
/// Shared by the OMR and JEE shells (r89 code-structure panel): the two
/// copies of this arithmetic had to be fixed twice.
OmrTimer resumeTimerFromDraft(
  AttemptDraft draft, {
  DateTime Function()? clock,
}) {
  final remainingMs = draft.remainingMs ?? 0;
  final deadMs = draft.deadMs;
  final resumeMs = remainingMs - deadMs;
  final windowMs = draft.windowMs;
  final resumeWindow = windowMs == null ? null : windowMs - deadMs;
  return OmrTimer(
    answeringDuration: Duration(milliseconds: resumeMs < 0 ? 0 : resumeMs),
    windowDuration: resumeWindow == null
        ? null
        : Duration(milliseconds: resumeWindow < 0 ? 0 : resumeWindow),
    clock: clock,
  );
}
