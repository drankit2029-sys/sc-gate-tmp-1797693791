/// Pure-Dart grading engine for the digital OMR (M5a NEET) and CBT (M5b JEE).
///
/// No Flutter imports: this file is unit-testable on the VM and shared by both
/// attempt shells. The engine grades an imported [PaperImport] against an
/// [AnswerSheet] using the official NEET/JEE marking scheme (+4 correct /
/// -1 wrong / 0 unattempted, FEATURE_SET §2 row 4, §3-A6; JEE applies it to
/// Section-B numericals too, research/02 §2.2). Numeric answers reuse
/// [Answer.option] as the entered integer, so there is one grading path.
///
/// Dropped-question rule (02§1.2; FEATURE_SET §3-A6): NTA awards the marks of
/// a dropped question to **every appeared candidate**, whatever they bubbled.
/// The engine therefore awards `marks.correct` to every question that is
/// dropped, including unattempted ones, and reports those separately as
/// [OmrResult.droppedAwarded]. A dropped question is recorded as
/// `correct: true` in [QuestionResult] because marks were awarded for it.
///
/// An all-options-correct question is not the same case: on NEET only those
/// who attempted it get the marks, so an unattempted one scores 0.
library;

import '../../core/attempt/answer.dart';
import '../../core/import/import_values.dart';
import '../../core/import/paper_import.dart';
import '../../core/question/multi_key_scheme.dart';

export '../../core/attempt/answer.dart';

/// What the student did with one question.

/// One answer-sheet entry: an MCQ option (or option set), unanswered, or
/// marked for review.
///
/// "Marked for review" can carry an option (NTA still evaluates a bubbled
/// answer on a marked question) or no option (treated as unattempted).

/// Exact numeric value as hundredths, for two-decimal answer comparison.
///
/// The official JEE Advanced entry rule is at most two decimal places, so
/// hundredths is exact for every legal answer. Anything that is not a finite
/// number is null and never matches.
int? numericHundredths(String text) {
  final value = double.tryParse(text.trim());
  if (value == null || !value.isFinite) return null;
  return (value * 100).round();
}

/// The bubbled state of a paper, keyed by zero-based question index.
class AnswerSheet {
  AnswerSheet([Map<int, Answer> answers = const <int, Answer>{}])
    : answers = Map<int, Answer>.unmodifiable(answers);

  final Map<int, Answer> answers;

  Answer? answerFor(int index) => answers[index];

  int? selectedOption(int index) => answers[index]?.option;

  bool isMarkedForReview(int index) =>
      answers[index]?.isMarkedForReview ?? false;

  /// Questions with a bubbled option (marked-for-review with an option
  /// counts, matching NTA evaluation).
  int get answeredCount => answers.values.where((a) => a.isAnswered).length;

  Iterable<int> get markedForReviewIndexes => answers.entries
      .where((entry) => entry.value.isMarkedForReview)
      .map((entry) => entry.key);

  AnswerSheet withAnswer(int index, Answer answer) {
    final copy = Map<int, Answer>.of(answers);
    copy[index] = answer;
    return AnswerSheet(copy);
  }

  AnswerSheet withoutAnswer(int index) {
    final copy = Map<int, Answer>.of(answers);
    copy.remove(index);
    return AnswerSheet(copy);
  }
}

/// Graded outcome of one question.
class QuestionResult {
  const QuestionResult({
    required this.index,
    required this.correct,
    required this.given,
    required this.expected,
    required this.dropped,
    required this.marks,
    required this.syllabusItemId,
    // Marks.standard.correct, spelled out: a property access is not a
    // constant expression in a default value.
    this.maxMarks = 4,
    this.numeric = false,
    this.subject = '',
    this.timeSpentMs = 0,
    this.partial = 0,
    this.optionTexts = const <String>[],
    this.givenText,
    this.expectedText,
    List<int>? givenKeys,
    List<int>? expectedKeys,
    // ignore: prefer_initializing_formals
  }) : _givenKeys = givenKeys,
       // ignore: prefer_initializing_formals
       _expectedKeys = expectedKeys;

