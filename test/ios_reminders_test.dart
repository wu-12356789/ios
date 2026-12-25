import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:forever/ios_reminders.dart';
import 'package:forever/models.dart';
import 'package:forever/reminders.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const notificationChannel = MethodChannel(
    'dexterous.com/flutter/local_notifications',
  );
  const timezoneChannel = MethodChannel('flutter_timezone');
  final calls = <MethodCall>[];
  final pending = <int, Map<String, dynamic>>{};
  bool? initializationResult;
  var authorized = true;
  var grantOnRequest = true;
  setUp(() {
    debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
    IOSFlutterLocalNotificationsPlugin.registerWith();
    calls.clear();
    pending.clear();
    // flutter_local_notifications 22.3.1 returns NO on iOS for deferred prompts.
    initializationResult = false;
    authorized = true;
    grantOnRequest = true;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(notificationChannel, (call) async {
          calls.add(call);
          if (call.method == 'zonedSchedule') {
            final args = call.arguments as Map;
            pending[args['id'] as int] = Map<String, dynamic>.from(args);
            return null;
          }
          if (call.method == 'requestPermissions') {
            authorized = grantOnRequest;
            return authorized;
          }
          return switch (call.method) {
            'initialize' => initializationResult,
            'openAppNotificationSettings' => true,
            'checkPermissions' => {
              'isEnabled': authorized,
              'isAlertEnabled': authorized,
              'isSoundEnabled': authorized,
            },
            'pendingNotificationRequests' => pending.values.toList(),
            _ => null,
          };
        });
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          timezoneChannel,
          (_) async => 'Asia/Shanghai',
        );
  });
  tearDown(() {
    debugDefaultTargetPlatformOverride = null;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(notificationChannel, null);
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(timezoneChannel, null);
  });

  test(
    'deferred iOS permission reaches the prompt and verifies all 36 reminders',
    () async {
      authorized = false;
      final now = DateTime.now();
      final coordinator = ReminderCoordinator(
        gateway: IosReminderGateway(),
        clock: () => now,
      );
      final tasks = List.generate(
        36,
        (i) => Task(
          id: 'task-$i',
          title: 'Task $i',
          reminders: [60],
          due: now.add(Duration(hours: i + 2)),
        ),
      );
      await coordinator.sync(tasks, []);
      expect(coordinator.planned, hasLength(36));
      expect(coordinator.error, isNull);
      expect(coordinator.permission, ReminderPermission.disabled);
      expect(calls.any((c) => c.method == 'requestPermissions'), isFalse);
      expect(pending, isEmpty);

      await coordinator.sync(tasks, [], requestPermission: true);
      expect(coordinator.error, isNull);
      expect(coordinator.permission, ReminderPermission.enabled);
      expect(coordinator.scheduledCount, 36);
      final request = calls.singleWhere(
        (c) => c.method == 'requestPermissions',
      );
      expect(request.arguments['alert'], true);
      expect(request.arguments['sound'], true);
      await coordinator.sync(tasks, []);
      expect(calls.where((c) => c.method == 'initialize'), hasLength(1));
      expect(calls.where((c) => c.method == 'zonedSchedule'), hasLength(36));
    },
  );

  test(
    'denying iOS permission keeps tasks without scheduling alerts',
    () async {
      authorized = false;
      grantOnRequest = false;
      final coordinator = ReminderCoordinator(gateway: IosReminderGateway());
      await coordinator.sync(
        [
          Task(
            id: 'one',
            title: 'Test',
            due: DateTime.now().add(const Duration(days: 2)),
          ),
        ],
        [],
        requestPermission: true,
      );
      expect(coordinator.error, isNull);
      expect(coordinator.permission, ReminderPermission.disabled);
      expect(coordinator.scheduledCount, 0);
      expect(coordinator.planned, isNotEmpty);
      expect(pending, isEmpty);
    },
  );

  test(
    'missing initialization result is retried instead of being cached',
    () async {
      initializationResult = null;
      final gateway = IosReminderGateway();
      await expectLater(gateway.initialize(), throwsStateError);
      initializationResult = true;
      await gateway.initialize();
      expect(calls.where((c) => c.method == 'initialize'), hasLength(2));
    },
  );

  test(
    'iOS adapter defers permission and schedules a one-shot request in device time zone',
    () async {
      final gateway = IosReminderGateway();
      await gateway.initialize();
      final init =
          calls.singleWhere((c) => c.method == 'initialize').arguments as Map;
      expect(init['requestAlertPermission'], false);
      expect(init['requestSoundPermission'], false);
      expect(calls.any((c) => c.method == 'requestPermissions'), false);
      expect(await gateway.permission(), ReminderPermission.enabled);
      final at = DateTime.now().toUtc().add(const Duration(hours: 2));
      final reminder = Reminder(
        key: 'test',
        title: '提交报告',
        body: '记得提交',
        at: at,
      );
      await gateway.schedule(42, reminder);
      final schedule =
          calls.singleWhere((c) => c.method == 'zonedSchedule').arguments
              as Map;
      expect(schedule['id'], 42);
      expect(schedule['timeZoneName'], 'Asia/Shanghai');
      expect(schedule['payload'], reminder.payload);
      expect(schedule.containsKey('matchDateTimeComponents'), false);
      expect((schedule['platformSpecifics'] as Map)['presentBadge'], false);
      await gateway.requestPermission();
      expect(calls.where((c) => c.method == 'requestPermissions').length, 1);
      await gateway.cancel(42);
      expect(calls.last.arguments, 42);
      await gateway.openSettings();
      expect(calls.last.method, 'openAppNotificationSettings');
    },
  );
}
