// Every mastery band must be distinguishable from the card it sits on.
//
// The bands encode data by colour alone at 18px, so each fill needs the 3:1
// non-text contrast of WCAG 1.4.11 against the card surface (r100 panel).

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:study_companion/core/theme/app_theme.dart';
import 'package:study_companion/feature/report/mastery_heatmap.dart';

double _contrast(Color a, Color b) {
  final la = a.computeLuminance();
  final lb = b.computeLuminance();
  final hi = la > lb ? la : lb;
  final lo = la > lb ? lb : la;
  return (hi + 0.05) / (lo + 0.05);
}

void main() {
  for (final (name, theme) in <(String, ThemeData)>[
    ('light', appLightTheme()),
    ('dark', appDarkTheme()),
  ]) {
    test('every band reaches 3:1 on the $name card', () {
      final scheme = theme.colorScheme;
      for (final band in MasteryBand.values) {
        final ratio = _contrast(band.color(scheme), scheme.surfaceContainerLow);
        expect(
          ratio,
          greaterThanOrEqualTo(3.0),
          reason: '$band is ${ratio.toStringAsFixed(2)}:1 on $name',
        );
      }
    });
  }
  test('every band is a distinct tone in both themes', () {
    for (final theme in <ThemeData>[appLightTheme(), appDarkTheme()]) {
      final colors = <MasteryBand, Color>{
        for (final band in MasteryBand.values)
          band: band.color(theme.colorScheme),
      };
      expect(
        colors.values.toSet().length,
        MasteryBand.values.length,
        reason: 'two bands collapsed in ${theme.brightness.name}: $colors',
      );
    }
  });
}