  factory QuestionResult.fromJson(Map<String, Object?> json) {
    return QuestionResult(
      index: asInt(json['index']),
      correct: json['correct'] is bool ? json['correct'] as bool : null,
      given: _asNullableInt(json['given']),
      expected: asInt(json['expected']),
      givenKeys: _asIntList(json['given_keys']),
      expectedKeys: _asIntList(json['expected_keys']),
      givenText: json['given_text'] is String
          ? json['given_text'] as String
          : null,
      expectedText: json['expected_text'] is String
          ? json['expected_text'] as String
          : null,
      dropped: json['dropped'] == true,
      marks: asInt(json['marks']),
      // Older stored results predate per-question schemes: the standard
      // total is the only value they could have used.
      maxMarks: json['max_marks'] is int
          ? json['max_marks'] as int
          : Marks.standard.correct,
      syllabusItemId: json['syllabus_item_id'] is String
          ? json['syllabus_item_id'] as String
          : '',
      // Older stored results predate the flag: an MCQ default is safe for
      // them because numeric entry only exists on JEE papers.
      numeric: json['numeric'] == true,
      // Older stored results predate the subject: empty, not a guess.
      subject: json['subject'] is String ? json['subject'] as String : '',
      // Older results predate per-question time: zero, not a guess.
      timeSpentMs: asInt(json['time_spent_ms']),
      // Older results predate partial credit: zero.
      partial: asInt(json['partial']),
      optionTexts: _asStringList(json['option_texts']),
    );
  }

  final int index;

  /// `true` correct (dropped questions count as correct: marks were
  /// awarded), `false` wrong, `null` unattempted.
  final bool? correct;

  /// Bubbled option (the first one when several were selected), or null when
  /// unattempted. Legacy single-value readers keep working.
  final int? given;

  /// The paper's correct key (the first one for a multi-key question).
  final int expected;

  /// Decimal numeric entry, when the answer was a decimal: [given] and
  /// [expected] are -1/0 placeholders then.
  final String? givenText;
  final String? expectedText;

  /// The full selected set when it has more than one option; null for the
  /// legacy single value (see [givenKeys]).
  final List<int>? _givenKeys;

  /// The full expected set when it has more than one key; null for one.
  final List<int>? _expectedKeys;

  /// Every selected option. Older stored results carry only [given]: it is
  /// then the single-element set.
  List<int> get givenKeys =>
      _givenKeys ?? (given == null ? const <int>[] : <int>[given!]);

  /// Every correct option. Older stored results carry only [expected];
  /// a decimal-key result stores no int key at all, and toJson omits the
  /// empty set - so the round trip must not fabricate `[-1]` (r102).
  List<int> get expectedKeys =>
      _expectedKeys ?? (expectedText != null ? const <int>[] : <int>[expected]);

  /// True when the question was dropped (paper flag or caller's
  /// `droppedIndexes`).
  final bool dropped;

  /// Marks awarded: the scheme total (+4 / +3 / +2 / +1 / -1 / 0), or +4 for
  /// a dropped question.
  final int marks;

  /// The question's maximum (its scheme's correct total): a wrong answer
  /// loses [marks] below this, and a skipped one loses all of it.
  final int maxMarks;

  /// Non-final marks: the positive partial award for a multi-key question
  /// (1-3), or 0. [marks] stays the awarded total (the wrong-option penalty
  /// included), so [OmrResult] sums remain right.
  final int partial;

  final String syllabusItemId;

  /// Numeric (JEE Section B) entry: [given] and [expected] are raw integers,
  /// not 0-based option indexes.
  final bool numeric;

  /// Subject code of the question ('' when the source did not carry one).
  final String subject;

  /// Time spent on this question, in milliseconds (0 when the attempt was
  /// graded without timer data, or for results stored by older builds).
  final int timeSpentMs;

  /// The question's option texts in authored order, so a Vault card made
  /// from a wrong answer keeps the choices it was chosen from. Empty for
  /// results stored by older builds.
  final List<String> optionTexts;

  /// How to name [value] to a student: a 1-based option for MCQs, the raw
  /// integer for numeric questions (stored in the same field).
  String answerLabel(int value) => numeric ? '$value' : 'option ${value + 1}';

  /// [answerLabel] for a whole set, in the stored order.
  String answerLabels(Iterable<int> values) =>
      values.map(answerLabel).join(', ');

