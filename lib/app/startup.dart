part of '../main.dart';

/// Registers the reminder plugin and reads the notification that launched the
/// app, bounded so a hung plugin cannot hang the shell.
///
/// Reminders are optional: any failure resolves to no payload.
Future<ReminderPayload?> _launchReminderPayload(AppContainer container) async {
  ReminderPayload? payload;
  try {
    // Read the launch payload FIRST: it needs only the plugin init, while
    // the renewal below can run long enough to exhaust one shared 3 s
    // budget and lose a notification tap on cold start (r93 panel).
    await container.initializeReminderPlugin().timeout(
      const Duration(seconds: 3),
    );
    payload = await container.takeLaunchReminderPayload().timeout(
      const Duration(seconds: 3),
    );
  } catch (_) {
    payload = null;
  }
  // Renewal is a separate best-effort step: a slow plugin must not cost the
  // tap read above, and a failed renewal must not fail the launch.
  try {
    await container.renewReminders().timeout(const Duration(seconds: 3));
  } catch (_) {
    // The rolling window simply renews next launch.
  }
  return payload;
}

/// Moves an unopenable database aside and starts again on a fresh file.
///
/// The old data is kept on disk (nothing is deleted), so a backup can be
/// restored over the fresh database from Settings once the app starts.
Future<void> _quarantineAndRestart() async {
  await quarantineLocalDatabase();
  await _startApp();
}

/// Last-resort screen when the app cannot open its database.
///
/// It never offers to delete data: the vault file is the only copy. Retry
/// re-runs the same startup path, and the message points at the recoverable
/// causes (free space, a restart, or a backup restore from another build)
/// before any reset is considered in system settings.
class StartupFailureApp extends StatefulWidget {
  const StartupFailureApp({
    super.key,
    required this.error,
    required this.onRetry,
    this.onReset,
  });

  /// The startup error; shown as details, never swallowed.
  final Object error;

  /// Re-runs the startup path. On success it replaces this screen via runApp.
  final Future<void> Function() onRetry;

  /// Quarantines the unopenable database and starts fresh. Null on web.
  final Future<void> Function()? onReset;

  @override
  State<StartupFailureApp> createState() => _StartupFailureAppState();
}

class _StartupFailureAppState extends State<StartupFailureApp> {
  bool _retrying = false;

  /// The messenger of the app THIS widget builds.
  ///
  /// `ScaffoldMessenger.of(context)` from here resolves above our own
  /// MaterialApp (the state's context is its parent), so it found no
  /// Scaffold - or none at all when the widget is the root - and the reset
  /// failure path asserted instead of reporting (r98 panel).
  final GlobalKey<ScaffoldMessengerState> _messengerKey =
      GlobalKey<ScaffoldMessengerState>();

  /// The navigator of the app THIS widget builds.
  ///
  /// The state's own context is above our MaterialApp, so `showDialog` from
  /// it found no Navigator in the real tree (the test supplied one) and the
  /// only recovery from an unopenable database threw instead of asking
  /// (r106 critic).
  final GlobalKey<NavigatorState> _navigatorKey = GlobalKey<NavigatorState>();

