/// Timed quick test: a short exam-style run with no per-question feedback.
///
/// Ten questions from the local bank, a countdown, free navigation and an
/// auto-submit at zero. The run is persisted as a [TestSessions] row and one
/// [QuestionAttempts] row per question at submit (so the coach can use it),
/// and ends in a reviewed result: score, per-question outcome, the correct
/// answer and the explanation.
///
/// Marking follows the app's OMR engine convention: +4 correct, -1 wrong,
/// 0 skipped. Design follows the same rules as the practice screen (theme
/// roles only, 48 dp controls, colour always paired with an icon and a word).
library;

import 'dart:async';
import 'dart:convert';

import 'package:drift/drift.dart' show Value;
import 'package:material_ui/material_ui.dart';

import '../../core/question/option_order.dart';
import '../../core/question/answer_inputs.dart';
import '../../core/question/question.dart';
import '../../core/question/marking.dart';

import '../../data/db/app_database.dart';

import '../../data/repositories/question_repository.dart';
import '../../data/repositories/study_repository.dart';
import '../common/answer_label.dart';
import '../common/feature_colors.dart';
import '../common/passage_panel.dart';
import '../common/question_diagram.dart';
import '../common/feature_metrics.dart';
import '../common/motion.dart';
import '../common/omr_timer.dart';
import '../common/option_row.dart';
import '../common/statement_grid_input.dart';
import '../omr/multi_key_scheme.dart';
import 'matrix_input.dart';
import 'practice_session.dart';
import 'question_pack_loader.dart';
import 'quick_test_draft.dart';

part 'quick_test_draft_part.dart';
part 'quick_test_widgets.dart';

/// Marks per outcome for NEET and JEE Main questions (the default scheme).
///
/// JEE Advanced questions earn their own format's marks - see
/// [baseMarksFor] - so these are the fallback, not the whole rule.
const int kQuickTestCorrectMarks = 4;
const int kQuickTestWrongMarks = -1;

/// One graded question of a finished run.
final class QuickTestResult {
  const QuickTestResult({
    required this.question,
    required this.submitted,
    required this.grade,
    required this.marks,
    required this.answered,
  });

  final Question question;
  final SubmittedAnswer submitted;
  final QuestionGrade grade;
  final int marks;

  /// Whether the student actually answered.
  ///
  /// The grade can be [QuestionGrade.partiallyCorrect] for an incomplete
  /// ordering or statement grid even though the answer was treated as
  /// skipped (no marks, no attempt row): the results must label it
  /// "skipped", not "partial" (r93 panel).
  final bool answered;
}

/// What an unfinished-draft offer decided.
enum _ResumeOutcome {
  /// Nothing was stored (or it was discarded/expired).
  none,

  /// The draft is back in the session.
  restored,

  /// The dialog was dismissed: the draft stays stored and nothing starts.
  kept,
}

/// Timed short test over the question bank.
class QuickTestScreen extends StatefulWidget {
  const QuickTestScreen({
    super.key,
    required this.questions,
    this.loader,
    this.settings,
    this.questionCount = 10,
    this.duration = const Duration(minutes: 15),
    this.clock = DateTime.now,
    this.sessionSeed = 0,
    this.examFilter,
    this.difficulties,
    this.chapterIds,
  });

  final QuestionRepository questions;
  final QuestionPackLoader? loader;

  /// Optional stamp store so an unchanged pack is not re-upserted on every
  /// mount; null loads every time (tests).
  final SettingsRepository? settings;
  final int questionCount;
  final Duration duration;

  /// Wall clock for the countdown; injectable so tests can advance time.
  final DateTime Function() clock;
  final int sessionSeed;

  /// Exam filter carried from Practice (NEET / JEE_MAIN / JEE_ADV):
  /// a NEET student must not be served JEE Advanced items in a timed test.
  /// Null keeps the mixed-bank behaviour.
  final String? examFilter;

  /// Optional difficulty band from the setup screen (bank values 1-5).
  final Set<int>? difficulties;

  /// Optional chapter filter from the setup screen (sectional tests).
  final Set<String>? chapterIds;

  @override
  State<QuickTestScreen> createState() => _QuickTestScreenState();
}

class _QuickTestScreenState extends State<QuickTestScreen> {

