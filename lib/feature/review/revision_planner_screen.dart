/// The revision planner: today's budgeted plan, a 7-day forecast, memory
/// decks and what the spacing is based on - all from recorded data.
///
/// The maths lives in `lib/core/revision/` and `lib/feature/revision/`
/// (pure Dart where it can be, unit-tested); this
/// screen only maps stored cards into candidates and presents the result.
library;

import 'dart:async';
import 'dart:isolate';

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/services.dart' show rootBundle;
import 'package:material_ui/material_ui.dart';

import '../../core/fsrs/fsrs.dart' show CardPhase;
import '../../core/question/mastery.dart';
import '../revision/memory_decks.dart';
import '../revision/revision_model_store.dart';
import '../../core/revision/revision_planner.dart';
import '../../core/syllabus/syllabus_seed.dart';
import '../../core/vault/cause_taxonomy.dart';
import '../../data/repositories/study_repository.dart';
import '../common/feature_metrics.dart';
import '../common/page_width.dart';
import '../common/semantics_text.dart';
import '../syllabus/syllabus_seed_loader.dart';

/// Loads the bundled memory decks; injectable so widget tests can read the
/// real asset without depending on the test asset bundle.
typedef MemoryDeckLoader = Future<MemoryDeckLibrary> Function();

/// Chapter mastery snapshots for the planner; injectable in tests.
typedef MasteryLoader = Future<Map<String, MasteryState>> Function();

/// Default loader: reads `assets/memory_decks.json` through [rootBundle].
Future<MemoryDeckLibrary> loadMemoryDecks() async => MemoryDeckLibrary.parse(
  await rootBundle.loadString('assets/memory_decks.json'),
);

/// Fits the forget-risk model; injectable so tests stay synchronous.
typedef ForgetRiskTrainer = Future<ForgetRiskModel> Function(
  List<RevisionSample> data,
);

/// Checks the holdout; injectable for the same reason as the trainer (a
/// widget test's fake-async zone cannot complete a real isolate).
typedef ForgetRiskValidator = Future<bool> Function(
  List<({List<double> features, bool lapsed})> rows,
);

/// The production fit: 400 epochs over a year of review history would jank
/// the planner's first frame, so it runs on a worker isolate (records and
/// doubles are sendable, the model comes back by copy).
///
/// The web target has no Isolate.run, where the old version failed silently
/// inside a catch and the model never trained (r89 panel): train inline there.
/// Runs the chronological-holdout check off the UI isolate.
///
/// [ForgetRiskModel.beatsBaseline] refits the model on the older samples - the
/// same 400-epoch cost as the trainer - so running it synchronously janked
/// the first frame (r97 panel). Records and doubles are sendable; the web
/// target has no Isolate.run and validates inline.
Future<bool> validateForgetRiskOffThread(
  List<({List<double> features, bool lapsed})> samples,
) {
  if (kIsWeb) return Future.value(ForgetRiskModel.beatsBaseline(samples));
  return Isolate.run(() => ForgetRiskModel.beatsBaseline(samples));
}

Future<ForgetRiskModel> trainForgetRiskOffThread(List<RevisionSample> data) {
  // The trainer takes the plain (features, lapsed) rows: the sample's
  // timestamp is only for the chronological holdout split.
  final rows = [
    for (final sample in data)
      (features: sample.features, lapsed: sample.lapsed),
  ];
  if (kIsWeb) return Future.value(ForgetRiskModel.train(rows));
  return Isolate.run(() => ForgetRiskModel.train(rows));
}

class RevisionPlannerScreen extends StatefulWidget {
  const RevisionPlannerScreen({
    super.key,
    required this.cards,
    required this.reviews,
    this.settings,
    this.masteryLoader,
    this.seedLoader = loadSyllabusSeed,
    this.deckLoader = loadMemoryDecks,
    this.trainer,
    this.validator,
    this.clock,
    this.onOpenReview,
  });

  final CardRepository cards;
  final ReviewRepository reviews;

  /// Settings backing the on-device lapse model; null keeps the planner on
  /// the plain FSRS curve (tests and hosts without persistence wiring).
  final SettingsRepository? settings;

  /// Mastery per chapter for ranking; null means "unseen chapter" values.
  final MasteryLoader? masteryLoader;
  final SyllabusSeedLoader seedLoader;
  final MemoryDeckLoader deckLoader;

  /// Model fit override; null trains on a worker isolate.
  final ForgetRiskTrainer? trainer;

  /// Holdout override; null validates on a worker isolate.
  final ForgetRiskValidator? validator;

  /// Opens a review sitting for the given card ids (a drill or the whole
  /// plan). The host owns the route so Review and the planner do not import
  /// each other (r97 panel); null explains instead of doing nothing.
  final Future<void> Function(BuildContext context, List<int> ids)?
  onOpenReview;

  /// Wall clock for the plan, forecast and daily allowance; null is the real
  /// clock. Goldens pin it so "today" is the seeded day.
  final DateTime Function()? clock;

  @override
  State<RevisionPlannerScreen> createState() => _RevisionPlannerScreenState();
}

class _RevisionPlannerScreenState extends State<RevisionPlannerScreen> {
  /// A drill is a burst, not the whole chapter backlog.
  static const int _drillLimit = 30;
  static const List<int> _budgets = <int>[15, 30, 60];

  /// Where the chosen budget is kept: a student who prefers 60 re-tapped it
  /// on every open (r101 panel).
  static const String _budgetKey = 'planner.budgetMinutes';

  int _budgetMinutes = 30;
  bool _loading = true;