  Map<String, Object?> toJson() => <String, Object?>{
    'index': index,
    'correct': correct,
    'given': given,
    // Written only for a real set, so a single-key payload stays identical.
    if (givenKeys.length > 1) 'given_keys': givenKeys,
    'expected': expected,
    if (expectedKeys.length > 1) 'expected_keys': expectedKeys,
    if (givenText != null) 'given_text': givenText,
    if (expectedText != null) 'expected_text': expectedText,
    'dropped': dropped,
    'marks': marks,
    // Legacy payloads stay byte-identical for a standard question.
    if (maxMarks != Marks.standard.correct) 'max_marks': maxMarks,
    // Zero keeps the legacy payload byte-identical; a non-final award is
    // written once the partial scheme exists.
    if (partial != 0) 'partial': partial,
    'syllabus_item_id': syllabusItemId,
    // Empty keeps a pre-subject payload byte-identical.
    if (subject.isNotEmpty) 'subject': subject,
    'numeric': numeric,
    'time_spent_ms': timeSpentMs,
    if (optionTexts.isNotEmpty) 'option_texts': optionTexts,
  };
}

/// Per-syllabus-item rollup; sums reconcile with [OmrResult].
class ChapterBreakdown {
  const ChapterBreakdown({
    required this.syllabusItemId,
    required this.questions,
    required this.correct,
    required this.wrong,
    required this.unattempted,
    required this.dropped,
    required this.marks,
    this.partial = 0,
  });

  factory ChapterBreakdown.fromJson(String id, Map<String, Object?> json) {
    return ChapterBreakdown(
      syllabusItemId: id,
      questions: asInt(json['questions']),
      correct: asInt(json['correct']),
      wrong: asInt(json['wrong']),
      unattempted: asInt(json['unattempted']),
      dropped: asInt(json['dropped']),
      marks: asInt(json['marks']),
      partial: asInt(json['partial']),
    );
  }

  final String syllabusItemId;
  final int questions;

  /// Includes dropped questions (they count as correct).
  final int correct;
  final int wrong;
  final int unattempted;
  final int dropped;
  final int marks;

  /// Positive non-final awards, excluded from [wrong].
  final int partial;

  Map<String, Object?> toJson() => <String, Object?>{
    'questions': questions,
    'correct': correct,
    'wrong': wrong,
    'unattempted': unattempted,
    'dropped': dropped,
    'marks': marks,
    'partial': partial,
  };
}

/// Full grading result for one attempt; persisted as the Attempts
/// `resultsJson` payload.
class OmrResult {
  const OmrResult({
    required this.rawScore,
    required this.maxScore,
    required this.correct,
    required this.wrong,
    required this.unattempted,
    required this.droppedAwarded,
    required this.perQuestion,
    required this.chapterBreakdown,
    this.subjectBreakdown = const <String, ChapterBreakdown>{},
    this.partial = 0,
  });

  factory OmrResult.fromJson(Map<String, Object?> json) {
    final rawQuestions = json['per_question'];
    final rawChapters = json['chapter_breakdown'];

    final questions = <QuestionResult>[];
    if (rawQuestions is List) {
      for (final item in rawQuestions) {
        if (item is Map) {
          questions.add(
            QuestionResult.fromJson(Map<String, Object?>.from(item)),
          );
        }
      }
    }

    final subjects = <String, ChapterBreakdown>{};
    final rawSubjects = json['subject_breakdown'];
    if (rawSubjects is Map) {
      for (final entry in rawSubjects.entries) {
        final key = entry.key;
        final value = entry.value;
        if (key is String && value is Map) {
          subjects[key] = ChapterBreakdown.fromJson(
            key,
            Map<String, Object?>.from(value),
          );
        }
      }
    }

    final chapters = <String, ChapterBreakdown>{};
    if (rawChapters is Map) {
      for (final entry in rawChapters.entries) {
        final key = entry.key;
        final value = entry.value;
        if (key is String && value is Map) {
          chapters[key] = ChapterBreakdown.fromJson(
            key,
            Map<String, Object?>.from(value),
          );
        }
      }
    }

    return OmrResult(
      rawScore: asInt(json['raw_score']),
      maxScore: asInt(json['max_score']),
      correct: asInt(json['correct']),
      wrong: asInt(json['wrong']),
      unattempted: asInt(json['unattempted']),
      droppedAwarded: asInt(json['dropped_awarded']),
      partial: asInt(json['partial']),
      perQuestion: List<QuestionResult>.unmodifiable(questions),
      chapterBreakdown: Map<String, ChapterBreakdown>.unmodifiable(chapters),
      subjectBreakdown: Map<String, ChapterBreakdown>.unmodifiable(subjects),
    );
  }

  final int rawScore;

