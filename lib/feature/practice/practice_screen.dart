/// Topic-mixed practice over the local question bank.
///
/// The first question-bank surface (v3): plays a short run of bank questions,
/// grades each answer with the pure-Dart core, records one
/// [QuestionAttempts] row per checked question (feeding targeted practice and
/// the coach later), and ends with an honest tally.
///
/// Design notes (skills applied: hallmark floor, Material 3 guidelines):
/// every colour comes from the theme's colour roles - no literals; the
/// correct/wrong states pair colour with an icon and a word, never colour
/// alone; every control is at least [FeatureMetrics.controlHeight] tall; the
/// screen has one primary action (check, then next) and no invented metrics -
/// the progress counter and the tally are real counts of this run.
library;

import 'dart:async';

import 'package:file_picker/file_picker.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/mock/mock_paper_builder.dart'
    show jeeMainPattern, neetPattern;
import '../../core/question/mastery.dart';
import '../../core/question/option_order.dart';
import '../../core/question/answer_inputs.dart';
import '../../core/question/question.dart';
import 'concept_clearing_screen.dart';
import '../../data/db/app_database.dart';
import '../../data/repositories/question_repository.dart';
import '../../data/repositories/study_repository.dart';
import '../syllabus/syllabus_seed_loader.dart';
import '../common/feature_chip.dart';
import '../common/answer_label.dart';
import '../common/feature_metrics.dart';
import '../common/semantics_text.dart';
import '../common/page_width.dart';
import '../common/passage_panel.dart';
import '../common/question_diagram.dart';
import '../common/statement_grid_input.dart';
import '../common/option_row.dart';
import '../common/motion.dart';
import '../common/matrix_input.dart';
import 'practice_session.dart';
import 'question_pack_loader.dart';
import 'quick_test_setup_screen.dart';

part 'practice_filters.dart';
part 'practice_question_view.dart';
part 'practice_screen_widgets.dart';

/// Practice run over the question bank.
class PracticeScreen extends StatefulWidget {
  const PracticeScreen({
    super.key,
    required this.questions,
    this.loader,
    this.settings,
    this.onAddToVault,
    this.sessionSize = 20,
    this.sessionSeed = 0,
    this.initialChapter,
    this.initialChapterTitle,
    this.initialTopic,
    this.seedLoader = loadSyllabusSeed,
  });

  final QuestionRepository questions;

  /// Called with a question the student answered wrong, so the caller can
  /// file it in the Vault (closing the practice -> spaced review loop);
  /// null hides the action.
  final Future<void> Function(Question question)? onAddToVault;

  /// Pack loader; tests inject one over a fake bundle. Defaults to the
  /// bundled seed pack on [rootBundle].
  final QuestionPackLoader? loader;

  /// Optional stamp store so an unchanged pack is not re-upserted on every
  /// mount; null loads every time (tests).
  final SettingsRepository? settings;

  final int sessionSize;
  final int sessionSeed;

  /// A chapter to start filtered to (opened from its lesson); null draws
  /// from every chapter. The chip stays dismissible.
  final String? initialChapter;
  final String? initialChapterTitle;

  /// A topic inside [initialChapter] to start filtered to; null keeps every
  /// topic. Ignored without a chapter, since a topic belongs to one chapter.
  final String? initialTopic;

  /// Resolves chapter ids to their syllabus titles for the meta row (a raw
  /// id like "bio-23-principles-of-inheritance-and-variation" is not UI).
  final SyllabusSeedLoader seedLoader;

  @override
  State<PracticeScreen> createState() => _PracticeScreenState();
}