  /// A sitting is being pushed: a second tap during the route transition
  /// would stack two ReviewScreens over the same plan and grade a card twice
  /// (round-4 panel).
  bool _opening = false;
  Object? _error;
  List<PlannerCard> _cards = const <PlannerCard>[];
  SyllabusSeed? _seed;
  MemoryDeckLibrary? _decks;

  /// Whether the deck asset failed to load (shown in the decks card).
  bool _decksFailed = false;
  Map<String, MasteryState> _mastery = const <String, MasteryState>{};

  /// Trained lapse model when enough of the student's own reviews exist;
  /// null falls back to the FSRS curve alone (never a half-trained guess).
  ForgetRiskModel? _model;

  /// Derived plan inputs, rebuilt only when [_cards] or [_mastery] change.
  /// They used to be recomputed inside every build (budget taps, ticks), each
  /// pass walking every card and rebuilding its cause map.
  List<RevisionCandidate>? _candidateCache;
  Map<String, Map<String, int>>? _causeCountCache;
  int? _newCardCountCache;

  void _invalidateDerived() {
    _candidateCache = null;
    _causeCountCache = null;
    _newCardCountCache = null;
    _derivedFor = null;
  }

  /// Cache of the three O(cards) derivations keyed by their real inputs.
  ///
  /// The plan depends on the budget, the risks and forecast only on the
  /// candidates and the model, and all three are pow-heavy FSRS math over
  /// every card - recomputing them on every rebuild (a budget chip, a tick,
  /// a setState) janked the screen (r95 panel). The local day is part of the
  /// key: retrievability moves within a day, but not by enough to redo the
  /// whole pass on every tick.
  List<RevisionCandidate>? _derivedFor;
  int? _derivedDay;
  int? _derivedMinute;
  int? _derivedBudget;
  ForgetRiskModel? _derivedModel;
  ForgetRiskModel? _planModel;
  RevisionPlan? _planCache;
  List<ChapterRevisionRisk> _riskCache = const <ChapterRevisionRisk>[];
  List<ForecastDay> _forecastCache = const <ForecastDay>[];

  void _refreshDerived(List<RevisionCandidate> candidates, DateTime now) {
    final day = now.year * 10000 + now.month * 100 + now.day;
    // Two caches, not one shared key: risks and the forecast do not depend on
    // the minute budget, so a 15/30/60 chip tap must not redo them (r97).
    final sameBase = identical(_derivedFor, candidates) && _derivedDay == day;
    if (!sameBase || !identical(_derivedModel, _model)) {
      _riskCache = rankChapterRisks(
        candidates: candidates,
        now: now,
        model: _model,
      );
      _forecastCache = forecastRevision(candidates: candidates, now: now);
      _derivedModel = _model;
    }
    // The plan reads isDue(now), which changes by the minute: a day-keyed
    // cache kept a card that became due while the screen sat open out of the
    // shown plan (r97 panel). Risks and the forecast stay day-keyed.
    final minute = now.millisecondsSinceEpoch ~/ Duration.millisecondsPerMinute;
    if (!sameBase ||
        _derivedMinute != minute ||
        _derivedBudget != _budgetMinutes ||
        !identical(_planModel, _model)) {
      _planCache = buildRevisionPlan(
        candidates: candidates,
        now: now,
        budgetMinutes: _budgetMinutes,
        model: _model,
      );
      _derivedBudget = _budgetMinutes;
      _derivedMinute = minute;
      _planModel = _model;
    }
    _derivedFor = candidates;
    _derivedDay = day;
  }

  /// Deck id currently importing (one at a time keeps the counts honest).
  String? _importingDeck;

  DateTime _now() => (widget.clock ?? DateTime.now)();

  /// Re-keys the minute-based plan cache while the screen sits open.
  ///
  /// The cache is keyed by minute so a card that becomes due is picked up on
  /// the next rebuild - but nothing rebuilt without a tap, so the key alone
  /// changed nothing (r99 panel). It also rolls the daily new-card allowance
  /// over at midnight.
  Timer? _minuteTicker;

  /// The local day [_newLeftToday] was computed for; a different day means
  /// the allowance must be re-read (r101 panel: the line stayed on
  /// yesterday's count while the screen sat open across midnight).
  DateTime? _allowanceDay;

  Future<void> _refreshAllowance() async {
    final now = _now();
    final day = DateTime(now.year, now.month, now.day);
    if (_allowanceDay == day) return;
    _allowanceDay = day;
    final int introduced;
    try {
      introduced = await widget.cards.introducedSince(day);
    } catch (_) {
      // A failed read keeps the shown count; the next tick retries.
      _allowanceDay = null;
      return;
    }
    if (!mounted) return;
    setState(() {
      _newLeftToday = (CardRepository.dailyNewCardLimit - introduced).clamp(
        0,
        CardRepository.dailyNewCardLimit,
      );
      _invalidateDerived();
    });
  }

  @override
  void initState() {
    super.initState();
    unawaited(_restoreBudget());
    _load();
    _minuteTicker = Timer.periodic(const Duration(minutes: 1), (_) {
      if (!mounted) return;
      unawaited(_refreshAllowance());
      setState(() {});
    });
  }

  @override
  void dispose() {
    _minuteTicker?.cancel();
    super.dispose();
  }

  /// Applies the stored budget before the first plan is derived.
  Future<void> _restoreBudget() async {
    final settings = widget.settings;
    if (settings == null) return;
    try {
      final stored = await settings.getJson(_budgetKey);
      final minutes = stored == null ? null : int.tryParse(stored);
      if (!mounted || minutes == null || !_budgets.contains(minutes)) return;
      setState(() {
        _budgetMinutes = minutes;
        _invalidateDerived();
      });
    } catch (_) {
      // A broken settings row keeps the 30-minute default.
    }
  }

