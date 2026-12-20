/// Shared plist reading for the privacy-manifest guards (iOS and macOS).
///
/// Both manifests are App Review contracts: a dropped or mis-coded reason
/// stays green unless something parses the shipped files, and the two tests
/// must agree on what a correct declaration looks like.
library;

import 'package:xml/xml.dart';

/// Top-level entries of a plist's root `<dict>`, keyed by their `<key>`.
Map<String, XmlElement> plistEntries(XmlDocument document) {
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

/// Declared `NSPrivacyAccessedAPIType` -> its reason codes.
Map<String, List<String>> apiTypeReasons(Map<String, XmlElement> manifest) {
  final apiTypes = manifest['NSPrivacyAccessedAPITypes']!;
  final out = <String, List<String>>{};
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
    out[fields['NSPrivacyAccessedAPIType']!.innerText] =
        fields['NSPrivacyAccessedAPITypeReasons']!
            .findElements('string')
            .map((reason) => reason.innerText)
            .toList();
  }
  return out;
}