class _PracticeScreenState extends State<PracticeScreen>
    with WidgetsBindingObserver {
  /// Runs [fn] through [setState].
  ///
  /// The filter extension lives in a part of this library; an extension is
  /// not a [State] subclass, so it cannot call the protected member itself.
  void _update(VoidCallback fn) => setState(fn);

  static String _examLabel(String exam) => switch (exam) {
    'NEET' => 'NEET',
    'JEE_MAIN' => 'JEE Main',
    'JEE_ADV' => 'JEE Advanced',
    _ => exam,
  };

  /// Paper-average seconds per question for the selected exam, derived from
  /// the official mock patterns (duration / questions). JEE Advanced's
  /// pattern changes every year, so it gets no pace claim.
  static Duration? _paceForExam(String? exam) {
    final pattern = switch (exam) {
      'NEET' => neetPattern,
      'JEE_MAIN' => jeeMainPattern,
      _ => null,
    };
    if (pattern == null) return null;
    final questions = pattern.sections.fold<int>(
      0,
      (sum, section) => sum + section.count,
    );
    if (questions == 0) return null;
    return Duration(seconds: (pattern.duration.inSeconds / questions).round());
  }

  late final QuestionPackLoader _loader;
  late final TextEditingController _numeric;
  late final TextEditingController _text;
  final Set<String> _selected = <String>{};
  final Map<String, Set<String>> _matrix = <String, Set<String>>{};

  /// Statement option key -> true/false mark for the current question.
  final Map<String, bool> _statementMarks = <String, bool>{};
  Map<String, String> _chapterTitles = const <String, String>{};
  final Stopwatch _stopwatch = Stopwatch();

  List<Question> _session = const <Question>[];
  List<QuestionRow> _allRows = const <QuestionRow>[];
  List<String> _subjects = const <String>[];
  Map<String, MasteryState> _mastery = const <String, MasteryState>{};
  bool _weakOnly = false;
  List<_AnsweredEntry> _answered = const <_AnsweredEntry>[];
  String? _subjectFilter;

  /// Chapter filter from a lesson; null means every chapter.
  String? _chapterFilter;
  String? _chapterTitle;

  /// Topic filter inside [_chapterFilter]; null means every topic of the
  /// chapter.
  String? _topicFilter;

  /// Single-exam filter (NEET / JEE_MAIN / JEE_ADV); null draws from every
  /// exam. NEET, JEE Main and JEE Advanced are prepared differently, so the
  /// student picks the exam they sit instead of getting a mixed run.
  String? _examFilter;

  /// Multi-select type and difficulty constraints; empty means no limit.
  Set<QuestionType> _typeFilter = <QuestionType>{};
  Set<int> _difficultyFilter = <int>{};

  /// Parent passage text by parent question id, fetched once per session:
  /// a paragraph child question stores only its parentId.
  final Map<String, Future<String?>> _passages = <String, Future<String?>>{};

  Future<String?> _passageFor(String parentId) =>
      _passages.putIfAbsent(parentId, () async {
        final row = await widget.questions.getQuestion(parentId);
        return row == null ? null : passageTextFromRow(row);
      });

  /// The D5 shortcut chip is on when the difficulty filter is exactly {5}.
  bool get _hardestOnly =>
      _difficultyFilter.length == 1 && _difficultyFilter.contains(5);

  /// Run counter folded into the selection seed: -1 so the first run uses the
  /// widget's seed unchanged, and every later run (again, filter change)
  /// reshuffles instead of replaying the identical set (round 37 panel).
  int _run = -1;
  PracticeTally _tally = const PracticeTally(
    attempted: 0,
    correct: 0,
    partiallyCorrect: 0,
  );
  int _index = 0;
  bool _loading = true;
  bool _finished = false;
  bool _checked = false;
  String? _error;
  QuestionGrade? _grade;

  /// Whether the app going to the background stopped the stopwatch, so
  /// resume restarts exactly what was running.
  bool _stopwatchPausedByLifecycle = false;

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      if (_stopwatchPausedByLifecycle) {
        _stopwatch.start();
        _stopwatchPausedByLifecycle = false;
      }
      return;
    }
    // Background time is not practice time: left running it inflates
    // timeSpentMs, the stored attempt time and the summary pace (r101 panel).
    if (_stopwatch.isRunning) {
      _stopwatch.stop();
      _stopwatchPausedByLifecycle = true;
    }
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _chapterFilter = widget.initialChapter;
    _chapterTitle = widget.initialChapterTitle;
    // A topic only means something inside its chapter.
    _topicFilter = widget.initialChapter == null ? null : widget.initialTopic;
    _loader =
        widget.loader ??
        QuestionPackLoader(
          repository: widget.questions,
          settings: widget.settings,
        );
    _numeric = TextEditingController();
    _text = TextEditingController();
    _load();
    _loadChapterTitles();
  }

  Future<void> _loadChapterTitles() async {
    try {
      final seed = await widget.seedLoader();
      if (!mounted) return;
      setState(() {
        _chapterTitles = <String, String>{
          for (final item in seed.items) item.id: item.title,
        };
      });
    } catch (_) {
      // Titles are best-effort; the meta row falls back to the raw id.
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _numeric.dispose();
    _text.dispose();
    super.dispose();
  }

  void _openQuickTest() {
    Navigator.of(context).push<void>(
      MaterialPageRoute<void>(
        builder: (context) => QuickTestSetupScreen(
          // The quick test files its mistakes into the same Vault queue as
          // practice itself (r104 panel).
          onAddMistake: widget.onAddToVault,
          questions: widget.questions,
          loader: widget.loader,
          settings: widget.settings,
          examFilter: _examFilter,
        ),
      ),
    );
  }

  /// Imports question packs the student picked from storage.
  ///
  /// The bundled bank stays untouched: packs are additive and remembered
  /// by the loader, so the next reconciliation keeps them. This is how a
  /// bank larger than the APK reaches the app: the full ~2M-question bank
  /// arrives as per-chapter packs (tool/split_pack_by_chapter.py) and is
  /// imported in as many picks as the student wants to make.
  Future<void> _importPack() async {
    final List<PlatformFile> picked;
    try {
      picked = await FilePicker.pickFiles(
        type: FileType.custom,
        allowedExtensions: const <String>['json'],
        dialogTitle: 'Choose question pack(s)',
      );
    } catch (error) {
      // A missing platform channel must say so, not crash the tap.
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Could not open the file picker: $error')),
        );
      }
      return;
    }
    if (picked.isEmpty || !mounted) return;
    setState(() => _loading = true);
    var inserted = 0;
    var skipped = 0;
    var imported = 0;
    String? firstFailure;
    for (final file in picked) {
      if (!mounted) return;
      final outcome = await _importOnePack(file);
      final error = outcome.error;
      if (error == null) {
        inserted += outcome.insertedCount;
        skipped += outcome.skippedCount;
        imported++;
      } else {
        firstFailure ??= '${file.name}: $error';
      }
    }
    if (!mounted) return;
    final message = imported == 0
        ? 'Import failed: ${firstFailure ?? 'nothing was imported.'}'
        : 'Imported $inserted question(s) from $imported pack(s)'
              '${skipped == 0 ? '' : ', skipped $skipped'}'
              '${firstFailure == null ? '' : '; also $firstFailure'}.';
    ScaffoldMessenger.of(context)
        .showSnackBar(SnackBar(content: Text(message)));
    await _load();
  }

  /// Imports one picked pack; never throws (the caller loops over picks).
  Future<({int insertedCount, int skippedCount, String? error})> _importOnePack(
    PlatformFile file,
  ) async {
    // XFile reads work on every platform (path, blob or data URI).
    final xFile = file.xFile;
    final int length;
    try {
      length = await xFile.length();
    } catch (error) {
      return (
        insertedCount: 0,
        skippedCount: 0,
        error: 'Could not read it: $error',
      );
    }
    if (length > QuestionPackLoader.maxFilePackBytes) {
      return (
        insertedCount: 0,
        skippedCount: 0,
        error:
            'pack is larger than '
            '${QuestionPackLoader.maxFilePackBytes ~/ (1024 * 1024)} MB. '
            'Split a large bank into per-chapter packs with '
            'tool/split_pack_by_chapter.py and import those instead.',
      );
    }
    final String raw;
    try {
      raw = await xFile.readAsString();
    } catch (error) {
      return (
        insertedCount: 0,
        skippedCount: 0,
        error: 'Could not read it: $error',
      );
    }
    try {
      final result = await _loader.loadFile(packId: file.name, raw: raw);
      if (result.packErrors.isNotEmpty) {
        return (
          insertedCount: 0,
          skippedCount: 0,
          error: result.packErrors.values.first,
        );
      }
      return (
        insertedCount: result.inserted,
        skippedCount: result.errors.length,
        error: null,
      );
    } catch (error) {
      return (insertedCount: 0, skippedCount: 0, error: '$error');
    }
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
      // A stale pack warning must not outlive the load that replaces it.
      _loadWarning = null;
      // A new session may point at different passages.
      _passages.clear();
    });
    try {
      final result = await _loader.load();
      // A bounded random sample, filtered in SQL: the bank is designed to
      // reach a million questions, and loading (then decoding) all of them
      // to keep 20 was the memory and jank hot spot. The subject chips come
      // from a DISTINCT query, so no subject becomes unreachable.
      final subjects = await widget.questions.bankSubjects();
      final mastery = await widget.questions.masteryByTopic();
      final rows = await _sampleRows(mastery);
      // Only an unreadable-everything bank is an error; one missing pack
      // with a readable one is an honest empty state.
      if (rows.isEmpty &&
          _subjectFilter == null &&
          _examFilter == null &&
          _typeFilter.isEmpty &&
          _difficultyFilter.isEmpty &&
          !_weakOnly &&
          result.packErrors.length >= _loader.assetPaths.length) {
        throw StateError('question packs unavailable');
      }
      if (!mounted) return;
      // A pending filter reload must not land on top of this fresh load.
      _sampleGeneration++;
      setState(() {
        _allRows = rows;
        _subjects = subjects;
        _mastery = mastery;
        _loading = false;
        _restartSession();
      });
      // A pack that failed to read while another loaded used to be silent:
      // a missing 31k-row pack left a tiny bank with no notice (r105 panel).
      // An app-bar warning, not a SnackBar: the SnackBar sat exactly over the
      // Check button and swallowed its taps.
      _loadWarning = result.packErrors.isEmpty ? null : result.packErrors;
      // Entry-level parse errors used to shrink the bank silently: say once
      // that some questions were skipped (r93 panel).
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
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = 'Could not load the question bank.';
      });
    }
  }

  /// Questions kept per sample. The session picks 20; the rest give the
  /// weak/subject filters something to choose from without loading the bank.
  static const int _sampleSize = 400;

  /// Whether the skipped-question notice was already shown: the loader runs
  /// again on every filter change.
  bool _reportedParseErrors = false;

  /// Packs that could not be read in the last load, shown as an app-bar
  /// warning with their paths (null when everything loaded).
  Map<String, String>? _loadWarning;

  /// The SQL sample for the current filters: subject and weak chapters are
  /// applied in the query, so only [_sampleSize] rows are ever read.
  Future<List<QuestionRow>> _sampleRows(Map<String, MasteryState> mastery) {
    Set<String>? weakChapters;
    if (_weakOnly) {
      weakChapters = {
        for (final entry in mastery.entries)
          if (entry.value.isWeak) entry.key,
      };
      if (weakChapters.isEmpty) return Future.value(const <QuestionRow>[]);
    }
    return widget.questions.sampleQuestions(
      limit: _sampleSize,
      subject: _subjectFilter,
      // Both filters can be active: intersecting keeps "weak" meaningful
      // inside a chapter instead of being silently ignored (r89 panel).
      chapterIds: _chapterFilter != null && weakChapters != null
          ? weakChapters.intersection(<String>{_chapterFilter!})
          : _chapterFilter != null
          ? <String>{_chapterFilter!}
          : weakChapters,
      exams: _examFilter == null ? null : {_examFilter!},
      // The chosen topic is part of the SQL sample: pruning it against a
      // random window silently dropped it before (r93 panel).
      topicIds: _topicFilter == null ? null : {_topicFilter!},
      // An exam only asks its own formats (NEET is all MCQ): without this
      // a NEET run drew numeric and matrix items the exam never uses
      // (r93 panel). An explicit type choice still wins.
      types: _typeFilter.isEmpty
          ? (_examFilter == null || examQuestionTypeCodes(_examFilter!).isEmpty
                ? null
                : examQuestionTypeCodes(_examFilter!))
          : {for (final type in _typeFilter) type.code},
      difficulties: _difficultyFilter.isEmpty ? null : _difficultyFilter,
    );
  }

  /// Re-samples after a filter change and rebuilds the run.
  /// Only the newest sample may land.
  ///
  /// Two fast filter changes can resolve out of order, leaving [_allRows]
  /// (and the restarted session) from the older chip state while the chips
  /// show the newer one (r95 panel).
  int _sampleGeneration = 0;

  Future<void> _reloadSample() async {
    final generation = ++_sampleGeneration;
    final List<QuestionRow> rows;
    try {
      rows = await _sampleRows(_mastery);
    } catch (_) {
      // The old sample stays under the new chips; say why instead of
      // leaving an unhandled async error (r101 panel).
      if (!mounted || generation != _sampleGeneration) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Could not load questions for these filters.'),
        ),
      );
      return;
    }
    // The distinct topic list of the selected chapter: the sample alone
    // cannot promise every topic is selectable.
    final chapter = _chapterFilter;
    List<String>? topics;
    if (chapter != null) {
      try {
        topics = await widget.questions.bankTopics(chapter);
      } catch (_) {
        // The sample-derived list still offers what is loaded.
      }
    }
    if (!mounted || generation != _sampleGeneration) return;
    setState(() {
      _allRows = rows;
      if (chapter != null && topics != null) {
        _chapterTopicsCache = (chapter: chapter, topics: topics);
      }
      _restartSession();
    });
  }

  /// Chapter -> its distinct topic ids from the last [bankTopics] read.
  ({String chapter, List<String> topics})? _chapterTopicsCache;

  /// The topics the selected chapter serves, sorted so the chip row is
  /// stable. Empty without a chapter.
  ///
  /// The sample's topics are merged with the distinct SQL list: the bounded
  /// sample alone left a chapter's rarer topics unselectable (r95 panel).
  List<String> get _chapterTopics {
    final chapter = _chapterFilter;
    if (chapter == null) return const <String>[];
    final cached = _chapterTopicsCache;
    final topics = <String>{
      for (final row in _allRows)
        if (row.chapterId == chapter && row.topicId != null) row.topicId!,
      if (cached != null && cached.chapter == chapter) ...cached.topics,
    };
    return topics.toList()..sort();
  }

  /// The sampled rows after the topic filter. Chapter, weak, exam, type and
  /// difficulty are applied in SQL; the topic narrows that same set here, so
  /// every filter composes with AND instead of one replacing another.
  List<QuestionRow> get _sessionRows {
    final topic = _topicFilter;
    if (topic == null) return _allRows;
    return <QuestionRow>[
      for (final row in _allRows)
        if (row.topicId == topic) row,
    ];
  }

  /// Rebuilds the run from the loaded sample.
  void _restartSession() {
    final rows = _sessionRows;
    _run++;
    _session = selectPracticeQuestions(
      rows,
      count: widget.sessionSize,
      seed: widget.sessionSeed + _run,
    );
    _index = 0;
    _finished = false;
    _checked = false;
    _addedToVault = false;
    _grade = null;
    _selected.clear();
    _matrix.clear();
    _numeric.clear();
    _text.clear();
    _statementMarks.clear();
    _answered = const <_AnsweredEntry>[];
    _tally = const PracticeTally(attempted: 0, correct: 0, partiallyCorrect: 0);
    if (_session.isNotEmpty) {
      _stopwatch
        ..reset()
        ..start();
    } else {
      _stopwatch
        ..reset()
        ..stop();
    }
  }

  Future<void> _check() async {
    // Two taps in one frame used to grade and record the same attempt twice
    // (the disabled button only exists after the rebuild) - r106 critic.
    if (_checked) return;
    final question = _current;
    final submitted = buildSubmittedAnswer(question, _inputs);
    if (submitted == null) return;
    final grade = gradeQuestion(question, submitted);
    _stopwatch.stop();
    setState(() {
      _grade = grade;
      _checked = true;
      _tally = _tally.plus(grade);
      _answered = [
        ..._answered,
        _AnsweredEntry(question, grade, _stopwatch.elapsedMilliseconds),
      ];
    });
    // One canonical mastery key everywhere: the syllabus chapter. Free-text
    // topic slugs fragmented mastery into hundreds of buckets nothing reads.
    final topicKey = question.chapterId;
    try {
      final next = await widget.questions.recordSubmittedAttempt(
        question: question,
        submitted: submitted,
        grade: grade,
        mode: 'practice',
        timeSpentMs: _stopwatch.elapsedMilliseconds,
      );
      if (mounted) setState(() => _mastery = {..._mastery, topicKey: next});
    } catch (_) {
      // The verdict on screen is valid, but it did not reach the history:
      // say so instead of pretending it was saved (round 37 panel).
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text(
            'This answer could not be saved to your practice history.',
          ),
        ),
      );
    }
  }

  bool _addingToVault = false;

  /// Whether the current question was already filed: a second tap would
  /// duplicate the Vault card and its review load (r94 panel).
  bool _addedToVault = false;

  /// Files the current (wrong) question in the Vault through the caller.
  Future<void> _addToVault() async {
    final question = _current;
    setState(() => _addingToVault = true);
    try {
      await widget.onAddToVault!(question);
      if (!mounted) return;
      // The user may have moved on while the write ran (Next resets the
      // flag): only the question that was filed keeps the added state, or
      // the next question would lose its Add action (r101 panel).
      if (!identical(_current, question)) return;
      setState(() => _addedToVault = true);
      ScaffoldMessenger.of(context)
          .showSnackBar(const SnackBar(content: Text('Added to the Vault')));
    } catch (error) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Could not add to the Vault: $error')),
      );
    } finally {
      if (mounted) setState(() => _addingToVault = false);
    }
  }

  /// Opens the concept-clearing flow for the current chapter.
  Future<void> _openConcept() async {
    final chapter = _current.chapterId;
    var questions = [
      for (final row in _allRows)
        if (row.chapterId == chapter) ?questionFromRow(row),
    ];
    try {
      // The session holds a bounded sample; the concept flow wants the
      // chapter's real bank so a thin sample cannot starve it (r92 panel).
      final rows = await widget.questions.listQuestions(
        chapterId: chapter,
        limit: 50,
      );
      final bank = [for (final row in rows) ?questionFromRow(row)];
      if (bank.isNotEmpty) questions = bank;
    } catch (_) {
      // A failed read keeps the sampled rows: the flow still works.
    }
    if (!mounted) return;
    Navigator.of(context).push<void>(
      MaterialPageRoute<void>(
        builder: (context) => ConceptClearingScreen(
          questions: questions,
          questionsRepo: widget.questions,
        ),
      ),
    );
  }

  void _next() {
    if (_index + 1 >= _session.length) {
      setState(() => _finished = true);
      return;
    }
    setState(() {
      _index++;
      _checked = false;
      _addedToVault = false;
      _grade = null;
      _selected.clear();
      _matrix.clear();
      _numeric.clear();
      _text.clear();
      _statementMarks.clear();
      _stopwatch
        ..reset()
        ..start();
    });
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('Practice'),
        actions: [
          if (_loadWarning != null)
            IconButton(
              key: const ValueKey('practice-load-warning'),
              tooltip:
                  '${_loadWarning!.length} question pack(s) could not be read',
              icon: const Icon(Icons.warning_amber),
              onPressed: () => showDialog<void>(
                context: context,
                builder: (context) => AlertDialog(
                  title: const Text('Some question packs could not be read'),
                  content: SingleChildScrollView(
                    child: Text(
                      'The bank may be incomplete:\n\n'
                      '${_loadWarning!.entries.map((e) => '${e.key}: ${e.value}').join('\n')}',
                    ),
                  ),
                  actions: [
                    TextButton(
                      onPressed: () => Navigator.pop(context),
                      child: const Text('Close'),
                    ),
                  ],
                ),
              ),
            ),
          IconButton(
            key: const ValueKey('practice-import-pack'),
            tooltip: 'Import question pack',
            onPressed: _importPack,
            icon: const Icon(Icons.library_add_outlined),
          ),
          TextButton(
            key: const ValueKey('practice-quick-test'),
            onPressed: _openQuickTest,
            child: const Text('Quick test'),
          ),
        ],
      ),
      body: PageWidth(
        child: SafeArea(
          child: AnimatedSwitcher(
            duration: MotionTokens.durationOf(context, MotionTokens.swapIn),
            switchInCurve: MotionTokens.swapInCurve,
            child: _body(context),
          ),
        ),
      ),
    );
  }

  Widget _body(BuildContext context) {
    if (_loading) {
      return const Center(
        key: ValueKey('practice-loading'),
        child: CircularProgressIndicator(),
      );
    }
    if (_error != null) {
      return _ErrorState(key: const ValueKey('practice-error'), onRetry: _load);
    }
    if (_session.isEmpty) {
      return _EmptyState(
        key: const ValueKey('practice-empty'),
        message: _emptyMessage,
        onClearFilters: _hasFilters ? _clearFilters : null,
      );
    }
    if (_finished) {
      return _Summary(
        key: const ValueKey('practice-summary'),
        tally: _tally,
        answered: _answered,
        onAgain: _load,
        pace: _paceForExam(_examFilter),
      );
    }
    return _questionView(context);
  }
}
