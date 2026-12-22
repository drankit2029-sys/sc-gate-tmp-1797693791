/// The practice screen's question header and answer view, split out of it.
///
/// A part extension of the same library: it reaches the state's private
/// fields through the [_update] bridge while the state class keeps the run
/// and grading logic (r98 panel: god classes).
part of 'practice_screen.dart';

extension _PracticeQuestionView on _PracticeScreenState {
  /// Filter chips, the question counter and the session progress bar:
  /// the header half of [_questionView], split out so neither grows
  /// past a screenful (r94 panel).
  Widget _questionHeader(BuildContext context) {
    final theme = Theme.of(context);
    final progress = (_index + 1) / _session.length;
    final topics = _chapterTopics;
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
          if (_allRows.isNotEmpty) ...[
            SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: Row(
                children: [
                  if (_chapterFilter != null)
                    Padding(
                      padding: const EdgeInsets.only(right: 8),
                      child: featureFilterChip(
                        context,
                        key: const ValueKey('practice-filter-chapter'),
                        label: _chapterTitle ?? 'This chapter',
                        selected: true,
                        onSelected: (_) => _setChapterFilter(null),
                      ),
                    ),
                  for (final exam in const <String>[
                    'NEET',
                    'JEE_MAIN',
                    'JEE_ADV',
                  ])
                    Padding(
                      padding: const EdgeInsets.only(right: 8),
                      child: featureFilterChip(
                        context,
                        key: ValueKey('practice-filter-exam-$exam'),
                        label: _PracticeScreenState._examLabel(exam),
                        selected: _examFilter == exam,
                        onSelected: (selected) =>
                            _setExamFilter(selected ? exam : null),
                      ),
                    ),
                  Padding(
                    padding: const EdgeInsets.only(right: 8),
                    child: featureFilterChip(
                      context,
                      key: const ValueKey('practice-filter-weak'),
                      // Mastery is stored and filtered per chapter (question.chapterId):
                      // the chip must not promise topic granularity (r103 panel).
                      label: 'Weak chapters',
                      selected: _weakOnly,
                      onSelected: _setWeakOnly,
                    ),
                  ),
                  Padding(
                    padding: const EdgeInsets.only(right: 8),
                    child: featureFilterChip(
                      context,
                      key: const ValueKey('practice-filter-hardest'),
                      label: 'Hardest (D5)',
                      selected: _hardestOnly,
                      onSelected: _setHardestOnly,
                    ),
                  ),
                  Padding(
                    padding: const EdgeInsets.only(right: 8),
                    child: featureFilterChip(
                      context,
                      key: const ValueKey('practice-filter-more'),
                      label: _typeFilter.isEmpty && _difficultyFilter.isEmpty
                          ? 'More filters'
                          : 'Filters (${_typeFilter.length + _difficultyFilter.length})',
                      selected:
                          _typeFilter.isNotEmpty ||
                          _difficultyFilter.isNotEmpty,
                      onSelected: (_) => _openMoreFilters(),
                    ),
                  ),
                  for (final subject in <String?>[null, ..._subjects])
                    Padding(
                      padding: const EdgeInsets.only(right: 8),
                      child: featureFilterChip(
                        context,
                        key: ValueKey('practice-filter-${subject ?? 'all'}'),
                        label: subject == null ? 'All' : _subjectLabel(subject),
                        selected: _subjectFilter == subject,
                        onSelected: (_) => _setSubjectFilter(subject),
                      ),
                    ),
                ],
              ),
            ),
            // Only a chapter with something to narrow to gets a topic
            // row: one topic (or none) would be a chip that changes
            // nothing.
            if (topics.length >= 2 || _topicFilter != null) ...[
              const SizedBox(height: 8),
              SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                child: Row(
                  children: [
                    Padding(
                      padding: const EdgeInsets.only(right: 8),
                      child: featureFilterChip(
                        context,
                        key: const ValueKey('practice-topic-all'),
                        label: 'All topics',
                        selected: _topicFilter == null,
                        onSelected: (_) => _setTopicFilter(null),
                      ),
                    ),
                    for (final topic in topics)
                      Padding(
                        padding: const EdgeInsets.only(right: 8),
                        child: featureFilterChip(
                          context,
                          key: ValueKey('practice-topic-$topic'),
                          label: _topicLabel(topic),
                          selected: _topicFilter == topic,
                          onSelected: (_) => _setTopicFilter(topic),
                        ),
                      ),
                  ],
                ),
              ),
            ],
            const SizedBox(height: 8),
          ],
          Row(
            children: [
              Expanded(
                child: Heading(
                  'Question ${_index + 1} of ${_session.length}',
                  style: theme.textTheme.labelLarge,
                ),
              ),
              Text(
                _tally.attempted == 0
                    ? 'No answers yet'
                    : '${_tally.correct} correct so far',
                style: theme.textTheme.labelMedium?.copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          ClipRRect(
            borderRadius: BorderRadius.circular(4),
            child: TweenAnimationBuilder<double>(
              tween: Tween(begin: 0, end: progress),
              duration: MotionTokens.durationOf(context, MotionTokens.progress),
              curve: MotionTokens.progressCurve,
              builder: (context, value, _) => LinearProgressIndicator(
                value: value,
                minHeight: 6,
                semanticsLabel: 'Practice progress',
                // Progress semantics parse this as a number: a bare
                // percent, never the word "percent" (scheduler assert).
                semanticsValue: '${(value * 100).round()}',
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _questionView(BuildContext context) {
    final theme = Theme.of(context);
    final question = _current;
    final orderedKeys = _selected.toList();
    final expectedOrder = question.answer is OrderedAnswer
        ? (question.answer as OrderedAnswer).items
        : const <String>[];
    bool orderingCorrectAt(String key) {
      final position = orderedKeys.indexOf(key);
      return position >= 0 &&
          position < expectedOrder.length &&
          expectedOrder[position] == key;
    }

    return Column(
      key: ValueKey('practice-question-${question.id}'),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _questionHeader(context),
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
                _MetaRow(
                  question: question,
                  chapterTitle: _chapterTitles[question.chapterId],
                ),
                const SizedBox(height: 12),
                if (question.parentId != null)
                  FutureBuilder<String?>(
                    future: _passageFor(question.parentId!),
                    builder: (context, snapshot) {
                      final passage = snapshot.data;
                      if (passage == null) return const SizedBox.shrink();
                      return PassagePanel(
                        passage: passage,
                        panelKey: const ValueKey('practice-passage'),
                      );
                    },
                  ),
                Semantics(
                  // The session swaps the question without moving focus:
                  // the attempt shell announces its stem for the same
                  // reason (r106 critic).
                  liveRegion: true,
                  child: Text(
                    question.stem,
                    key: const ValueKey('practice-stem'),
                    style: theme.textTheme.titleMedium,
                  ),
                ),
                if (question.imageAsset != null) ...[
                  const SizedBox(height: 12),
                  QuestionDiagram(
                    asset: question.imageAsset!,
                    caption: question.imageCaption,
                    alt: question.imageAlt,
                    imageKey: const ValueKey('practice-diagram'),
                  ),
                ],
                const SizedBox(height: 16),
                if (question.answer is OptionAnswer)
                  for (final display in displayOptions(question))
                    Padding(
                      padding: const EdgeInsets.only(bottom: 8),
                      child: _OptionTile(
                        option: display.option,
                        label: display.label,
                        selected: _selected.contains(display.option.key),
                        checked: _checked,
                        isCorrect:
                            _grade != null &&
                            (question.answer as OptionAnswer).keys.contains(
                              display.option.key,
                            ),
                        multi: question.type == QuestionType.mcqMulti,
                        onTap: _checked
                            ? null
                            : () => _update(() {
                                if (question.type == QuestionType.mcqMulti) {
                                  if (!_selected.remove(display.option.key)) {
                                    _selected.add(display.option.key);
                                  }
                                } else {
                                  _selected
                                    ..clear()
                                    ..add(display.option.key);
                                }
                              }),
                      ),
                    )
                else if (question.answer is OrderedAnswer)
                  for (final option in question.options)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 8),
                      child: _OptionTile(
                        option: option,
                        // A placed item shows its rank, so "tap in order"
                        // is verifiable at a glance.
                        label: _selected.contains(option.key)
                            ? '${orderedKeys.indexOf(option.key) + 1}'
                            : option.key,
                        selected: _selected.contains(option.key),
                        checked: _checked,
                        // Per position, not false: a fully correct order
                        // painted every tile as wrong (r105 panel).
                        isCorrect: orderingCorrectAt(option.key),
                        multi: true,
                        onTap: _checked
                            ? null
                            : () => _update(() {
                                if (!_selected.remove(option.key)) {
                                  _selected.add(option.key);
                                }
                              }),
                      ),
                    )
                else if (question.answer is NumericAnswer)
                  TextField(
                    key: const ValueKey('practice-numeric'),
                    controller: _numeric,
                    enabled: !_checked,
                    keyboardType: const TextInputType.numberWithOptions(
                      decimal: true,
                      signed: true,
                    ),
                    decoration: InputDecoration(
                      labelText: 'Your answer',
                      hintText: 'Enter a number',
                      border: const OutlineInputBorder(),
                      // Check stays disabled on unparseable input; say why
                      // instead of a button that silently does nothing.
                      helperText: _numericInvalid
                          ? 'Enter a valid number'
                          : null,
                    ),
                    onChanged: (_) => _update(() {}),
                    onSubmitted: (_) {
                      if (_canCheck) _check();
                    },
                  )
                else if (question.answer is MatrixAnswer)
                  MatrixInput(
                    key: const ValueKey('practice-matrix'),
                    question: question,
                    selected: _matrix,
                    checked: _checked,
                    onToggle: _checked
                        ? null
                        : (row, col) => _update(() {
                            final cols = _matrix.putIfAbsent(
                              row,
                              () => <String>{},
                            );
                            if (cols.contains(col)) {
                              cols.remove(col);
                            } else {
                              // MATRIX_MATCH is one column per row: a second
                              // tap replaces the first instead of silently
                              // adding a second match (r105 panel).
                              cols
                                ..clear()
                                ..add(col);
                            }
                          }),
                  )
                else if (question.answer is StatementGridAnswer)
                  StatementGridInput(
                    question: question,
                    marks: _statementMarks,
                    checked: _checked,
                    onMark: _checked
                        ? null
                        : (key, mark) =>
                              _update(() => _statementMarks[key] = mark),
                  )
                else if (question.answer is TextAnswer)
                  TextField(
                    key: const ValueKey('practice-text'),
                    controller: _text,
                    enabled: !_checked,
                    keyboardType: TextInputType.text,
                    textInputAction: TextInputAction.done,
                    decoration: const InputDecoration(
                      labelText: 'Your answer',
                      hintText: 'Type your answer',
                      border: OutlineInputBorder(),
                    ),
                    onChanged: (_) => _update(() {}),
                    onSubmitted: (_) {
                      if (_canCheck) _check();
                    },
                  )
                else
                  _UnanswerableKey(question: question),
                if (_checked && _grade != null) ...[
                  const SizedBox(height: 8),
                  _Verdict(grade: _grade!, question: question),
                  const SizedBox(height: 8),
                  if (!_grade!.correct && widget.onAddToVault != null)
                    TextButton.icon(
                      key: const ValueKey('practice-add-to-vault'),
                      onPressed: _addingToVault || _addedToVault
                          ? null
                          : _addToVault,
                      icon: const Icon(Icons.bookmark_add_outlined),
                      label: const Text('Add to Vault'),
                    ),
                  // The teaching surface: after a graded question, study the
                  // chapter's worked example and try a sibling.
                  TextButton.icon(
                    key: const ValueKey('practice-learn'),
                    onPressed: _openConcept,
                    icon: const Icon(Icons.school_outlined),
                    label: const Text('Learn this concept'),
                  ),
                ],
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
          child: _checked
              ? FilledButton(
                  key: const ValueKey('practice-next'),
                  onPressed: _next,
                  style: FilledButton.styleFrom(
                    minimumSize: const Size.fromHeight(
                      FeatureMetrics.controlHeight,
                    ),
                  ),
                  child: Text(
                    _index + 1 >= _session.length
                        ? 'See results'
                        : 'Next question',
                  ),
                )
              : question.answer is OptionAnswer ||
                    question.answer is NumericAnswer ||
                    question.answer is MatrixAnswer ||
                    question.answer is OrderedAnswer ||
                    question.answer is StatementGridAnswer ||
                    question.answer is TextAnswer
              ? FilledButton(
                  key: const ValueKey('practice-check'),
                  onPressed: _canCheck ? _check : null,
                  style: FilledButton.styleFrom(
                    minimumSize: const Size.fromHeight(
                      FeatureMetrics.controlHeight,
                    ),
                  ),
                  child: const Text('Check answer'),
                )
              // Types with no input UI (matrix match, paragraph) used to be
              // a dead end: Check disabled forever and no way forward.
              : OutlinedButton(
                  key: const ValueKey('practice-skip'),
                  onPressed: _next,
                  style: OutlinedButton.styleFrom(
                    minimumSize: const Size.fromHeight(
                      FeatureMetrics.controlHeight,
                    ),
                  ),
                  child: const Text('Skip question'),
                ),
        ),
      ],
    );
  }
}
