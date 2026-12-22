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
import '../common/semantics_text.dart';
import '../common/motion.dart';
import '../common/omr_timer.dart';
import '../common/option_row.dart';
import '../common/statement_grid_input.dart';
import '../../core/question/multi_key_scheme.dart';
import '../common/matrix_input.dart';
import 'practice_session.dart';
import 'question_pack_loader.dart';
import 'quick_test_draft.dart';

part 'quick_test_draft_part.dart';
part 'quick_test_question_view.dart';
part 'quick_test_submit_part.dart';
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
  /// Nothing was stored (or it was discarded/unreadable).
  none,

  /// The draft is back in the session.
  restored,

  /// The stored sitting had expired: its answers were graded and shown
  /// instead of being deleted (the open sitting would have auto-submitted).
  graded,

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
    this.onAddMistake,
  });

  final QuestionRepository questions;
  final QuestionPackLoader? loader;

  /// Files one wrong result as a Vault card; null hides the action (tests).
  /// A timed test used to be the one surface whose mistakes never entered
  /// the FSRS queue (r104 panel).
  final Future<void> Function(Question question)? onAddMistake;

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

  /// Whether the last draft read found an expired sitting and graded it.
  bool _gradedExpiredDraft = false;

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
      if (resume == _ResumeOutcome.restored ||
          resume == _ResumeOutcome.graded) {
        return;
      }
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
      await widget.questions.startSession(
        id: _sessionId,
        mode: 'quick_test',
        exam: widget.examFilter ?? 'MIXED',
        configJson:
            '{"count":${session.length},'
            '"durationMin":${widget.duration.inMinutes}}',
        questionIdsJson: jsonEncode([for (final q in session) q.id]),
        createdAt: DateTime.now().toUtc(),
        startedAt: _startedAt,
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

  /// Files every wrong, answered result as a Vault card (the repository
  /// de-dupes by front, so a repeat sitting adds nothing twice).
  Future<void> _addMistakes(List<QuickTestResult> results) async {
    final add = widget.onAddMistake;
    if (add == null) return;
    var filed = 0;
    for (final result in results) {
      if (!result.answered || result.grade.correct) continue;
      await add(result.question);
      filed++;
    }
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          filed == 0
              ? 'No wrong answers to add.'
              : '$filed wrong answer${filed == 1 ? '' : 's'} added to the '
                    'Vault.',
        ),
      ),
    );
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
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(_error!, style: Theme.of(context).textTheme.titleMedium),
            const SizedBox(height: 12),
            // A dead end before: the only way out was leaving the screen
            // (r105 panel).
            FilledButton(
              key: const ValueKey('quick-test-retry'),
              onPressed: _load,
              child: const Text('Retry'),
            ),
          ],
        ),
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
      // Name the filters that are actually set: the old copy blamed the
      // exam filter even when the emptiness came from chapters or
      // difficulty (r105 panel).
      final filters = <String>[
        if (widget.examFilter != null) widget.examFilter!,
        if (widget.chapterIds?.isNotEmpty ?? false) 'the chosen chapters',
        if (widget.difficulties?.isNotEmpty ?? false) 'the chosen difficulty',
      ];
      return Center(
        key: const ValueKey('quick-test-empty'),
        child: Text(
          filters.isEmpty
              ? 'No questions yet - add a question pack in Practice.'
              : 'No questions for ${filters.join(', ')} yet - change the '
                    'filters on the setup screen.',
        ),
      );
    }
    final results = _results;
    if (results != null) {
      return _Results(
        results: results,
        onAddMistakes: widget.onAddMistake == null
            ? null
            : () => _addMistakes(results),
      );
    }
    return _questionView();
  }
}
