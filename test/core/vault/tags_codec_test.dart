// Round-trip and hostile-input contract for the card tags codec.

import 'package:flutter_test/flutter_test.dart';
import 'package:study_companion/core/vault/tags_codec.dart';

void main() {
  test('round-trips tags, trimming and dropping empties', () {
    final encoded = encodeTags(const [' maths ', '', 'physics']);
    expect(decodeTags(encoded), ['maths', 'physics']);
  });

  test('case-insensitive duplicates keep the first spelling', () {
    expect(
      decodeTags(encodeTags(const ['NEET', 'neet', 'Neet', 'jee'])),
      ['NEET', 'jee'],
    );
  });

  test('a corrupt or legacy value decodes as no tags', () {
    for (final raw in <String>['', 'not json', '{"a": 1}', '[1, null, {}]']) {
      expect(decodeTags(raw), isEmpty, reason: raw);
    }
  });

  test('non-string entries in a stored list are skipped', () {
    expect(decodeTags('["a", 2, "", " b "]'), ['a', 'b']);
  });
}
