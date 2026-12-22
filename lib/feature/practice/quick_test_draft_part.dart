/// Draft persistence and resume for [QuickTestScreen], split out of it.
///
/// A part extension of the same library: it reaches the state's private
/// fields while the state class stays on the sitting itself (r98 panel:
/// god classes).
part of 'quick_test_screen.dart';

extension _QuickTestDraft on _QuickTestScreenState {
  /// Offers the stored draft back once (R3-16).
  ///
  /// Restore rebuilds the exact session from the stored question ids and
  /// keeps the clock honest (dead time is debited). Discard deletes it. A
  /// dismissed dialog keeps the draft without starting anything (the body
  /// then offers both again), so the kept answers are never overwritten.
  Future<_ResumeOutcome> _offerResume() async {
    final draft = await _readDraft();
    if (_gradedExpiredDraft) return _ResumeOutcome.graded;
    if (draft == null || !mounted) return _ResumeOutcome.none;
    final choice = await showDialog<String>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Resume the unfinished test?'),
        content: Text(
          // An untimed sitting has no minutes to name (r101 panel).
          draft.durationMs == null || draft.durationMs == 0
              ? 'You left an untimed test unfinished. Resuming continues '
                    'where you stopped; discarding starts fresh.'
              : 'You left a test with '
                    '${(draft.liveRemainingMs / 60000).ceil()} minute(s) left. '
                    'Resuming continues where you stopped; discarding starts '
                    'fresh.',
        ),
        actions: [
          TextButton(
            key: const ValueKey('quick-resume-discard'),
            onPressed: () => Navigator.of(context).pop('discard'),
            child: const Text('Discard'),
          ),
          FilledButton(
            key: const ValueKey('quick-resume-restore'),
            onPressed: () => Navigator.of(context).pop('restore'),
            child: const Text('Resume'),
          ),
        ],
      ),
    );
    if (choice == 'discard') {
      await _removeDraft();
      return _ResumeOutcome.none;
    }
    if (choice != 'restore') return _ResumeOutcome.kept;
    final restored = await _restoreDraft(draft);
    return restored ? _ResumeOutcome.restored : _ResumeOutcome.none;
  }

  /// The stored draft, or null when absent, unreadable or expired.
  ///
  /// An expired sitting is graded from its stored answers, not deleted: the
  /// open sitting auto-submits at zero, and closing the app must not cost a
  /// student their work or leave the session row 'running' forever
  /// (r103 panel).
  Future<QuickTestDraft?> _readDraft() async {
    _gradedExpiredDraft = false;
    final settings = widget.settings;
    if (settings == null) return null;
    final QuickTestDraft? draft;
    try {
      draft = QuickTestDraft.parse(
        await settings.getJson(QuickTestDraft.storageKey),
      );
    } catch (_) {
      return null;
    }
    if (draft == null) return null;
    if (draft.isExpired) {
      // The sitting's clock ran out while it was closed: restore the stored
      // answers and grade them exactly like the auto-submit the open
      // sitting would have run. The results screen shows the score and the
      // session row leaves 'running'; only a draft nothing could be
      // restored from is dropped.
      final restored = await _restoreDraft(draft);
      if (restored && mounted) {
        // _submit's auto path already says "Time up" and clears the draft
        // once every answer reached the bank, exactly like the open sitting.
        await _submit(auto: true);
        if (mounted) _gradedExpiredDraft = true;
      }
      // No else-delete: _restoreDraft removes a draft whose questions are
      // all gone, and a screen left while loading must keep the saved
      // answers for the next open (r106 critic - it deleted them).
      return null;
    }
    return draft;
  }

  Future<void> _removeDraft() async {
    try {
      await widget.settings?.removeJson(QuickTestDraft.storageKey);
    } catch (_) {
      // Cleanup is best-effort; a stale draft is ignored or re-offered.
    }
  }

  /// Rebuilds the session from [draft]; false when nothing could be
  /// restored (pack change retired every id - the draft is deleted then).
  Future<bool> _restoreDraft(QuickTestDraft draft) async {
    final restored = <Question>[];
    // Old index -> new index: a retired id is dropped, so answer maps keyed
    // by the old positions must be remapped or they attach to the wrong
    // questions (r89 panel).
    final remap = <int, int>{};
    for (var oldIndex = 0; oldIndex < draft.questionIds.length; oldIndex++) {
      final row = await widget.questions.getQuestion(
        draft.questionIds[oldIndex],
      );
      final question = row == null ? null : questionFromRow(row);
      if (question == null) continue;
      remap[oldIndex] = restored.length;
      restored.add(question);
    }
    // A pack change can retire ids: a partial session is still the same
    // sitting, but an empty one cannot be resumed.
    if (restored.isEmpty) {
      await _removeDraft();
      return false;
    }
    // The restore itself succeeded: the caller skips the submit when the
    // screen is gone, and the draft stays for the next open.
    if (!mounted) return true;
    _update(() {
      _session = restored;
      _sessionId = draft.sessionId.isEmpty ? _sessionId : draft.sessionId;
      _index = (remap[draft.index] ?? restored.length - 1).clamp(
        0,
        restored.length - 1,
      );
      _mcq
        ..clear()
        ..addAll({
          for (final entry in draft.mcq.entries)
            if (remap.containsKey(entry.key))
              remap[entry.key]!: entry.value.toSet(),
        });
      _numericAnswers
        ..clear()
        ..addAll({
          for (final entry in draft.numeric.entries)
            if (remap.containsKey(entry.key)) remap[entry.key]!: entry.value,
        });
      _matrix
        ..clear()
        ..addAll({
          for (final entry in draft.matrix.entries)
            if (remap.containsKey(entry.key))
              remap[entry.key]!: {
                for (final row in entry.value.entries)
                  row.key: row.value.toSet(),
              },
        });
      _statements
        ..clear()
        ..addAll({
          for (final entry in draft.statements.entries)
            if (remap.containsKey(entry.key)) remap[entry.key]!: entry.value,
        });
      _textAnswers
        ..clear()
        ..addAll({
          for (final entry in draft.texts.entries)
            if (remap.containsKey(entry.key)) remap[entry.key]!: entry.value,
        });
      _questionElapsedMs
        ..clear()
        ..addAll({
          for (final entry in draft.elapsed.entries)
            if (remap.containsKey(entry.key)) remap[entry.key]!: entry.value,
        });
      // Keep the remaining clock, not the wall clock: startedAt is shifted
      // so the countdown continues from liveRemainingMs. A draft from a
      // LONGER sitting is clamped: the old remaining time used to restore
      // into a shorter test and the "10-minute" run lasted 30+ (r96 panel).
      final kept = draft.liveRemainingMs;
      final cap = widget.duration.inMilliseconds;
      // An untimed draft has no clock to keep: a timed setup gives it its
      // full time back instead of a zero that would auto-submit at once.
      // parse() normalises a stored 0 to null, so both mean untimed (r102).
      final wasUntimed = draft.durationMs == null || draft.durationMs == 0;
      final remainingMs = wasUntimed ? cap : (kept > cap ? cap : kept);
      _remaining = Duration(milliseconds: remainingMs);
      _remainingNotifier.value = _remaining;
      _startedAt = widget.clock().toUtc().subtract(
        widget.duration - _remaining,
      );
      _loading = false;
      _questionStartedAt = widget.clock();
    });
    _numeric.text = _numericAnswers[_index] ?? '';
    _text.text = _textAnswers[_index] ?? '';
    if (widget.duration > Duration.zero) {
      _ticker = Timer.periodic(const Duration(seconds: 1), (_) {
        if (!mounted || _results != null) return;
        final next = widget.duration - widget.clock().difference(_startedAt);
        _remaining = next.isNegative ? Duration.zero : next;
        _remainingNotifier.value = _remaining;
        if (_remaining == Duration.zero) _submit(auto: true);
      });
    }
    return true;
  }

  /// Resumes the kept draft from the kept card.
  Future<void> _resumeKeptDraft() async {
    final draft = await _readDraft();
    if (_gradedExpiredDraft) {
      // The kept sitting had expired: its graded results are on screen, so
      // starting a fresh test would overwrite them.
      _update(() {
        _keptDraft = false;
        _loading = false;
      });
      return;
    }
    _update(() {
      _keptDraft = false;
      _loading = true;
    });
    if (draft == null || !await _restoreDraft(draft)) await _load();
  }

  /// Deletes the kept draft and starts a fresh test.
  Future<void> _discardKeptDraft() async {
    await _removeDraft();
    _update(() {
      _keptDraft = false;
      _loading = true;
    });
    await _load();
  }

  /// Writes the current sitting to the draft slot (R3-16).
  Future<void> _saveDraft() async {
    final settings = widget.settings;
    if (settings == null || _results != null || _session.isEmpty) return;
    final draft = QuickTestDraft(
      sessionId: _sessionId,
      questionIds: [for (final q in _session) q.id],
      index: _index,
      mcq: {
        // Only multi-select answers are a set that can be stored sorted: an
        // ordering answer IS the insertion order (a cascade's sort would
        // bind to the whole conditional and scramble it - r90 panel).
        for (final entry in _mcq.entries)
          if (entry.value.isNotEmpty)
            entry.key: _session[entry.key].answer is OrderedAnswer
                ? entry.value.toList()
                : (entry.value.toList()..sort()),
      },
      numeric: {
        for (final entry in _numericAnswers.entries)
          if (entry.value.trim().isNotEmpty) entry.key: entry.value,
      },
      matrix: {
        for (final entry in _matrix.entries)
          if (entry.value.values.any((c) => c.isNotEmpty))
            entry.key: {
              for (final row in entry.value.entries)
                if (row.value.isNotEmpty) row.key: row.value.toList()..sort(),
            },
      },
      statements: {
        for (final entry in _statements.entries)
          if (entry.value.isNotEmpty) entry.key: entry.value,
      },
      texts: {
        for (final entry in _textAnswers.entries)
          if (entry.value.trim().isNotEmpty) entry.key: entry.value,
      },
      elapsed: {
        for (final entry in _questionElapsedMs.entries)
          if (entry.value > 0) entry.key: entry.value,
      },
      startedAt: _startedAt,
      savedAt: widget.clock().toUtc(),
      remainingMs: _remaining.inMilliseconds,
      durationMs: widget.duration.inMilliseconds,
    );
    try {
      await settings.setJson(QuickTestDraft.storageKey, draft.encode());
    } catch (_) {
      // Autosave is best-effort; the sitting continues in memory.
    }
  }

  Future<void> _clearDraft() async {
    try {
      await widget.settings?.removeJson(QuickTestDraft.storageKey);
    } catch (_) {
      // Best effort.
    }
  }

  Question get _current => _session[_index];

  bool get _isLast => _index + 1 >= _session.length;

  /// Raw input for [index], in the shape the core dispatch takes.
  AnswerInputs _inputsAt(int index) => (
    numeric: _numericAnswers[index] ?? '',
    text: _textAnswers[index] ?? '',
    selected: _mcq[index] ?? const <String>{},
    matrix: _matrix[index] ?? const <String, Set<String>>{},
    statements: _statements[index] ?? const <String, bool>{},
  );

  SubmittedAnswer _answerFor(int index) =>
      buildSubmittedAnswer(_session[index], _inputsAt(index)) ??
      // Ungradeable entry (an unparseable number): the same empty answer
      // the screen always built, so it is never counted as attempted.
      const SubmittedAnswer.option([]);

  bool _isAnswered(int index) =>
      isAnswerComplete(_session[index], _inputsAt(index));

  /// Marks for a partly correct multi-correct answer.
  ///
  /// JEE Advanced awards +3/+2/+1 for all-correct subsets (the same pure
  /// table the CBT attempt engine uses); the other exams award nothing for a
  /// subset. A wrong option is the -1 branch, not this one.
  int _partialMarks(Question question, SubmittedAnswer submitted) {
    final answer = question.answer;
    final selected = submitted.optionKeys;
    // The question's own exam decides, not the setup filter: a JEE Advanced
    // item in an "Any" test earns the same subset award as in a JEE-filtered
    // one (r95 panel).
    // No option-count guard: gradeMultiKey reads the official table by
    // correct-key count, and JEE Advanced has 5-option multi items (r102).
    if (question.exam != 'JEE_ADV' ||
        answer is! OptionAnswer ||
        selected == null) {
      return 0;
    }
    final correctIndexes = <int>{
      for (var i = 0; i < question.options.length; i++)
        if (answer.keys.contains(question.options[i].key)) i,
    };
    final selectedIndexes = <int>{
      for (var i = 0; i < question.options.length; i++)
        if (selected.contains(question.options[i].key)) i,
    };
    return gradeMultiKey(correctIndexes, selectedIndexes).marks;
  }

  int get _answeredCount {
    var n = 0;
    for (var i = 0; i < _session.length; i++) {
      if (_isAnswered(i)) n++;
    }
    return n;
  }
}