  void _setBudget(int minutes) {
    // The plan cache is already keyed by the budget and the risks/forecast
    // do not depend on it: invalidating everything here defeated the r97
    // split and re-ranked every chapter on a chip tap (r102 panel).
    setState(() => _budgetMinutes = minutes);
    unawaited(_saveBudget(minutes));
  }

  Future<void> _saveBudget(int minutes) async {
    final settings = widget.settings;
    if (settings == null) return;
    try {
      await settings.setJson(_budgetKey, '$minutes');
    } catch (_) {
      // Best effort: the chip still applies for this session.
    }
  }

  Future<void> _load() async {
    try {
      final cards = await widget.cards.plannerCards();
      final seed = await widget.seedLoader();
      // A broken deck asset must not blank the planner: the FSRS plan does
      // not depend on the memory decks (r92 panel).
      MemoryDeckLibrary decks;
      try {
        decks = await widget.deckLoader();
        // A later successful load clears the warning a failed one set.
        _decksFailed = false;
      } catch (_) {
        decks = const MemoryDeckLibrary(<MemoryDeck>[]);
        _decksFailed = true;
      }
      final now = _now();
      final day = DateTime(now.year, now.month, now.day);
      // The allowance is decoration next to the plan: a failed count keeps
      // the last shown value instead of blanking the whole planner (r105
      // panel; the minute refresh already treated it as non-fatal).
      int? newLeft;
      try {
        final introduced = await widget.cards.introducedSince(day);
        newLeft = (CardRepository.dailyNewCardLimit - introduced).clamp(
          0,
          CardRepository.dailyNewCardLimit,
        );
      } catch (_) {
        newLeft = null;
      }
      // A failed read only hides the per-deck counts: the plan itself is
      // independent of the memory decks.
      Set<String> memoryFronts;
      try {
        memoryFronts = await widget.cards.memoryCardFronts();
      } catch (_) {
        memoryFronts = const <String>{};
      }
      if (!mounted) return;
      setState(() {
        _cards = cards;
        _memoryFronts = memoryFronts;
        _allowanceDay = day;
        if (newLeft != null) _newLeftToday = newLeft;
        _seed = seed;
        _decks = decks;
        _loading = false;
        _error = null;
        _invalidateDerived();
      });
      await _loadMasteryAndModel(cards);
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _error = error;
        _loading = false;
      });
    }
  }

  /// Best-effort personalisation: mastery snapshots and the lapse model.
  /// Any failure leaves the FSRS-only ranking in place - the planner never
  /// breaks because the optional model layer failed.
  Future<void> _loadMasteryAndModel(List<PlannerCard> cards) async {
    try {
      final loader = widget.masteryLoader;
      final mastery = loader == null
          ? const <String, MasteryState>{}
          : await loader();
      if (!mounted) return;
      setState(() {
        _mastery = mastery;
        _invalidateDerived();
      });

      final settings = widget.settings;
      if (settings == null || !await revisionModelEnabled(settings)) return;
      final stored = await loadRevisionModel(settings);
      // A bounded window: the trainer only needs enough samples to beat the
      // minimum, and the whole history at a million reviews is tens of MB
      // (r96 panel).
      final reviews = await widget.reviews.recentReviews(limit: 20000);
      // Samples are per review: one heavily reviewed card could satisfy the
      // sample minimum alone, so distinct cards are required too (r96 panel).
      final distinctCards = reviews.map((review) => review.cardId).toSet();
      final data = revisionTrainingData(
        reviews: reviews,
        knownCardIds: {for (final card in cards) card.id},
      );
      // The holdout is only meaningful chronologically: train on the older
      // examples, score on the newer ones, and use the model only when it
      // beats the FSRS baseline out of sample (r96 panel).
      final chronological = data.toList()
        ..sort((a, b) {
          final byTime = a.at.compareTo(b.at);
          if (byTime != 0) return byTime;
          // Equal timestamps are common (drift stores whole seconds) and
          // List.sort is not stable: without a tie-break the holdout split
          // could differ between opens and flip the validation verdict
          // (r101 panel). The feature tuple is the sample's own identity.
          final shared = a.features.length < b.features.length
              ? a.features.length
              : b.features.length;
          for (var i = 0; i < shared; i++) {
            final byFeature = a.features[i].compareTo(b.features[i]);
            if (byFeature != 0) return byFeature;
          }
          if (a.features.length != b.features.length) {
            return a.features.length.compareTo(b.features.length);
          }
          return a.lapsed == b.lapsed ? 0 : (a.lapsed ? 1 : -1);
        });
      var validated = false;
      if (distinctCards.length >= ForgetRiskModel.minDistinctCards) {
        final rows = [
          for (final sample in chronological)
            (features: sample.features, lapsed: sample.lapsed),
        ];
        // The verdict reads only these rows and the validator: the stored
        // model decides whether it is used, not what it says, so it is not
        // part of the key (the first open saves a model and would otherwise
        // miss on the second).
        final memoKey = (
          identityHashCode(widget.validator),
          Object.hashAll([
            for (final row in rows)
              Object.hash(row.lapsed, Object.hashAll(row.features)),
          ]),
        );
        final memo = _validationMemo[memoKey];
        if (memo != null) {
          validated = memo;
        } else {
          validated = await (widget.validator ?? validateForgetRiskOffThread)(
            rows,
          );
          // Bounded: a long session with many edits keeps recently used keys.
          if (_validationMemo.length >= 8) _validationMemo.clear();
          _validationMemo[memoKey] = validated;
        }
      }
      // The window's content, not just its size: the 20k cap rolls, so an
      // equal sample count can hide a completely different set (r101).
      final windowFingerprint = Object.hashAll([
        for (final sample in chronological)
          Object.hash(sample.lapsed, Object.hashAll(sample.features)),
      ]);
      final storedWindow = await loadRevisionModelWindow(settings);
      ForgetRiskModel? model = stored.isReady && validated ? stored : null;
      if (validated &&
          data.length >= ForgetRiskModel.minSamples &&
          (!stored.isReady ||
              stored.samples < data.length ||
              storedWindow != windowFingerprint)) {
        model = await (widget.trainer ?? trainForgetRiskOffThread)(data);
        await saveRevisionModel(settings, model);
        await saveRevisionModelWindow(settings, windowFingerprint);
      }
      if (!mounted) return;
      setState(() => _model = model);
    } catch (_) {
      // Documented fallback: FSRS-only ranking (see revision_model_store).
    }
  }

  /// Cause counts per chapter from the stored cards themselves.
  ///
  /// Cached for the screen's own card list: the planner calls it from both the
  /// candidate list and the chapter covariates, and each pass allocates a map
  /// per chapter.
  Map<String, Map<String, int>> _causeCounts(List<PlannerCard> cards) {
    if (identical(cards, _cards)) {
      return _causeCountCache ??= _countCauses(cards);
    }
    return _countCauses(cards);
  }

  Map<String, Map<String, int>> _countCauses(List<PlannerCard> cards) {
    final counts = <String, Map<String, int>>{};
    for (final card in cards) {
      final chapter = card.syllabusItemId;
      final cause = card.cause;
      if (chapter == null || cause == null) continue;
      final map = counts.putIfAbsent(chapter, () => <String, int>{});
      map[cause] = (map[cause] ?? 0) + 1;
    }
    return counts;
  }

  /// Scheduled cards become plan candidates; brand-new cards (no due time)
  /// are counted separately - the plan is for work FSRS already scheduled.
  List<RevisionCandidate> _candidates() {
    final cached = _candidateCache;
    if (cached != null) return cached;
    final causes = _causeCounts(_cards);
    return _candidateCache = <RevisionCandidate>[
      for (final card in _cards)
        if (card.dueAt != null)
          RevisionCandidate(
            id: 'card-${card.id}',
            chapterId: card.syllabusItemId ?? '',
            stabilityDays: card.stability ?? 1,
            lastReviewedAt: card.lastReview ?? card.createdAt,
            dueAt: card.dueAt,
            difficulty: (card.difficulty ?? 5).round().clamp(1, 10),
            mastery: _mastery[card.syllabusItemId]?.mastery ?? 0,
            wrongStreak: _mastery[card.syllabusItemId]?.streakWrong ?? 0,
            causeCounts: causes[card.syllabusItemId] ?? const <String, int>{},
            estimatedSeconds: 45,
          ),
    ];
  }

  int get _newCardCount =>
      _newCardCountCache ??= _cards.where((card) => card.dueAt == null).length;

  /// New cards the daily cap still allows today (the queue enforces it).
  int _newLeftToday = CardRepository.dailyNewCardLimit;

  /// Fronts of the memory-deck cards already in the queue, so a deck shows
  /// what is in it and can be removed as a unit.
  Set<String> _memoryFronts = const <String>{};

  Future<void> _addDeck(MemoryDeck deck) async {
    if (_importingDeck != null) return;
    setState(() => _importingDeck = deck.id);
    try {
      final added = await importMemoryDeck(deck, widget.cards);
      // The import already committed: a refresh failure from here on must
      // not be reported as a failed import (r105 panel).
      try {
        await _load();
      } catch (_) {
        // _load keeps its own error state.
      }
      if (!mounted) return;
      final total = deck.cards.length;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            added == 0
                ? 'All $total cards were already in your queue'
                : added == total
                ? 'Added $added cards to your review queue'
                : 'Added $added of $total (the rest were already there)',
          ),
        ),
      );
    } catch (_) {
      // A failed import must say so, not just stop the spinner.
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('The deck could not be added.')),
        );
      }
    } finally {
      if (mounted) setState(() => _importingDeck = null);
    }
  }

  /// Removes the cards of one imported memory deck from the review queue.
  ///
  /// Matched by front (the import is idempotent on it) and limited to memory
  /// cards, so a mistake with the same front survives. The deck asset stays,
  /// so adding it again is the undo.
  Future<void> _removeDeck(MemoryDeck deck) async {
    final present = <String>{
      for (final card in deck.cards)
        if (_memoryFronts.contains(card.front)) card.front,
    };
    if (present.isEmpty) return;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text('Remove ${deck.title}?'),
        content: Text(
          '${present.length} card${present.length == 1 ? '' : 's'} from '
          'this deck will leave your review queue. You can add the deck '
          'again.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            key: const ValueKey('planner-deck-remove-confirm'),
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Remove'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    try {
      final removed = await widget.cards.deleteMemoryCardsByFronts(present);
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            'Removed $removed card${removed == 1 ? '' : 's'}. Add the deck '
            'again to restore them.',
          ),
        ),
      );
      await _load();
    } catch (_) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('The deck could not be removed.')),
      );
    }
  }

  /// One-tap targeted drill: the chapter's DUE, already-scheduled cards.
  ///
  /// It used to push every card of the chapter, including never-reviewed
  /// ones, bypassing the daily new-card cap and turning a 500-card chapter
  /// into a 500-item sitting (r89 panel). New cards stay in the normal queue;
  /// the drill is a short burst, so the list is also capped.
  Future<void> _drill(ChapterRevisionRisk risk) async {
    if (_opening) return;
    final now = _now();
    // A chapterless card stores a null syllabus id but is shown under the
    // empty "Other" chapter, so match null there (r95 panel).
    final chapterId = risk.chapterId.isEmpty ? null : risk.chapterId;
    // Most overdue first: the old id order drilled the oldest cards even
    // when other ones had been waiting far longer (r99 panel).
    final drillable =
        <PlannerCard>[
          for (final card in _cards)
            // dueAt non-null: a scheduled card without one is not due, and
            // the old filter served it early and unscheduled (r101 panel).
            if (card.syllabusItemId == chapterId &&
                card.phase != CardPhase.newCard.name &&
                card.dueAt != null &&
                !card.dueAt!.isAfter(now))
              card,
        ]..sort((a, b) {
          final byDue = a.dueAt!.compareTo(b.dueAt!);
          return byDue != 0 ? byDue : a.id.compareTo(b.id);
        });
    final ids = drillable.take(_drillLimit).map((card) => card.id).toList();
    if (ids.isEmpty) {
      // The button is shown for every chapter: say why nothing starts
      // instead of doing nothing (r90 panel).
      ScaffoldMessenger.maybeOf(context)?.showSnackBar(
        const SnackBar(
          content: Text(
            'Nothing to drill here: no reviewed cards of this chapter are due.',
          ),
        ),
      );
      return;
    }
    final onDrill = widget.onOpenReview;
    if (onDrill == null) {
      ScaffoldMessenger.maybeOf(context)?.showSnackBar(
        const SnackBar(
          content: Text('Targeted drill is not available on this screen.'),
        ),
      );
      return;
    }
    _opening = true;
    try {
      await onDrill(context, ids);
    } finally {
      _opening = false;
    }
    if (mounted) await _load();
  }

  Future<void> _startReview() async {
    if (_opening) return;
    // The plan's own order is what the student saw: serve exactly those cards
    // first. Recompute it here so a stale button cannot start an old plan.
    final plan = buildRevisionPlan(
      candidates: _candidates(),
      now: _now(),
      budgetMinutes: _budgetMinutes,
      model: _model,
    );
    final plannedCardIds = <int>[
      for (final entry in plan.entries)
        if (entry.candidate.id.startsWith('card-'))
          int.tryParse(entry.candidate.id.substring(5)) ?? -1,
    ].where((id) => id >= 0).toList();
    final onOpen = widget.onOpenReview;
    if (onOpen == null) {
      ScaffoldMessenger.maybeOf(context)?.showSnackBar(
        const SnackBar(
          content: Text('Review is not available on this screen.'),
        ),
      );
      return;
    }
    _opening = true;
    try {
      await onOpen(context, plannedCardIds);
    } finally {
      _opening = false;
    }
    if (mounted) await _load();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Revision plan')),
      body: PageWidth(child: _buildBody(context)),
    );
  }

  Widget _buildBody(BuildContext context) {
    final theme = Theme.of(context);
    if (_loading) {
      return const Center(child: CircularProgressIndicator());
    }
    final error = _error;
    if (error != null) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(FeatureMetrics.pageHorizontal),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                'The plan could not be loaded.',
                style: theme.textTheme.titleMedium,
              ),
              const SizedBox(height: 8),
              Text(
                '$error',
                style: theme.textTheme.bodySmall,
                textAlign: TextAlign.center,
              ),
              const SizedBox(height: 16),
              FilledButton(
                key: const ValueKey('planner-retry'),
                onPressed: () {
                  setState(() => _loading = true);
                  _load();
                },
                child: const Text('Retry'),
              ),
            ],
          ),
        ),
      );
    }

    final candidates = _candidates();
    final now = _now();
    _refreshDerived(candidates, now);
    final plan = _planCache!;
    final risks = _riskCache;
    final forecast = _forecastCache;
    final chapters = {for (final item in _seed!.items) item.id: item.title};
    final fronts = {for (final card in _cards) 'card-${card.id}': card.front};

    return ListView(
      key: const ValueKey('planner-body'),
      padding: const EdgeInsets.fromLTRB(
        FeatureMetrics.pageHorizontal,
        8,
        FeatureMetrics.pageHorizontal,
        FeatureMetrics.listBottom,
      ),
      children: [
        _PlanCard(
          plan: plan,
          chapters: chapters,
          fronts: fronts,
          budgetMinutes: _budgetMinutes,
          budgets: _budgets,
          newCardCount: _newCardCount,
          newLeftToday: _newLeftToday,
          modelSamples: _model?.isReady == true ? _model!.samples : 0,
          onBudget: _setBudget,
          onStart: _startReview,
        ),
        const SizedBox(height: FeatureMetrics.pageGap),
        _ForecastCard(forecast: forecast),
        if (risks.isNotEmpty) ...[
          const SizedBox(height: FeatureMetrics.pageGap),
          _WeakSpotsCard(risks: risks, chapters: chapters, onDrill: _drill),
        ],
        const SizedBox(height: FeatureMetrics.pageGap),
        _DecksCard(
          library: _decks!,
          importingDeck: _importingDeck,
          unavailable: _decksFailed,
          onAdd: _addDeck,
          onRemove: _removeDeck,
          memoryFronts: _memoryFronts,
        ),
      ],
    );
  }
}