  /// The sum of every question's effective maximum.
  ///
  /// A dropped question still counts toward the maximum (everyone is awarded
  /// its marks), so a full NEET paper is always 720 and a full JEE Paper-1 is
  /// always 300 - but a paper with per-question schemes (JEE Advanced) sums
  /// those, not questions × +4.
  final int maxScore;

  /// Includes dropped questions (see [droppedAwarded]).
  final int correct;
  final int wrong;

  /// Positive non-final awards (JEE Advanced partial sets): neither correct
  /// nor wrong, and not part of [wrong].
  final int partial;
  final int unattempted;

  /// Questions dropped and awarded `marks.correct` regardless of answer.
  final int droppedAwarded;

  final List<QuestionResult> perQuestion;

  /// Keyed by the paper's `syllabus_item_id`, insertion order (paper order).
  final Map<String, ChapterBreakdown> chapterBreakdown;

  /// Keyed by subject code, same rollup as [chapterBreakdown]: empty for a
  /// paper whose source carried no subjects (an old import or stored result).
  final Map<String, ChapterBreakdown> subjectBreakdown;

  int get totalQuestions => perQuestion.length;

  String get scoreLabel => '$rawScore / $maxScore';

  /// `correct + wrong + unattempted + partial` always equals
  /// [totalQuestions] (a JEE Advanced partial award is in none of the first
  /// three).
  Map<String, Object?> toJson() => <String, Object?>{
    'raw_score': rawScore,
    'max_score': maxScore,
    'correct': correct,
    'wrong': wrong,
    'unattempted': unattempted,
    'dropped_awarded': droppedAwarded,
    'partial': partial,
    'per_question': <Map<String, Object?>>[
      for (final question in perQuestion) question.toJson(),
    ],
    'chapter_breakdown': <String, Map<String, Object?>>{
      for (final entry in chapterBreakdown.entries)
        entry.key: entry.value.toJson(),
    },
    if (subjectBreakdown.isNotEmpty)
      'subject_breakdown': <String, Map<String, Object?>>{
        for (final entry in subjectBreakdown.entries)
          entry.key: entry.value.toJson(),
      },
  };
}

