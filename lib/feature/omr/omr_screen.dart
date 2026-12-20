/// The digital OMR / CBT entry (M5a NEET bubbling, M5b JEE CBT).
///
/// Import a paper, then branch on `paper.examConfig`:
/// - `neet-2025/26` opens the 180-question bubbling surface ([OmrAttemptView]).
/// - `jee-main` opens the 75-question CBT with the Section-B numeric keypad
///   ([JeeCbtScreen]).
///
/// Entry point for the navigation shell:
///
/// ```dart
/// OmrScreen(attempts: attempts, settings: settings, cards: cards)
/// ```
///
/// Both attempts reuse the same grading engine, timer and result view; the
/// import/selection screen stays reusable and each attempt owns its timer.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;

import 'package:file_picker/file_picker.dart';
import 'package:flutter/rendering.dart' show RenderAbstractViewport;
import 'package:flutter/services.dart' show rootBundle;
import 'package:material_ui/material_ui.dart';

import '../../core/import/paper_import.dart';
import '../../core/lifecycle/draft_lifecycle_flush.dart';
import '../../core/mock/exam_weights.dart';
import '../../core/mock/mock_paper_builder.dart';
import '../../core/mock/mock_paper_import.dart';
import '../../core/question/question.dart';
import '../../data/repositories/question_repository.dart';
import '../../data/repositories/study_repository.dart';
import '../common/attempt_nav_bar.dart';
import '../common/attempt_option_tile.dart';
import '../common/attempt_question_card.dart';
import '../common/feature_colors.dart';
import '../common/feature_metrics.dart';
import '../common/motion.dart';
import '../common/omr_timer.dart';
import '../common/scroll_end_hint.dart';
import '../practice/practice_session.dart';
import '../practice/question_pack_loader.dart';
import '../syllabus/chapter_titles.dart';
import '../syllabus/syllabus_seed_loader.dart';
import 'answer_key_editor.dart';
import 'attempt_draft.dart';
import 'attempt_draft_autosave.dart';
import 'attempt_history_screen.dart';
import 'attempt_lifecycle.dart';
import 'attempt_mutations.dart';
import 'attempt_palette_card.dart';
import 'attempt_submit.dart';
import 'attempt_timer_header.dart';
import 'burst_slice.dart';
import 'jee_cbt_screen.dart';
import 'leave_guard.dart';
import 'omr_engine.dart';
import 'omr_mode.dart';
import 'omr_result_view.dart';
import 'paper_keys.dart';
import 'quick_log_screen.dart';

part 'omr_attempt_screen.dart';

/// True when an imported paper opens the JEE CBT instead of NEET bubbling.
///
/// Only the paper's own `exam_config` decides; the rest of the NEET flow is
/// unchanged for `neet-2025/26`.
bool opensJeeCbt(PaperImport paper) =>
    paper.examConfig == ExamConfigs.jeeMain ||
    paper.examConfig == ExamConfigs.jeeAdvanced;

/// The bundled sample paper, read from the asset bundle.
Future<String> _loadSamplePaperAsset() =>
    rootBundle.loadString('assets/sample-paper.json');

/// Import/selection screen for OMR attempts.
class OmrScreen extends StatefulWidget {
  const OmrScreen({
    super.key,
    required this.attempts,
    required this.settings,
    required this.cards,
    this.questions,
    this.seedLoader = loadSyllabusSeed,
    this.pickPaperJson,
    this.loadSamplePaper = _loadSamplePaperAsset,
    this.ensureBankLoaded,
  });

  final AttemptRepository attempts;
  final SettingsRepository settings;
  final CardRepository cards;

  /// Question bank, threaded to the quick log so a saved log updates topic
  /// mastery. Null in tests that do not exercise it.
  final QuestionRepository? questions;

  /// Syllabus seed source; tests inject a file-based loader.
  final SyllabusSeedLoader seedLoader;

  /// Reads the picked paper JSON (null = cancelled). Tests inject it;
  /// production uses the system file picker.
  final Future<String?> Function()? pickPaperJson;

  /// Sample-paper JSON source; tests inject it, production reads the asset.
  final Future<String> Function() loadSamplePaper;

  /// Pre-loads the question bank before a bank mock is built. Null means the
  /// bundled packs are loaded lazily (real asset I/O, so tests inject a fake
  /// that seeds the in-memory bank).
  final Future<void> Function()? ensureBankLoaded;

  @override
  State<OmrScreen> createState() => _OmrScreenState();
}

class _OmrScreenState extends State<OmrScreen> {
  /// Pending post-route grace (see [_waitDraftFlush]); cancelled in
  /// [dispose] so a widget teardown never leaves a timer behind.
  Timer? _draftFlushTimer;

  /// The future every [Future] caller of [_waitDraftFlush] shares.
  Completer<void>? _draftFlushPending;

