part of '../main.dart';

class _HomeShell extends StatefulWidget {
  const _HomeShell({
    required this.container,
    this.initialReminderPayload,
    required this.storageStatus,
    this.debugAdsConsent,
    this.themeMode = ThemeMode.system,
    this.onThemeModeChanged,
    this.onProfileImported,
  });

  /// Current appearance choice, shown in Settings; null callback hides the
  /// control (tests that do not care about theming).
  final ThemeMode themeMode;
  final ValueChanged<ThemeMode>? onThemeModeChanged;

  /// Called after an import or erase replaced the settings rows.
  final Future<void> Function()? onProfileImported;

  final Future<bool> Function(BuildContext context)? debugAdsConsent;

  final AppContainer container;

  /// Due-reminder notification that launched the app, resolved after the
  /// first frame.
  final Future<ReminderPayload?>? initialReminderPayload;

  /// Web storage honesty state for the launch banner.
  final WebStorageStatus storageStatus;

  @override
  State<_HomeShell> createState() => _HomeShellState();
}

class _HomeShellState extends State<_HomeShell> with WidgetsBindingObserver {
  static const int _dashboardIndex = 0;
  static const int _vaultIndex = 1;
  static const int _reviewIndex = 2;
  static const int _syllabusIndex = 3;
  static const int _settingsIndex = 4;
  static const int _tabCount = 5;

  /// The shell destinations, shared by the bottom bar and the wide rail.
  static const List<({IconData icon, IconData selectedIcon, String label})>
  _destinations = <({IconData icon, IconData selectedIcon, String label})>[
    (
      icon: Icons.dashboard_outlined,
      selectedIcon: Icons.dashboard,
      label: 'Dashboard',
    ),
    (icon: Icons.inbox_outlined, selectedIcon: Icons.inbox, label: 'Vault'),
    (icon: Icons.school_outlined, selectedIcon: Icons.school, label: 'Review'),
    (
      icon: Icons.menu_book_outlined,
      selectedIcon: Icons.menu_book,
      label: 'Syllabus',
    ),
    (
      icon: Icons.settings_outlined,
      selectedIcon: Icons.settings,
      label: 'Settings',
    ),
  ];

  int _index = _vaultIndex;

  /// Bumped when the profile is replaced (import or erase).
  ///
  /// The tabs stay alive across a replacement, so the Review sitting kept
  /// its graded-id sets from the old profile: after an import, restored
  /// cards whose ids collided with graded ones were filtered out of the
  /// queue, and after an erase (ids restart) a new card could never appear
  /// again. The key forces the tab to rebuild as a new sitting (r99 panel).
  int _profileGeneration = 0;

  void _renewProfileTabs() {
    if (!mounted) return;
    setState(() => _profileGeneration++);
  }

  /// Lets the dashboard's Add-mistake action open the Vault's add sheet.
  final GlobalKey<VaultListScreenState> _vaultKey =
      GlobalKey<VaultListScreenState>();

  /// Keeps the tab stack's state when the layout crosses the rail breakpoint
  /// (a phone rotation): without it the whole subtree is deactivated and
  /// rebuilt, discarding every kept-alive tab (r106 critic).
  final GlobalKey _contentKey = GlobalKey(debugLabel: 'shell-content');

  @override
  void didUpdateWidget(_HomeShell oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.themeMode != widget.themeMode) {
      // A cached tab widget keeps its constructor props: without this the
      // Settings selector still highlighted the old mode and the segment it
      // showed as selected could not be tapped back (r106 critic).
      _renewProfileTabs();
    }
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    // Warm notification taps arrive through the container's notifier.
    widget.container.onReminderTap = _handleReminderTap;
    // Cold start: the notification that launched the app opens Review. The
    // payload resolves after the first frame (the reminder plugin is not on
    // the startup path), so it arrives as a future.
    widget.initialReminderPayload?.then((payload) {
      if (!mounted || payload == null) return;
      if (payload.type != ReminderPayload.dueReminderType) return;
      // No popUntil here: this is not a tap made now, so an attempt the
      // student already opened must not be dismissed under them.
      _select(_reviewIndex);
    });
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // A consent change made in the OS ad settings while the app was in the
    // background must take effect - but only when the platform's answer
    // actually changed: dropping the memo unconditionally re-ran UMP on
    // every resume (r101/r102 panels).
    if (state == AppLifecycleState.resumed) {
      unawaited(recheckAdsConsentMemo());
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    widget.container.onReminderTap = null;
    super.dispose();
  }

