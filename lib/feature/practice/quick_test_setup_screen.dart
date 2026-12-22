/// Configures a quick test before it starts: exam, chapters, length and time.
///
/// The test itself is [QuickTestScreen], unchanged; this screen only collects
/// its parameters so the fixed 10-question/15-minute default is no longer the
/// only option (r92 panel: no sectional or custom tests).
library;

import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../../core/question/question.dart';
import '../../core/syllabus/syllabus_seed.dart';
import '../../data/repositories/question_repository.dart';
import '../../data/repositories/study_repository.dart';
import '../common/feature_metrics.dart';
import '../common/semantics_text.dart';
import '../syllabus/syllabus_seed_loader.dart';
import 'question_pack_loader.dart';
import 'quick_test_screen.dart';

/// Exam filter values the bank uses, with their labels.
const Map<String, String> quickTestExams = <String, String>{
  'NEET': 'NEET',
  'JEE_MAIN': 'JEE Main',
  // The bank's stored tag is JEE_ADV (not JEE_ADVANCED): a chip with the
  // wrong token matched no rows (r93 panel).
  'JEE_ADV': 'JEE Advanced',
};

/// Difficulty bands offered, as bank difficulty values (1 easiest).
const Map<String, Set<int>> quickTestDifficultyBands = <String, Set<int>>{
  'Easy': <int>{1, 2},
  'Medium': <int>{3},
  'Hard': <int>{4, 5},
};

/// Question counts offered.
const List<int> quickTestCounts = <int>[10, 15, 30, 45];

/// Durations offered, in minutes.
const List<int> quickTestMinutes = <int>[10, 15, 30, 45];

/// Setup form for a quick test.
class QuickTestSetupScreen extends StatefulWidget {
  const QuickTestSetupScreen({
    super.key,
    required this.questions,
    this.loader,
    this.settings,
    this.examFilter,
    this.seedLoader,
    this.now,
    this.onAddMistake,
  });

  final QuestionRepository questions;
  final QuestionPackLoader? loader;
  final SettingsRepository? settings;

  /// Exam the practice session was filtered to, preselected here.
  final String? examFilter;

  /// Syllabus loader for the chapter picker; tests inject one.
  final SyllabusSeedLoader? seedLoader;

  /// Clock for the session seed; tests pin it.
  final DateTime Function()? now;

  /// Files a wrong quick-test answer as a Vault card; null hides it.
  final Future<void> Function(Question)? onAddMistake;

  @override
  State<QuickTestSetupScreen> createState() => _QuickTestSetupScreenState();
}

class _QuickTestSetupScreenState extends State<QuickTestSetupScreen> {
  int _count = quickTestCounts.first;
  int _minutes = quickTestMinutes[1];
  late String? _exam = widget.examFilter;
  String? _difficulty;
  bool _untimed = false;
  final Set<String> _chapters = <String>{};
  late final Future<SyllabusSeed> _seed =
      (widget.seedLoader ?? loadSyllabusSeed)();

  /// One subject makes a quick test a section test (JEE/NEET papers are
  /// sat section by section); null draws from every subject.
  String? _subject;
  List<String> _subjects = const <String>[];

  @override
  void initState() {
    super.initState();
    unawaited(_loadSubjects());
  }

  Future<void> _loadSubjects() async {
    try {
      final seed = await _seed;
      final subjects = <String>{
        for (final item in seed.items) item.subject,
      }.toList()..sort();
      if (mounted) setState(() => _subjects = subjects);
    } catch (_) {
      // An unreadable seed only hides the chips; the test still starts.
    }
  }

  Future<void> _pickChapters() async {
    final seed = await _seed;
    if (!mounted) return;
    final picked = await Navigator.of(context).push<Set<String>>(
      MaterialPageRoute<Set<String>>(
        builder: (context) =>
            _ChapterPicker(seed: seed, initial: _chapters, subject: _subject),
      ),
    );
    if (picked == null || !mounted) return;
    setState(() {
      _chapters
        ..clear()
        ..addAll(picked);
    });
  }