  /// Waits out the attempt route's dispose-time draft flush.
  ///
  /// The flush runs after the exit animation, so the sweep must wait too
  /// (r92 panel). A plain Future.delayed could not be cancelled: a test that
  /// unmounted the screen inside the grace failed with "A Timer is still
  /// pending even after the widget tree was disposed" (r96 VM run).
  ///
  /// One shared future: a second caller used to cancel the timer and strand
  /// the first caller's completer forever, so its resume pass never finished
  /// (r97 panel).
  Future<void> _waitDraftFlush() {
    final pending = _draftFlushPending;
    if (pending != null) return pending.future;
    final done = Completer<void>();
    _draftFlushPending = done;
    _draftFlushTimer = Timer(kDraftFlushGrace, () {
      _draftFlushTimer = null;
      _draftFlushPending = null;
      if (!done.isCompleted) done.complete();
    });
    return done.future;
  }

  @override
  void dispose() {
    _draftFlushTimer?.cancel();
    _draftFlushTimer = null;
    // Never leave a waiter hanging on a screen that is gone.
    final pending = _draftFlushPending;
    _draftFlushPending = null;
    if (pending != null && !pending.isCompleted) pending.complete();
    super.dispose();
  }

  PaperImport? _paper;

  /// The raw JSON the current paper was imported from; stored beside the draft
  /// so an unfinished attempt can be resumed after the app was killed
  /// (without it the draft was unreachable until the same file was picked
  /// again). Null for papers not imported from text (bank mocks).
  String? _paperRaw;

  /// Unfinished attempts found on disk: paper id, OMR mode name, the raw
  /// paper JSON needed to reopen them, and whether their clock already ran
  /// out (an expired draft is salvaged into a graded result, not deleted).
  List<({String paperId, String mode, String raw, bool expired})> _resumable =
      const <({String paperId, String mode, String raw, bool expired})>[];

  List<String> _warnings = const <String>[];
  String? _error;
  bool _importing = false;

  @override
  void initState() {
    super.initState();
    _loadResumable();
    // Real-exam topic weightage for mock papers (official past papers). It
    // is an enhancement, never a blocker: until it loads, papers sample
    // uniformly, and a failed load stays uniform.
    unawaited(
      ExamWeights.load().then((weights) {
        if (mounted) _weights = weights;
      }),
    );
  }

  ExamWeights _weights = ExamWeights.none;

  /// Finds unfinished attempts whose paper JSON is still stored, so they can
  /// be resumed (or discarded) without picking the file again.
  Future<void> _loadResumable() async {
    try {
      final paperKeys = await widget.settings.keysWithPrefix(_paperKeyPrefix);
      final found =
          <({String paperId, String mode, String raw, bool expired})>[];
      for (final key in paperKeys) {
        final paperId = key.substring(_paperKeyPrefix.length);
        final raw = await widget.settings.getJson(key);
        if (raw == null) continue;
        // List every mode that holds a draft (R2-10: the old scan stopped
        // at the first mode, hiding a second sitting on the same paper).
        // An expired draft is kept and flagged: opening it grades and
        // archives the answers instead of deleting them (r94 panel).
        for (final mode in OmrMode.values) {
          final key = 'omr.draft.$paperId.${mode.name}';
          final draft = await AttemptDraft.read(widget.settings, key);
          if (draft == null) continue;
          found.add((
            paperId: paperId,
            mode: mode.name,
            raw: raw,
            expired: draft.isExpired,
          ));
        }
        // JEE drafts live under their own key: without this scan a kill
        // during a JEE sitting left the attempt invisible on this list.
        final jeeKey = 'jee.draft.$paperId';
        final jee = await AttemptDraft.read(widget.settings, jeeKey);
        if (jee != null) {
          found.add((
            paperId: paperId,
            mode: _jeeMode,
            raw: raw,
            expired: jee.isExpired,
          ));
        }
        // Nothing holds the paper any more (submitted, salvaged or
        // discarded): sweep its JSON and key rows in the same pass, or they
        // linger forever (r94 panel). Only the forget case waits out the
        // post-route draft flush, so a just-flushed draft is not orphaned
        // (r96 panel); a held paper never waits, so resume cards still
        // appear on the first frame.
        final held = found.any((entry) => entry.paperId == paperId);
        if (mounted && !held) {
          await _waitDraftFlush();
          if (mounted) await _forgetPaperIfNoDraftFor(paperId);
        }
      }
      if (!mounted) return;
      setState(() => _resumable = found);
    } catch (_) {
      // Resuming is a bonus: a settings read failure must never block OMR.
    }
  }

  static const String _paperKeyPrefix = 'omr.paper.';

  /// Bank rows fetched per subject when building a full mock: enough to fill
  /// any section with a difficulty spread, bounded for the million-row bank.
  static const int _bankMockSamplePerSubject = 400;

  /// Mode marker for a JEE draft (the JEE screen has no [OmrMode]).
  static const String _jeeMode = 'jee';

  Future<void> _rememberPaper(PaperImport paper) async {
    // A text import keeps its original body (it may carry fields the model
    // drops); a generated paper (bank mock) is serialized from the model.
    final raw = _paperRaw ?? jsonEncode(paper.toJson());
    try {
      await widget.settings.setJson('$_paperKeyPrefix${paper.paperId}', raw);
      // Key edits are not in the raw JSON; a resumed attempt would grade a
      // corrected question wrong without them. An existing entry is never
      // clobbered: it may hold edits newer than the imported file, and a
      // resumed attempt applies it.
      final keysKey = paperKeysSetting(paper.paperId);
      if (await widget.settings.getJson(keysKey) == null) {
        await widget.settings.setJson(keysKey, encodePaperKeys(paper));
      }
    } catch (_) {
      // The attempt still starts; only resuming is lost.
    }
  }