  /// A lesson's Practice action: the practice run starts filtered to that
  /// chapter, with the chip dismissible.
  void _openChapterPractice(String chapterId, String title) {
    Navigator.of(context).push<void>(
      MaterialPageRoute<void>(
        builder: (context) => PracticeScreen(
          questions: widget.container.questions,
          settings: widget.container.settings,
          // The same Vault filing as the dashboard practice: a wrong answer
          // here must not be the one path that drops the mistake (r94 panel).
          onAddToVault: (question) =>
              filePracticeMistake(widget.container.cards, question),
          initialChapter: chapterId,
          initialChapterTitle: title,
        ),
      ),
    );
  }

  void _handleReminderTap(ReminderPayload payload) {
    if (!mounted) return;
    if (payload.type != ReminderPayload.dueReminderType) return;
    // A pushed route (Focus, OMR, Practice) sits above the shell: pop back
    // to it first, or the tab switch is invisible.
    Navigator.of(context).popUntil((route) => route.isFirst);
    _select(_reviewIndex);
  }

  bool _isAdSurface(int index) =>
      index == _dashboardIndex || index == _vaultIndex;

  void _select(int index) {
    if (index == _index) return;
    // Ads gather their UMP consent themselves (StudyAdBanner), after the
    // gates that decide whether an ad can load at all - warming it from the
    // shell ran the UMP flow even when monetization is disabled and left a
    // pending timeout in tests (round 33 panel).
    setState(() => _index = index);
  }