  /// Runs [fn] through [setState]; the draft extension cannot call the
  /// protected member itself.
  void _update(VoidCallback fn) => setState(fn);
  late final QuestionPackLoader _loader;
  final TextEditingController _numeric = TextEditingController();
  final TextEditingController _text = TextEditingController();

  /// Selected option keys per question index (a set: multi-correct
  /// questions can never be fully answered with one key).
  final Map<int, Set<String>> _mcq = <int, Set<String>>{};
  final Map<int, String> _numericAnswers = <int, String>{};
  final Map<int, Map<String, Set<String>>> _matrix = {};

  /// Statement marks and typed text per question index.
  final Map<int, Map<String, bool>> _statements = <int, Map<String, bool>>{};
  final Map<int, String> _textAnswers = <int, String>{};

  /// Time actually spent per question, in ms. The sitting has one countdown,
  /// but each attempt row stores its own elapsed time (analytics and the
  /// mastery fold read it), so the clock accumulates when the index moves.
  final Map<int, int> _questionElapsedMs = <int, int>{};

  /// Parent passage per parent id: a paragraph child is unanswerable alone
  /// (r90 panel - practice resolves it, this screen did not).
  final Map<String, Future<String?>> _passages = <String, Future<String?>>{};

  Future<String?> _passageFor(String parentId) =>
      _passages.putIfAbsent(parentId, () async {
        final row = await widget.questions.getQuestion(parentId);
        return row == null ? null : passageTextFromRow(row);
      });

  /// When the question on screen was reached; null until the session loads.
  DateTime? _questionStartedAt;
  Timer? _ticker;

  List<Question> _session = const <Question>[];
  List<QuickTestResult>? _results;
  String _sessionId = '';
  late DateTime _startedAt;
  int _index = 0;
  Duration _remaining = Duration.zero;

  /// The clock the header listens to.
  ///
  /// The one-second tick used to setState the whole screen, rebuilding the
  /// question card, options and inputs every second for the whole sitting;
  /// the OMR and CBT shells already rebuild only their timer header
  /// (r98 panel).
  final ValueNotifier<Duration> _remainingNotifier = ValueNotifier<Duration>(
    Duration.zero,
  );
  bool _loading = true;
  String? _error;

  /// Whether the skipped-question notice was already shown.
  bool _reportedParseErrors = false;

  /// A stored draft the student chose to keep instead of resuming or
  /// discarding: the body offers both again.
  bool _keptDraft = false;

  @override
  void initState() {
    super.initState();
    _loader =
        widget.loader ??
        QuestionPackLoader(
          repository: widget.questions,
          settings: widget.settings,
        );
    _sessionId = 'quick-${DateTime.now().microsecondsSinceEpoch}';
    _load();
  }

