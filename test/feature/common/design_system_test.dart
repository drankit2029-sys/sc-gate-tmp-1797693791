/// Design-system guard rails for the feature layer (UX Stage 2 R10).
///
/// These tests encode the rules in `docs/UX_DESIGN.md` §3.1-§3.4 so a new
/// screen cannot quietly reintroduce raw colours, off-scale spacing or a
/// headline-sized app name.
library;

import 'dart:io';

import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:study_companion/core/theme/app_theme.dart';
import 'package:study_companion/feature/common/feature_colors.dart';
import 'package:material_ui/material_ui.dart';
import 'package:study_companion/feature/settings/settings_screen.dart';

import '../../support/purchase_fakes.dart';

/// Off-scale spacing grandfathered at audit time. Do not extend: a new
/// literal must either sit on the 4dp scale or become a FeatureMetrics token,
/// and the only way to add an entry here is with a written reason.
final Map<String, Set<double>> _spacingAllowlist = <String, Set<double>>{
  // End-of-list badge inset.
  'lib/feature/common/scroll_end_hint.dart': <double>{10},
  // Metric card rhythm.
  'lib/feature/dashboard/dashboard_screen.dart': <double>{14},
  // Option-tile marker inset (the row padding is a FeatureMetrics token) and
  // the palette bubble inset, which moved with the palette.
  'lib/feature/omr/omr_screen.dart': <double>{2},
  'lib/feature/omr/attempt_palette_card.dart': <double>{2},
  // Legend marker inset, moved here with the shared palette state.
  'lib/feature/common/palette_state.dart': <double>{2},
  'lib/feature/omr/jee_palette_card.dart': <double>{2},
  'lib/feature/omr/jee_cbt_screen.dart': <double>{2},
  // Chip gaps, tile padding and marker insets.
  'lib/feature/review/review_screen.dart': <double>{6, 10, 14},
  'lib/feature/syllabus/syllabus_screen.dart': <double>{6},
  // Capture chrome (documented one-offs: shutter ring).
  'lib/feature/vault/capture/capture_flow.dart': <double>{22},
  // Chip gaps, tile padding, badge inset and 30dp marker offset.
  'lib/feature/vault/ui/vault_list_screen.dart': <double>{6, 14, 30},
};

/// The 4dp spacing scale from §3.1.
final Set<double> _spacingScale = <double>{0, 4, 8, 12, 16, 20, 24, 28, 32};

/// Source guards for the design system: they scan code, they do not render
/// it. Runtime appearance is covered by the goldens; these catch what a
/// golden would only show as a diff someone might rubber-stamp.

/// Raw colour tokens the feature layer may use, with the reason each is
/// outside the theme. File:token granularity: any new use fails, including a
/// new `Colors.*` in a file that already has an allowed one of another name.
const Map<String, String> _rawColourExceptions = <String, String>{
  // Full-screen photo viewer: black chrome is the point.
  'lib/feature/review/review_screen.dart: Colors.black': 'photo viewer chrome',
  'lib/feature/review/review_screen.dart: Colors.white': 'photo viewer chrome',
  // Measured ring track tone (contrast documented at the call site).
  'lib/feature/syllabus/syllabus_screen.dart: Color(0xFFA8A3B9)':
      'ring track tone',
  // Diagrams are authored on opaque white: their frame stays light in both
  // themes by design (r102 panel).
  'lib/feature/common/question_diagram.dart: Color(0xFFFDFCFF)':
      'diagram paper stays light in dark mode',
};

/// Any literal colour: a named Material colour or a raw hex constructor.
final RegExp _rawColour = RegExp(
  r'Colors\.[A-Za-z0-9]+|Color\(0x[0-9A-Fa-f]+\)',
);

Iterable<File> _featureSources() =>
    Directory('lib/feature')
        .listSync(recursive: true)
        .whereType<File>()
        .where((f) => f.path.endsWith('.dart'));