class _PlanCard extends StatelessWidget {
  const _PlanCard({
    required this.plan,
    required this.chapters,
    required this.fronts,
    required this.budgetMinutes,
    required this.budgets,
    required this.newCardCount,
    required this.newLeftToday,
    required this.modelSamples,
    required this.onBudget,
    required this.onStart,
  });

  final RevisionPlan plan;
  final Map<String, String> chapters;
  final Map<String, String> fronts;
  final int budgetMinutes;
  final List<int> budgets;
  final int newCardCount;
  final int newLeftToday;

  /// Reviews the lapse model trained on (0 = FSRS-only ranking).
  final int modelSamples;
  final ValueChanged<int> onBudget;
  final VoidCallback onStart;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return Card(
      key: const ValueKey('planner-plan'),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Heading("Today's plan", style: theme.textTheme.titleMedium),
            const SizedBox(height: 4),
            Text(
              plan.isEmpty
                  // Cards can exist and still be scheduled ahead: this is
                  // the backlog-cleared state, not an empty database.
                  ? 'Nothing is due right now.'
                  : '${plan.entries.length} item${plan.entries.length == 1 ? '' : 's'} '
                        '\u2013 about ${plan.totalMinutes} min',
              style: theme.textTheme.bodySmall?.copyWith(
                color: scheme.onSurfaceVariant,
              ),
            ),
            const SizedBox(height: 12),
            if (plan.entries.isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(bottom: 8),
                child: Text(
                  // With nothing left, a 100% line says nothing: say the
                  // plan clears the backlog instead (r94 panel).
                  plan.leftOut == 0
                      ? 'This plan clears the due backlog.'
                      : 'If you stop after this plan, expected recall of '
                            'what is left is '
                            '${(plan.expectedRecallAfter * 100).round()}%.',
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: scheme.onSurfaceVariant,
                  ),
                ),
              ),
            Wrap(
              spacing: 8,
              children: [
                for (final minutes in budgets)
                  ChoiceChip(
                    key: ValueKey('planner-budget-$minutes'),
                    label: Text('$minutes min'),
                    selected: minutes == budgetMinutes,
                    onSelected: (_) => onBudget(minutes),
                  ),
              ],
            ),
            for (final entry in plan.entries.take(8))
              Padding(
                padding: const EdgeInsets.only(top: 8),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Icon(
                      entry.kind == RevisionKind.review
                          ? Icons.replay
                          : Icons.fitness_center,
                      size: 18,
                      color: scheme.primary,
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            fronts[entry.candidate.id] ?? 'Card',
                            style: theme.textTheme.bodyMedium,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                          ),
                          Text(
                            [
                              entry.kind == RevisionKind.review
                                  ? 'Due review'
                                  : 'Weak-topic practice',
                              if (chapters[entry.candidate.chapterId] != null)
                                chapters[entry.candidate.chapterId]!,
                            ].join(' · '),
                            style: theme.textTheme.labelSmall?.copyWith(
                              color: scheme.onSurfaceVariant,
                            ),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(width: 8),
                    Text(
                      '${entry.minutes}m',
                      style: theme.textTheme.labelMedium,
                    ),
                  ],
                ),
              ),
            if (plan.entries.length > 8)
              Padding(
                padding: const EdgeInsets.only(top: 8),
                child: Text(
                  'and ${plan.entries.length - 8} more in the plan',
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: scheme.onSurfaceVariant,
                  ),
                ),
              ),
            const SizedBox(height: 12),
            if (newCardCount > 0)
              Padding(
                padding: const EdgeInsets.only(bottom: 8),
                child: Text(
                  '$newCardCount new card${newCardCount == 1 ? '' : 's'} waiting · '
                  '$newLeftToday left today',
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: scheme.onSurfaceVariant,
                  ),
                ),
              ),
            if (modelSamples > 0)
              Padding(
                padding: const EdgeInsets.only(bottom: 8),
                child: Text(
                  'Ranked by your own forgetting pattern '
                  '($modelSamples reviews, on this device).',
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: scheme.onSurfaceVariant,
                  ),
                ),
              ),
            FilledButton.icon(
              key: const ValueKey('planner-start'),
              // An empty plan opens the whole queue - exactly right when new
              // cards are waiting (the line above tells the student to start),
              // wrong when there is nothing to serve at all (r91 panel).
              // New cards held by the daily allowance cannot be served
              // either: the tap used to open a queue that had nothing (r96).
              onPressed:
                  plan.isEmpty && (newCardCount == 0 || newLeftToday == 0)
                  ? null
                  : onStart,
              style: FilledButton.styleFrom(
                minimumSize: const Size.fromHeight(
                  FeatureMetrics.controlHeight,
                ),
              ),
              icon: const Icon(Icons.play_arrow),
              label: const Text('Start review'),
            ),
          ],
        ),
      ),
    );
  }
}

