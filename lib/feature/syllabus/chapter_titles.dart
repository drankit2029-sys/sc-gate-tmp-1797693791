/// Syllabus id -> chapter title, for attempt result breakdowns.
///
/// Both attempt shells (the NEET OMR and the JEE CBT) need the same map; this
/// is the one implementation, so a fix lands in both. A load failure is an
/// empty map on purpose: the breakdown then falls back to the ids.
library;

import 'syllabus_seed_loader.dart';

Future<Map<String, String>> loadChapterTitles(SyllabusSeedLoader loader) async {
  try {
    final seed = await loader();
    return <String, String>{for (final item in seed.items) item.id: item.title};
  } catch (_) {
    return const <String, String>{};
  }
}
