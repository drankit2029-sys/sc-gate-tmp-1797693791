/// Guards the iOS privacy manifest and its Xcode wiring.
///
/// Nothing else fails if PrivacyInfo.xcprivacy is dropped from the bundle, or
/// if an edit breaks a plist - this test parses the files we ship and checks
/// the declarations App Review reads (round 32 panel).
library;

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:xml/xml.dart';

import '../support/privacy_manifest.dart';

void main() {
  test('the privacy manifest declares no tracking and known API reasons', () {
    final manifest = plistEntries(
      XmlDocument.parse(
        File('ios/Runner/PrivacyInfo.xcprivacy').readAsStringSync(),
      ),
    );

    // Boolean plist values are empty elements: the tag is the value.
    expect(manifest['NSPrivacyTracking']?.name.local, 'false');
    expect(manifest['NSPrivacyTrackingDomains']?.name.local, 'array');
    expect(
      manifest['NSPrivacyTrackingDomains']!.childElements,
      isEmpty,
      reason: 'no tracking SDK runs, so no tracking domains',
    );
    expect(
      manifest['NSPrivacyCollectedDataTypes']!.childElements,
      isEmpty,
      reason: 'nothing is collected: study data stays on the device',
    );

    final apiTypes = manifest['NSPrivacyAccessedAPITypes']!;
    expect(apiTypes.name.local, 'array');
    // The exact type-to-reason mapping, not just well-formed codes: Apple
    // validates the codes at submission, so a wrong but plausible one would
    // stay green here (round 35 panel).
    const verifiedReasons = <String, String>{
      'NSPrivacyAccessedAPICategoryFileTimestamp': 'C617.1',
      'NSPrivacyAccessedAPICategoryUserDefaults': 'CA92.1',
    };
    // Declared as a safety margin: no source in the tree uses them, the
    // Flutter engine is the likely consumer. Over-declaring is safer than
    // under-declaring at App Review, but they are NOT pinned - Xcode's
    // Privacy Report on a real archive decides (r95 panel).
    const unverifiedReasons = <String, String>{
      'NSPrivacyAccessedAPICategoryDiskSpace': 'E174.1',
      'NSPrivacyAccessedAPICategorySystemBootTime': '35F9.1',
    };
    const knownReasons = <String, String>{
      ...verifiedReasons,
      ...unverifiedReasons,
    };
    final knownTypes = knownReasons.keys.toSet();
    final declared = <String>{};
    for (final entry in apiTypes.findElements('dict')) {
      final fields = <String, XmlElement>{};
      String? key;
      for (final child in entry.childElements) {
        if (key == null) {
          if (child.name.local == 'key') key = child.innerText;
          continue;
        }
        fields[key] = child;
        key = null;
      }
      final type = fields['NSPrivacyAccessedAPIType']!.innerText;
      expect(knownTypes, contains(type));
      declared.add(type);
      final reasons = fields['NSPrivacyAccessedAPITypeReasons']!
          .findElements('string')
          .map((reason) => reason.innerText)
          .toList();
      expect(reasons, <String>[
        knownReasons[type]!,
      ], reason: '$type must declare exactly its known reason');
    }
    expect(declared, containsAll(verifiedReasons.keys));
  });

  test('the iOS app keeps its vault out of platform backups', () {
    // The whole vault would otherwise leave the device through iCloud or a
    // computer backup; Android already opts out in its manifest (r105
    // panel). The Swift cannot be compiled on this host, so the guard is
    // static: the attribute must be set for both data directories.
    final swift = File('ios/Runner/AppDelegate.swift').readAsStringSync();
    expect(swift, contains('isExcludedFromBackup = true'));
    expect(swift, contains('libraryDirectory'));
    expect(swift, contains('documentDirectory'));
    expect(swift, contains('excludeFromBackup()'));
  });

  test('the Info.plist parses and declares the purpose strings we use', () {
    final info = plistEntries(
      XmlDocument.parse(File('ios/Runner/Info.plist').readAsStringSync()),
    );

    // Camera is the gated capability iOS code invokes. The photo picker
    // (PHPicker) requests no library permission because the pick is made
    // with requestFullMetadata:false - but image_picker's README is explicit
    // that App Store policy still requires the purpose string, so it must be
    // present with honest copy (round 35 panel, shards 6/7/8/10).
    expect(info['NSCameraUsageDescription']?.innerText, isNotEmpty);
    expect(info['NSPhotoLibraryUsageDescription']?.innerText, isNotEmpty);
    // The camera plugin's audio session references the microphone key even
    // with audio disabled: a future plist edit must not remove it while
    // green (r96 panel).
    expect(info['NSMicrophoneUsageDescription']?.innerText, isNotEmpty);
    expect(info['ITSAppUsesNonExemptEncryption']?.name.local, 'false');
  });

  test('the Xcode project copies the manifest into the app bundle', () {
    final project = File('ios/Runner.xcodeproj/project.pbxproj')
        .readAsStringSync();

    // Not just "mentioned somewhere": the build file must sit in a Resources
    // phase that the Runner target owns (round 35 panel).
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

  test('the Podfile defines every permission_handler macro the app uses', () {
    // permission_handler_apple compiles each handler out unless its macro is
    // 1: request() then returns permanentlyDenied without an OS prompt
    // (r97 panel). The Podfile is committed for exactly this.
    final podfile = File('ios/Podfile');
    expect(podfile.existsSync(), isTrue, reason: 'ios/Podfile is missing');
    final text = podfile.readAsStringSync();
    final used = <String, String>{
      'Permission.camera': 'PERMISSION_CAMERA=1',
      'Permission.notification': 'PERMISSION_NOTIFICATIONS=1',
    };
    // Code only: a comment mentioning a permission used to force its
    // Podfile macro (r102 panel).
    final lib = Directory('lib')
        .listSync(recursive: true)
        .whereType<File>()
        .where((file) => file.path.endsWith('.dart'))
        .map((file) => file.readAsStringSync())
        .map(
          (source) => source
              .split('\n')
              .where((line) => !line.trimLeft().startsWith('//'))
              .join('\n'),
        )
        .join('\n');
    for (final entry in used.entries) {
      if (!lib.contains(entry.key)) continue;
      expect(
        text,
        contains(entry.value),
        reason: '${entry.key} is requested but ${entry.value} is not set',
      );
    }
  });
}