class _ForecastCard extends StatelessWidget {
  const _ForecastCard({required this.forecast});

  final List<ForecastDay> forecast;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final maxDue = forecast.fold<int>(
      0,
      (max, day) => day.dueCount > max ? day.dueCount : max,
    );
    return Card(
      key: const ValueKey('planner-forecast'),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Heading('Next 7 days', style: theme.textTheme.titleMedium),
            const SizedBox(height: 4),
            Text(
              'Scheduled load and what you stand to forget if nothing is reviewed.',
              style: theme.textTheme.bodySmall?.copyWith(
                color: scheme.onSurfaceVariant,
              ),
            ),
            const SizedBox(height: 12),
            for (var i = 0; i < forecast.length; i++)
              Padding(
                padding: const EdgeInsets.only(bottom: 8),
                child: Row(
                  children: [
                    SizedBox(
                      width: 56,
                      child: Text(
                        i == 0 ? 'Today' : '+$i d',
                        style: theme.textTheme.labelMedium,
                      ),
                    ),
                    if (_isSpike(forecast, i))
                      Padding(
                        padding: const EdgeInsets.only(right: 4),
                        child: Tooltip(
                          message: 'Heavy day - plan a longer session',
                          child: Icon(
                            Icons.warning_amber_rounded,
                            key: ValueKey('planner-forecast-spike-$i'),
                            size: 14,
                            color: scheme.error,
                          ),
                        ),
                      ),
                    Expanded(
                      // The count is in the text beside the bar: a
                      // percentage relative to the tallest day means
                      // nothing to TalkBack (r101 panel).
                      child: ExcludeSemantics(
                        child: ClipRRect(
                          borderRadius: BorderRadius.circular(4),
                          child: LinearProgressIndicator(
                            key: ValueKey('planner-forecast-bar-$i'),
                            value: maxDue == 0
                                ? 0
                                : forecast[i].dueCount / maxDue,
                            minHeight: 8,
                            backgroundColor: scheme.surfaceContainerHighest,
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
                    SizedBox(
                      width: 100,
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.end,
                        children: [
                          Text(
                            '${forecast[i].dueCount} due',
                            style: theme.textTheme.labelMedium,
                          ),
                          // Rounded to 0 the risk line read "1 due / 0 at
                          // risk": below half a question it says nothing
                          // (r94 panel).
                          if (forecast[i].dueCount > 0 &&
                              forecast[i].expectedForgetting >= 0.5)
                            Text(
                              '${forecast[i].expectedForgetting.round()} at risk',
                              key: ValueKey('planner-forecast-risk-$i'),
                              style: theme.textTheme.labelSmall?.copyWith(
                                color: scheme.onSurfaceVariant,
                              ),
                            ),
                          if (forecast[i].dueCount > 0 &&
                              forecast[i].estimatedMinutes > 0)
                            Text(
                              '~${forecast[i].estimatedMinutes} min',
                              key: ValueKey('planner-forecast-minutes-$i'),
                              style: theme.textTheme.labelSmall?.copyWith(
                                color: scheme.onSurfaceVariant,
                              ),
                            ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
          ],
        ),
      ),
    );
  }

  /// A day is a spike when its load is at least double the mean of the other
  /// loaded days (and worth warning about at all).
  static bool _isSpike(List<ForecastDay> forecast, int index) {
    final loaded = forecast.where((day) => day.dueCount > 0).toList();
    if (loaded.length < 3) return false;
    final day = forecast[index];
    if (day.dueCount < 5) return false;
    final others = loaded.where((other) => other != day).toList();
    if (others.isEmpty) return false;
    final mean =
        others.fold<int>(0, (sum, other) => sum + other.dueCount) /
        others.length;
    return day.dueCount >= 2 * mean;
  }
}

class _DecksCard extends StatelessWidget {
  const _DecksCard({
    required this.library,
    required this.importingDeck,
    required this.onAdd,
    required this.onRemove,
    required this.memoryFronts,
    this.unavailable = false,
  });

  final MemoryDeckLibrary library;

  /// The deck asset could not be read this time.
  final bool unavailable;
  final String? importingDeck;
  final ValueChanged<MemoryDeck> onAdd;
  final ValueChanged<MemoryDeck> onRemove;

  /// Fronts already in the queue: a deck's Add becomes Added and offers
  /// Remove once any of its cards are there.
  final Set<String> memoryFronts;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return Card(
      key: const ValueKey('planner-decks'),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Heading('Memory decks', style: theme.textTheme.titleMedium),
            const SizedBox(height: 4),
            Text(
              'Front/back cards that must be memorised. They join the same '
              'spaced-repetition queue as your mistakes.',
              style: theme.textTheme.bodySmall?.copyWith(
                color: scheme.onSurfaceVariant,
              ),
            ),
            if (unavailable)
              Padding(
                padding: const EdgeInsets.only(top: 8),
                child: Text(
                  'Memory decks could not be read. The plan above is '
                  'unaffected.',
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: scheme.error,
                  ),
                ),
              ),
            for (final deck in library.decks)
              Builder(
                builder: (context) {
                  final added = deck.cards
                      .where((card) => memoryFronts.contains(card.front))
                      .length;
                  final all = added == deck.cards.length;
                  return Padding(
                    padding: const EdgeInsets.only(top: 12),
                    child: Row(
                      children: [
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                deck.title,
                                style: theme.textTheme.bodyMedium,
                              ),
                              Text(
                                '${deck.subject} · ${deck.cards.length} cards'
                                '${added == 0 ? '' : ' · $added in your queue'}',
                                style: theme.textTheme.labelSmall?.copyWith(
                                  color: scheme.onSurfaceVariant,
                                ),
                              ),
                            ],
                          ),
                        ),
                        const SizedBox(width: 8),
                        if (added > 0)
                          TextButton(
                            key: ValueKey('planner-deck-remove-${deck.id}'),
                            onPressed: importingDeck == null
                                ? () => onRemove(deck)
                                : null,
                            child: Text(
                              'Remove',
                              semanticsLabel: 'Remove ${deck.title}',
                            ),
                          ),
                        FilledButton.tonal(
                          key: ValueKey('planner-deck-${deck.id}'),
                          onPressed: importingDeck == null && !all
                              ? () => onAdd(deck)
                              : null,
                          child: importingDeck == deck.id
                              ? const SizedBox(
                                  width: 16,
                                  height: 16,
                                  child: CircularProgressIndicator(
                                    strokeWidth: 2,
                                  ),
                                )
                              // The deck name is a sibling text: by control,
                              // every Add button read the same (r100 panel).
                              : Text(
                                  all ? 'Added' : 'Add',
                                  semanticsLabel: all
                                      ? '${deck.title} already added'
                                      : 'Add ${deck.title}',
                                ),
                        ),
                      ],
                    ),
                  );
                },
              ),
          ],
        ),
      ),
    );
  }
}