  /// Clears the stored paper once no unfinished draft references it.
  Future<void> _forgetPaperIfNoDraft(PaperImport paper) =>
      _forgetPaperIfNoDraftFor(paper.paperId);

  Future<void> _forgetPaperIfNoDraftFor(String paperId) async {
    try {
      if (await _hasDraft(paperId)) return;
      await widget.settings.removeJson('$_paperKeyPrefix$paperId');
      await widget.settings.removeJson(paperKeysSetting(paperId));
    } catch (_) {
      // Leaving one stale entry is harmless: it is cleared when discarded.
    }
  }

  /// Whether any OMR mode or the JEE screen still has a draft for [paperId].
  Future<bool> _hasDraft(String paperId) async {
    for (final mode in OmrMode.values) {
      final draft = await AttemptDraft.read(
        widget.settings,
        'omr.draft.$paperId.${mode.name}',
      );
      if (draft != null) return true;
    }
    final jee = await AttemptDraft.read(widget.settings, 'jee.draft.$paperId');
    return jee != null;
  }

  Future<void> _resume(
    ({String paperId, String mode, String raw, bool expired}) entry,
  ) => _guarded(() => _openResume(entry));

  Future<void> _openResume(
    ({String paperId, String mode, String raw, bool expired}) entry,
  ) async {
    await _importPaperJson(entry.raw);
    final imported = _paper;
    if (!mounted || imported == null) return;
    // Key edits are not in the raw JSON: apply them or a corrected question
    // grades wrong on the resumed attempt.
    _paper = applyPaperKeys(
      imported,
      await widget.settings.getJson(paperKeysSetting(entry.paperId)),
    );
    if (entry.mode == _jeeMode) {
      final paper = _paper;
      if (!mounted || paper == null) return;
      // The JEE screen offers its own resume dialog and restores the draft.
      await Navigator.of(context).push<void>(
        MaterialPageRoute<void>(
          builder: (context) => JeeCbtScreen(
            paper: paper,
            cards: widget.cards,
            attempts: widget.attempts,
            settings: widget.settings,
            questions: widget.questions,
          ),
        ),
      );
      if (mounted) {
        // The attempt screen flushes its debounced draft in dispose, which
        // runs after the exit animation: deciding too early that the paper
        // has no draft orphaned the flushed draft and lost the answers
        // (r92 panel).
        await _waitDraftFlush();
        if (mounted) await _forgetPaperIfNoDraft(paper);
        await _loadResumable();
      }
      return;
    }
    final mode = OmrMode.values.firstWhere((m) => m.name == entry.mode);
    // Already inside the guard of the resume tap.
    await _openAttempt(mode);
    if (mounted) await _loadResumable();
  }

  Future<void> _discardResumable(
    ({String paperId, String mode, String raw, bool expired}) entry,
  ) async {
    try {
      await widget.settings.removeJson(
        entry.mode == _jeeMode
            ? 'jee.draft.${entry.paperId}'
            : 'omr.draft.${entry.paperId}.${entry.mode}',
      );
      // The paper and its keys are shared by every mode: another draft may
      // still need them.
      await _forgetPaperIfNoDraftFor(entry.paperId);
    } catch (_) {
      // Nothing else to do: the card simply stays.
    }
    if (mounted) await _loadResumable();
  }

  /// Syllabus ids from the bundled seed; null until loaded, empty when the
  /// seed could not be read (the unknown-id warning is then non-actionable
  /// and hidden, as before).
  Set<String>? _knownSyllabusIds;

  Future<void> _pickPaper() async {
    if (_importing) return;
    String? body;
    try {
      body = await _readPaperJson();
    } catch (exception) {
      // The size cap throws and the picker can fail (a vanished file, no
      // read permission): as a button callback that was an unhandled async
      // error with no UI change (round 35 panel).
      if (!mounted) return;
      setState(() => _error = 'Could not read that paper: $exception');
      return;
    }
    if (body == null) return;
    await _importPaperJson(body);
  }

  /// Loads the bundled sample paper so OMR practice works without a file.
  Future<void> _loadSample() async {
    if (_importing) return;
    String body;
    try {
      body = await widget.loadSamplePaper();
    } catch (exception) {
      if (!mounted) return;
      setState(() => _error = 'Could not load the sample paper: $exception');
      return;
    }
    await _importPaperJson(body);
  }

