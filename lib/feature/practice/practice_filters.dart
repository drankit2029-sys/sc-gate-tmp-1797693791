/// Filter state changes for [PracticeScreen], split out of it.
///
/// An extension on the state class in the same library: it reaches the
/// private fields without widening them, and keeps the 1,200-line state
/// class focused on the run itself (r97 panel: god-class split).
part of 'practice_screen.dart';

extension _PracticeFilters on _PracticeScreenState {
  void _setChapterFilter(String? chapter) {
    if (_chapterFilter == chapter) return;
    _update(() {
      _chapterFilter = chapter;
      // A topic belongs to one chapter: keeping it across a chapter change
      // would filter invisibly.
      _topicFilter = null;
    });
    unawaited(_reloadSample());
  }

  void _setTopicFilter(String? topic) {
    if (_topicFilter == topic) return;
    // The topic is part of the SQL sample: chips come from the whole bank
    // inventory, so a rare topic is usually absent from the 400-row window
    // and "no questions match" was a lie (r97 panel). Re-query instead of
    // pruning the sample.
    _update(() => _topicFilter = topic);
    unawaited(_reloadSample());
  }

  void _setWeakOnly(bool weakOnly) {
    if (_weakOnly == weakOnly) return;
    _update(() => _weakOnly = weakOnly);
    unawaited(_reloadSample());
  }

  void _setHardestOnly(bool hardestOnly) {
    if (_hardestOnly == hardestOnly) return;
    _update(() => _difficultyFilter = hardestOnly ? {5} : <int>{});
    unawaited(_reloadSample());
  }

  void _setExamFilter(String? exam) {
    if (_examFilter == exam) return;
    _update(() => _examFilter = exam);
    unawaited(_reloadSample());
  }

  Future<void> _openMoreFilters() async {
    final result = await showModalBottomSheet<_MoreFilters>(
      context: context,
      isScrollControlled: true,
      builder: (context) => _MoreFiltersSheet(
        types: _typeFilter,
        difficulties: _difficultyFilter,
      ),
    );
    if (result == null || !mounted) return;
    _update(() {
      _typeFilter = result.types;
      _difficultyFilter = result.difficulties;
    });
    unawaited(_reloadSample());
  }

  void _setSubjectFilter(String? subject) {
    if (_subjectFilter == subject) return;
    _update(() => _subjectFilter = subject);
    unawaited(_reloadSample());
  }

  bool get _hasFilters =>
      _chapterFilter != null ||
      _topicFilter != null ||
      _examFilter != null ||
      _subjectFilter != null ||
      _weakOnly ||
      _hardestOnly ||
      _typeFilter.isNotEmpty ||
      _difficultyFilter.isNotEmpty;

  /// Clears every filter and reloads: the empty state must not be a dead end
  /// where the only way out is leaving the screen.
  void _clearFilters() {
    _update(() {
      _chapterFilter = null;
      _topicFilter = null;
      _examFilter = null;
      _subjectFilter = null;
      _weakOnly = false;
      _typeFilter.clear();
      _difficultyFilter.clear();
    });
    unawaited(_reloadSample());
  }

  /// Why the run is empty, in the order that explains it: a stretch filter
  /// with no D5 items, any other filter, weak-only, or an empty bank.
  String get _emptyMessage {
    if (_topicFilter != null) return 'No questions from this topic match.';
    if (_chapterFilter != null) return 'No questions from this chapter match.';
    if (_subjectFilter != null) {
      return 'No questions from this subject match.';
    }
    if (_hardestOnly) return 'No D5 questions match this filter.';
    if (_examFilter != null ||
        _typeFilter.isNotEmpty ||
        _difficultyFilter.isNotEmpty) {
      return 'No questions match these filters.';
    }
    if (_weakOnly) {
      return 'Nothing is flagged weak yet - answer a few questions first.';
    }
    return 'The question bank is empty on this device.';
  }

  Question get _current => _session[_index];

  bool get _numericInvalid {
    final text = _numeric.text.trim();
    if (text.isEmpty) return false;
    final value = num.tryParse(text);
    return value == null || !value.isFinite;
  }

  bool get _canCheck {
    if (_checked) return false;
    final answer = _current.answer;
    if (answer is NumericAnswer) {
      final value = num.tryParse(_numeric.text.trim());
      return value != null && value.isFinite;
    }
    if (answer is OptionAnswer) return _selected.isNotEmpty;
    if (answer is OrderedAnswer) {
      // Every item must be placed: a partial arrangement is not an answer.
      return _selected.length == _current.options.length;
    }
    if (answer is MatrixAnswer) {
      return _matrix.values.any((cols) => cols.isNotEmpty);
    }
    if (answer is StatementGridAnswer) {
      // Every statement needs a mark: a partial grid is not an answer.
      final options = _current.options;
      return options.isNotEmpty &&
          options.every((o) => _statementMarks.containsKey(o.key));
    }
    if (answer is TextAnswer) return _text.text.trim().isNotEmpty;
    return false;
  }
}
