// Contract tests for the reminder notification gateway.
//
// The scheduler tests use a fake notifier, so the real plugin calls (initialize,
// zonedSchedule, cancelAllPendingNotifications, pendingNotificationRequests,
// openAppNotificationSettings) were never exercised (r97 panel). A plugin
// subclass stands in here - methods are virtual, and the gateway only calls
// the documented API.

import 'package:flutter/foundation.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:study_companion/feature/reminders/flutter_local_notifications_gateway.dart';
import 'package:study_companion/feature/reminders/reminder_scheduler.dart';
import 'package:timezone/timezone.dart' show TZDateTime;

/// Records the calls the gateway makes and lets a test answer them.
///
/// `implements` (not `extends`): the plugin's public constructor is a
/// factory, so it cannot be a superclass. noSuchMethod covers the members
/// the gateway never calls.
class _FakePlugin implements FlutterLocalNotificationsPlugin {
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);

  // The generic type argument is invisible to noSuchMethod: override it.
  @override
  T? resolvePlatformSpecificImplementation<
    T extends FlutterLocalNotificationsPlatform
  >() => null;

  final List<String> calls = <String>[];
  final List<Map<String, Object?>> schedules = <Map<String, Object?>>[];
  List<PendingNotificationRequest> pending = <PendingNotificationRequest>[];
  bool? settingsOpened;
  DidReceiveNotificationResponseCallback? onResponse;

  @override
  Future<bool?> initialize({
    required InitializationSettings settings,
    DidReceiveNotificationResponseCallback? onDidReceiveNotificationResponse,
    DidReceiveBackgroundNotificationResponseCallback?
    onDidReceiveBackgroundNotificationResponse,
  }) async {
    calls.add('initialize');
    onResponse = onDidReceiveNotificationResponse;
    return true;
  }

  @override
  Future<void> zonedSchedule({
    required int id,
    required TZDateTime scheduledDate,
    required NotificationDetails notificationDetails,
    required AndroidScheduleMode androidScheduleMode,
    String? title,
    String? body,
    String? payload,
    DateTimeComponents? matchDateTimeComponents,
  }) async {
    calls.add('zonedSchedule');
    schedules.add(<String, Object?>{
      'id': id,
      'at': scheduledDate,
      'mode': androidScheduleMode,
      'title': title,
      'body': body,
      'payload': payload,
      'repeat': matchDateTimeComponents,
    });
  }

  @override
  Future<void> cancelAllPendingNotifications() async {
    calls.add('cancelAllPending');
  }

  @override
  Future<List<PendingNotificationRequest>> pendingNotificationRequests() async {
    calls.add('pending');
    return pending;
  }

  @override
  Future<bool?> openAppNotificationSettings() async {
    calls.add('openSettings');
    return settingsOpened;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late _FakePlugin plugin;

  FlutterLocalNotificationsReminderNotifier notifier({
    TargetPlatform platform = TargetPlatform.android,
    ReminderTapHandler? onTap,
  }) => FlutterLocalNotificationsReminderNotifier(
    plugin: plugin,
    onTap: onTap,
    debugPlatform: platform,
  );

  setUp(() => plugin = _FakePlugin());

  test('a schedule reaches the plugin with the paper details', () async {
    final at = DateTime(2026, 1, 2, 20, 30);
    await notifier().schedule(
      id: 7,
      scheduledAt: at,
      title: 'Due today',
      body: '12 cards are due.',
      payload: 'due:12',
      precision: ReminderPrecision.approximate,
      repeatDaily: true,
    );

    expect(plugin.calls.where((c) => c == 'initialize'), hasLength(1));
    final call = plugin.schedules.single;
    expect(call['id'], 7);
    // The instant is preserved whatever zone was resolved for the device.
    expect(
      (call['at']! as TZDateTime).millisecondsSinceEpoch,
      at.millisecondsSinceEpoch,
    );
    expect(call['title'], 'Due today');
    expect(call['body'], '12 cards are due.');
    expect(call['payload'], 'due:12');
    // Inexact on Android whatever the caller asks (no exact-alarm
    // permission is declared), and a daily reminder repeats by time.
    expect(call['mode'], AndroidScheduleMode.inexactAllowWhileIdle);
    expect(call['repeat'], DateTimeComponents.time);
  });

  test('a one-off reminder does not repeat', () async {
    await notifier().schedule(
      id: 1,
      scheduledAt: DateTime(2026, 1, 2, 8),
      title: 't',
      body: 'b',
      payload: '',
      precision: ReminderPrecision.approximate,
      repeatDaily: false,
    );
    expect(plugin.schedules.single['repeat'], isNull);
  });

  test(
    'cancelAll clears pending only, never the blocker notification',
    () async {
      await notifier().cancelAll();
      expect(plugin.calls, contains('cancelAllPending'));
    },
  );

  test('pendingCount is the plugin pending count', () async {
    plugin.pending = <PendingNotificationRequest>[
      const PendingNotificationRequest(1, 't', 'b', 'p'),
      const PendingNotificationRequest(2, 't', 'b', 'p'),
    ];
    expect(await notifier().pendingCount(), 2);
  });

  test('opening settings reports the plugin answer', () async {
    plugin.settingsOpened = true;
    expect(await notifier().openNotificationSettings(), isTrue);
    plugin.settingsOpened = null;
    expect(await notifier().openNotificationSettings(), isFalse);
  });

  test('an unsupported platform never touches the plugin', () async {
    final desktop = notifier(platform: TargetPlatform.linux);
    expect(desktop.platform, ReminderPlatform.unsupported);
    await desktop.schedule(
      id: 1,
      scheduledAt: DateTime(2026, 1, 2),
      title: 't',
      body: 'b',
      payload: '',
      precision: ReminderPrecision.approximate,
      repeatDaily: false,
    );
    await desktop.cancelAll();
    expect(await desktop.pendingCount(), 0);
    expect(plugin.calls, isEmpty);
  });

  test('a tapped notification decodes its payload', () async {
    final tapped = <ReminderPayload>[];
    final gateway = notifier(onTap: tapped.add);
    // initialize registers the response callback with the plugin.
    await gateway.pendingCount();
    final payload = const ReminderPayload.dueReminder(3).encode();
    plugin.onResponse!(
      NotificationResponse(
        notificationResponseType: NotificationResponseType.selectedNotification,
        payload: payload,
      ),
    );
    expect(tapped, hasLength(1));
    expect(tapped.single.dueCount, 3);
  });
}