/// Validator verdicts from earlier planner opens.
///
/// Validating fits a holdout model (400 epochs); repeating it on every open
/// for an unchanged stored model and review history was pure repeat work
/// (r99 panel). The key is everything the verdict reads: the stored model's
/// sample count, the window's size and span, the distinct-card count and the
/// validator itself (tests inject their own).
final Map<Object, bool> _validationMemo = <Object, bool>{};

/// Plain-language read of a chapter's risk from recorded data only.
///
/// Names the dominant tagged cause when it clearly dominates, a wrong
/// streak worth a drill, or today's due count - never a fabricated pattern.
String revisionCoachLine(ChapterRevisionRisk risk) {
  final fragments = <String>[];
  String? topCode;
  var topCount = 0;
  var total = 0;
  for (final entry in risk.causes.entries) {
    total += entry.value;
    if (entry.value > topCount) {
      topCount = entry.value;
      topCode = entry.key;
    }
  }
  // A strict majority: at exactly half the causes tie and "Mostly" would
  // name one of them arbitrarily (r95 panel).
  if (topCode != null && total >= 2 && topCount * 2 > total) {
    fragments.add('Mostly ${CauseCodes.hints[topCode] ?? topCode} here.');
  }
  final driver = risk.topDriver;
  if (driver != null && fragments.length < 2) {
    fragments.add('Your own pattern points at $driver.');
  }
  // The streak hint is the most actionable line: first, so the two-fragment
  // cut never drops it (appended last it vanished whenever a cause and a
  // driver already filled both slots - r97 panel).
  // Only when the drill can actually serve something: the button is shown
  // for every chapter, but with nothing due it can only say so (r99 panel).
  if (risk.worstWrongStreak >= 3 && risk.dueCount > 0) {
    fragments.insert(0, 'Several wrong in a row - a short drill helps now.');
  }
  if (risk.dueCount > 0) {
    fragments.add('${risk.dueCount} due today.');
  }
  if (fragments.isEmpty) return 'No clear pattern yet.';
  return fragments.take(2).join(' ');
}

