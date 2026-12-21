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
const Map<String, Set<String>> _forbidden = {
  'core': {'data', 'feature'},
  'data': {'feature'},
};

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
        final pinned = const {'flutter', 'material_ui', 'cupertino_ui'}
                .contains(package)
            ? _coreFlutterExceptions.contains(path)
            : (_corePackageExceptions[package]?.contains(path) ?? false);
        if (!pinned) offenders.add('$path -> ${match.group(1)}');
      }
    }
    expect(offenders, isEmpty);
  });

  test('the layers only depend inward', () {
    final offenders = <String>[];
    final importPattern = RegExp(
      r'''^\s*(?:import|export)\s+(?:'|")([^'"]+)(?:'|")''',
      multiLine: true,
    );
    for (final entity in Directory('lib').listSync(recursive: true)) {
      if (entity is! File || !entity.path.endsWith('.dart')) continue;
      final path = entity.path.replaceAll('\\', '/');
      final segments = path.split('/');
      if (segments.length < 3) continue;
      final forbidden = _forbidden[segments[1]];
      if (forbidden == null) continue;
      for (final match in importPattern.allMatches(entity.readAsStringSync())) {
        final target = _resolve(match.group(1)!, path);
        if (target == null) continue;
        final targetSegments = target.split('/');
        final targetLayer = targetSegments.length > 2
            ? targetSegments[1]
            : null;
        if (forbidden.contains(targetLayer)) {
          offenders.add('$path -> ${match.group(1)}');
        }
      }
    }
    expect(offenders, isEmpty, reason: offenders.join('\n'));
  });
}
