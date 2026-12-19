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
String encodePaperKeys(PaperImport paper) => jsonEncode({
  'fingerprint': paperContentFingerprint(paper),
  'keys': [
    for (final question in paper.questions)
      question.hasCorrectKey ? question.correctKey : null,
  ],
});

/// Applies stored key edits to [paper]; unreadable or mismatched data is
/// ignored (the paper stays as imported).
PaperImport applyPaperKeys(PaperImport paper, String? stored) {
  if (stored == null) return paper;
  List<int?> keys;
  try {
    final decoded = jsonDecode(stored);
    if (decoded is Map && decoded['keys'] is List) {
      // Stored against a fingerprint: ignore it when the paper body changed
      // (re-imported with corrections), or the old keys would grade the new
      // questions by index (r94 panel).
      if (decoded['fingerprint'] != paperContentFingerprint(paper)) {
        return paper;
      }
      keys = List<int?>.from(decoded['keys'] as List);
    } else if (decoded is List) {
      // Legacy bare list: no fingerprint to check. It is kept because an
      // untouched resumed paper is the common case; the next edit rewrites
      // it in the fingerprinted form.
      keys = List<int?>.from(decoded);
    } else {
      return paper;
    }
  } catch (_) {
    return paper;
  }
  if (keys.length != paper.questions.length) return paper;
  return paper.withQuestions([
    for (var index = 0; index < keys.length; index++)
      // A null entry is a question that was keyless when stored; older
      // stores wrote -1 for that, and a question that is still keyless
      // keeps it (a negative numerical answer is only real once a key was
      // actually entered - r93 panel).
      if (keys[index] == null ||
          (keys[index] == -1 && !paper.questions[index].hasCorrectKey))
        paper.questions[index]
      else
        paper.questions[index].withCorrectKey(keys[index]!),
  ]);
}
