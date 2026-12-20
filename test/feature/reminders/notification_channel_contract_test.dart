// The reminder gateway against the real plugin over its method channel.
//
// notification_gateway_test.dart fakes the plugin API, so a wrong assumption
// about how the plugin maps our calls to the platform channel could not be
// caught there. Here the real FlutterLocalNotificationsPlugin is registered
// for Android and the channel is mocked instead: the contract pinned is the
// one the OS will actually see (channel id, inexact schedule mode, pending-
// only cancel).

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:study_companion/feature/reminders/flutter_local_notifications_gateway.dart';
import 'package:study_companion/feature/reminders/reminder_scheduler.dart';
import 'package:timezone/timezone.dart' as tz;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('dexterous.com/flutter/local_notifications');

  late List<MethodCall> calls;

  setUp(() {
    calls = <MethodCall>[];
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    AndroidFlutterLocalNotificationsPlugin.registerWith();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
          calls.add(call);
          return switch (call.method) {
            'initialize' => true,
            'pendingNotificationRequests' => <Map<Object?, Object?>>[
              <Object?, Object?>{
                'id': 1,
                'title': 't',
                'body': 'b',
                'payload': 'p',
              },
            ],
            'getNotificationChannels' => <Map<Object?, Object?>>[],
            'areNotificationsEnabled' => true,
            'openAppNotificationSettings' => true,
            _ => null,
          };
        });
  });

  tearDown(() {
    debugDefaultTargetPlatformOverride = null;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, null);
  });

  FlutterLocalNotificationsReminderNotifier notifier() =>
      FlutterLocalNotificationsReminderNotifier(
        localLocation: tz.UTC,
        debugPlatform: TargetPlatform.android,
      );

  Map<Object?, Object?> argsOf(String method) =>
      calls.lastWhere((call) => call.method == method).arguments
          as Map<Object?, Object?>;

  test('a schedule reaches the OS channel with the reminder details', () async {
    final at = DateTime.now().add(const Duration(hours: 2));
    await notifier().schedule(
      id: 7,
      scheduledAt: at,
      title: 'Due today',
      body: '12 cards are due.',
      payload: 'due:12',
      precision: ReminderPrecision.approximate,
      repeatDaily: true,
    );

    // The channel is created on the real plugin path, with the id the
    // scheduler names.
    final channelArgs = argsOf('createNotificationChannel');
    expect(channelArgs['id'], ReminderScheduler.channelId);

    final schedule = argsOf('zonedSchedule');
    expect(schedule['id'], 7);
    expect(schedule['title'], 'Due today');
    expect(schedule['body'], '12 cards are due.');
    expect(schedule['payload'], 'due:12');
    // The two decisions the OS depends on: inexact (no exact-alarm
    // permission is declared) and time-based repetition.
    final specifics = schedule['platformSpecifics']! as Map<Object?, Object?>;
    expect(specifics['scheduleMode'], 'inexactAllowWhileIdle');
    expect(
      schedule['matchDateTimeComponents'],
      DateTimeComponents.time.index,
    );
  });

  test('initialize runs once for many schedules', () async {
    final n = notifier();
    for (var id = 1; id <= 3; id++) {
      await n.schedule(
        id: id,
        scheduledAt: DateTime.now().add(const Duration(hours: 2)),
        title: 't',
        body: 'b',
        payload: '',
        precision: ReminderPrecision.approximate,
        repeatDaily: false,
      );
    }
    expect(calls.where((call) => call.method == 'initialize'), hasLength(1));
    expect(calls.where((call) => call.method == 'zonedSchedule'), hasLength(3));
  });

  test('pendingCount reads the pending list over the channel', () async {
    expect(await notifier().pendingCount(), 1);
  });

  test('cancelAll clears pending only, never shown notifications', () async {
    await notifier().cancelAll();
    expect(
      calls.map((call) => call.method),
      contains('cancelAllPendingNotifications'),
    );
    expect(calls.map((call) => call.method), isNot(contains('cancelAll')));
  });

  test('opening settings reports the OS answer', () async {
    expect(await notifier().openNotificationSettings(), isTrue);
  });
}
