// The shared pause/resume rule for attempts.
//
// The r94 fix (act on an expiry immediately on resume instead of at the next
// tick) lived in two near-verbatim copies before the mixin; this pins the
// mixin itself, so a regression cannot hide behind the shells.

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:study_companion/feature/common/omr_timer.dart';
import 'package:study_companion/feature/omr/attempt_lifecycle.dart';

class _Harness extends StatefulWidget {
  const _Harness({super.key, required this.timer});

  final OmrTimer timer;

  @override
  State<_Harness> createState() => _HarnessState();
}

class _HarnessState extends State<_Harness>
    with WidgetsBindingObserver, AttemptLifecycle<_Harness> {
  int restarts = 0;
  int pauses = 0;
  int finishes = 0;
  bool resumePending = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  OmrTimer get attemptTimer => widget.timer;

  @override
  bool get attemptRunning => true;

  @override
  bool get attemptResumePending => resumePending;

  @override
  void restartAttemptTicker() => restarts++;

  @override
  void pauseAttemptTicker() => pauses++;

  @override
  Future<void> finishAttempt() async => finishes++;

  @override
  Widget build(BuildContext context) => const SizedBox.shrink();
}

void main() {
  late DateTime now;
  late OmrTimer timer;
  late GlobalKey<_HarnessState> key;

  setUp(() {
    now = DateTime(2026, 1, 1, 9);
    timer = OmrTimer(
      answeringDuration: const Duration(minutes: 10),
      clock: () => now,
    )..start();
    key = GlobalKey<_HarnessState>();
  });

  Future<void> pumpHarness(WidgetTester tester) async {
    await tester.pumpWidget(
      MaterialApp(
        home: _Harness(key: key, timer: timer),
      ),
    );
  }

  void send(AppLifecycleState state) {
    TestWidgetsFlutterBinding.instance.handleAppLifecycleStateChanged(state);
  }

  testWidgets('going to the background pauses the ticker', (tester) async {
    await pumpHarness(tester);
    send(AppLifecycleState.paused);
    await tester.pump();
    expect(key.currentState!.pauses, 1);
    expect(key.currentState!.restarts, 0);
    expect(key.currentState!.finishes, 0);
  });

  testWidgets('resuming an unexpired attempt restarts the ticker', (
    tester,
  ) async {
    await pumpHarness(tester);
    send(AppLifecycleState.paused);
    now = now.add(const Duration(minutes: 2));
    send(AppLifecycleState.resumed);
    await tester.pump();
    expect(key.currentState!.restarts, 1);
    expect(key.currentState!.finishes, 0);
  });

  testWidgets('expiry waits while the resume prompt is open', (tester) async {
    await pumpHarness(tester);
    send(AppLifecycleState.paused);
    now = now.add(const Duration(minutes: 11));
    // The stored answers are not applied yet: finishing now would archive
    // an empty attempt and delete the draft (r98 panel).
    key.currentState!.resumePending = true;
    send(AppLifecycleState.resumed);
    await tester.pump();
    expect(key.currentState!.finishes, 0);
    expect(key.currentState!.restarts, 1);
    key.currentState!.resumePending = false;
  });

  testWidgets('resuming an expired attempt finishes it at once', (
    tester,
  ) async {
    await pumpHarness(tester);
    send(AppLifecycleState.paused);
    // Expired while backgrounded: the wall clock kept running.
    now = now.add(const Duration(minutes: 11));
    send(AppLifecycleState.resumed);
    await tester.pump();
    expect(key.currentState!.finishes, 1);
    expect(key.currentState!.restarts, 0);
  });
}
