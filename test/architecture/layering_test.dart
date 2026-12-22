// The dependency direction between the layers, enforced instead of agreed.
//
// `data/` never imports `feature/` (docs and code comments say so, but nothing
// failed if someone did) and `core/` stays the innermost layer: no imports of
// `data/` or `feature/`. A wrong-direction import compiles fine and only
// surfaces later as a circular dependency or a widget leaking into SQL code
// (r94 panel).

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// Layers each layer must never import.
///
/// `app/` (with `main.dart`, the composition root) is the outermost layer:
/// an inward layer importing it would close a cycle that the old rule could
/// not see, because `lib/main.dart` and `lib/app/` never matched a layer
/// (r105 panel).
const Map<String, Set<String>> _forbidden = {
  'core': {'app', 'data', 'feature'},
  'data': {'app', 'feature'},
  'feature': {'app'},
};

/// The layer a lib-relative path belongs to, or null outside the layering.
String? _layerOf(String path) {
  final segments = path.split('/');
  if (segments.length < 2 || segments[0] != 'lib') return null;
  if (segments.length == 2) {
    return segments[1] == 'main.dart' ? 'app' : null;
  }
  return segments[1];
}

/// The lib-relative path an import points at, or null for packages/dart.
String? _resolve(String uri, String filePath) {
  const package = 'package:study_companion/';
  if (uri.startsWith(package)) return 'lib/${uri.substring(package.length)}';
  if (uri.startsWith('package:') || uri.startsWith('dart:')) return null;
  final base = filePath.split('/')..removeLast();
  final out = <String>[];
  for (final part in <String>[...base, uri]) {
    if (part == '.') continue;
    if (part == '..') {
      if (out.isNotEmpty) out.removeLast();
      continue;
    }
    out.add(part);
  }
  return out.join('/');
}

/// Core files that legitimately touch the Flutter framework today.
///
/// `core/` is documented as pure Dart (README), but theme, lifecycle glue and
/// the bundled exam-weights loader need Flutter types. The set is pinned so a
/// NEW Flutter import in core fails here and forces a decision - move the file
/// out of core, or add it here with a reason (r98 panel).
const Set<String> _coreFlutterExceptions = {
  'lib/core/lifecycle/draft_lifecycle_flush.dart',
  'lib/core/lifecycle/tab_visibility.dart',
  'lib/core/mock/exam_weights.dart',
  'lib/core/theme/app_theme.dart',
};

/// Third-party packages core may import, per file, with the reason.
///
/// [permission_handler] is a Flutter plugin inside a core file; the match
/// used to cover only flutter/material_ui, so it slipped through. Pinned so
/// a NEW plugin in core still fails here (r101 panel).
const Map<String, Set<String>> _corePackageExceptions = {
  'permission_handler': {'lib/core/permissions/permission_service.dart'},
};

/// Feature-to-feature edges that exist today (navigation into another
/// feature's screen, or a shared piece that lives in a feature).
///
/// `common` is the sanctioned shared layer and is not listed. The map makes
/// every other edge a deliberate decision: a new one fails the test below,
/// forcing either an entry with a reason or a move of the shared piece to
/// common/core/data (r104 panel).
const Set<String> _allowedFeatureEdges = {
  'dashboard->blocker', // Focus action opens FocusScreen.
  'dashboard->coach', // The exam profile model.
  'dashboard->omr', // OMR practice entry.
  'dashboard->practice', // Practice entry.
  'dashboard->report', // Progress report entry.
  'dashboard->syllabus', // Syllabus entry.
  'dashboard->vault', // Vault entry.
  'omr->practice', // Practice from the OMR import surface.
  'omr->syllabus', // Chapter titles on the attempt history.
  'omr->vault', // Bulk "add wrong answers" files Vault cards.
  'practice->syllabus', // Chapter picker and titles.
  'syllabus->coach', // The tab's default exam filter follows the track.
  'report->syllabus', // Chapter titles in the report.
  'review->revision', // The revision planner is opened from Review.
  'review->syllabus', // Planner chapter titles.
  'settings->monetization', // Ad consent lives in Settings.
  'settings->privacy', // Privacy screen entry.
  'settings->reminders', // Reminder settings section.
  'settings->revision', // Planner preferences.
  'vault->privacy', // Privacy notice from the Vault.
  'vault->syllabus', // Chapter picker in the card editor.
};

void main() {
  test('core stays pure Dart except for the pinned exceptions', () {
    final packageImport = RegExp(
      r'''^\s*(?:import|export)\s+(?:'|")(package:([^/]+)/[^'"]+)(?:'|")''',
      multiLine: true,
    );
    final offenders = <String>[];
    for (final entity in Directory('lib/core').listSync(recursive: true)) {
      if (entity is! File || !entity.path.endsWith('.dart')) continue;
      final path = entity.path.replaceAll('\\', '/');
      for (final match in packageImport.allMatches(entity.readAsStringSync())) {
        final package = match.group(2)!;
        // The pinned Flutter-family packages share one exception set
        // (app_theme imports material_ui and cupertino_ui).
        final pinned =
            const {'flutter', 'material_ui', 'cupertino_ui'}.contains(package)
            ? _coreFlutterExceptions.contains(path)
            : (_corePackageExceptions[package]?.contains(path) ?? false);
        if (!pinned) offenders.add('$path -> ${match.group(1)}');
      }
    }
    expect(offenders, isEmpty);
  });

  test('the layers only depend inward', () {
    final offenders = <String>[];
    final uri = RegExp(r'''['"]([^'"]+)['"]''');
    for (final entity in Directory('lib').listSync(recursive: true)) {
      if (entity is! File || !entity.path.endsWith('.dart')) continue;
      final path = entity.path.replaceAll('\\', '/');
      final forbidden = _forbidden[_layerOf(path)];
      if (forbidden == null) continue;
      for (final line in entity.readAsStringSync().split('\n')) {
        final trimmed = line.trimLeft();
        if (!trimmed.startsWith('import ') && !trimmed.startsWith('export ')) {
          continue;
        }
        // Every URI on the directive, not only the first: the platform
        // branches of a conditional import are imports too, and checking
        // only the first let a forbidden one through (r106 critic).
        for (final match in uri.allMatches(line)) {
          final target = _resolve(match.group(1)!, path);
          if (target == null) continue;
          final targetLayer = _layerOf(target);
          if (forbidden.contains(targetLayer)) {
            offenders.add('$path -> ${match.group(1)}');
          }
        }
      }
    }
    expect(offenders, isEmpty, reason: offenders.join('\n'));
  });
  test('feature-to-feature imports are explicit', () {
    final offenders = <String>[];
    final importPattern = RegExp(
      r'''^\s*(?:import|export)\s+(?:'|")([^'"]+)(?:'|")''',
      multiLine: true,
    );
    for (final entity in Directory('lib/feature').listSync(recursive: true)) {
      if (entity is! File || !entity.path.endsWith('.dart')) continue;
      final path = entity.path.replaceAll('\\', '/');
      final source = path.split('/')[2];
      for (final match in importPattern.allMatches(entity.readAsStringSync())) {
        final target = _resolve(match.group(1)!, path);
        if (target == null || !target.startsWith('lib/feature/')) continue;
        final destination = target.split('/')[2];
        if (destination == source || destination == 'common') continue;
        final edge = '$source->$destination';
        if (!_allowedFeatureEdges.contains(edge)) {
          offenders.add('$path -> ${match.group(1)}');
        }
      }
    }
    expect(offenders, isEmpty, reason: offenders.join('\n'));
  });
}
