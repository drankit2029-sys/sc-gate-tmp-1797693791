/// Web keeps the picker's URL as the handle; there is no file to delete.
Future<void> discardCapturedImage(String path) async {}

/// Web: no writable local folder, so the picker's image URL is the handle.
Future<String> persistCapturedImage(String sourcePath) async => sourcePath;

/// Web has no writable captures folder: nothing to clear.
Future<void> clearCapturedImages({bool? cacheIsAppPrivate}) async {}

/// Web has no shared cache of staged copies.
Future<int> clearAppCacheCopies({bool? cacheIsAppPrivate}) async => 0;

/// Web has no captures folder: nothing to sweep.
Future<int> sweepUnreferencedCaptures(
  Set<String> referenced, {
  String? directory,
  Duration minAge = const Duration(minutes: 10),
}) async => 0;

/// Web has no local captures folder to migrate.
Future<Map<String, String>> migrateLegacyCaptures() async =>
    const <String, String>{};

/// Web has no legacy captures folder to clean up.
Future<void> cleanupLegacyCaptures({Set<String>? referenced}) async {}

/// Web has no captures folder: nothing to rebase.
Future<Map<String, String>> rebaseCapturePaths(Iterable<String> stored) async =>
    const <String, String>{};