  @override
  void dispose() {
    // Leaving the screen mid-sitting leaves a resumable draft (R3-16).
    unawaited(_saveDraft());
    _ticker?.cancel();
    _numeric.dispose();
    _text.dispose();
    _remainingNotifier.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final result = await _loader.load();
      // R3-16: an unfinished sitting is offered before a fresh sample.
      final resume = await _offerResume();
      if (resume == _ResumeOutcome.restored) return;
      if (resume == _ResumeOutcome.kept) {
        // The draft was kept for the next open, so a fresh run must not
        // start over it (r92 panel): it would overwrite the kept answers on
        // the first change. The body offers Resume or Discard instead.
        if (!mounted) return;
        setState(() {
          _session = const <Question>[];
          _keptDraft = true;
          _loading = false;
          _error = null;
        });
        return;
      }
      _keptDraft = false;
      // A bounded random sample, filtered in SQL (same reason as Practice):
      // decoding the whole bank at a million questions is minutes of jank,
      // and the timed test needs at most questionCount of them. 20 per
      // question with a 400 floor keeps every subject reachable.
      final wanted = widget.questionCount * 20;
      final examTypes = widget.examFilter == null
          ? const <String>{}
          : examQuestionTypeCodes(widget.examFilter!);
      final rows = await widget.questions.sampleQuestions(
        limit: wanted < 400 ? 400 : wanted,
        exams: widget.examFilter == null ? null : <String>{widget.examFilter!},
        // Same per-exam format restriction as Practice.
        types: examTypes.isEmpty ? null : examTypes,
        difficulties: widget.difficulties,
        chapterIds: widget.chapterIds,
      );
      // Only an unreadable-everything bank is an error; one missing pack
      // with a readable one is an honest empty state.
      if (rows.isEmpty &&
          result.packErrors.length >= _loader.assetPaths.length) {
        throw StateError('question packs unavailable');
      }
      final session = selectPracticeQuestions(
        rows,
        count: widget.questionCount,
        seed: widget.sessionSeed,
      );
      if (!mounted) return;
      // Entry-level parse errors used to shrink the bank silently.
      // Only when nothing loaded: with questions to practise, an overlay
      // would cover the controls and the skipped rows are a detail.
      if (rows.isEmpty && result.errors.isNotEmpty && !_reportedParseErrors) {
        _reportedParseErrors = true;
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              '${result.errors.length} question(s) in the bank could not '
              'be read and were skipped.',
            ),
          ),
        );
      }
      setState(() {
        _session = session;
        _index = 0;
        _remaining = widget.duration;
        _remainingNotifier.value = _remaining;
        _loading = false;
        _questionStartedAt = widget.clock();
        _mcq.clear();
        _numericAnswers.clear();
        _matrix.clear();
        _statements.clear();
        _textAnswers.clear();
        _text.clear();
        _questionElapsedMs.clear();
        // The clock starts when the questions are on screen: pack-load time
        // must not be deducted from the student.
        _startedAt = widget.clock().toUtc();
      });
      if (session.isEmpty) return;
      await widget.questions.insertSession(
        TestSessionsCompanion.insert(
          id: _sessionId,
          mode: 'quick_test',
          exam: widget.examFilter ?? 'MIXED',
          configJson: Value(
            '{"count":${session.length},'
            '"durationMin":${widget.duration.inMinutes}}',
          ),
          questionIdsJson: Value(jsonEncode([for (final q in session) q.id])),
          state: const Value('running'),
          createdAt: DateTime.now().toUtc(),
          startedAt: Value(_startedAt),
        ),
      );
      // An untimed sitting (zero duration) runs no ticker at all: the first
      // tick used to compute 0 - elapsed < 0 and auto-submit after one
      // second (r97 panel).
      if (widget.duration > Duration.zero) {
        _ticker = Timer.periodic(const Duration(seconds: 1), (_) {
          if (!mounted || _results != null) return;
          // Derived from wall time, not one second per tick: a throttled or
          // backgrounded isolate would otherwise let the shown time drift
          // behind reality and auto-submit late.
          final next = widget.duration - widget.clock().difference(_startedAt);
          _remaining = next.isNegative ? Duration.zero : next;
          _remainingNotifier.value = _remaining;
          if (_remaining == Duration.zero) _submit(auto: true);
        });
      }
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = 'Could not start the test.';
      });
    }
  }

  Future<void> _confirmSubmit() async {
    final unanswered = _session.length - _answeredCount;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Submit test?'),
        content: Text(
          unanswered == 0
              ? 'All questions are answered.'
              : '$unanswered question${unanswered == 1 ? '' : 's'} '
                    'still unanswered.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: const Text('Keep working'),
          ),
          TextButton(
            key: const ValueKey('quick-test-confirm'),
            onPressed: () => Navigator.of(context).pop(true),
            child: const Text('Submit'),
          ),
        ],
      ),
    );
    if (confirmed == true) await _submit();
  }

  Future<void> _submit({bool auto = false}) async {
    if (_results != null) return;
    _ticker?.cancel();
    _recordClock();
    final results = <QuickTestResult>[];
    var raw = 0;
    for (var i = 0; i < _session.length; i++) {
      final question = _session[i];
      final submitted = _answerFor(i);
      final grade = gradeQuestion(question, submitted);
      final answered = _isAnswered(i);
      // The question's own exam decides the scheme, exactly as in a mock:
      // Advanced numericals carry no negative mark and single MCQs +3.
      final scheme = baseMarksFor(
        question.answer,
        advanced: question.exam == 'JEE_ADV',
      );
      final marks = !answered
          ? 0
          : grade.correct
          ? scheme.correct
          : grade.partiallyCorrect
          // A correct subset of a multi-correct answer is not penalised, and
          // JEE Advanced pays the official subset table for it.
          ? _partialMarks(question, submitted)
          : scheme.wrong;
      raw += marks;
      results.add(
        QuickTestResult(
          question: question,
          submitted: submitted,
          grade: grade,
          marks: marks,
          answered: answered,
        ),
      );
    }
    // The maximum is the sum of each question's own maximum, not +4 each:
    // an Advanced single MCQ is worth 3.
    final maxScore = _session.fold<int>(
      0,
      (sum, question) =>
          sum +
          baseMarksFor(
            question.answer,
            advanced: question.exam == 'JEE_ADV',
          ).correct,
    );
    setState(() => _results = results);
    try {
      await widget.questions.markSessionSubmitted(
        _sessionId,
        scoreRaw: raw.toDouble(),
        scoreMax: maxScore.toDouble(),
        submittedAt: DateTime.now().toUtc(),
      );
    } catch (_) {
      // The results on screen are valid, but the session row stays
      // 'running': say so instead of silently losing the sitting.
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text(
              'The test results could not be saved to your history.',
            ),
          ),
        );
      }
    }
    var unsaved = 0;
    // A half-saved earlier submit already wrote some of these rows.
    Set<String> alreadySaved = const <String>{};
    try {
      alreadySaved = await widget.questions.attemptedQuestionIds(_sessionId);
    } catch (_) {
      // Without the check the worst case is the old double fold.
    }
    final pending = <SubmittedAttempt>[];
    for (var i = 0; i < results.length; i++) {
      // A skipped question is not evidence of a wrong answer: storing it
      // would fold a false failure into topic mastery and streakWrong
      // (r87 panel). Only answered questions reach the coach.
      if (!_isAnswered(i)) continue;
      final result = results[i];
      if (alreadySaved.contains(result.question.id)) continue;
      // The same path as Practice: the attempt is stored AND folded into
      // topic mastery, so timed-test evidence reaches the weak-topic coach.
      pending.add(
        SubmittedAttempt(
          question: result.question,
          submitted: result.submitted,
          grade: result.grade,
          mode: 'quick_test',
          timeSpentMs: _questionElapsedMs[i] ?? 0,
          sessionId: _sessionId,
        ),
      );
    }
    try {
      // ONE transaction for the whole sitting: a per-question loop could
      // leave it half-saved, and each call opened its own transaction
      // (r96 panel). A failure rolls everything back and the draft stays.
      await widget.questions.recordSubmittedAttempts(pending);
    } catch (_) {
      unsaved = pending.length;
    }
    if (unsaved > 0 && mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            '$unsaved answer${unsaved == 1 ? '' : 's'} could not be saved to '
            'your history.',
          ),
        ),
      );
    }
    // Only once every answer reached the bank: the draft is the last copy,
    // so clearing it before the writes lost the sitting on a failure
    // (r94 panel).
    if (unsaved == 0) await _clearDraft();
    if (auto && mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Time up - the test was submitted.')),
      );
    }
  }

  /// Banks the current question's elapsed time; the index keeps its total.
  void _recordClock() {
    final started = _questionStartedAt;
    if (started == null) return;
    final now = widget.clock();
    _questionElapsedMs[_index] =
        (_questionElapsedMs[_index] ?? 0) +
        now.difference(started).inMilliseconds;
    _questionStartedAt = now;
  }

  void _go(int delta) {
    final next = _index + delta;
    if (next < 0 || next >= _session.length) return;
    _recordClock();
    setState(() => _index = next);
    unawaited(_saveDraft());
    // Restore the numeric and text entries for the question being shown;
    // doing this in build would reset the cursor on every keystroke.
    _numeric.text = _numericAnswers[_index] ?? '';
    _text.text = _textAnswers[_index] ?? '';
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('Quick test'),
        actions: [
          if (_results == null && _session.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(right: 8),
              child: ValueListenableBuilder<Duration>(
                valueListenable: _remainingNotifier,
                builder: (_, left, _) =>
                    _TimerLabel(remaining: left, total: widget.duration),
              ),
            ),
        ],
      ),
      body: SafeArea(
        child: AnimatedSwitcher(
          duration: MotionTokens.durationOf(context, MotionTokens.swapIn),
          switchInCurve: MotionTokens.swapInCurve,
          child: _body(),
        ),
      ),
    );
  }

  Widget _body() {
    if (_loading) {
      return const Center(
        key: ValueKey('quick-test-loading'),
        child: CircularProgressIndicator(),
      );
    }
    if (_error != null) {
      return Center(
        key: const ValueKey('quick-test-error'),
        child: Text(_error!, style: Theme.of(context).textTheme.titleMedium),
      );
    }
    if (_keptDraft) {
      return Center(
        key: const ValueKey('quick-test-kept-draft'),
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                'An unfinished test is kept.',
                style: Theme.of(context).textTheme.titleMedium,
                textAlign: TextAlign.center,
              ),
              const SizedBox(height: 8),
              Text(
                'Resume it, or discard it and start a new one.',
                style: Theme.of(context).textTheme.bodyMedium,
                textAlign: TextAlign.center,
              ),
              const SizedBox(height: 16),
              FilledButton(
                key: const ValueKey('quick-kept-resume'),
                onPressed: _resumeKeptDraft,
                child: const Text('Resume it'),
              ),
              const SizedBox(height: 8),
              OutlinedButton(
                key: const ValueKey('quick-kept-discard'),
                onPressed: _discardKeptDraft,
                child: const Text('Discard and start fresh'),
              ),
            ],
          ),
        ),
      );
    }
    if (_session.isEmpty) {
      return Center(
        key: const ValueKey('quick-test-empty'),
        child: Text(
          widget.examFilter == null
              ? 'No questions yet'
              : 'No questions for ${widget.examFilter} yet - clear the exam '
                    'filter or add questions.',
        ),
      );
    }
    final results = _results;
    if (results != null) return _Results(results: results);
    return _questionView();
  }

  /// Question counter, answered count and test progress: the header
  /// half of [_questionView], split out so neither grows past a
  /// screenful (r94 panel).
  Widget _questionHeader() {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return Padding(
      padding: const EdgeInsets.fromLTRB(
        FeatureMetrics.pageHorizontal,
        8,
        FeatureMetrics.pageHorizontal,
        0,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  'Question ${_index + 1} of ${_session.length}',
                  style: theme.textTheme.labelLarge,
                ),
              ),
              Text(
                '$_answeredCount answered',
                style: theme.textTheme.labelMedium?.copyWith(
                  color: scheme.onSurfaceVariant,
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          ClipRRect(
            borderRadius: BorderRadius.circular(4),
            child: LinearProgressIndicator(
              value: (_index + 1) / _session.length,
              minHeight: 6,
              semanticsLabel: 'Test progress',
              semanticsValue: '${_index + 1}',
            ),
          ),
        ],
      ),
    );
  }

  Widget _questionView() {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final question = _current;
    final selected = _mcq[_index] ?? const <String>{};
    return Column(
      key: ValueKey('quick-test-question-${question.id}'),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _questionHeader(),
        Expanded(
          child: SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(
              FeatureMetrics.pageHorizontal,
              12,
              FeatureMetrics.pageHorizontal,
              12,
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (question.parentId != null)
                  FutureBuilder<String?>(
                    future: _passageFor(question.parentId!),
                    builder: (context, snapshot) {
                      final passage = snapshot.data;
                      if (passage == null) return const SizedBox.shrink();
                      return PassagePanel(
                        passage: passage,
                        panelKey: const ValueKey('quick-test-passage'),
                      );
                    },
                  ),
                Text(
                  question.stem,
                  key: const ValueKey('quick-test-stem'),
                  style: theme.textTheme.titleMedium,
                ),
                const SizedBox(height: 16),
                if (question.imageAsset != null) ...[
                  QuestionDiagram(
                    asset: question.imageAsset!,
                    caption: question.imageCaption,
                    alt: question.imageAlt,
                    imageKey: const ValueKey('quick-test-diagram'),
                  ),
                  const SizedBox(height: 12),
                ],
                if (question.answer is OptionAnswer)
                  for (final display in displayOptions(question))
                    Padding(
                      padding: const EdgeInsets.only(bottom: 8),
                      child: _ChoiceTile(
                        option: display.option,
                        label: display.label,
                        selected: selected.contains(display.option.key),
                        onTap: () {
                          setState(() {
                            final current = _mcq.putIfAbsent(
                              _index,
                              () => <String>{},
                            );
                            if (question.type == QuestionType.mcqMulti) {
                              if (!current.remove(display.option.key)) {
                                current.add(display.option.key);
                              }
                            } else {
                              // Single-correct: a second tap replaces, never
                              // accumulates (it graded {A,B} as wrong).
                              current
                                ..clear()
                                ..add(display.option.key);
                            }
                            if (current.isEmpty) _mcq.remove(_index);
                          });
                          unawaited(_saveDraft());
                        },
                      ),
                    )
                else if (question.answer is OrderedAnswer)
                  for (final option in question.options)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 8),
                      child: _ChoiceTile(
                        option: option,
                        // Placed items show their rank.
                        label: selected.contains(option.key)
                            ? '${selected.toList().indexOf(option.key) + 1}'
                            : option.key,
                        selected: selected.contains(option.key),
                        onTap: () {
                          setState(() {
                            final current = _mcq.putIfAbsent(
                              _index,
                              () => <String>{},
                            );
                            if (!current.remove(option.key)) {
                              current.add(option.key);
                            }
                            if (current.isEmpty) _mcq.remove(_index);
                          });
                          unawaited(_saveDraft());
                        },
                      ),
                    )
                else if (question.answer is NumericAnswer)
                  TextField(
                    key: const ValueKey('quick-test-numeric'),
                    controller: _numeric,
                    keyboardType: const TextInputType.numberWithOptions(
                      decimal: true,
                      signed: true,
                    ),
                    decoration: const InputDecoration(
                      labelText: 'Your answer',
                      border: OutlineInputBorder(),
                    ),
                    onChanged: (value) {
                      setState(() => _numericAnswers[_index] = value);
                      unawaited(_saveDraft());
                    },
                  )
                else if (question.answer is MatrixAnswer)
                  MatrixInput(
                    key: const ValueKey('quick-test-matrix'),
                    question: question,
                    selected: _matrix[_index] ?? const {},
                    checked: _results != null,
                    onToggle: (row, col) {
                      setState(() {
                        final rows = _matrix.putIfAbsent(_index, () => {});
                        final cols = rows.putIfAbsent(row, () => <String>{});
                        if (!cols.remove(col)) cols.add(col);
                      });
                      unawaited(_saveDraft());
                    },
                  )
                else if (question.answer is StatementGridAnswer)
                  StatementGridInput(
                    question: question,
                    keyPrefix: 'quick-test',
                    marks: _statements[_index] ?? const <String, bool>{},
                    onMark: (key, mark) {
                      setState(() {
                        final marks = _statements.putIfAbsent(
                          _index,
                          () => <String, bool>{},
                        );
                        marks[key] = mark;
                      });
                      unawaited(_saveDraft());
                    },
                  )
                else if (question.answer is TextAnswer)
                  TextField(
                    key: const ValueKey('quick-test-text'),
                    controller: _text,
                    keyboardType: TextInputType.text,
                    textInputAction: TextInputAction.done,
                    decoration: const InputDecoration(
                      labelText: 'Your answer',
                      hintText: 'Type your answer',
                      border: OutlineInputBorder(),
                    ),
                    onChanged: (value) {
                      setState(() => _textAnswers[_index] = value);
                      unawaited(_saveDraft());
                    },
                  )
                else
                  Text(
                    'This type cannot be answered here; it is skipped and its '
                    'key appears in the results.',
                    style: theme.textTheme.bodyMedium?.copyWith(
                      color: scheme.onSurfaceVariant,
                    ),
                  ),
              ],
            ),
          ),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(
            FeatureMetrics.pageHorizontal,
            8,
            FeatureMetrics.pageHorizontal,
            16,
          ),
          child: Row(
            children: [
              Expanded(
                child: OutlinedButton(
                  key: const ValueKey('quick-test-prev'),
                  onPressed: _index == 0 ? null : () => _go(-1),
                  style: OutlinedButton.styleFrom(
                    minimumSize: const Size.fromHeight(
                      FeatureMetrics.controlHeight,
                    ),
                  ),
                  child: const Text('Previous'),
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: _isLast
                    ? FilledButton(
                        key: const ValueKey('quick-test-submit'),
                        onPressed: _confirmSubmit,
                        style: FilledButton.styleFrom(
                          minimumSize: const Size.fromHeight(
                            FeatureMetrics.controlHeight,
                          ),
                        ),
                        child: const Text('Submit test'),
                      )
                    : FilledButton(
                        key: const ValueKey('quick-test-next'),
                        onPressed: () => _go(1),
                        style: FilledButton.styleFrom(
                          minimumSize: const Size.fromHeight(
                            FeatureMetrics.controlHeight,
                          ),
                        ),
                        child: const Text('Next'),
                      ),
              ),
            ],
          ),
        ),
      ],
    );
  }
}