  Future<void> _importPaperJson(String body) async {
    setState(() {
      _importing = true;
      _error = null;
    });

    PaperImport? imported;
    List<String> warnings = const <String>[];
    String? error;

    try {
      // The picked-file path checks the byte cap before reading; a paper
      // restored from settings (resume) or a backup must get the same bound
      // before it is decoded (r94 panel).
      if (body.length > PaperImportLimits.maxPaperBytes) {
        error =
            'That paper is larger than '
            '${PaperImportLimits.maxPaperBytes ~/ (1024 * 1024)} MB.';
        throw const FormatException('paper too large');
      }
      final knownIds = await _syllabusIds();
      final parsed = PaperImportParser.parse(body, knownSyllabusIds: knownIds);
      final paper = parsed.paper;
      if (paper == null || !parsed.validation.isValid) {
        error = parsed.validation.errors.isEmpty
            ? 'Could not read that paper.'
            : 'Paper has errors: ${parsed.validation.errors.join(', ')}';
      } else {
        imported = paper;
        warnings = parsed.validation.warnings
            // Only hide the unknown-id warning when the seed is unavailable:
            // with real ids it is actionable (round 26 panel).
            .where(
              (code) =>
                  knownIds.isNotEmpty ||
                  code != PaperImportCode.unknownSyllabusItemId,
            )
            .toList(growable: false);
      }
    } catch (exception) {
      // A specific reason set before the throw (size cap) is kept.
      error ??= 'Import failed: $exception';
    }

    if (!mounted) return;
    setState(() {
      _importing = false;
      if (error != null) {
        _error = error;
      } else if (imported != null) {
        _paper = imported;
        _paperRaw = body;
        _warnings = warnings;
        _error = null;
      }
    });
  }

  /// The picked paper JSON, or null when the picker was cancelled.
  Future<String?> _readPaperJson() async {
    final injected = widget.pickPaperJson;
    if (injected != null) return injected();

    final picked = await FilePicker.pickFiles(
      type: FileType.custom,
      allowedExtensions: const <String>['json'],
    );
    if (picked.isEmpty) return null;

    // XFile reads work on every platform (file path, blob or data URI).
    // The length is checked before the bytes are materialized: a paper is
    // untrusted input (round 22 panel).
    final xFile = picked.single.xFile;
    if (await xFile.length() > PaperImportLimits.maxPaperBytes) {
      throw FormatException(
        'paper file is too large '
        '(limit ${PaperImportLimits.maxPaperBytes ~/ (1024 * 1024)} MB)',
      );
    }
    return xFile.readAsString();
  }

  /// Seed ids for the import validator, loaded once per screen.
  Future<Set<String>> _syllabusIds() async {
    final cached = _knownSyllabusIds;
    if (cached != null) return cached;
    try {
      final seed = await widget.seedLoader();
      return _knownSyllabusIds = <String>{
        for (final item in seed.items) item.id,
      };
    } catch (_) {
      return _knownSyllabusIds = const <String>{};
    }
  }

  /// One attempt route at a time.
  ///
  /// Two quick taps both passed the async gap (a settings read, a paper
  /// remember) and pushed two shells sharing one draft key - two timers,
  /// both offering the same draft (r96 panel).
  bool _startingAttempt = false;

  Future<void> _guarded(Future<void> Function() open) async {
    if (_startingAttempt) return;
    _startingAttempt = true;
    try {
      await open();
    } finally {
      _startingAttempt = false;
    }
  }

  Future<void> _startAttempt(OmrMode mode) =>
      _guarded(() => _openAttempt(mode));

  Future<void> _openAttempt(OmrMode mode) async {
    final current = _paper;
    if (current == null) return;
    // Apply stored key edits (same as JEE/resume paths) so a corrected key is
    // not ignored on a direct OMR start (r90 panel).
    final paper = applyPaperKeys(
      current,
      await widget.settings.getJson(paperKeysSetting(current.paperId)),
    );
    _paper = paper;
    var burstOffset = 0;
    var burstKey = '';
    var burstSubmitted = false;
    if (mode == OmrMode.burstDrill) {
      burstKey = 'omr.burst.${paper.paperId}';
      try {
        final stored = await widget.settings.getJson(burstKey);
        burstOffset = stored == null ? 0 : (jsonDecode(stored) as int);
      } catch (_) {
        // Rotation is a bonus: the first slice still works.
      }
    }
    await _rememberPaper(paper);
    if (!mounted) return;
    await Navigator.of(context).push<void>(
      MaterialPageRoute<void>(
        builder: (context) => OmrAttemptView(
          paper: paper,
          attempts: widget.attempts,
          settings: widget.settings,
          cards: widget.cards,
          mode: mode,
          questions: widget.questions,
          burstOffset: burstOffset,
          seedLoader: widget.seedLoader,
          onAttemptSubmitted: mode == OmrMode.burstDrill
              ? () => burstSubmitted = true
              : null,
        ),
      ),
    );
    // R2-12: rotate only after a submitted sitting. Advancing at drill
    // start permanently skipped the slice when the student abandoned it.
    if (burstSubmitted && mode == OmrMode.burstDrill) {
      try {
        await widget.settings.setJson(
          burstKey,
          jsonEncode(burstOffset + BurstDrill.questionCount),
        );
      } catch (_) {
        // Rotation is a bonus; the next drill repeats this slice.
      }
    }
    if (mounted) {
      // The attempt flushes its debounced draft in dispose, which runs
      // after the exit animation: sweeping too early orphaned the flushed
      // draft (same rule as the resume paths - r96 panel).
      await _waitDraftFlush();
      if (mounted) await _forgetPaperIfNoDraft(paper);
    }
  }

