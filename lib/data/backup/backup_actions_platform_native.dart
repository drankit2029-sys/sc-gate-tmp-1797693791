import 'dart:io';

import 'package:path_provider/path_provider.dart';

import 'backup_actions.dart';
import 'backup_actions_native.dart';
import '../db/app_database.dart';
import 'backup_service.dart';

export 'backup_actions_native.dart' show sweepStaleBackupDirs;

/// Native backup wiring: real directories, file picker and zip service.
Future<SettingsBackupActions?> createPlatformBackupActions(
  AppDatabase db,
) async {
  // Mobile sandboxes Documents; desktop Documents is the user's shared folder,
  // so desktop uses the app-private support dir (r90 shard 13).
  final base = (Platform.isAndroid || Platform.isIOS)
      ? await getApplicationDocumentsDirectory()
      : await getApplicationSupportDirectory();
  return createNativeBackupActions(
    backupService: BackupService(db),
    // Same folder the Vault writes captured images to, so restored card
    // images live next to fresh ones.
    filesDir: Directory('${base.path}${Platform.pathSeparator}captures'),
  );
}
