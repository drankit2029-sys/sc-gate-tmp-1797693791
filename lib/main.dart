import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart'
    show TargetPlatform, defaultTargetPlatform, kIsWeb;
import 'package:material_ui/material_ui.dart';

import 'core/drafts/draft_keys.dart';
import 'core/lifecycle/tab_visibility.dart';
import 'core/theme/app_theme.dart';
import 'data/backup/backup_actions_platform.dart';
import 'data/billing/entitlement_writer.dart';
import 'data/db/app_database.dart';
import 'data/db/capture_janitor.dart';
import 'data/db/capture_store.dart';
import 'data/db/erase_all.dart';
import 'data/db/db_opener.dart';
import 'data/db/web_storage_status.dart';
import 'data/repositories/question_repository.dart';
import 'data/repositories/study_repository.dart';
import 'feature/practice/practice_screen.dart';
import 'feature/blocker/blocker_service.dart';
import 'feature/common/motion.dart';
import 'feature/common/practice_mistake.dart';
import 'feature/dashboard/dashboard_screen.dart';
import 'feature/monetization/ad_banner.dart';
import 'feature/monetization/consent.dart';
import 'feature/monetization/purchase_service.dart';
import 'feature/reminders/flutter_local_notifications_gateway.dart';
import 'feature/reminders/reminder_scheduler.dart';
import 'feature/reminders/reminder_settings_store.dart';
import 'feature/review/review_screen.dart';
import 'data/backup/backup_actions.dart';
import 'feature/settings/settings_screen.dart';
import 'feature/syllabus/syllabus_screen.dart';
import 'feature/vault/capture/camera_permission_memory.dart';
import 'feature/vault/capture/capture_flow.dart';
import 'feature/vault/ui/vault_list_screen.dart';

// The startup screens, the composition root and the home shell live in
// parts so this file is the entry point only (r96 panel: 1,181 lines).
part 'app/app_container.dart';
part 'app/home_shell.dart';
part 'app/startup.dart';

Future<void> main() async {
  // Composition root. Platform plumbing (the SQLite file, documents dir and
  // backup file picker) sits behind conditional imports so this file itself
  // has no dart:io: `db_opener.dart` opens a native file or Drift's
  // WasmDatabase on web, and `backup_actions_platform.dart` wires native backup
  // or the web's typed unsupported actions.
  WidgetsFlutterBinding.ensureInitialized();
  await _startApp();
}

/// Opens the database and starts the UI, showing [StartupFailureApp] instead
/// of a dead launch when opening, migrating or seeding fails.
///
/// A corrupt or locked database, a failed migration or a missing web wasm
/// worker must stay recoverable: the failure screen offers a retry and keeps
/// the vault on disk (it never clears data), so the student is not forced to
/// wipe the app to get back in.
Future<void> _startApp() async {
  AppDatabase? openedDb;
  try {
    final opened = await openAppDatabase();
    final db = openedDb = opened.db;
    await EntitlementRepository(db).ensureSingleton(DateTime.now());

    final purchaseService = PurchaseService(
      entitlementWriter: EntitlementWriter(db),
    );

    // Backup actions are optional by design (the settings rows hide without
    // them): a path_provider failure must not make the app unlaunchable
    // (round 35 panel).
    SettingsBackupActions? backupActions;
    try {
      backupActions = await createPlatformBackupActions(db);
    } catch (_) {
      backupActions = null;
    }
    final container = AppContainer(
      db,
      purchaseService: purchaseService,
      backupActions: backupActions,
    );
    // Reminders are optional and can be slow (channel + tzdata): the payload
    // future is started now but awaited by the shell after the first frame,
    // like billing. A hung plugin is bounded inside the helper.
    final launchPayload = _launchReminderPayload(container);
    runApp(
      StudyCompanionApp(
        container: container,
        initialReminderPayload: launchPayload,
        storageStatus: opened.storage,
      ),
    );
    // Billing is a background concern: resolve the store once, after the app
    // is running, so a slow store lookup never delays the first frame.
    unawaited(purchaseService.init());
    // Housekeeping: captures abandoned by a quit editor or a killed process
    // are referenced by neither a card nor a resume draft - and a crashed
    // export leaves a full unencrypted backup copy in the cache.
    unawaited(_sweepAbandonedCaptures(db));
    unawaited(sweepStaleBackupDirs());
  } catch (error) {
    // Release a half-opened connection so Retry can reopen the same file
    // instead of hitting its own lock.
    final db = openedDb;
    if (db != null) {
      try {
        await db.close();
      } catch (_) {
        // A corrupt database may fail to close too; Retry reports the cause.
      }
    }
    runApp(
      StartupFailureApp(
        error: error,
        onRetry: _startApp,
        // Web storage cannot be quarantined; there the browser owns it.
        onReset: kIsWeb ? null : _quarantineAndRestart,
      ),
    );
  }
}

