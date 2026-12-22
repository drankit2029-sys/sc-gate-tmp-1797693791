// The real capture media helpers: every screen test injects fakes for them,
// so the platform branches are only covered here (r106 critic).

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:study_companion/feature/vault/capture/capture_media.dart';

void main() {
  test('desktop keeps the original image (no cropper UI)', () async {
    debugDefaultTargetPlatformOverride = TargetPlatform.linux;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);

    // There is no cropper UI on desktop, so the source path comes back
    // unchanged instead of failing the capture.
    expect(await cropCapturedImage('/tmp/captured.png'), '/tmp/captured.png');
  });
}
