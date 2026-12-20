/// Submitting a quick test (confirm, grade, tally, persist), split out.
///
/// A part extension of the same library, on the same pattern as the draft
/// part (r98 panel: god classes).
part of 'quick_test_screen.dart';

extension _QuickTestSubmit on _QuickTestScreenState {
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
    _update(() => _results = results);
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
}