class StudyCompanionApp extends StatefulWidget {
  const StudyCompanionApp({
    super.key,
    required this.container,
    this.initialReminderPayload,
    this.storageStatus = const WebStorageStatus.native(),
    this.debugAdsConsent,
  });

  /// Test seam: replaces the UMP flow the ad banner would run (the real SDK
  /// never answers in a widget test). Production leaves it null.
  @visibleForTesting
  final Future<bool> Function(BuildContext context)? debugAdsConsent;

  final AppContainer container;

  /// Due-reminder notification that launched the app, resolved after the
  /// first frame (the reminder plugin must never delay startup).
  final Future<ReminderPayload?>? initialReminderPayload;

  /// Web storage backend/durability, surfaced by the launch banner when the
  /// browser cannot keep data safely (FEATURE_SET §5.2). Native defaults to
  /// [WebStorageStatus.native] so existing tests need no wiring.
  final WebStorageStatus storageStatus;

  @override
  State<StudyCompanionApp> createState() => _StudyCompanionAppState();
}

class _StudyCompanionAppState extends State<StudyCompanionApp> {
  /// The student's appearance choice; [ThemeMode.system] until the stored
  /// one loads (a read failure keeps the system default).
  ThemeMode _themeMode = ThemeMode.system;

  @override
  void initState() {
    super.initState();
    unawaited(_loadThemeMode());
  }

  Future<void> _loadThemeMode() async {
    try {
      final raw = await widget.container.settings.getJson(
        SettingsRepository.themeModeKey,
      );
      if (raw == null) {
        // No stored choice (fresh install, or the row went with an import or
        // erase): follow the system again instead of keeping the old one.
        if (mounted) setState(() => _themeMode = ThemeMode.system);
        return;
      }
      // Stored as JSON text; older installs wrote the bare name.
      Object? decoded;
      try {
        decoded = jsonDecode(raw);
      } on FormatException {
        decoded = raw;
      }
      if (decoded is! String) return;
      ThemeMode? mode;
      for (final value in ThemeMode.values) {
        if (value.name == decoded) mode = value;
      }
      if (mode != null && mounted) setState(() => _themeMode = mode!);
    } catch (_) {
      // Keep the system default.
    }
  }

  Future<void> _setThemeMode(ThemeMode mode) async {
    setState(() => _themeMode = mode);
    try {
      await widget.container.settings.setJson(
        SettingsRepository.themeModeKey,
        // JSON text: the backup importer drops settings rows that are not
        // valid JSON, so a bare name silently lost the choice on restore.
        jsonEncode(mode.name),
      );
    } catch (_) {
      // The choice still applies for this run.
    }
  }

  @override
  void dispose() {
    // The composition root owns the purchase service; release it with the app.
    unawaited(widget.container.dispose());
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'Study Companion',
      // The debug banner is a build-time ribbon, not product UI: it would
      // otherwise sit on top of the shell's own content in every debug
      // render and read as a defect.
      debugShowCheckedModeBanner: false,
      theme: appLightTheme(),
      darkTheme: appDarkTheme(),
      themeMode: _themeMode,
      home: _HomeShell(
        container: widget.container,
        initialReminderPayload: widget.initialReminderPayload,
        storageStatus: widget.storageStatus,
        debugAdsConsent: widget.debugAdsConsent,
        themeMode: _themeMode,
        onThemeModeChanged: _setThemeMode,
        // An imported or erased profile replaces the settings rows: reload
        // the appearance choice so the old theme does not linger (r91 panel).
        onProfileImported: _loadThemeMode,
      ),
    );
  }
}
