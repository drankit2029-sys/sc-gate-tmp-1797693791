import 'package:flutter/widgets.dart';

/// Web image from the picker's URL (a `blob:` URL for the current session).
///
/// There is no local file system on web, so the URL is the only handle. A
/// stale blob URL from a previous session fails to load and falls back; the
/// bytes themselves are not persisted yet (the web tier is a preview).
Widget buildLocalImage({
  required String path,
  required Widget fallback,
  double? width,
  double? height,
  BoxFit? fit,
  int? cacheWidth,
  int? cacheHeight,
  String? semanticLabel,
}) {
  return Image.network(
    path,
    width: width,
    height: height,
    fit: fit,
    cacheWidth: cacheWidth,
    cacheHeight: cacheHeight,
    semanticLabel: semanticLabel,
    errorBuilder: (context, error, stackTrace) =>
        _sessionOnlyFallback(fallback),
  );
}

Widget _sessionOnlyFallback(Widget fallback) {
  // The web capture handle is a session-only blob URL: after a reload it is
  // gone. The generic icon-only fallback looked like a corrupt photo, so
  // explain what happened and what to do (report-14 MED 1).
  return const Center(
    child: Padding(
      padding: EdgeInsets.all(12),
      child: Text(
        'Photo unavailable after reload on web.\nAdd it again from this device.',
        textAlign: TextAlign.center,
        style: TextStyle(fontSize: 12),
      ),
    ),
  );
}

/// Web has no local file system: the blob URL dies with the session, so
/// there is nothing to delete here.
Future<void> deleteLocalImage(String path) async {}
