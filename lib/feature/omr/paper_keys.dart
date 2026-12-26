/// Persistence for answer-key edits made after an import.
///
/// The stored raw paper JSON is what a resumed attempt re-imports, so without
/// this an edited key (or a keyless paper fixed in the editor) would come
/// back as the original and a corrected question would grade wrong on resume.
library;

import 'dart:convert';

import '../../core/import/paper_import.dart';
import 'attempt_draft.dart';

/// Settings key holding the edited key list for [paperId].
String paperKeysSetting(String paperId) => 'omr.keys.$paperId';

/// Encodes the current key of every question; null means "no key".
///
/// Tied to the paper's content fingerprint: a corrected re-import under the
/// same paper id must not be graded with the old keys (r94 panel).
///
/// [identity] is the fingerprint of the paper a resume RE-IMPORTS (the raw
/// body, before any key edit); it defaults to [paper]'s own. A caller that
/// has just edited keys must pass the pre-edit identity: storing the edited
/// fingerprint made [applyPaperKeys] reject the edits and the attempt draft
/// be discarded on resume (r96 panel).
String encodePaperKeys(PaperImport paper, {String? identity}) => jsonEncode({
  'fingerprint': identity ?? paperContentFingerprint(paper),
  'keys': [
    for (final question in paper.questions)
      // A decimal numeric key is stored as its text: the int list cannot
      // hold it, and dropping it lost the edit on resume (r96 panel).
      if (question.correctKeyText != null)
        question.correctKeyText
      else if (!question.hasCorrectKey)
        null
      else if (question.extraCorrectKeys.isEmpty)
        // The single key keeps the old int shape.
        question.correctKey
      else
        // A multi-correct set is stored whole: keeping only the first key
        // made the extras uncorrectable and lost them on resume (r94 panel).
        question.answerKeys,
  ],
});

/// Applies stored key edits to [paper]; unreadable or mismatched data is
/// ignored (the paper stays as imported).
PaperImport applyPaperKeys(PaperImport paper, String? stored) {
  if (stored == null) return paper;
  // One key entry per question: a list of option keys, or the text of a
  // decimal numeric key; an empty list means "no key stored".
  List<Object> keys;
  // Only the legacy bare list wrote -1 for "no key": the fingerprinted form
  // stores null, so a -1 there is a real numerical answer (r102 panel).
  var legacy = false;
  try {
    final decoded = jsonDecode(stored);
    final Object? raw = decoded is Map ? decoded['keys'] : decoded;
    legacy = decoded is List;
    if (decoded is Map && raw is List) {
      // Stored against a fingerprint: ignore it when the paper body changed
      // (re-imported with corrections), or the old keys would grade the new
      // questions by index (r94 panel).
      if (decoded['fingerprint'] != paperContentFingerprint(paper)) {
        return paper;
      }
    } else if (decoded is! List) {
      return paper;
    }
    // Legacy bare list: no fingerprint to check. It is kept because an
    // untouched resumed paper is the common case; the next edit rewrites it
    // in the fingerprinted form.
    keys = [
      for (final entry in raw as List)
        if (entry is int)
          <int>[entry]
        else if (entry is String && double.tryParse(entry) != null)
          entry
        else if (entry is List)
          [
            for (final key in entry)
              if (key is int) key,
          ]
        else
          const <int>[],
    ];
  } catch (_) {
    return paper;
  }
  if (keys.length != paper.questions.length) return paper;
  return paper.withQuestions([
    for (var index = 0; index < keys.length; index++)
      if (keys[index] case final String text)
        paper.questions[index].withCorrectKeyText(text)
      // An empty entry is a question that was keyless when stored; older
      // stores wrote -1 for that, and a question that is still keyless
      // keeps it (a negative numerical answer is only real once a key was
      // actually entered - r93 panel).
      else if ((keys[index] as List<int>).isEmpty ||
          (legacy &&
              (keys[index] as List<int>).length == 1 &&
              (keys[index] as List<int>).single == -1 &&
              !paper.questions[index].hasCorrectKey))
        paper.questions[index]
      // Re-applying the stored set unchanged must not rebuild the question:
      // withCorrectKeys nulls a multi-key question's per-question marks,
      // which changes the draft fingerprint and discarded every Advanced
      // resume as a "different version" (round-4 panel). Only when the
      // question already has a real key: a keyless question's answerKeys
      // sentinel (-1) must not be confused with a stored real -1 answer.
      else if (paper.questions[index].hasCorrectKey &&
          (keys[index] as List<int>).toSet().length ==
              paper.questions[index].answerKeys.length &&
          paper.questions[index].answerKeys.every(
            (keys[index] as List<int>).contains,
          ))
        paper.questions[index]
      else
        paper.questions[index].withCorrectKeys(
          (keys[index] as List<int>).toSet(),
        ),
  ]);
}