  /// One bank-mock build at a time.
  ///
  /// Sampling runs for seconds at a million rows; a double tap used to start
  /// two builds and push two attempts (r95 panel).
  bool _buildingMock = false;

  /// Builds a full exam-pattern mock from the local bank and opens it in the
  /// existing attempt engine (OMR for NEET, CBT for JEE Main).
  Future<void> _startBankMock(MockPattern pattern) async {
    if (_buildingMock) return;
    _buildingMock = true;
    try {
      await _buildBankMock(pattern);
    } finally {
      _buildingMock = false;
    }
  }

  Future<void> _buildBankMock(MockPattern pattern) async {
    final questions = widget.questions;
    if (questions == null) return;
    // Fresh install: Practice normally loads the bundled packs, but a mock
    // started here first used to read an empty bank and fail the build.
    try {
      final preload = widget.ensureBankLoaded;
      if (preload != null) {
        await preload();
      } else {
        await ensureBundledQuestionsLoaded(
          questions,
          loader: QuestionPackLoader(
            repository: questions,
            settings: widget.settings,
          ),
        );
      }
    } catch (_) {
      // The shortfall message below stays honest if the load fails.
    }
    // The stored bank rows are mapped to the pure domain type; the row type
    // itself stays out of this file (its generated name shadows Question).
    // Sampled per subject in SQL: a full paper needs at most ~200 questions,
    // and loading the whole bank first was minutes of decode at a million
    // rows. The spread sampler tops up any chapter the 400-row window missed,
    // so every chapter is reachable (a fixed window alone could not promise
    // that). Difficulty spread is reported on the built paper (offBand).
    // Each pattern draws only from its own exam's questions: a JEE Main
    // item inside a JEE Advanced paper (or the reverse) measures the wrong
    // marking scheme (r93 panel).
    final examTag = switch (pattern.examConfig) {
      ExamConfigs.neet => 'NEET',
      ExamConfigs.jeeMain => 'JEE_MAIN',
      _ => 'JEE_ADV',
    };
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
        // subject dominated by another exam could otherwise starve this one
        // (r93 panel).
        final rows = await questions.sampleQuestionsSpread(
          limit: _bankMockSamplePerSubject,
          subject: subject,
          exams: <String>{examTag},
          types: patternTypes.isEmpty ? null : patternTypes,
        );
        bank.addAll([for (final row in rows) ?questionFromRow(row)]);
      }
    } catch (error) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('The question bank could not be read: $error')),
      );
      return;
    }
    final paper = buildMockPaper(
      bank: bank,
      pattern: pattern,
      seed: DateTime.now().millisecondsSinceEpoch & 0x7fffffff,
      weights: _weights,
      accepts: (question) =>
          isMockGradeable(question) && question.exam == examTag,
    );
    if (!mounted) return;
    if (paper.questionCount == 0) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('The bank has no questions this paper can use yet.'),
        ),
      );
      return;
    }
    final short = paper.shortfall;
    if (short == 0 && paper.offBand > 0) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            'The bank is thin at this paper\'s difficulty mix: '
            '${paper.offBand} of ${paper.questionCount} questions came '
            'from other levels.',
          ),
        ),
      );
    }
    if (short > 0) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            'The bank is short by $short question${short == 1 ? '' : 's'} '
            'for a full paper - this mock uses ${paper.questionCount}.',
          ),
        ),
      );
    }
    final imported = mockPaperToImport(paper);
    // No original body exists for a generated paper; and a stale one from a
    // previously imported paper must never be stored under this paperId.
    _paperRaw = null;
    await _rememberPaper(imported);
    if (!mounted) return;
    // The shell follows the paper's own exam config, not the bank tag: a JEE
    // Advanced pattern gets the CBT shell even if its last question was NEET.
    final isNeetPaper = pattern.examConfig == ExamConfigs.neet;
    await Navigator.of(context).push<void>(
      MaterialPageRoute<void>(
        builder: (context) => isNeetPaper
            ? OmrAttemptView(
                paper: imported,
                attempts: widget.attempts,
                settings: widget.settings,
                cards: widget.cards,
                mode: OmrMode.full,
                questions: widget.questions,
                seedLoader: widget.seedLoader,
              )
            : JeeCbtScreen(
                paper: imported,
                attempts: widget.attempts,
                settings: widget.settings,
                questions: widget.questions,
                cards: widget.cards,
                seedLoader: widget.seedLoader,
              ),
      ),
    );
    if (mounted) {
      await _waitDraftFlush();
      if (mounted) await _forgetPaperIfNoDraft(imported);
    }
  }

  /// Opens the per-chapter tally entry for a mock sat elsewhere.
  Future<void> _openQuickLog() => _guarded(_openQuickLogRoute);

  Future<void> _openQuickLogRoute() async {
    await Navigator.of(context).push<bool>(
      MaterialPageRoute<bool>(
        builder: (context) => QuickLogScreen(
          attempts: widget.attempts,
          settings: widget.settings,
          questions: widget.questions,
          seedLoader: widget.seedLoader,
        ),
      ),
    );
  }

  /// Lets the student correct the key before an attempt starts.
  Future<void> _editAnswerKey() async {
    final paper = _paper;
    if (paper == null) return;
    final questions = await Navigator.of(context).push<List<PaperQuestion>>(
      MaterialPageRoute<List<PaperQuestion>>(
        builder: (context) => AnswerKeyEditor(paper: paper),
      ),
    );
    if (questions == null || !mounted) return;
    setState(() => _paper = paper.withQuestions(questions));
    // The edit is the student's latest word on the key: persist it now, or a
    // later re-import (which never clobbers a stored entry) would hide it
    // from every resumed attempt.
    //
    // Stored against the identity of the paper as IMPORTED, not as edited: a
    // resume re-parses the raw body and then applies these keys, so the
    // edited fingerprint would never match and the edits - and with them the
    // attempt draft - were silently dropped (r96 panel).
    var identity = paperContentFingerprint(paper);
    final raw = _paperRaw;
    if (raw != null) {
      final reparsed = PaperImportParser.parse(
        raw,
        knownSyllabusIds: const <String>{},
      );
      final base = reparsed.paper;
      if (base != null) identity = paperContentFingerprint(base);
    }
    try {
      await widget.settings.setJson(
        paperKeysSetting(paper.paperId),
        encodePaperKeys(_paper!, identity: identity),
      );
    } catch (_) {
      // The attempt still uses the edited paper in memory.
    }
  }

  Future<void> _startJeeCbt() => _guarded(_openJeeCbt);

  Future<void> _openJeeCbt() async {
    final current = _paper;
    if (current == null) return;
    // A resumed or re-imported paper may carry stale keys: the stored entry
    // (with any edits) wins, exactly as on the OMR resume path.
    final paper = applyPaperKeys(
      current,
      await widget.settings.getJson(paperKeysSetting(current.paperId)),
    );
    _paper = paper;
    await _rememberPaper(paper);
    if (!mounted) return;
    await Navigator.of(context).push<void>(
      MaterialPageRoute<void>(
        builder: (context) => JeeCbtScreen(
          paper: paper,
          cards: widget.cards,
          attempts: widget.attempts,
          settings: widget.settings,
          questions: widget.questions,
          // Same reason as the resume route above: titles on every entry.
          seedLoader: widget.seedLoader,
        ),
      ),
    );
    if (mounted) {
      await _waitDraftFlush();
      if (mounted) await _forgetPaperIfNoDraft(paper);
    }
  }

  @override
  Widget build(BuildContext context) {
    final paper = _paper;
    return Scaffold(
      appBar: AppBar(
        title: const Text('OMR & CBT practice'),
        // Same 4 px end padding as the vault's AppBar action: M3's default is
        // zero, which leaves the 48 px IconButton flush to the page edge and
        // its 24 px icon box at x375-398. With 4 the icon box ends on the
        // 16 px rail (x394) while the target keeps the standard 4 px inset.
        actionsPadding: const EdgeInsets.only(right: 4),
        actions: [
          IconButton(
            key: const ValueKey('omr-history'),
            tooltip: 'Attempt history',
            icon: const Icon(Icons.history),
            onPressed: () => Navigator.of(context).push(
              MaterialPageRoute<void>(
                builder: (_) => AttemptHistoryScreen(
                  attempts: widget.attempts,
                  cards: widget.cards,
                ),
              ),
            ),
          ),
        ],
      ),
      body: paper == null ? _importBody(context) : _paperBody(context, paper),
    );
  }

  Widget _importBody(BuildContext context) {
    final theme = Theme.of(context);
    // Top-anchored, not centred: the import card is the first thing under the
    // app bar, so the whole void is trailing space below it (round-56 counts:
    // ring y280-666 was centred, ~224 px above / ~225 below; the top anchor
    // leaves the 16 px page token above and ~432 px below the ring). The
    // scroll view keeps a taller card (error text) usable.
    return SingleChildScrollView(
      padding: const EdgeInsets.all(FeatureMetrics.pageHorizontal),
      child: Align(
        alignment: Alignment.topCenter,
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 520),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              for (final entry in _resumable) ...[
                Card(
                  key: ValueKey('omr-resume-${entry.paperId}-${entry.mode}'),
                  child: Padding(
                    padding: const EdgeInsets.all(16),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          entry.expired
                              ? 'Unfinished attempt - time ran out'
                              : 'Unfinished attempt',
                          style: theme.textTheme.titleMedium,
                        ),
                        const SizedBox(height: 4),
                        Text(
                          '${entry.paperId} · ${omrModeLabel(entry.mode)}',
                          style: theme.textTheme.bodySmall,
                        ),
                        const SizedBox(height: 8),
                        Row(
                          children: [
                            Expanded(
                              child: FilledButton(
                                key: ValueKey(
                                  'omr-resume-start-${entry.paperId}-${entry.mode}',
                                ),
                                onPressed: () => _resume(entry),
                                child: Text(
                                  entry.expired ? 'Submit result' : 'Resume',
                                ),
                              ),
                            ),
                            const SizedBox(width: 8),
                            TextButton(
                              key: ValueKey(
                                'omr-resume-discard-${entry.paperId}-${entry.mode}',
                              ),
                              onPressed: () => _discardResumable(entry),
                              child: const Text('Discard'),
                            ),
                          ],
                        ),
                      ],
                    ),
                  ),
                ),
                const SizedBox(height: FeatureMetrics.pageGap),
              ],
              Card(
                child: Padding(
                  // Horizontal 16 keeps the card-hosted CTA on the shared grid
                  // (focus, vault empty); the extra vertical inset grows the only
                  // card on the landing so the trailing page band shrinks.
                  padding: const EdgeInsets.symmetric(
                    horizontal: FeatureMetrics.pageHorizontal,
                    vertical: FeatureMetrics.sectionGap,
                  ),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Icon(
                        Icons.document_scanner_outlined,
                        size: 64,
                        color: theme.colorScheme.primary,
                      ),
                      const SizedBox(height: FeatureMetrics.pageGap),
                      Text(
                        'Import a practice paper',
                        style: theme.textTheme.headlineSmall,
                        textAlign: TextAlign.center,
                      ),
                      const SizedBox(height: FeatureMetrics.controlGap),
                      Text(
                        'Pick a JSON file: tap Import paper JSON below. '
                        'NEET papers open the bubble sheet; JEE Main '
                        'papers open the computer-based test with a '
                        'number pad for Section B. Answers score +4 '
                        'when correct, −1 when wrong and 0 when blank, '
                        'and dropped questions are marked correct for '
                        'everyone.',
                        // Round-61 census (omr_import_light): the six body
                        // lines were #1B1B21, the same core as the heading
                        // (16.50:1 on the card), so the card read as one flat
                        // block. The secondary role is onSurfaceVariant
                        // (#46464F light) = 8.99:1 on #FBFAFF, still AA and
                        // the same hierarchy the focus screen uses.
                        style: theme.textTheme.bodyMedium?.copyWith(
                          color: theme.colorScheme.onSurfaceVariant,
                        ),
                        textAlign: TextAlign.center,
                      ),
                      const SizedBox(height: 32),
                      FilledButton.icon(
                        key: const ValueKey('omr-import'),
                        onPressed: _importing ? null : _pickPaper,
                        style: FilledButton.styleFrom(
                          minimumSize: const Size.fromHeight(
                            FeatureMetrics.controlHeight,
                          ),
                        ),
                        icon: _importing
                            ? const SizedBox(
                                width: 18,
                                height: 18,
                                child: CircularProgressIndicator(
                                  strokeWidth: 2,
                                ),
                              )
                            : const Icon(Icons.file_open_outlined),
                        label: Text(
                          _importing ? 'Importing…' : 'Import paper JSON',
                        ),
                      ),
                      const SizedBox(height: FeatureMetrics.controlGap),
                      OutlinedButton.icon(
                        key: const ValueKey('omr-sample'),
                        onPressed: _importing ? null : _loadSample,
                        style: OutlinedButton.styleFrom(
                          minimumSize: const Size.fromHeight(
                            FeatureMetrics.controlHeight,
                          ),
                        ),
                        icon: const Icon(Icons.science_outlined),
                        label: const Text('Try a sample paper'),
                      ),
                      const SizedBox(height: FeatureMetrics.controlGap),
                      OutlinedButton.icon(
                        key: const ValueKey('omr-quick-log'),
                        onPressed: _importing ? null : _openQuickLog,
                        style: OutlinedButton.styleFrom(
                          minimumSize: const Size.fromHeight(
                            FeatureMetrics.controlHeight,
                          ),
                        ),
                        icon: const Icon(Icons.edit_note),
                        label: const Text('Quick log a mock'),
                      ),
                      if (widget.questions != null) ...[
                        const SizedBox(height: FeatureMetrics.pageGap),
                        Text(
                          'Or build a full mock from your bank',
                          style: theme.textTheme.titleSmall,
                          textAlign: TextAlign.center,
                        ),
                        const SizedBox(height: FeatureMetrics.controlGap),
                        FilledButton.tonalIcon(
                          key: const ValueKey('omr-bank-mock-neet'),
                          onPressed: _importing
                              ? null
                              : () => _startBankMock(neetPattern),
                          style: FilledButton.styleFrom(
                            minimumSize: const Size.fromHeight(
                              FeatureMetrics.controlHeight,
                            ),
                          ),
                          icon: const Icon(Icons.assignment_outlined),
                          label: const Text('NEET mock · 180 Q · 180 min'),
                        ),
                        const SizedBox(height: FeatureMetrics.controlGap),
                        FilledButton.tonalIcon(
                          key: const ValueKey('omr-bank-mock-jee'),
                          onPressed: _importing
                              ? null
                              : () => _startBankMock(jeeMainPattern),
                          style: FilledButton.styleFrom(
                            minimumSize: const Size.fromHeight(
                              FeatureMetrics.controlHeight,
                            ),
                          ),
                          icon: const Icon(Icons.computer_outlined),
                          label: const Text('JEE Main mock · 75 Q · 180 min'),
                        ),
                        const SizedBox(height: FeatureMetrics.controlGap),
                        FilledButton.tonalIcon(
                          key: const ValueKey('omr-bank-mock-jee-adv'),
                          onPressed: _importing
                              ? null
                              : () => _startBankMock(jeeAdvancedPattern),
                          style: FilledButton.styleFrom(
                            minimumSize: const Size.fromHeight(
                              FeatureMetrics.controlHeight,
                            ),
                          ),
                          icon: const Icon(Icons.workspaces_outlined),
                          label: const Text(
                            'JEE Advanced practice · 57 Q · 180 min',
                          ),
                        ),
                      ],
                      if (_error != null) ...[
                        const SizedBox(height: FeatureMetrics.pageGap),
                        Text(
                          _error!,
                          key: const ValueKey('omr-import-error'),
                          style: TextStyle(color: errorTextOn(theme)),
                        ),
                      ],
                    ],
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _paperBody(BuildContext context, PaperImport paper) {
    final theme = Theme.of(context);
    final questionCount = paper.questions.length;
    // Presence, not the sign: a negative numerical key is a real answer.
    final missingKeys = paper.questions
        .where((question) => !question.hasCorrectKey)
        .length;
    final canStart = questionCount > 0 && missingKeys == 0;
    final windowText = paper.windowMin == null
        ? ''
        : ' within a ${paper.windowMin} min window';
    return ListView(
      padding: const EdgeInsets.all(FeatureMetrics.pageHorizontal),
      children: [
        Card(
          child: Padding(
            padding: const EdgeInsets.all(FeatureMetrics.cardPadding),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(paper.sourceLabel, style: theme.textTheme.titleLarge),
                Text('${paper.sittingLabel} · ${paper.examConfig}'),
                const SizedBox(height: FeatureMetrics.controlGap),
                Text(
                  '$questionCount questions · ${paper.durationMin} min '
                  'answering$windowText',
                ),
                if (_warnings.isNotEmpty) ...[
                  const SizedBox(height: FeatureMetrics.controlGap),
                  Text(
                    '${_warnings.length} validator warning(s): '
                    '${_warnings.toSet().join(', ')}',
                    style: theme.textTheme.bodySmall,
                  ),
                ],
              ],
            ),
          ),
        ),
        if (_error != null) ...[
          const SizedBox(height: FeatureMetrics.controlGap),
          Text(
            _error!,
            key: const ValueKey('omr-import-error'),
            style: TextStyle(color: errorTextOn(theme)),
          ),
        ],
        Align(
          alignment: Alignment.centerLeft,
          child: TextButton.icon(
            key: const ValueKey('omr-edit-key'),
            onPressed: questionCount == 0 ? null : _editAnswerKey,
            icon: const Icon(Icons.edit_note),
            label: const Text('Edit answer key'),
          ),
        ),
        if (missingKeys > 0) ...[
          Text(
            '$missingKeys question(s) have no answer key yet: edit the key '
            'to start.',
            key: const ValueKey('omr-missing-key-note'),
            style: theme.textTheme.bodySmall?.copyWith(
              color: errorTextOn(theme),
            ),
          ),
          const SizedBox(height: FeatureMetrics.controlGap),
        ],
        const SizedBox(height: FeatureMetrics.controlGap),
        if (opensJeeCbt(paper)) ...[
          FilledButton.icon(
            key: const ValueKey('omr-start-jee-cbt'),
            onPressed: canStart ? _startJeeCbt : null,
            style: FilledButton.styleFrom(
              minimumSize: const Size.fromHeight(FeatureMetrics.controlHeight),
            ),
            icon: const Icon(Icons.play_arrow),
            label: const Text('Start JEE CBT'),
          ),
          const SizedBox(height: FeatureMetrics.controlGap),
          Text(
            paper.examConfig == ExamConfigs.jeeAdvanced
                ? 'Section A · MCQ and Section B · integer keypad. '
                      'Marking follows the JEE (Advanced) paper scheme.'
                : 'Section A · MCQ (A–D) and Section B · integer keypad, '
                      '+4 / −1 in both sections.',
            key: const ValueKey('omr-jee-hint'),
            style: theme.textTheme.bodySmall,
          ),
        ] else ...[
          FilledButton.icon(
            key: const ValueKey('omr-start-full'),
            onPressed: canStart ? () => _startAttempt(OmrMode.full) : null,
            style: FilledButton.styleFrom(
              minimumSize: const Size.fromHeight(FeatureMetrics.controlHeight),
            ),
            icon: const Icon(Icons.play_arrow),
            label: const Text('Start full mock'),
          ),
          const SizedBox(height: FeatureMetrics.controlGap),
          OutlinedButton.icon(
            key: const ValueKey('omr-start-burst'),
            onPressed: canStart
                ? () => _startAttempt(OmrMode.burstDrill)
                : null,
            style: OutlinedButton.styleFrom(
              minimumSize: const Size.fromHeight(FeatureMetrics.controlHeight),
            ),
            icon: const Icon(Icons.bolt_outlined),
            label: Text(
              'Burst drill · '
              '${math.min(BurstDrill.questionCount, questionCount)} Q · '
              '${BurstDrill.duration.inMinutes} min',
            ),
          ),
        ],
        const SizedBox(height: FeatureMetrics.controlGap),
        TextButton.icon(
          key: const ValueKey('omr-choose-another'),
          onPressed: _importing ? null : _pickPaper,
          icon: const Icon(Icons.file_open_outlined),
          label: const Text('Choose another paper'),
        ),
      ],
    );
  }
}
