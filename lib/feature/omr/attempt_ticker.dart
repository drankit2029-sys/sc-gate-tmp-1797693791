/// The one-second repaint ticker shared by the attempt shells.
///
/// The first slice of the attempt controller (r99/r100 panel: the NEET and
/// JEE shells carry near-identical lifecycle members): the shell owns the
/// countdown timer - its window and question rules differ - while this owns
/// the ticker and its notifier. The timer is read through a callback, so a
/// replaced timer (resume, reattempt) needs no re-wiring.
library;

import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../common/omr_timer.dart';

class AttemptTicker {
  AttemptTicker({
    required this.readTimer,
    required this.interval,
    required this.canExpire,
    required this.onExpired,
  });

  /// The repaint interval; [Duration.zero] runs no ticker (untimed papers,
  /// widget tests with a frozen clock).
  final Duration interval;

  /// Bumped once per tick; the timer band listens to it.
  final ValueNotifier<int> tick = ValueNotifier<int>(0);

  /// The shell's countdown timer; read per tick so a replaced one (resume,
  /// reattempt) needs no re-wiring.
  final OmrTimer Function() readTimer;
  final bool Function() canExpire;
  final VoidCallback onExpired;
  Timer? _ticker;

  /// Starts (or restarts) ticking.
  ///
  /// The expiry check runs here, not in the shell: an expired timer submits
  /// once, and only while the shell says a submit is possible (mounted, no
  /// result, no resume prompt open).
  void start() {
    _ticker?.cancel();
    if (interval <= Duration.zero) return;
    _ticker = Timer.periodic(interval, (_) {
      if (!canExpire()) return;
      if (readTimer().isExpired) {
        onExpired();
        return;
      }
      tick.value++;
    });
  }

  void stop() {
    _ticker?.cancel();
    _ticker = null;
  }

  void dispose() {
    stop();
    tick.dispose();
  }
}
