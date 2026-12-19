/// Persistence for answer-key edits made after an import.
///
/// The stored raw paper JSON is what a resumed attempt re-imports, so without
/// this an edited key (or a keyless paper fixed in the editor) would come
/// back as the original and a corrected question would grade wrong on resume.
library;

import 'dart:convert';

import '../../core/import/paper_import.dart';

/// Settings key holding the edited key list for [paperId].
String paperKeysSetting(String paperId) => 'omr.keys.$paperId';

/// Encodes the current key of every question; null means "no key".
String encodePaperKeys(PaperImport paper) => jsonEncode([
  for (final question in paper.questions)
    question.hasCorrectKey ? question.correctKey : null,
]);

/// Applies stored key edits to [paper]; unreadable or mismatched data is
/// ignored (the paper stays as imported).
PaperImport applyPaperKeys(PaperImport paper, String? stored) {
  if (stored == null) return paper;
  List<int?> keys;
  try {
    // Eager: a lazy cast would throw outside this guard on first index.
    keys = List<int?>.from(jsonDecode(stored) as List);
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
