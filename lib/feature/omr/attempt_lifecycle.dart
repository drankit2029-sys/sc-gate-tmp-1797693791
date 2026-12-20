/// The attempt's pause/resume rule, shared by the OMR and JEE shells.
///
/// The wall clock keeps running while the app is backgrounded: the ticker is
/// paused there (battery) and an expiry is acted on immediately on resume
/// instead of at the next tick (r94 panel). The two shells had near-verbatim
/// copies of this handler (r95 panel), so a fix to one had to be repeated.
library;

import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../common/omr_timer.dart';

/// Mix into a shell State AFTER [WidgetsBindingObserver] so this handler wins.
///
/// The observer is part of the `on` clause because that is where
/// [didChangeAppLifecycleState] is declared - without it the override has no
/// member to override.
mixin AttemptLifecycle<T extends StatefulWidget>
    on State<T>, WidgetsBindingObserver {
  /// The sitting's clock.
  OmrTimer get attemptTimer;

  /// Whether an attempt is on screen (the timer exists only then).
  bool get attemptRunning;

  /// Restarts the one-second repaint (and any shell-specific timers).
  void restartAttemptTicker();

  /// Cancels the repaint timers on the way to the background.
  void pauseAttemptTicker();

  /// Grades and archives the sitting.
  Future<void> finishAttempt();

  /// Whether the stored-draft prompt is open (expiry is deferred then).
  bool get attemptResumePending => false;

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (!attemptRunning) return;
    if (state == AppLifecycleState.resumed) {
      if (attemptResumePending) {
        // The stored answers are not applied yet; the ticker finishes the
        // sitting on its next tick once the prompt closes (r98 panel).
        restartAttemptTicker();
        return;
      }
      if (attemptTimer.isExpired) {
        unawaited(finishAttempt());
      } else {
        restartAttemptTicker();
      }
    } else if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.hidden) {
      pauseAttemptTicker();
    }
  }
}
