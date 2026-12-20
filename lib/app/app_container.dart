part of '../main.dart';

/// Manual composition root: the single database plus the repositories and
/// app-wide services the UI needs. Tests build the same container around an
/// in-memory database.
class AppContainer {
  AppContainer(
    this.db, {
    PurchaseService? purchaseService,
    this.backupActions,
    ReminderScheduler? reminderScheduler,
    BlockerApi? blockerClient,
  }) : cards = CardRepository(db),
       reviews = ReviewRepository(db, SettingsRepository(db)),
       attempts = AttemptRepository(db),
       settings = SettingsRepository(db),
       progress = ProgressRepository(db),
       questions = QuestionRepository(db),
       // Built here, not in a PurchaseService.forDatabase factory: the
       // feature layer must not pull the raw database in (r97 panel).
       purchaseService =
           purchaseService ??
           PurchaseService(entitlementWriter: EntitlementWriter(db)) {
    if (reminderScheduler != null) {
      reminders = reminderScheduler;
      _reminderNotifier = null;
    } else {
      final notifier = FlutterLocalNotificationsReminderNotifier(
        onTap: _handleReminderTap,
      );
      _reminderNotifier = notifier;
      reminders = ReminderScheduler(
        notifier: notifier,
        permissions: PermissionHandlerReminderPermissionService(
          canDeliver: notifier.notificationsDeliverable,
        ),
        dueCards: CardRepositoryDueCounter(cards),
      );
    }
    blocker = blockerClient ?? BlockerClient();
  }

  final AppDatabase db;
  final CardRepository cards;
  final ReviewRepository reviews;
  final AttemptRepository attempts;
  final SettingsRepository settings;
  final ProgressRepository progress;
  final QuestionRepository questions;

  /// Billing state machine, initialised once by [main].
  final PurchaseService purchaseService;

  /// Platform backup wiring; null disables the Settings Data buttons.
  final SettingsBackupActions? backupActions;

  /// Daily due-card reminder scheduling used by the Settings section.
  late final ReminderScheduler reminders;

  /// Android focus-blocker channel shared by the Focus screen.
  late final BlockerApi blocker;

  /// Kept so [main] can initialise the plugin and read the cold-start payload;
  /// null when a scheduler was injected (tests).
  late final FlutterLocalNotificationsReminderNotifier? _reminderNotifier;

  /// Set by the app shell so a notification tap can switch tabs.
  ReminderTapHandler? onReminderTap;

  void _handleReminderTap(ReminderPayload payload) {
    onReminderTap?.call(payload);
  }

  /// Registers the notification plugin and its tap handler.
  ///
  /// Only [main] calls this: widget tests inject a scheduler instead, so no
  /// platform channel is touched during a test.
  Future<void> initializeReminders() async {
    await initializeReminderPlugin();
    await renewReminders();
  }

  /// Registers the notification plugin only (no scheduling).
  Future<void> initializeReminderPlugin() async {
    await _reminderNotifier?.initialize();
  }

  /// Renews the daily reminder from the saved settings.
  ///
  /// Renew at app start, not only when Settings mounts: the iOS rolling
  /// window expires after 30 days and a force-stop kills the Android
  /// alarm, so a healthy reminder would silently stop firing for a
  /// student who never opens Settings (round 34 panel). checkOnly
  /// derives the true outcome and never prompts.
  Future<void> renewReminders() async {
    final saved = await ReminderSettingsStore(settings).load();
    if (saved.enabled != true) return;
    await reminders.scheduleDailyDueReminder(
      hour: saved.hour ?? ReminderScheduler.defaultHour,
      deniedBefore: saved.deniedBefore ?? false,
      checkOnly: true,
    );
  }

  /// Payload of the notification that cold-started the app, if any.
  Future<ReminderPayload?> takeLaunchReminderPayload() async {
    final notifier = _reminderNotifier;
    if (notifier == null) return null;
    return notifier.takeLaunchPayload();
  }

  /// Releases the app-wide services owned by this container.
  ///
  /// The database too: without the close, a desktop window close left the
  /// SQLite handle and its WAL to process teardown (r99 panel).
  Future<void> dispose() async {
    blocker.dispose();
    await purchaseService.dispose();
    await db.close();
  }
}