  /// One screen per tab. Called lazily by [_KeepAliveTabs] and cached by it,
  /// so building a screen here never happens for a tab never visited.
  Widget _screenFor(int index) {
    final container = widget.container;
    return switch (index) {
      _dashboardIndex => DashboardScreen(
        // A profile replacement rebuilds the dashboard too: it reads the
        // exam profile once in initState, and a stale copy would re-save the
        // old track/date/goal over the imported settings on the next edit
        // (r105 panel).
        key: ValueKey('dashboard-profile-$_profileGeneration'),
        cards: container.cards,
        progress: container.progress,
        reviews: container.reviews,
        attempts: container.attempts,
        settings: container.settings,
        questions: container.questions,
        blocker: container.blocker,
        onStartReview: () => _select(_reviewIndex),
        onAddMistake: () {
          _select(_vaultIndex);
          // The Vault may not be built yet (lazy keep-alive tabs): open the
          // sheet after the frame that mounts it (round 35 panel).
          WidgetsBinding.instance.addPostFrameCallback((_) {
            _vaultKey.currentState?.openAddMenu();
          });
        },
        onOpenSyllabus: () => _select(_syllabusIndex),
      ),
      _vaultIndex => VaultListScreen(
        key: _vaultKey,
        cards: container.cards,
        settings: container.settings,
        captureFlow: (context, {bool galleryOnly = false}) => showCaptureFlow(
          context,
          cameraMemory: CameraPermissionMemory(container.settings),
          galleryOnly: galleryOnly,
        ),
      ),
      _reviewIndex => ReviewScreen(
        // A profile replacement rebuilds the sitting (see
        // _profileGeneration): its graded sets belong to the old rows.
        key: ValueKey('review-profile-$_profileGeneration'),
        cards: container.cards,
        reviews: container.reviews,
        settings: container.settings,
        masteryLoader: container.questions.masteryByTopic,
      ),
      _settingsIndex => SettingsScreen(
        purchaseService: container.purchaseService,
        storageStatus: widget.storageStatus,
        backupActions: container.backupActions,
        reminderScheduler: container.reminders,
        settingsRepository: container.settings,
        themeMode: widget.themeMode,
        onThemeModeChanged: widget.onThemeModeChanged,
        // The imported profile replaces every row: renew the reminder
        // schedule from it so the old profile's notifications stop
        // (round 34 panel). Disabling first drops every pending id, then the
        // startup renewal re-schedules only what the imported settings ask
        // for - checkOnly, never a prompt.
        onImported: () async {
          // Two steps, two guards: a failing disable used to skip the
          // renewal, so the imported schedule was never applied (r106
          // critic). Reminders are optional; a plugin failure must not fail
          // the import, which already succeeded.
          try {
            await container.reminders.disable();
          } catch (_) {}
          try {
            await container.initializeReminders();
          } catch (_) {}
          // A quarantined database copy is kept: startup promises the
          // unopenable database was moved aside, not deleted, and it can
          // be the only copy of data newer than the backup just imported
          // (r105 panel). Only the explicit erase-all clears it.
          // The blocker's package list and unlock expiry live outside the
          // database: an import replaces all study data, so a stale block
          // must not survive it - stop it and clear the list, like erase
          // does (r94 panel).
          try {
            await container.blocker.clearBlockerData();
          } catch (_) {
            // No blocker on this platform: nothing to clear.
          }
          _renewProfileTabs();
          await widget.onProfileImported?.call();
        },
        // Cancel scheduled notifications and stop/wash the blocker first
        // (both outlive the rows), then wipe content; the entitlement anchor
        // survives by design (it is the install's grandfather record).
        onEraseAll: () async {
          // Best effort per platform step, then the wipe ALWAYS runs: the
          // blocker channel exists only on Android, and an unguarded call
          // aborted the whole erase on every other platform (round 23 panel).
          // Whatever could not be cleared is reported instead of a flat
          // success message (round 30 panel).
          final leftovers = <String>[];
          try {
            await container.reminders.disable();
          } catch (_) {
            leftovers.add('scheduled reminders could not be cancelled');
          }
          try {
            await container.blocker.clearBlockerData();
          } catch (_) {
            // No blocker on this platform (or a stale service): only a
            // leftover on Android, where the channel should exist.
            if (!kIsWeb && defaultTargetPlatform == TargetPlatform.android) {
              leftovers.add('focus-block settings could not be cleared');
            }
          }
          final walWarning = await eraseAllUserData(
            container.db,
            // A leftover copy is the old profile: report it rather than
            // claim a complete wipe (the erase warning branch needs a throw).
            clearQuarantine: () async {
              if (await clearQuarantinedDatabases() > 0) {
                throw StateError('quarantined copies remain');
              }
            },
          );
          // The WAL can keep pre-delete frames when a reader held it open:
          // do not claim a complete wipe then.
          if (walWarning != null) leftovers.add(walWarning);
          // The SDK keeps its own consent record outside the database; the
          // dialog promises every setting is removed (round 35 panel). The
          // wipe already succeeded: a consent failure is a leftover to
          // report, not an erase failure.
          if (!await resetAdsConsent()) {
            leftovers.add('the ad consent record could not be cleared');
          }
          // The appearance choice was a settings row too: re-read it so the
          // Appearance control stops showing (and cannot write back) a value
          // that no longer exists (r93 panel). The callback falls back to
          // ThemeMode.system when the row is gone.
          _renewProfileTabs();
          await widget.onProfileImported?.call();
          return leftovers.isEmpty ? null : leftovers.join(' and ');
        },
      ),
      _ => SyllabusScreen(
        progress: container.progress,
        settings: container.settings,
        onPracticeChapter: _openChapterPractice,
      ),
    };
  }