void main() {
  test('core token pairs meet AA in both themes', () {
    // The golden harness skips Flutter's textContrastGuideline (its pixel
    // histogram reads anti-aliasing blends, not solid cores); this table is
    // the real token check it points at (r106 critic).
    double contrast(Color a, Color b) {
      final la = a.computeLuminance();
      final lb = b.computeLuminance();
      final hi = la > lb ? la : lb;
      final lo = la > lb ? lb : la;
      return (hi + 0.05) / (lo + 0.05);
    }

    for (final theme in <ThemeData>[appLightTheme(), appDarkTheme()]) {
      final scheme = theme.colorScheme;
      final mode = theme.brightness.name;
      void atLeast(double floor, Color a, Color b, String what) {
        expect(
          contrast(a, b),
          greaterThanOrEqualTo(floor),
          reason: '$what in $mode',
        );
      }

      // Text pairs: AA (4.5) for body ink, AA-large (3.0) for the outline
      // that carries a control boundary.
      atLeast(4.5, scheme.onSurface, scheme.surface, 'onSurface/surface');
      atLeast(
        4.5,
        scheme.onSurfaceVariant,
        scheme.surface,
        'onSurfaceVariant/surface',
      );
      atLeast(4.5, scheme.onPrimary, scheme.primary, 'onPrimary/primary');
      atLeast(
        4.5,
        scheme.onPrimaryContainer,
        scheme.primaryContainer,
        'onPrimaryContainer/primaryContainer',
      );
      atLeast(
        4.5,
        scheme.onSecondaryContainer,
        scheme.secondaryContainer,
        'onSecondaryContainer/secondaryContainer',
      );
      // The theme's raw error is 3.99:1 on the light page; the app paints
      // error text with its own AA ink (errorTextOn), which is what must
      // hold.
      atLeast(
        4.5,
        errorTextOn(theme),
        scheme.surface,
        'errorTextOn/surface',
      );
      atLeast(3.0, scheme.outline, scheme.surface, 'outline/surface');
      // The outside edge is the component boundary (the card/page behind a
      // control), not the control's own fill: outline on the nested bubble
      // fill is 2.90 in dark, documented at attempt_option_tile.dart.
      atLeast(
        3.0,
        scheme.outline,
        scheme.surfaceContainerLow,
        'outline/surfaceContainerLow',
      );
    }
  });

  test('feature sources use no raw colours outside the exceptions', () {
    final offenders = <String>[];
    for (final file in _featureSources()) {
      final source = file.readAsStringSync();
      for (final match in _rawColour.allMatches(source)) {
        final key = '${file.path}: ${match.group(0)}';
        if (_rawColourExceptions.containsKey(key)) continue;
        offenders.add(key);
      }
    }
    expect(offenders.toSet(), isEmpty, reason: offenders.toSet().join('\n'));
  });

  test('spacing literals stay on the 4dp scale or a documented exception', () {
    final edgeInsets = RegExp(r'EdgeInsets\.[a-zA-Z]+\(([^)]*)\)');
    final number = RegExp(r'\d+(?:\.\d+)?');
    final offenders = <String>{};
    for (final file in _featureSources()) {
      final allowed = _spacingAllowlist[file.path] ?? const <double>{};
      final source = file.readAsStringSync();
      for (final match in edgeInsets.allMatches(source)) {
        for (final raw in number.allMatches(match.group(1)!)) {
          final value = double.parse(raw.group(0)!);
          if (!_spacingScale.contains(value) && !allowed.contains(value)) {
            offenders.add('${file.path}: ${match.group(0)}');
          }
        }
      }
    }
    expect(offenders, isEmpty, reason: offenders.join('\n'));
  });

  testWidgets('the app name never renders at headline size', (tester) async {
    // Settings is the surface that shows the app name (About tile); the rule
    // from §3.2 is that no Text containing it resolves to >= 24dp anywhere.
    await tester.pumpWidget(
      MaterialApp(
        home: SettingsScreen(purchaseService: FakePurchaseController()),
      ),
    );
    await tester.pump();

    final appName = find.textContaining('Study Companion');
    expect(appName, findsWidgets);
    for (final element in appName.evaluate()) {
      final paragraph = element.renderObject! as RenderParagraph;
      final size = paragraph.text.style?.fontSize;
      expect(
        size ?? 14,
        lessThan(24),
        reason: 'app name rendered at $size: ${paragraph.text.toPlainText()}',
      );
    }

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(milliseconds: 1));
  });

  testWidgets('settings at 2x text scale renders without overflow', (
    tester,
  ) async {
    // A phone viewport, like the other 2x tests: a wide window hides the
    // horizontal overflow 2x text causes (r105 panel).
    tester.view.physicalSize = const Size(411, 891);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (context) => MediaQuery(
            data: MediaQuery.of(context)
                .copyWith(textScaler: TextScaler.linear(2)),
            child: SettingsScreen(purchaseService: FakePurchaseController()),
          ),
        ),
      ),
    );
    await tester.pump();
    // An overflowing row reports a FlutterError in debug (r94 panel: only
    // Practice had 2x coverage).
    expect(tester.takeException(), isNull);

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(milliseconds: 1));
  });

  test('the reminder-hour accent chip source sets its clip', () {
    // Widget-level would need the full reminder harness; the regression this
    // guards is the missing clipBehavior on the 10dp-radius Material.
    final source = File('lib/feature/reminders/reminder_settings_section.dart')
        .readAsStringSync();
    final start = source.indexOf("ValueKey('reminder-hour-accent')");
    expect(start, greaterThanOrEqualTo(0));
    final block = source.substring(
      start,
      source.indexOf('borderRadius', start),
    );
    expect(block, contains('clipBehavior: Clip.antiAlias'));
  });

  test('Apple platforms keep the edge-swipe back transition', () {
    for (final theme in <ThemeData>[appLightTheme(), appDarkTheme()]) {
      // Only the Cupertino builder installs the back-gesture detector.
      expect(
        theme.pageTransitionsTheme.builders[TargetPlatform.iOS],
        isA<CupertinoPageTransitionsBuilder>(),
      );
      expect(
        theme.pageTransitionsTheme.builders[TargetPlatform.macOS],
        isA<CupertinoPageTransitionsBuilder>(),
      );
    }
  });

  test('disabled filled CTAs differ from enabled ones in both themes', () {
    for (final theme in <ThemeData>[appLightTheme(), appDarkTheme()]) {
      final style = theme.filledButtonTheme.style!;
      final enabledBackground = style.backgroundColor!.resolve(<WidgetState>{});
      final disabledBackground = style.backgroundColor!.resolve(<WidgetState>{
        WidgetState.disabled,
      });
      // The light theme painted both states identically, so a disabled CTA
      // looked tappable.
      expect(disabledBackground, isNot(enabledBackground));

      final enabledInk = style.foregroundColor!.resolve(<WidgetState>{});
      final disabledInk = style.foregroundColor!.resolve(<WidgetState>{
        WidgetState.disabled,
      });
      // The dark theme kept the enabled fill under the disabled ink (1.5:1).
      expect(disabledInk, isNot(enabledInk));
    }
  });
}
