/// Deterministic display order for a question's options.
///
/// The bank's authored keys are heavily A-biased (always guessing A scored
/// about 49% on the authored pack), and practice/quick-test rendered options
/// in stored order. Rotating per question id fixes the display bias without
/// touching stored data: grading is by key, so correctness is unchanged,
/// and the same question always shows the same order (no flicker, tests are
/// deterministic).
library;

import 'question.dart';
import 'stable_hash.dart';

/// One option as displayed: the authored option and its display position.
///
/// [option] keeps the authored key - selection and grading use it - while
/// [label] is what the student reads. Showing the authored letter at a
/// rotated position made the letters read out of order (r87 panel).
final class DisplayOption {
  const DisplayOption({required this.option, required this.position});

  final QuestionOption option;

  /// 0-based position in the displayed list.
  final int position;

  /// A, B, C ... for the position.
  String get label => String.fromCharCode(0x41 + position);
}

/// One avalanche step over the FNV-1a hash before taking the remainder.
///
/// FNV-1a mixes low bits weakly: ids that differ only in a trailing counter
/// (`tpl_math_ap_nth-1`, `-2`, ...) produced rotations correlated with the
/// authored key, so the correct answer still displayed at B/D 99% of the
/// time over the generated pack (r92 panel: 0.4/42.7/0.6/56.2 %). The
/// murmur-style finalizer spreads those bits (same bank: 24.9/25.0/24.9/
/// 25.2 %).
int _rotation(int hash, int count) {
  var h = hash;
  h ^= h >> 16;
  h = (h * 0x7feb352d) & 0xffffffff;
  h ^= h >> 15;
  h = (h * 0x846ca68b) & 0xffffffff;
  h ^= h >> 16;
  return h % count;
}

/// Whether the solution or explanation names option letters (A-D).
///
/// The text was written against the STORED order, so after a rotation every
/// named letter points at another option - 509 authored questions showed a
/// letter that contradicted their solution (r96 panel). Conservative on
/// purpose: a false positive only skips the rotation, a false negative shows
/// a wrong letter. Uppercase only: a lowercase `a` is ordinary prose.
bool referencesOptionLetters(Question question) {
  final text = <String>[
    ?question.explanation,
    ...question.solutionSteps,
  ].join('\n');
  return RegExp(r'(?<![A-Za-z])[A-D](?![A-Za-z])').hasMatch(text);
}

/// The options of [question] in a stable, id-dependent rotated order,
/// labelled by position.
///
/// A question whose text names option letters keeps the stored order:
/// correctness beats the display-bias rotation there.
List<DisplayOption> displayOptions(Question question) {
  final options = question.options;
  final rotation = options.length < 2 || referencesOptionLetters(question)
      ? 0
      : _rotation(stableHash(question.id), options.length);
  return <DisplayOption>[
    for (var i = 0; i < options.length; i++)
      DisplayOption(
        option: options[(i + rotation) % options.length],
        position: i,
      ),
  ];
}