/// Grades [paper] against [sheet].
///
/// A question is dropped when the paper flags it
/// (`dropped_or_multi_correct`) or when its index is in [droppedIndexes].
/// Dropped questions award `paper.marks.correct` to every candidate,
/// including unattempted ones (NEET rule, 02§1.2).
OmrResult grade(
  PaperImport paper,
  AnswerSheet sheet, {
  Set<int> droppedIndexes = const <int>{},
  Map<int, int> timeSpentMs = const <int, int>{},
}) {
  final perQuestion = <QuestionResult>[];
  final chapters = <String, _ChapterAccumulator>{};
  final subjects = <String, _ChapterAccumulator>{};
  var rawScore = 0;
  var correctCount = 0;
  var partialCount = 0;
  var wrongCount = 0;
  var unattemptedCount = 0;
  var droppedAwarded = 0;

  for (var index = 0; index < paper.questions.length; index++) {
    final question = paper.questions[index];
    final answer = sheet.answers[index];
    // The first option keeps the legacy single-value readers working; the
    // full set is what grading compares.
    final given = answer?.option;
    final givenText = answer?.numericText;
    final selected = answer?.selectedOptions ?? const <int>{};
    final givenKeys = selected.toList()..sort();
    final expectedKeys = question.answerKeySet.toList()..sort();
    final expectedText = question.correctKeyText;
    // `dropped_or_multi_correct` is the import format's single flag for
    // "dropped OR multi-correct". When the paper actually carries several
    // keys, the multi-key reading wins: grading it as dropped awarded full
    // marks to everyone and told the review "Dropped" (r89 panel).
    final dropped =
        (question.droppedOrMultiCorrect && question.answerKeys.length <= 1) ||
        droppedIndexes.contains(index);
    // The question's own scheme when it has one (JEE Advanced sections),
    // else the paper's.
    final scheme = question.marks ?? paper.marks;
    // A question whose every option is correct: NTA gives +4 only to those
    // who attempted (NEET), unlike a dropped question (+4 to all appeared).
    final allOptionsCorrect =
        question.options != null &&
        question.options!.length > 1 &&
        question.answerKeys.length == question.options!.length;

    final int marks;
    final bool? correct;
    var partial = 0;
    // A positive non-final award is a partial, not a wrong answer (r94
    // panel): it gets its own bucket in the counts and the chapter rollup.

    if (dropped) {
      marks = scheme.correct;
      correct = true;
      droppedAwarded++;
      correctCount++;
    } else if (givenText != null ||
        (expectedText != null && (given != null || selected.isNotEmpty))) {
      // A decimal numeric answer on either side: compare exact values.
      // Legal entries have at most two decimals (official rule), so
      // hundredths is exact; a non-number never matches.
      final givenValue = givenText != null
          ? numericHundredths(givenText)
          : (given == null ? null : given * 100);
      final expectedValue = expectedText != null
          ? numericHundredths(expectedText)
          : question.correctKey * 100;
      if (givenValue != null && givenValue == expectedValue) {
        marks = scheme.correct;
        correct = true;
        correctCount++;
      } else {
        marks = scheme.wrong;
        correct = false;
        wrongCount++;
      }
    } else if (question.matrixMapping case final matrix?) {
      // Matrix match: the mapping is the key, all rows or nothing (the
      // scheme decides the award). NEET bubbling never produces one; the
      // JEE shell renders the rows.
      final expectedMatrix = <String, List<String>>{
        for (final entry in matrix.entries)
          entry.key: entry.value.toList()..sort(),
      };
      final givenMatrix = answer?.matrixRows ?? const <String, List<String>>{};
      if (givenMatrix.isEmpty) {
        marks = scheme.unattempted;
        correct = null;
        unattemptedCount++;
      } else if (_sameMatrix(givenMatrix, expectedMatrix)) {
        marks = scheme.correct;
        correct = true;
        correctCount++;
      } else {
        marks = scheme.wrong;
        correct = false;
        wrongCount++;
      }
    } else if (selected.isEmpty) {
      marks = scheme.unattempted;
      correct = null;
      unattemptedCount++;
    } else if (paper.examConfig != ExamConfigs.jeeAdvanced &&
        (question.isMultiKey || allOptionsCorrect)) {
      // NEET (and any non-Advanced paper) multi-key rule: +4 when at least
      // one correct option is marked and no wrong option (02§1.2 [N25][N26]);
      // -1 for any wrong option. JEE Advanced keeps its partial scheme.
      final hasWrong = selected.any((k) => !question.answerKeySet.contains(k));
      if (hasWrong) {
        marks = scheme.wrong;
        correct = false;
        wrongCount++;
      } else {
        marks = scheme.correct;
        correct = true;
        correctCount++;
      }
    } else if (question.isMultiKey) {
      // Official JEE Advanced multi-correct scheme: full marks for the exact
      // set, +1..+3 for an incomplete but fully correct subset, the penalty
      // for any wrong option. `correct` still means fully correct; `partial`
      // carries the positive non-final award.
      // The multi-key table is absolute (+4/+3/+2/+1) and the engine's
      // maxScore is questions x marks.correct: only a standard paper keeps
      // an award from exceeding the maximum (the validator admits nothing
      // else - r96 panel).
      assert(scheme.correct == Marks.standard.correct);
      final awarded = gradeMultiKey(
        question.answerKeySet,
        selected,
        // The paper's own penalty: a non-standard scheme must not grade
        // with the 2026 default (r94 panel).
        wrongOptionPenalty: scheme.wrong,
      );
      final fullyCorrect = awarded.outcome == MultiKeyOutcome.allCorrect;
      marks = awarded.marks;
      correct = fullyCorrect;
      partial = fullyCorrect ? 0 : (marks > 0 ? marks : 0);
      if (fullyCorrect) {
        correctCount++;
      } else if (marks > 0) {
        partialCount++;
      } else {
        wrongCount++;
      }
    } else if (_sameKeySet(selected, question.answerKeySet)) {
      marks = scheme.correct;
      correct = true;
      correctCount++;
    } else {
      marks = scheme.wrong;
      correct = false;
      wrongCount++;
    }

    rawScore += marks;
    final matrixGiven = answer?.matrixRows;
    perQuestion.add(
      QuestionResult(
        index: index,
        correct: correct,
        given: given,
        expected: question.correctKey,
        givenKeys: givenKeys,
        expectedKeys: expectedKeys,
        givenText: matrixGiven == null ? givenText : _matrixLabel(matrixGiven),
        expectedText: question.matrixMapping == null
            ? expectedText
            : _matrixLabel(question.matrixMapping!),
        dropped: dropped,
        marks: marks,
        partial: partial,
        syllabusItemId: question.syllabusItemId,
        subject: question.subject ?? '',
        maxMarks: scheme.correct,
        numeric: question.type == PaperQuestionType.numeric,
        timeSpentMs: timeSpentMs[index] ?? 0,
        optionTexts: question.options ?? const <String>[],
      ),
    );

    void bucket(_ChapterAccumulator into) {
      into.questions++;
      into.marks += marks;
      if (dropped) {
        into.dropped++;
        into.correct++;
        // A decimal numeric answer carries no selected options: bucket on
        // whether an answer exists at all, or every JEE Advanced decimal -
        // right or wrong - counted as unattempted in the chapter lines while
        // the totals counted it (r97 panel).
      } else if (selected.isEmpty &&
          givenText == null &&
          (answer?.matrixRows?.isEmpty ?? true)) {
        // A matrix answer carries no selected options and no numeric text -
        // its label is only written into QuestionResult.givenText later - so
        // a wrong matrix used to bucket as unattempted here (r105 panel).
        into.unattempted++;
      } else if (correct == true) {
        into.correct++;
      } else if (partial > 0) {
        into.partial++;
      } else {
        into.wrong++;
      }
    }

    bucket(
      chapters.putIfAbsent(question.syllabusItemId, _ChapterAccumulator.new),
    );
    final subject = question.subject;
    if (subject != null && subject.isNotEmpty) {
      // The same counts per subject: after a full mock the first question is
      // usually "which subject was weakest", and the chapter lines do not
      // answer it (r105 panel).
      bucket(subjects.putIfAbsent(subject, _ChapterAccumulator.new));
    }
  }

  return OmrResult(
    rawScore: rawScore,
    maxScore: paper.questions.fold<int>(
      0,
      (sum, question) => sum + (question.marks ?? paper.marks).correct,
    ),
    correct: correctCount,
    wrong: wrongCount,
    unattempted: unattemptedCount,
    partial: partialCount,
    droppedAwarded: droppedAwarded,
    perQuestion: List<QuestionResult>.unmodifiable(perQuestion),
    chapterBreakdown: Map<String, ChapterBreakdown>.unmodifiable(
      <String, ChapterBreakdown>{
        for (final entry in chapters.entries)
          entry.key: entry.value.toBreakdown(entry.key),
      },
    ),
    subjectBreakdown: Map<String, ChapterBreakdown>.unmodifiable(
      <String, ChapterBreakdown>{
        for (final entry in subjects.entries)
          entry.key: entry.value.toBreakdown(entry.key),
      },
    ),
  );
}

