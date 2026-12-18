import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:docs_grid/features/reminders/data/reminder_notifications.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test('snooze IDs are stable and independent from recurring reminder IDs', () {
    final reminderId = 'reminder-123';
    final baseId = ReminderNotifications.stableNotificationId(reminderId);
    final snoozeId = ReminderNotifications.stableSnoozeNotificationId(reminderId);
    expect(snoozeId, isNot(baseId));
    expect(snoozeId, ReminderNotifications.stableSnoozeNotificationId(reminderId));
  });

  group('ReminderNotifications.nextScheduledOccurrence', () {
    test('keeps a future one-time reminder unchanged', () {
      final at = DateTime(2026, 12, 10, 9);
      expect(ReminderNotifications.nextScheduledOccurrence(
        at: at, now: DateTime(2026, 12, 1),
      ), at);
    });

    test('advances an expired daily reminder to the next day', () {
      final next = ReminderNotifications.nextScheduledOccurrence(
        at: DateTime(2026, 10, 1, 9), now: DateTime(2026, 11, 8, 10), recurrence: 'daily',
      );
      expect(next, DateTime(2026, 11, 9, 9));
    });

    test('advances an expired weekly reminder to the next matching weekday', () {
      final next = ReminderNotifications.nextScheduledOccurrence(
        at: DateTime(2026, 10, 2, 9), now: DateTime(2026, 11, 8, 10), recurrence: 'weekly',
      );
      expect(next, DateTime(2026, 11, 13, 9));
    });

    test('advances monthly reminders while retaining the selected day', () {
      final next = ReminderNotifications.nextScheduledOccurrence(
        at: DateTime(2026, 10, 15, 9), now: DateTime(2026, 11, 20, 10), recurrence: 'monthly',
      );
      expect(next, DateTime(2026, 12, 15, 9));
    });

    test('skips months that do not contain a 29th, 30th or 31st', () {
      final next = ReminderNotifications.nextScheduledOccurrence(
        at: DateTime(2026, 1, 31, 9), now: DateTime(2026, 2, 1), recurrence: 'monthly',
      );
      expect(next, DateTime(2026, 3, 31, 9));
    });

    test('returns null for an expired one-time reminder', () {
      expect(ReminderNotifications.nextScheduledOccurrence(
        at: DateTime(2026, 10, 1), now: DateTime(2026, 11, 1),
      ), isNull);
    });
  });


  group('Native reminder scheduler contracts', () {
    const native = MethodChannel('dexterous.com/flutter/local_notifications');
    const settings = MethodChannel('docsgrid/notifications');
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    late ReminderNotifications service;
    late List<MethodCall> calls;
    late Map<int, Map<String, Object?>> pending;
    late List<bool> exactAnswers;
    bool notificationPermission = true;
    bool exactPermission = true;
    bool permissionRequest = false;
    bool rejectSchedule = false;
    bool rejectSettings = false;
    bool? sound = true;
    bool ios = false;
    String? launchPayload;
    bool launch = false;

    int count(String method) => calls.where((c) => c.method == method).length;
    List<Map> schedules() => calls.where((c) => c.method == 'zonedSchedule').map((c) => c.arguments as Map).toList();
    List<int> cancelled() => calls.where((c) => c.method == 'cancel').map((c) => c.arguments is Map ? (c.arguments as Map)['id'] as int : c.arguments as int).toList();
    String mode(Map request) => (request['platformSpecifics'] as Map)['scheduleMode'] as String;

    setUp(() {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      AndroidFlutterLocalNotificationsPlugin.registerWith();
      SharedPreferences.setMockInitialValues({});
      ReminderNotifications.takePendingDocumentId();
      ReminderNotifications.onDocumentNotificationTap = null;
      service = ReminderNotifications.forTesting();
      calls = [];
      pending = {};
      exactAnswers = [];
      notificationPermission = true;
      exactPermission = true;
      permissionRequest = false;
      rejectSchedule = false;
      rejectSettings = false;
      sound = true;
      ios = false;
      launchPayload = null;
      launch = false;
      messenger.setMockMethodCallHandler(native, (call) async {
        calls.add(call);
        switch (call.method) {
          case 'initialize':
            return true;
          case 'getNotificationAppLaunchDetails':
            return {'notificationLaunchedApp': launch,
              if (launch) 'notificationResponse': {'notificationId': 1,
                'notificationResponseType': 0, 'payload': launchPayload}};
          case 'canScheduleExactNotifications':
            return exactAnswers.isEmpty ? exactPermission : exactAnswers.removeAt(0);
          case 'requestExactAlarmsPermission':
            exactPermission = permissionRequest;
            return permissionRequest;
          case 'requestNotificationsPermission':
          case 'requestPermissions':
            return notificationPermission;
          case 'areNotificationsEnabled':
            return notificationPermission;
          case 'getNotificationChannels':
            return <Object?>[];
          case 'checkPermissions':
            return {'isEnabled': notificationPermission};
          case 'pendingNotificationRequests':
            return pending.values.toList();
          case 'cancel':
            final id = call.arguments is Map ? (call.arguments as Map)['id'] as int : call.arguments as int;
            pending.remove(id);
            return null;
          case 'zonedSchedule':
            final args = Map<String, Object?>.from(call.arguments as Map);
            if (rejectSchedule && (ios || mode(args) == 'exactAllowWhileIdle')) {
              throw PlatformException(code: 'SCHEDULE_DENIED');
            }
            final id = args['id'] as int;
            pending[id] = {'id': id, 'title': args['title'],
              'body': args['body'], 'payload': args['payload']};
            return null;
        }
        throw MissingPluginException(call.method);
      });
      messenger.setMockMethodCallHandler(settings, (call) async {
        calls.add(call);
        if (rejectSettings) throw PlatformException(code: 'DENIED');
        if (call.method == 'isReminderSoundEnabled') return sound;
        if (call.method == 'reminderSoundName') return 'Silent';
        if (call.method == 'openAppNotifications') return true;
        if (call.method == 'openSettings') return true;
        throw MissingPluginException(call.method);
      });
    });

    tearDown(() {
      messenger.setMockMethodCallHandler(native, null);
      messenger.setMockMethodCallHandler(settings, null);
      ReminderNotifications.onDocumentNotificationTap = null;
      ReminderNotifications.takePendingDocumentId();
      AndroidFlutterLocalNotificationsPlugin.registerWith();
      debugDefaultTargetPlatformOverride = null;
    });

    DateTime future() => DateTime.now().add(const Duration(days: 3));
    int id(String value) => ReminderNotifications.stableNotificationId(value);
    int snoozeId(String value) => ReminderNotifications.stableSnoozeNotificationId(value);

    test('Cold notification launch queues exactly one PDF identity and initializes once', () async {
      launch = true;
      launchPayload = 'policy-id';
      await service.initialize();
      await service.initialize();
      expect(count('initialize'), 1);
      expect(count('getNotificationAppLaunchDetails'), 1);
      expect(ReminderNotifications.takePendingDocumentId(), 'policy-id');
      expect(ReminderNotifications.takePendingDocumentId(), isNull);
      ReminderNotifications.queueDocumentTap('');
      expect(ReminderNotifications.takePendingDocumentId(), isNull);
    });

    for (final payload in [null, '', 'policy-live']) {
      test('Launch callback dispatches only a valid identity: $payload', () async {
        launch = true;
        launchPayload = payload;
        final opened = <String>[];
        ReminderNotifications.onDocumentNotificationTap = opened.add;
        await service.initialize();
        expect(opened, payload == null || payload.isEmpty ? <String>[] : [payload]);
        expect(ReminderNotifications.takePendingDocumentId(), isNull);
      });
    }

    test('Notification permissions and muted-sound settings never request exact alarms implicitly', () async {
      notificationPermission = false;
      expect(await service.requestPermission(), isFalse);
      expect(await service.areNotificationsEnabled(), isFalse);
      notificationPermission = true;
      expect(await service.areNotificationsEnabled(), isTrue);
      sound = false;
      expect(await service.isReminderSoundEnabled(), isFalse);
      await service.openNotificationSettings();
      rejectSettings = true;
      expect(await service.isReminderSoundEnabled(), isNull);
      await expectLater(service.openNotificationSettings(), throwsA(isA<PlatformException>()));
      expect(count('requestExactAlarmsPermission'), 0);
    });

    test('Precise timing follows platform permission and respects revocation', () async {
      exactPermission = false;
      expect(await service.preciseRemindersEnabled(), isFalse);
      expect(count('canScheduleExactNotifications'), 1);
      expect(await service.enablePreciseReminders(), isFalse);
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getBool(ReminderNotifications.precisePreferenceKey), isNot(true));
      permissionRequest = true;
      expect(await service.enablePreciseReminders(), isTrue);
      expect(await service.preciseRemindersEnabled(), isTrue);
      exactPermission = false;
      expect(await service.preciseRemindersEnabled(), isFalse);
      await service.disablePreciseReminders();
      expect(prefs.getBool(ReminderNotifications.precisePreferenceKey), isFalse);
      expect(count('requestExactAlarmsPermission'), 2);
    });

    test('Denied timing asks once, preserves ordinary alerts and system sound', () async {
      exactPermission = false;
      await service.offerPrecisionOnce();
      await service.offerPrecisionOnce();
      expect(count('requestExactAlarmsPermission'), 1);
      await service.schedule(id: 'policy', title: 'Renew', at: future());
      expect(mode(schedules().single), 'inexactAllowWhileIdle');
      expect(await service.soundName(), 'Silent');
      await service.openAppNotifications();
      expect(count('openAppNotifications'), 1);
    });

    test('Exact by default with access and no permission prompt', () async {
      await service.schedule(id: 'policy', title: 'Renew', at: future());
      expect(mode(schedules().single), 'exactAllowWhileIdle');
      expect(count('requestExactAlarmsPermission'), 0);
    });

    for (final recurrence in <String?>[null, 'daily', 'weekly', 'monthly']) {
      test('Real plugin schedules recurrence and stable payload in standard timing: $recurrence', () async {
        exactPermission = false;
        await service.schedule(id: 'policy', title: 'Renew policy', body: 'Check premium',
          at: future(), recurrence: recurrence, documentId: 'pdf-id');
        final request = schedules().single;
        expect(request['id'], id('policy'));
        expect(request['title'], 'Renew policy');
        expect(request['payload'], 'pdf-id');
        expect(request['matchDateTimeComponents'], switch (recurrence) {
          'daily' => DateTimeComponents.time.index,
          'weekly' => DateTimeComponents.dayOfWeekAndTime.index,
          'monthly' => DateTimeComponents.dayOfMonthAndTime.index,
          _ => null,
        });
        expect(mode(request), 'inexactAllowWhileIdle');
        expect((request['platformSpecifics'] as Map)['channelId'], 'docsgrid_reminders_v4');
        expect(await service.pendingAlertIds(), {id('policy')});
        expect(count('requestExactAlarmsPermission'), 0);
      });
    }

    test('Revocation between precision check and scheduling falls back to standard once', () async {
      SharedPreferences.setMockInitialValues({ReminderNotifications.precisePreferenceKey: true});
      exactAnswers = [true, false];
      rejectSchedule = true;
      await service.schedule(id: 'policy', title: 'Renew', at: future(), documentId: 'doc');
      expect(schedules().map(mode), ['exactAllowWhileIdle', 'inexactAllowWhileIdle']);
      expect(await service.pendingAlertIds(), {id('policy')});
      expect(count('requestExactAlarmsPermission'), 0);
    });

    test('Unrelated exact scheduling failure is not hidden by standard fallback', () async {
      SharedPreferences.setMockInitialValues({ReminderNotifications.precisePreferenceKey: true});
      exactPermission = true;
      rejectSchedule = true;
      await expectLater(service.schedule(id: 'policy', title: 'Renew', at: future()), throwsA(isA<PlatformException>()));
      expect(schedules().map(mode), ['exactAllowWhileIdle']);
      expect(await service.pendingAlertIds(), isEmpty);
    });

    test('Expired one-time and snoozed reminders cancel exact stable IDs', () async {
      await service.schedule(id: 'policy', title: 'Renew', at: future());
      await service.scheduleSnooze(id: 'policy', title: 'Renew', at: future());
      expect(await service.pendingAlertIds(), {id('policy'), snoozeId('policy')});
      await service.schedule(id: 'policy', title: 'Expired', at: DateTime.now().subtract(const Duration(days: 1)));
      expect(cancelled(), [id('policy'), snoozeId('policy')]);
      expect(await service.pendingAlertIds(), isEmpty);
      await service.scheduleSnooze(id: 'policy', title: 'Expired', at: DateTime.now().subtract(const Duration(days: 1)));
      expect(cancelled().last, snoozeId('policy'));
      expect(schedules(), hasLength(2));
    });

    Map<String, Object?> reminder(String key, {bool enabled = true, String status = 'scheduled',
      String? recurrence, DateTime? at, DateTime? snoozed}) => {
        'id': key, 'title': 'Reminder $key', 'note': 'Note $key', 'document_id': 'doc-$key',
        'enabled': enabled ? 1 : 0, 'status': status, 'recurrence_rule': recurrence,
        'remind_at_utc': (at ?? future()).toUtc().toIso8601String(),
        'snoozed_until': snoozed?.toUtc().toIso8601String(),
      };

    test('Reconciliation removes stale alerts and retains normal and snooze IDs only as required', () async {
      final old = DateTime.now().subtract(const Duration(days: 4));
      final rows = [
        reminder('active'),
        reminder('repeat', recurrence: 'weekly', at: old, snoozed: future()),
        reminder('snoozed', at: old, snoozed: future()),
        reminder('disabled', enabled: false),
        reminder('completed', status: 'completed'),
        reminder('cancelled', status: 'cancelled'),
        reminder('expired', at: old),
        reminder('old-snooze', recurrence: 'daily', at: old, snoozed: old),
      ];
      for (final key in ['disabled', 'completed', 'cancelled', 'expired', 'unknown', 'snoozed']) {
        pending[id(key)] = {'id': id(key)};
      }
      pending[snoozeId('old-snooze')] = {'id': snoozeId('old-snooze')};
      final before = rows.map((r) => Map<String, Object?>.from(r)).toList();
      await service.reconcile(rows);
      expect(await service.pendingAlertIds(), {id('active'), id('repeat'),
        snoozeId('repeat'), snoozeId('snoozed'), id('old-snooze')});
      expect(cancelled(), containsAll(['disabled', 'completed', 'cancelled', 'expired', 'unknown', 'snoozed'].map(id)));
      expect(cancelled(), contains(snoozeId('old-snooze')));
      expect(rows, before);
      expect(count('requestNotificationsPermission'), 0);
      expect(count('requestExactAlarmsPermission'), 0);
    });

    test('iOS notification permission and scheduling never request Android exact alarms', () async {
      ios = true;
      debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
      IOSFlutterLocalNotificationsPlugin.registerWith();
      notificationPermission = false;
      expect(await service.requestPermission(), isFalse);
      expect(await service.areNotificationsEnabled(), isFalse);
      expect(await service.enablePreciseReminders(), isFalse);
      notificationPermission = true;
      expect(await service.requestPermission(), isTrue);
      expect(await service.areNotificationsEnabled(), isTrue);
      await service.schedule(id: 'apple', title: 'Renew', at: future(), documentId: 'apple-pdf');
      expect(schedules().single['payload'], 'apple-pdf');
      expect(await service.pendingAlertIds(), {id('apple')});
      expect(count('canScheduleExactNotifications'), 0);
      expect(count('requestExactAlarmsPermission'), 0);
    });
  });

}
