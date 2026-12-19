/// Guards the macOS entitlements, privacy manifest and their Xcode wiring.
///
/// Nothing else fails if a sandbox entitlement is dropped or the manifest
/// leaves the bundle: the app still builds, and only the backup picker or
/// file access breaks at runtime on macOS (r94 panel). No CI job compiles
/// macOS, so these file-level checks are the only guard.
library;

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:xml/xml.dart';

/// Top-level entries of a plist's root `<dict>`, keyed by their `<key>`.
Map<String, XmlElement> _plistEntries(XmlDocument document) {
  final dict = document.rootElement.findElements('dict').first;
  final entries = <String, XmlElement>{};
  String? key;
  for (final child in dict.childElements) {
    if (key == null) {
      if (child.name.local == 'key') key = child.innerText;
      continue;
    }
    entries[key] = child;
    key = null;
  }
  return entries;
}

Map<String, XmlElement> _readPlist(String path) =>
    _plistEntries(XmlDocument.parse(File(path).readAsStringSync()));

void main() {
  test('the release entitlements keep the sandbox and file access', () {
    final release = _readPlist('macos/Runner/Release.entitlements');

    expect(release['com.apple.security.app-sandbox']?.name.local, 'true');
    expect(
      release['com.apple.security.files.user-selected.read-write']?.name.local,
      'true',
      reason: 'backup export/import and the file picker need it',
    );
    // Debug-only powers must not ship in the release build.
    expect(release.containsKey('com.apple.security.cs.allow-jit'), isFalse);
    expect(release.containsKey('com.apple.security.network.server'), isFalse);
  });

  test('the debug profile keeps the sandbox and adds only debug powers', () {
    final debug = _readPlist('macos/Runner/DebugProfile.entitlements');

    expect(debug['com.apple.security.app-sandbox']?.name.local, 'true');
    expect(
      debug['com.apple.security.files.user-selected.read-write']?.name.local,
      'true',
      reason: 'the backup picker must work in debug too',
    );
    expect(debug['com.apple.security.cs.allow-jit']?.name.local, 'true');
  });

  test('each Xcode configuration signs with the right entitlements', () {
    final project = File(
      'macos/Runner.xcodeproj/project.pbxproj',
    ).readAsStringSync();

    var seen = 0;
    for (final match in RegExp(
      r'isa = XCBuildConfiguration;(.*?)name = (\w+);',
      dotAll: true,
    ).allMatches(project)) {
      final body = match.group(1)!;
      final name = match.group(2)!;
      final entitlements = RegExp(
        r'CODE_SIGN_ENTITLEMENTS = ([^;]+);',
      ).firstMatch(body)?.group(1);
      if (entitlements == null) continue;
      seen++;
      expect(
        entitlements,
        name == 'Release'
            ? 'Runner/Release.entitlements'
            : 'Runner/DebugProfile.entitlements',
        reason: '$name configuration',
      );
    }
    expect(seen, greaterThanOrEqualTo(3), reason: 'Debug, Profile, Release');
  });

  test('the privacy manifest ships in the macOS bundle', () {
    expect(File('macos/Runner/PrivacyInfo.xcprivacy').existsSync(), isTrue);

    final project = File(
      'macos/Runner.xcodeproj/project.pbxproj',
    ).readAsStringSync();
    final buildFile = RegExp(
      r'([0-9A-F]{24}) /\* PrivacyInfo\.xcprivacy in Resources \*/ = '
      r'\{isa = PBXBuildFile',
    ).firstMatch(project)?.group(1);
    expect(buildFile, isNotNull, reason: 'no PBXBuildFile for the manifest');
    final phase = RegExp(
      '([0-9A-F]{24}) /\\* Resources \\*/ = \\{\\s*isa = '
      'PBXResourcesBuildPhase;[^}]*?$buildFile',
      dotAll: true,
    ).firstMatch(project)?.group(1);
    expect(phase, isNotNull, reason: 'the build file is in no Resources phase');
    final runnerPhases = RegExp(
      r'[0-9A-F]{24} /\* Runner \*/ = \{\s*isa = PBXNativeTarget;'
      r'.*?buildPhases = \((.*?)\);',
      dotAll: true,
    ).firstMatch(project)?.group(1);
    expect(
      runnerPhases,
      contains(phase!),
      reason: 'the manifest is not in the Runner target',
    );
  });
}
