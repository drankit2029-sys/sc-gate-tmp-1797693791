// The palette state table shared by the OMR and JEE CBT attempt screens.

import 'package:flutter_test/flutter_test.dart';
import 'package:study_companion/feature/common/palette_state.dart';

void main() {
  test('marked wins over answered, answered over visited', () {
    expect(
      paletteStateOf(answered: true, marked: true, visited: true),
      PaletteState.answeredAndMarked,
    );
    expect(
      paletteStateOf(answered: true, marked: false, visited: true),
      PaletteState.answered,
    );
    expect(
      paletteStateOf(answered: false, marked: false, visited: true),
      PaletteState.notAnswered,
    );
    expect(
      paletteStateOf(answered: false, marked: false),
      PaletteState.notVisited,
    );
  });

  test('the current question counts as visited', () {
    expect(
      paletteStateOf(answered: false, marked: false, current: true),
      PaletteState.notAnswered,
    );
  });

  test('every state has a distinct label, slug, spoken text and markers', () {
    expect(
      PaletteState.values.map((state) => state.label).toSet(),
      hasLength(5),
    );
    expect(
      PaletteState.values.map((state) => state.slug).toSet(),
      hasLength(5),
    );
    expect(
      PaletteState.values.map((state) => state.spoken).toSet(),
      hasLength(5),
    );
    // The marker set is what separates states when the fills collapse in the
    // dark scheme, so no two states may share it.
    expect(
      PaletteState.values.map((state) => state.markers.join(',')).toSet(),
      hasLength(5),
    );
    // Slugs are key fragments: lowercase, no spaces.
    for (final state in PaletteState.values) {
      expect(state.slug, matches(RegExp(r'^[a-z&-]+$')));
    }
  });
}