/// Where forgetting is most likely next, strongest first.
class _WeakSpotsCard extends StatelessWidget {
  const _WeakSpotsCard({
    required this.risks,
    required this.chapters,
    this.onDrill,
  });

  final List<ChapterRevisionRisk> risks;
  final Map<String, String> chapters;

  /// One-tap drill for a chapter, when the caller can start a session.
  final void Function(ChapterRevisionRisk risk)? onDrill;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return Card(
      key: const ValueKey('planner-weakspots'),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Heading('Weak spots', style: theme.textTheme.titleMedium),
            const SizedBox(height: 4),
            Text(
              'Chapters where your answers are most likely to be forgotten next.',
              style: theme.textTheme.bodySmall?.copyWith(
                color: scheme.onSurfaceVariant,
              ),
            ),
            for (final risk in risks.take(5))
              Padding(
                padding: const EdgeInsets.only(top: 12),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            chapters[risk.chapterId] ??
                                (risk.chapterId.isEmpty
                                    ? 'Other'
                                    : risk.chapterId),
                            style: theme.textTheme.bodyMedium,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                          Text(
                            revisionCoachLine(risk),
                            style: theme.textTheme.bodySmall?.copyWith(
                              color: scheme.onSurfaceVariant,
                            ),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(width: 8),
                    Column(
                      crossAxisAlignment: CrossAxisAlignment.end,
                      children: [
                        Text(
                          // A model score out of 100, not a calibrated
                          // probability: the model only re-ranks the FSRS
                          // order (r94 panel). Banded, so a low value does
                          // not read as an alarm (r96 panel).
                          'risk ${(risk.riskScore * 100).round()}/100',
                          style: theme.textTheme.labelMedium?.copyWith(
                            color: risk.riskScore >= 0.67
                                ? scheme.error
                                : risk.riskScore >= 0.34
                                ? scheme.onSurface
                                : scheme.onSurfaceVariant,
                          ),
                        ),
                        if (onDrill != null)
                          TextButton(
                            key: ValueKey('planner-drill-${risk.chapterId}'),
                            onPressed: () => onDrill!(risk),
                            style: TextButton.styleFrom(
                              minimumSize: const Size(48, 32),
                              padding: const EdgeInsets.symmetric(
                                horizontal: 8,
                              ),
                            ),
                            // Same: the chapter is a sibling, so name it in
                            // the button itself (r100 panel).
                            child: Text(
                              'Drill',
                              semanticsLabel:
                                  'Drill ${chapters[risk.chapterId] ?? (risk.chapterId.isEmpty ? 'Other' : risk.chapterId)}',
                            ),
                          ),
                      ],
                    ),
                  ],
                ),
              ),
            // The list stops at five: say how many chapters are behind it
            // instead of ending silently (r96 panel).
            if (risks.length > 5)
              Padding(
                padding: const EdgeInsets.only(top: 8),
                child: Text(
                  'and ${risks.length - 5} more '
                  'chapter${risks.length - 5 == 1 ? '' : 's'}',
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: scheme.onSurfaceVariant,
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}