final class _ChapterAccumulator {
  int questions = 0;
  int correct = 0;
  int wrong = 0;
  int partial = 0;
  int unattempted = 0;
  int dropped = 0;
  int marks = 0;

  ChapterBreakdown toBreakdown(String syllabusItemId) => ChapterBreakdown(
    syllabusItemId: syllabusItemId,
    questions: questions,
    correct: correct,
    wrong: wrong,
    unattempted: unattempted,
    dropped: dropped,
    marks: marks,
    partial: partial,
  );
}

/// Exact set equality (all-or-nothing grading).
/// Order-insensitive equality of two row -> columns mappings.
bool _sameMatrix(
  Map<String, List<String>> given,
  Map<String, List<String>> expected,
) {
  if (given.length != expected.length) return false;
  for (final entry in expected.entries) {
    final columns = given[entry.key];
    if (columns == null || columns.length != entry.value.length) return false;
    final sorted = columns.toList()..sort();
    for (var i = 0; i < sorted.length; i++) {
      if (sorted[i] != entry.value[i]) return false;
    }
  }
  return true;
}

/// 'A-1, 2; B-3' for the result view.
String _matrixLabel(Map<String, List<String>> mapping) {
  final rows = mapping.keys.toList()..sort();
  return [
    for (final row in rows)
      '$row-${(mapping[row]!.toList()..sort()).join(',')}',
  ].join('; ');
}

bool _sameKeySet(Set<int> given, Set<int> expected) =>
    given.length == expected.length && given.containsAll(expected);

int? _asNullableInt(Object? value) => value is num ? value.toInt() : null;

/// A stored option/key list; null when the field is absent or not a list.
List<String> _asStringList(Object? value) => value is List
    ? List<String>.unmodifiable(value.whereType<String>())
    : const <String>[];

List<int>? _asIntList(Object? value) {
  if (value is! List) return null;
  return <int>[
    for (final item in value)
      if (item is int) item,
  ];
}
