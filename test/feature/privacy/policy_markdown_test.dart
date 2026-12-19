// The policy renders as blocks with a hierarchy, not raw Markdown.

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:study_companion/feature/privacy/policy_markdown.dart';

void main() {
  test('headings keep their level and bullets stay separate', () {
    final blocks = parsePolicyMarkdown(
      '# Title\n\nIntro line\nwrapped line\n\n## Section\n\n- one\n- two\n',
    );
    expect(blocks, hasLength(5));
    expect((blocks[0] as PolicyHeading).level, 1);
    expect(blocks[0].text, 'Title');
    expect((blocks[1] as PolicyParagraph).text, 'Intro line wrapped line');
    expect((blocks[2] as PolicyHeading).level, 2);
    expect((blocks[3] as PolicyBullet).text, 'one');
    expect((blocks[4] as PolicyBullet).text, 'two');
  });

  test('a wrapped bullet stays one bullet', () {
    // The policy wraps its bullets; each continuation line used to become
    // its own paragraph, splitting the sentence in the in-app copy (r96).
    final blocks = parsePolicyMarkdown(
      '- first line\n  second line\n\nAfter\n',
    );
    expect(blocks, hasLength(2));
    expect((blocks[0] as PolicyBullet).text, 'first line second line');
    expect((blocks[1] as PolicyParagraph).text, 'After');
  });

  test('HTML comments are dropped, including multi-line ones', () {
    final blocks = parsePolicyMarkdown(
      '# Title\n\n<!--\nowner note\nhidden\n-->\n\nVisible text\n\n'
      'Inline <!-- gone --> kept\n',
    );
    expect(blocks.map((b) => b.text), ['Title', 'Visible text', 'Inline kept']);
  });

  test('inline emphasis markers are stripped', () {
    final blocks = parsePolicyMarkdown(
      'This is **bold** and `code` and __strong__.',
    );
    expect(blocks.single.text, 'This is bold and code and strong.');
  });

  test('the hosted HTML is not stale against the markdown', () {
    // The HTML is generated from the markdown; a stale copy on the policy
    // site is a real disclosure gap (r94 panel). Full render equality needs
    // the Python renderer, but every section must at least be present.
    final markdown = File('docs/privacy-policy.md').readAsStringSync();
    final html = File('docs/privacy-policy.html').readAsStringSync();
    for (final line in markdown.split('\n')) {
      if (!line.startsWith('## ')) continue;
      final heading = line.substring(3).trim();
      expect(html, contains(heading), reason: 'missing section "$heading"');
    }
    expect(html.contains('OWNER ACTION'), isFalse);
  });

  test('the policy reconciles with the shipped platform manifests', () {
    final policy = File('docs/privacy-policy.md').readAsStringSync();
    final ios = File('ios/Runner/Info.plist').readAsStringSync();
    if (ios.contains('NSMicrophoneUsageDescription')) {
      expect(
        policy.toLowerCase(),
        contains('microphone'),
        reason: 'a shipped purpose string must be explained in the policy',
      );
    }
    final android = File('android/app/src/main/AndroidManifest.xml')
        .readAsStringSync();
    if (android.contains('android:allowBackup="false"')) {
      expect(
        policy,
        isNot(contains('Google on Android')),
        reason: 'Android platform backup is disabled',
      );
    }
    // The ad SDK processes data on Android: the policy must name it.
    expect(policy, contains('AdMob'));
  });

  test('the shipped policy parses with no raw markers left as paragraphs', () {
    final blocks = parsePolicyMarkdown(
      File('docs/privacy-policy.md').readAsStringSync(),
    );
    expect(blocks, isNotEmpty);
    expect(blocks.whereType<PolicyHeading>(), isNotEmpty);
    for (final block in blocks.whereType<PolicyParagraph>()) {
      expect(block.text.startsWith('#'), isFalse, reason: block.text);
      expect(block.text.contains('**'), isFalse, reason: block.text);
    }
    for (final block in blocks) {
      expect(block.text.contains('<!--'), isFalse, reason: block.text);
      expect(block.text.contains('OWNER ACTION'), isFalse, reason: block.text);
    }
  });
}