  Future<void> _confirmReset() async {
    final onReset = widget.onReset;
    if (onReset == null || _retrying) return;
    final navigatorContext = _navigatorKey.currentContext;
    if (navigatorContext == null) return;
    final confirmed = await showDialog<bool>(
      context: navigatorContext,
      builder: (context) => AlertDialog(
        title: const Text('Start with a fresh database?'),
        content: const Text(
          'The database that cannot be opened is moved aside, not deleted, '
          'and the app starts empty. You can then import a backup from '
          'Settings -> Data.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: const Text('Cancel'),
          ),
          TextButton(
            key: const ValueKey('startup-reset-confirm'),
            onPressed: () => Navigator.of(context).pop(true),
            child: const Text('Start fresh'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    setState(() => _retrying = true);
    try {
      await onReset();
    } catch (error) {
      // A rename can fail (disk full, permissions): the button must not look
      // dead, and the failure is not an unhandled async error (round 37
      // panel).
      if (mounted) {
        _messengerKey.currentState?.showSnackBar(
          SnackBar(content: Text('Could not start fresh: $error')),
        );
      }
    } finally {
      if (mounted) setState(() => _retrying = false);
    }
  }

  Future<void> _retry() async {
    if (_retrying) return;
    setState(() => _retrying = true);
    try {
      await widget.onRetry();
    } finally {
      if (mounted) setState(() => _retrying = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    // This widget builds the MaterialApp itself, so Theme.of(context) above
    // it is the default LIGHT theme even when the app below renders dark -
    // the heading came out near-black on near-black in dark mode (r93 panel).
    // The platform brightness is what themeMode.system resolves to.
    final platformBrightness = View.of(context)
        .platformDispatcher
        .platformBrightness;
    final theme = platformBrightness == Brightness.dark
        ? appDarkTheme()
        : appLightTheme();
    return MaterialApp(
      title: 'Study Companion',
      debugShowCheckedModeBanner: false,
      scaffoldMessengerKey: _messengerKey,
      navigatorKey: _navigatorKey,
      theme: appLightTheme(),
      darkTheme: appDarkTheme(),
      themeMode: ThemeMode.system,
      home: Scaffold(
        body: SafeArea(
          child: Center(
            child: SingleChildScrollView(
              padding: const EdgeInsets.all(24),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Icon(
                    Icons.error_outline,
                    size: 48,
                    color: theme.colorScheme.error,
                  ),
                  const SizedBox(height: 16),
                  Text(
                    'Study Companion could not start',
                    style: theme.textTheme.titleLarge,
                  ),
                  const SizedBox(height: 8),
                  Text(
                    // The reset action (and backup import) exists only on
                    // native: on the web the honest remedy is clearing the
                    // site's data in the browser, so the copy says that
                    // instead of promising buttons that are not there
                    // (round 37 panel).
                    widget.onReset == null
                        ? 'Your saved data has not been deleted. Retry first. '
                              'On the web this is often a hosting or '
                              'browser-storage problem (for example the site '
                              'was not served with the headers it needs) — '
                              'reload, or try a private window. If nothing '
                              'else works, clearing this site\'s data in '
                              'browser settings removes the local database and '
                              'permanently deletes all Study Companion data on '
                              'this origin (other sites are not affected).'
                        : 'Your saved data has not been deleted. Retry first. '
                              'If it keeps failing, check that the device has '
                              'free storage or restart the device. Starting '
                              'fresh moves the unopenable database aside '
                              '(nothing is deleted) and lets you import a '
                              'backup from Settings -> Data afterwards.',
                    style: theme.textTheme.bodyMedium,
                  ),
                  const SizedBox(height: 16),
                  Container(
                    width: double.infinity,
                    padding: const EdgeInsets.all(12),
                    decoration: BoxDecoration(
                      color: theme.colorScheme.surfaceContainerHighest,
                      borderRadius: BorderRadius.circular(8),
                    ),
                    child: SelectableText(
                      '${widget.error}',
                      key: const ValueKey('startup-error-details'),
                      style: theme.textTheme.bodySmall,
                    ),
                  ),
                  const SizedBox(height: 16),
                  FilledButton.icon(
                    key: const ValueKey('startup-retry'),
                    onPressed: _retrying ? null : _retry,
                    icon: const Icon(Icons.refresh),
                    label: Text(_retrying ? 'Retrying...' : 'Retry'),
                  ),
                  if (widget.onReset != null) ...[
                    const SizedBox(height: 8),
                    TextButton(
                      key: const ValueKey('startup-reset'),
                      onPressed: _retrying ? null : _confirmReset,
                      child: const Text('Start fresh (keeps the old data)'),
                    ),
                  ],
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Deletes capture images nothing references (best effort, never blocks).
Future<void> _sweepAbandonedCaptures(AppDatabase db) async {
  try {
    // A quarantined database still references its photos: sweeping now would
    // delete them even though the reset promised the old data is kept for
    // recovery (r106 critic).
    if (await hasQuarantinedDatabases()) return;
    await _rewriteMigratedCapturePaths(db);
    await _rebaseStaleCapturePaths(db);
    final images = await CardRepository(db).imagePaths();
    // The settings table is tiny; filtering here avoids a drift extension
    // import just for LIKE.
    final drafts = (await db.select(db.settings).get()).where(
      (row) => row.key.startsWith(draftSettingPrefix),
    );
    await sweepUnreferencedCaptures(
      referencedCapturePaths(images, drafts.map((row) => row.valueJson)),
    );
  } catch (_) {
    // Housekeeping must never affect startup.
  }
}

/// Rebases stored capture references left behind by a recreated app
/// container (an iOS restore or reinstall changes the sandbox root).
///
/// Runs before the sweep: with the stale absolute paths still stored, every
/// restored photo looked unreferenced and was deleted (r99 panel).
Future<void> _rebaseStaleCapturePaths(AppDatabase db) async {
  final images = await CardRepository(db).imagePaths();
  final drafts = (await db.select(db.settings).get()).where(
    (row) => row.key.startsWith(draftSettingPrefix),
  );
  final stored = referencedCapturePaths(
    images,
    drafts.map((row) => row.valueJson),
  );
  final rebased = await rebaseCapturePaths(stored);
  if (rebased.isEmpty) return;
  await CardRepository(db).rewriteImagePaths(rebased);
  await SettingsRepository(db).rewriteDraftPaths(rebased);
}

/// Rewrites stored image references after the desktop captures folder moved
/// from Documents to the app-private folder, so the sweep below cannot delete
/// photos the database still points at (r91 panel).
///
/// Raw SQL keeps main.dart free of drift companion types; the table and
/// column names are the generated schema's.
Future<void> _rewriteMigratedCapturePaths(AppDatabase db) async {
  final moved = await migrateLegacyCaptures();
  if (moved.isEmpty) return;
  // Behind the repositories: main.dart used to carry raw SQL for two tables
  // (r96 panel).
  await CardRepository(db).rewriteImagePaths(moved);
  await SettingsRepository(db).rewriteDraftPaths(moved);
  // Only after every stored reference points at the new folder may the
  // legacy copies go (r92 panel: a kill in between must not lose a photo).
  // Restricted to the copies just referenced: anything else in the shared
  // Documents folder is kept.
  await cleanupLegacyCaptures(referenced: moved.values.toSet());
}