  Future<void> _start() async {
    final now = (widget.now ?? DateTime.now)();
    var chapterIds = _chapters.isEmpty ? null : Set<String>.of(_chapters);
    if (chapterIds == null && _subject != null) {
      // A section test over every chapter of the subject.
      final seed = await _seed;
      chapterIds = <String>{
        for (final item in seed.items)
          if (item.subject == _subject) item.id,
      };
    }
    if (!mounted) return;
    Navigator.of(context).push<void>(
      MaterialPageRoute<void>(
        builder: (context) => QuickTestScreen(
          questions: widget.questions,
          loader: widget.loader,
          settings: widget.settings,
          examFilter: _exam,
          questionCount: _count,
          duration: _untimed ? Duration.zero : Duration(minutes: _minutes),
          difficulties: _difficulty == null
              ? null
              : quickTestDifficultyBands[_difficulty!],
          chapterIds: chapterIds,
          onAddMistake: widget.onAddMistake,
          sessionSeed: now.millisecondsSinceEpoch & 0x7fffffff,
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Scaffold(
      appBar: AppBar(title: const Text('Quick test setup')),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(
          FeatureMetrics.pageHorizontal,
          FeatureMetrics.controlGap,
          FeatureMetrics.pageHorizontal,
          FeatureMetrics.listBottom,
        ),
        children: [
          Heading('Exam', style: theme.textTheme.titleSmall),
          const SizedBox(height: FeatureMetrics.controlGap),
          Wrap(
            spacing: FeatureMetrics.controlGap,
            runSpacing: FeatureMetrics.controlGap,
            children: [
              ChoiceChip(
                key: const ValueKey('quick-setup-exam-any'),
                label: const Text('Any'),
                selected: _exam == null,
                onSelected: (_) => setState(() => _exam = null),
              ),
              for (final entry in quickTestExams.entries)
                ChoiceChip(
                  key: ValueKey('quick-setup-exam-${entry.key}'),
                  label: Text(entry.value),
                  selected: _exam == entry.key,
                  onSelected: (_) => setState(() => _exam = entry.key),
                ),
            ],
          ),
          const SizedBox(height: FeatureMetrics.pageGap),
          Heading('Difficulty', style: theme.textTheme.titleSmall),
          const SizedBox(height: FeatureMetrics.controlGap),
          Wrap(
            spacing: FeatureMetrics.controlGap,
            runSpacing: FeatureMetrics.controlGap,
            children: [
              ChoiceChip(
                key: const ValueKey('quick-setup-difficulty-any'),
                label: const Text('Any'),
                selected: _difficulty == null,
                onSelected: (_) => setState(() => _difficulty = null),
              ),
              for (final band in quickTestDifficultyBands.keys)
                ChoiceChip(
                  key: ValueKey('quick-setup-difficulty-$band'),
                  label: Text(band),
                  selected: _difficulty == band,
                  onSelected: (_) => setState(() => _difficulty = band),
                ),
            ],
          ),
          if (_subjects.isNotEmpty) ...[
            const SizedBox(height: FeatureMetrics.pageGap),
            Heading('Subject', style: theme.textTheme.titleSmall),
            const SizedBox(height: FeatureMetrics.controlGap),
            Wrap(
              spacing: FeatureMetrics.controlGap,
              runSpacing: FeatureMetrics.controlGap,
              children: [
                ChoiceChip(
                  key: const ValueKey('quick-setup-subject-any'),
                  label: const Text('Any'),
                  selected: _subject == null,
                  onSelected: (_) => setState(() => _subject = null),
                ),
                for (final subject in _subjects)
                  ChoiceChip(
                    key: ValueKey('quick-setup-subject-$subject'),
                    label: Text(subject),
                    selected: _subject == subject,
                    onSelected: (_) => setState(() => _subject = subject),
                  ),
              ],
            ),
          ],
          const SizedBox(height: FeatureMetrics.pageGap),
          Heading('Questions', style: theme.textTheme.titleSmall),
          const SizedBox(height: FeatureMetrics.controlGap),
          SegmentedButton<int>(
            key: const ValueKey('quick-setup-count'),
            segments: [
              for (final count in quickTestCounts)
                ButtonSegment<int>(value: count, label: Text('$count')),
            ],
            selected: <int>{_count},
            onSelectionChanged: (selection) =>
                setState(() => _count = selection.single),
          ),
          const SizedBox(height: FeatureMetrics.pageGap),
          Row(
            children: [
              Expanded(
                child: Heading('Time', style: theme.textTheme.titleSmall),
              ),
              // A practice mode, not an exam simulation: untimed drills are
              // part of the full testing environment the brief asks for.
              FilterChip(
                key: const ValueKey('quick-setup-untimed'),
                label: const Text('Untimed'),
                selected: _untimed,
                onSelected: (selected) => setState(() => _untimed = selected),
              ),
            ],
          ),
          const SizedBox(height: FeatureMetrics.controlGap),
          SegmentedButton<int>(
            key: const ValueKey('quick-setup-minutes'),
            // Inert while untimed: the choice stays visible.
            onSelectionChanged: _untimed
                ? null
                : (selection) => setState(() => _minutes = selection.single),
            segments: [
              for (final minutes in quickTestMinutes)
                ButtonSegment<int>(value: minutes, label: Text('$minutes min')),
            ],
            selected: <int>{_minutes},
          ),
          const SizedBox(height: FeatureMetrics.pageGap),
          Heading('Chapters', style: theme.textTheme.titleSmall),
          const SizedBox(height: FeatureMetrics.controlGap),
          OutlinedButton.icon(
            key: const ValueKey('quick-setup-chapters'),
            onPressed: _pickChapters,
            icon: const Icon(Icons.menu_book_outlined),
            label: Text(
              _chapters.isEmpty
                  ? 'All chapters'
                  : '${_chapters.length} chapter'
                        '${_chapters.length == 1 ? '' : 's'} selected',
            ),
          ),
          const SizedBox(height: FeatureMetrics.sectionGap),
          FilledButton.icon(
            key: const ValueKey('quick-setup-start'),
            onPressed: _start,
            icon: const Icon(Icons.play_circle_outline),
            label: const Text('Start test'),
            style: FilledButton.styleFrom(
              minimumSize: const Size.fromHeight(FeatureMetrics.controlHeight),
            ),
          ),
        ],
      ),
    );
  }
}

/// Full-screen multi-select of syllabus chapters, grouped by subject.
class _ChapterPicker extends StatefulWidget {
  const _ChapterPicker({
    required this.seed,
    required this.initial,
    this.subject,
  });

  final SyllabusSeed seed;
  final Set<String> initial;

  /// Narrows the list to one subject's chapters (the section chips).
  final String? subject;

  @override
  State<_ChapterPicker> createState() => _ChapterPickerState();
}

class _ChapterPickerState extends State<_ChapterPicker> {
  late final Set<String> _selected = Set<String>.of(widget.initial);
  final TextEditingController _search = TextEditingController();

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final query = _search.text.trim().toLowerCase();
    final items = [
      for (final item in widget.seed.items)
        if ((widget.subject == null || item.subject == widget.subject) &&
            (query.isEmpty ||
                item.title.toLowerCase().contains(query) ||
                item.subject.toLowerCase().contains(query)))
          item,
    ];
    return Scaffold(
      appBar: AppBar(
        title: const Text('Chapters'),
        actions: [
          TextButton(
            key: const ValueKey('chapter-picker-done'),
            onPressed: () => Navigator.of(context).pop(_selected),
            child: const Text('Done'),
          ),
        ],
      ),
      body: Column(
        children: [
          Padding(
            padding: const EdgeInsets.all(FeatureMetrics.pageHorizontal),
            child: TextField(
              key: const ValueKey('chapter-picker-search'),
              controller: _search,
              onChanged: (_) => setState(() {}),
              decoration: const InputDecoration(
                labelText: 'Search a chapter or subject',
                prefixIcon: Icon(Icons.search),
              ),
            ),
          ),
          Expanded(
            child: items.isEmpty
                ? Center(
                    child: Text(
                      'No chapter matches.',
                      style: theme.textTheme.bodyMedium,
                    ),
                  )
                : ListView.builder(
                    itemCount: items.length,
                    itemBuilder: (context, index) {
                      final item = items[index];
                      return CheckboxListTile(
                        key: ValueKey('chapter-picker-${item.id}'),
                        value: _selected.contains(item.id),
                        onChanged: (checked) => setState(() {
                          if (checked == true) {
                            _selected.add(item.id);
                          } else {
                            _selected.remove(item.id);
                          }
                        }),
                        title: Text(
                          item.title,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                        ),
                        subtitle: Text(item.subject),
                      );
                    },
                  ),
          ),
        ],
      ),
    );
  }
}