  @override
  Widget build(BuildContext context) {
    // The web preview has no backup export, so a warning that the browser
    // may clear this data is never dismissible (R1-5, r103 panel: the
    // Dismiss branch was unreachable - a durable backend does not warn at
    // all - and a dead button is worse than none). Once export exists,
    // best-effort backends can become dismissible again.
    final showStorageWarning = widget.storageStatus.needsExportPrompt;

    // G2: tab content still animates between destinations, but each tab is
    // built once and kept mounted: the previous AnimatedSwitcher disposed the
    // outgoing tab's State, losing a review sitting, Vault search text and
    // scroll offsets on every switch (round 34 panel).
    final animatedContent = _KeepAliveTabs(
      index: _index,
      count: _tabCount,
      generator: _profileGeneration,
      builder: _screenFor,
    );

    final content = KeyedSubtree(
      key: _contentKey,
      child: Column(
        children: [
          if (showStorageWarning)
            _StorageWarningBanner(
              status: widget.storageStatus,
              onOpenSettings: () => _select(_settingsIndex),
            ),
          Expanded(
            child: Column(
              children: [
                Expanded(child: animatedContent),
                // One banner, mounted for the shell's lifetime: only its
                // visibility flips. Removing it on non-ad tabs disposed the
                // State and discarded the loaded ad, re-initialising the SDK
                // on every return (round 37 panel); building it above the
                // keep-alive stack also rebuilt every tab's State on an
                // ad/non-ad switch (round 36 panel).
                // The wide layout has no bottom navigation bar to absorb the
                // gesture inset, so the banner pads itself there (r95 panel).
                SafeArea(
                  top: false,
                  child: StudyAdBanner(
                    visible: _isAdSurface(_index),
                    debugConsent: widget.debugAdsConsent,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
    // A tablet or a desktop window is not a stretched phone: above this
    // width the destinations move to a side rail and the content keeps its
    // reading width instead of spanning 1280 px.
    final wide = MediaQuery.sizeOf(context).width >= 720;

    return Scaffold(
      // Home-surface banner only. StudyAdBanner renders nothing off Android
      // or without consent, and never overlays content.
      body: wide
          ? Row(
              children: [
                NavigationRail(
                  key: const ValueKey('shell-rail'),
                  selectedIndex: _index,
                  onDestinationSelected: _select,
                  labelType: NavigationRailLabelType.all,
                  destinations: [
                    for (final tab in _destinations)
                      NavigationRailDestination(
                        icon: Icon(tab.icon),
                        selectedIcon: Icon(tab.selectedIcon),
                        label: Text(tab.label),
                      ),
                  ],
                ),
                const VerticalDivider(width: 2, thickness: 2),
                Expanded(
                  child: Center(
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(maxWidth: 840),
                      child: content,
                    ),
                  ),
                ),
              ],
            )
          : content,
      // The bar is the most elevated surface but has the weakest fill
      // boundary: #F4F1F9 is 1.45:1 on the light page (1.08 on a sheet) and in
      // dark it is the page itself (1.00). The fill cannot carry the edge in
      // light: even pure white is only 1.62 against the #CEC9D9 page, so 3:1
      // is impossible without inverting the bar (dark fill, light labels).
      // NavigationBarThemeData has no border field, so the shell paints the
      // top rule on the divider token (#676474 light / #898A92 dark): 3.94
      // light page / 5.15 light bar / 5.58 dark page. Rounds 32-34 shipped it
      // at 1 px; a critic still read the 1.31 fill as the boundary, and every
      // other boundary in this theme is 2 px (card, chip, button, input)
      // because a 1 px row can split at a fractional offset. 2 px keeps the
      // same token and contrast, doubles the painted edge and matches the
      // boundary family; the bar stays 80 px, so the shell footer is 82.
      bottomNavigationBar: wide
          ? null
          : Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                const Divider(height: 2, thickness: 2),
                NavigationBar(
                  selectedIndex: _index,
                  onDestinationSelected: _select,
                  destinations: [
                    for (final tab in _destinations)
                      NavigationDestination(
                        icon: Icon(tab.icon),
                        selectedIcon: Icon(tab.selectedIcon),
                        label: tab.label,
                      ),
                  ],
                ),
              ],
            ),
    );
  }
}

/// Launch banner for unsafe or non-durable web storage (FEATURE_SET §5.2).
///
/// It states the Drift backend and the browser's persistence answer. The web
/// preview has no backup export, so it points at Settings for the storage
/// details instead of promising an export it cannot perform, and it never
/// claims persistence that the browser did not grant.
class _StorageWarningBanner extends StatelessWidget {
  const _StorageWarningBanner({
    required this.status,
    required this.onOpenSettings,
  });

  final WebStorageStatus status;
  final VoidCallback onOpenSettings;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return Material(
      color: scheme.errorContainer,
      child: SafeArea(
        bottom: false,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 8, 8, 4),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Icon(
                Icons.warning_amber_outlined,
                color: scheme.onErrorContainer,
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      status.bannerTitle,
                      style: theme.textTheme.titleSmall?.copyWith(
                        color: scheme.onErrorContainer,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      status.bannerBody,
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: scheme.onErrorContainer,
                      ),
                    ),
                    const SizedBox(height: 4),
                    Text(
                      'Storage: ${status.backendLabel} · '
                      'persistent: ${status.persistenceLabel}',
                      style: theme.textTheme.labelSmall?.copyWith(
                        color: scheme.onErrorContainer,
                      ),
                    ),
                    if (status.missingFeatures.isNotEmpty)
                      // Collected from Drift but never shown: the student
                      // (and a support report) needs to know the browser
                      // lacks the pieces the app relies on (round 35 panel).
                      Text(
                        'Missing browser support: '
                        '${status.missingFeatures.join(', ')}',
                        style: theme.textTheme.labelSmall?.copyWith(
                          color: scheme.onErrorContainer,
                        ),
                      ),
                    Wrap(
                      spacing: 8,
                      children: [
                        TextButton(
                          onPressed: onOpenSettings,
                          // The banner is the error container, and the dark
                          // text-button ink is #DCE1FF: 1.31:1 on #FFB4AB.
                          // Route both actions to the container's own
                          // on-colour (7.72 dark / 7.24 light).
                          style: TextButton.styleFrom(
                            foregroundColor: scheme.onErrorContainer,
                          ),
                          child: const Text('Storage settings'),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Lazily-built keep-alive tab stack with a fade-through transition.
///
/// A tab is built on its first visit and then kept mounted ([IndexedStack]),
/// so its State - review position, search text, scroll offsets - survives a
/// switch. The incoming tab fades in with the shared swap tokens; the
/// outgoing one disappears immediately (a true cross-fade needs both visible,
/// and keeping both alive is exactly what duplicated the state). Reduce
/// motion collapses the fade to [MotionTokens.reduced].
class _KeepAliveTabs extends StatefulWidget {
  const _KeepAliveTabs({
    required this.index,
    required this.count,
    required this.generator,
    required this.builder,
  });

  final int index;
  final int count;

  /// Bumped when the student's profile rows are replaced (import/erase):
  /// cached tab widgets then rebuild so keyed screens pick the new rows up.
  final int generator;
  final Widget Function(int index) builder;

  @override
  State<_KeepAliveTabs> createState() => _KeepAliveTabsState();
}

class _KeepAliveTabsState extends State<_KeepAliveTabs>
    with SingleTickerProviderStateMixin {
  late final AnimationController _fade = AnimationController(
    vsync: this,
    duration: MotionTokens.swapIn,
    value: 1,
  );
  final Set<int> _built = <int>{};

  /// One built widget per visited tab. IndexedStack keeps every visited tab
  /// mounted, and rebuilding them all on every shell setState (a tab switch
  /// or an ad-surface flip) rebuilt and laid out every hidden screen too
  /// (r105 panel). Element reconciliation still keeps each tab's state:
  /// clearing the cache only rebuilds widgets, it never resets state.
  final Map<int, Widget> _cache = <int, Widget>{};

  @override
  void didUpdateWidget(_KeepAliveTabs oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.generator != widget.generator) _cache.clear();
    if (oldWidget.index != widget.index) {
      _fade.duration = MotionTokens.durationOf(context, MotionTokens.swapIn);
      _fade.forward(from: 0);
    }
  }

  @override
  void dispose() {
    _fade.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    _built.add(widget.index);
    return FadeTransition(
      key: const ValueKey('shell-content-fade'),
      opacity: CurvedAnimation(parent: _fade, curve: MotionTokens.swapInCurve),
      child: IndexedStack(
        index: widget.index,
        children: [
          for (var i = 0; i < widget.count; i++)
            if (!_built.contains(i))
              const SizedBox.shrink()
            else
              // A hidden tab keeps its state but must not keep ticking or
              // listening: TickerMode stops animations, TabVisibility lets
              // the screen pause its own timers and stream subscriptions.
              TickerMode(
                enabled: i == widget.index,
                child: TabVisibility(
                  visible: i == widget.index,
                  child: _cache.putIfAbsent(i, () => widget.builder(i)),
                ),
              ),
        ],
      ),
    );
  }
}
