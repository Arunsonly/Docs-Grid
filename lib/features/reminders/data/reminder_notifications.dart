import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:shared_preferences/shared_preferences.dart';

import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:flutter_timezone/flutter_timezone.dart';
import 'package:timezone/data/latest.dart' as tzdata;
import 'package:timezone/timezone.dart' as tz;

/// Device-local notification scheduler. Reminder contents remain on-device.
class ReminderNotifications {
  ReminderNotifications._();
  @visibleForTesting
  ReminderNotifications.forTesting();
  static final ReminderNotifications instance = ReminderNotifications._();

  final FlutterLocalNotificationsPlugin _plugin = FlutterLocalNotificationsPlugin();
  static const MethodChannel _settingsChannel = MethodChannel('docsgrid/notifications');
  bool _ready = false;

  static void Function(String documentId)? onDocumentNotificationTap;
  static String? _pendingDocumentId;

  static void queueDocumentTap(String documentId) {
    if (documentId.isNotEmpty) _pendingDocumentId = documentId;
  }

  static String? takePendingDocumentId() {
    final value = _pendingDocumentId;
    _pendingDocumentId = null;
    return value;
  }

  static void _dispatchDocumentTap(String? payload) {
    if (payload == null || payload.isEmpty) return;
    final handler = onDocumentNotificationTap;
    if (handler == null) {
      _pendingDocumentId = payload;
    } else {
      handler(payload);
    }
  }

  Future<void> initialize() async {
    if (_ready) return;
    tzdata.initializeTimeZones();
    try {
      final deviceTimeZone = await FlutterTimezone.getLocalTimezone();
      // Android vendors may still report legacy IANA aliases.
      final reportedId = deviceTimeZone.identifier;
      final canonicalId = switch (reportedId) {
        'Asia/Calcutta' => 'Asia/Kolkata',
        'Asia/Katmandu' => 'Asia/Kathmandu',
        'Asia/Rangoon' => 'Asia/Yangon',
        _ => reportedId,
      };
      tz.setLocalLocation(tz.getLocation(canonicalId));
    } catch (_) {
      // Timezone plugins can fail on vendor ROMs. Keep reminder setup usable
      // rather than preventing the rest of the app from opening.
      tz.setLocalLocation(tz.UTC);
    }
    const settings = InitializationSettings(
      android: AndroidInitializationSettings('@mipmap/ic_launcher'),
      iOS: DarwinInitializationSettings(
        requestAlertPermission: false,
        requestBadgePermission: false,
        requestSoundPermission: false,
      ),
    );
    await _plugin.initialize(
      settings,
      onDidReceiveNotificationResponse: (response) {
        _dispatchDocumentTap(response.payload);
      },
    );
    _ready = true;
    final launchDetails = await _plugin.getNotificationAppLaunchDetails();
    if (launchDetails?.didNotificationLaunchApp == true) {
      _dispatchDocumentTap(launchDetails?.notificationResponse?.payload);
    }
  }

  static const precisePreferenceKey = 'docsgrid_precise_reminders_v1';

  /// Prefer precise timing when Android permits it. Never prompt from background jobs.
  Future<bool> preciseRemindersEnabled() async {
    final prefs = await SharedPreferences.getInstance();
    if (prefs.getBool(precisePreferenceKey) == false) return false;
    final android = _plugin.resolvePlatformSpecificImplementation<AndroidFlutterLocalNotificationsPlugin>();
    return await android?.canScheduleExactNotifications() == true;
  }

  Future<bool> enablePreciseReminders() async {
    await initialize();
    final android = _plugin.resolvePlatformSpecificImplementation<AndroidFlutterLocalNotificationsPlugin>();
    if (android == null) return false;
    final granted = await android.canScheduleExactNotifications() == true ||
        await android.requestExactAlarmsPermission() == true;
    if (!granted) return false;
    final prefs = await SharedPreferences.getInstance();
    return prefs.setBool(precisePreferenceKey, true);
  }

  Future<void> disablePreciseReminders() async {
    final prefs = await SharedPreferences.getInstance();
    if (!await prefs.setBool(precisePreferenceKey, false)) {
      throw StateError('Could not save reminder timing preference.');
    }
  }

  static AndroidScheduleMode scheduleModeFor(bool precise) => precise
      ? AndroidScheduleMode.exactAllowWhileIdle
      : AndroidScheduleMode.inexactAllowWhileIdle;

  Future<void> _withScheduleMode(
      Future<void> Function(AndroidScheduleMode mode) schedule) async {
    var precise = false;
    try { precise = await preciseRemindersEnabled(); } catch (_) {}
    try {
      await schedule(scheduleModeFor(precise));
    } on PlatformException catch (_) {
      // Access can be revoked between checking and scheduling. Fall back
      // only when the OS no longer permits precise timing.
      if (!precise || await preciseRemindersEnabled()) rethrow;
      await schedule(scheduleModeFor(false));
    }
  }

  Future<bool> requestPermission() async {
    await initialize();
    final android = _plugin.resolvePlatformSpecificImplementation<AndroidFlutterLocalNotificationsPlugin>();
    final androidGranted = await android?.requestNotificationsPermission() ?? true;
    final ios = _plugin.resolvePlatformSpecificImplementation<IOSFlutterLocalNotificationsPlugin>();
    final iosGranted = await ios?.requestPermissions(alert: true, badge: true, sound: true) ?? true;
    return androidGranted && iosGranted;
  }

  Future<bool> areNotificationsEnabled() async {
    await initialize();
    final android = _plugin.resolvePlatformSpecificImplementation<AndroidFlutterLocalNotificationsPlugin>();
    final androidEnabled = await android?.areNotificationsEnabled() ?? true;
    if (!androidEnabled) return false;
    final channels = await android?.getNotificationChannels();
    if (channels != null) {
      final reminderChannel = channels.where((channel) => channel.id == 'docsgrid_reminders_v4');
      if (reminderChannel.isNotEmpty && reminderChannel.first.importance == Importance.none) {
        return false;
      }
    }
    final ios = _plugin.resolvePlatformSpecificImplementation<IOSFlutterLocalNotificationsPlugin>();
    final permissions = await ios?.checkPermissions();
    return permissions?.isEnabled ?? true;
  }

  /// Android channel and device settings may still mute an otherwise enabled alert.
  Future<bool?> isReminderSoundEnabled() async {
    try { return await _settingsChannel.invokeMethod<bool>('isReminderSoundEnabled'); }
    catch (_) { return null; }
  }

  Future<void> offerPrecisionOnce() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      const asked = 'docsgrid_exact_prompt_v1';
      if (prefs.containsKey(precisePreferenceKey) || prefs.getBool(asked) == true ||
          !await areNotificationsEnabled() || await preciseRemindersEnabled()) {
        return;
      }
      await prefs.setBool(asked, true);
      await enablePreciseReminders();
    } catch (_) {
      // Lack of special access must never prevent saving a standard reminder.
    }
  }

  Future<String> soundName() async {
    try {
      return await _settingsChannel.invokeMethod<String>('reminderSoundName') ?? 'System settings';
    } catch (_) {
      return 'System settings';
    }
  }

  Future<void> openAppNotifications() async {
    await _settingsChannel.invokeMethod<bool>('openAppNotifications');
  }

  Future<void> openNotificationSettings() async {
    await _settingsChannel.invokeMethod<bool>('openSettings');
  }

  /// Stable across app launches; String.hashCode is not a persistence contract.
  static int stableNotificationId(String id) {
    var hash = 0x811c9dc5;
    for (final byte in utf8.encode(id)) {
      hash ^= byte;
      hash = (hash * 0x01000193) & 0xffffffff;
    }
    return hash & 0x7fffffff;
  }

  int _id(String id) => stableNotificationId(id);
  static int stableSnoozeNotificationId(String id) => stableNotificationId('$id:snooze');
  int _snoozeId(String id) => stableSnoozeNotificationId(id);

  /// Read the OS queue independently of the saved database records.
  /// A pending request does not prove delivery; a missing future request
  /// means the user should be warned and offered a reconciliation retry.
  Future<Set<int>> pendingAlertIds() async {
    await initialize();
    return (await _plugin.pendingNotificationRequests())
        .map((request) => request.id).toSet();
  }

  static bool missingFutureAlert({
    required String id,
    required bool enabled,
    required String status,
    required DateTime at,
    required DateTime now,
    required Set<int> pendingIds,
    String? recurrence,
    DateTime? snoozedUntil,
  }) {
    if (!enabled || status == 'completed' || status == 'cancelled') return false;
    final normalExpected = !(recurrence == null && snoozedUntil != null) &&
        nextScheduledOccurrence(at: at, now: now, recurrence: recurrence) != null;
    final snoozeExpected = snoozedUntil?.isAfter(now) == true;
    return (normalExpected && !pendingIds.contains(stableNotificationId(id))) ||
        (snoozeExpected && !pendingIds.contains(stableSnoozeNotificationId(id)));
  }

  /// Computes the next wall-clock occurrence without changing the stored
  /// original date. This keeps daily/weekly reminders alive after their first
  /// occurrence when the app is reopened or the device timezone changes.
  static DateTime? nextScheduledOccurrence({
    required DateTime at,
    required DateTime now,
    String? recurrence,
  }) {
    if (at.isAfter(now)) return at;
    if (recurrence == 'daily') {
      var next = DateTime(now.year, now.month, now.day, at.hour, at.minute, at.second);
      if (!next.isAfter(now)) {
        next = DateTime(now.year, now.month, now.day + 1, at.hour, at.minute, at.second);
      }
      return next;
    }
    if (recurrence == 'weekly') {
      final daysUntil = (at.weekday - now.weekday + 7) % 7;
      var next = DateTime(
        now.year, now.month, now.day + daysUntil,
        at.hour, at.minute, at.second,
      );
      if (!next.isAfter(now)) {
        next = DateTime(now.year, now.month, now.day + 7, at.hour, at.minute, at.second);
      }
      return next;
    }
    if (recurrence == 'monthly') {
      var year = now.year;
      var month = now.month;
      // Match the selected calendar day. Months without that day (for
      // example February for a 29th–31st reminder) are skipped rather than
      // silently changing the user's chosen date.
      while (true) {
        final lastDay = DateTime(year, month + 1, 0).day;
        if (at.day <= lastDay) {
          final candidate = DateTime(
            year, month, at.day, at.hour, at.minute, at.second,
          );
          if (candidate.isAfter(now)) return candidate;
        }
        month++;
        if (month > 12) {
          month = 1;
          year++;
        }
      }
    }
    return null;
  }

  /// Reconciles OS pending notifications with the SQLite source of truth.
  /// It never requests permission; denied notifications do not block the app.
  Future<void> reconcile(List<Map<String, Object?>> reminders) async {
    await initialize();
    final activeIds = <int>{};
    for (final row in reminders) {
      if ((row['enabled'] as int? ?? 0) != 1 ||
          row['status'] == 'completed' || row['status'] == 'cancelled') {
        continue;
      }
      final at = DateTime.parse(row['remind_at_utc'] as String).toLocal();
      final recurrence = row['recurrence_rule'] as String?;
      final snoozed = DateTime.tryParse(row['snoozed_until'] as String? ?? '');
      if (!(recurrence == null && snoozed != null) && nextScheduledOccurrence(
            at: at, now: DateTime.now(), recurrence: recurrence,
          ) != null) {
        activeIds.add(_id(row['id'] as String));
      }
      final snoozedUntil = row['snoozed_until'] as String?;
      if (snoozedUntil != null && DateTime.parse(snoozedUntil).isAfter(DateTime.now())) {
        activeIds.add(_snoozeId(row['id'] as String));
      }
    }
    final pending = await _plugin.pendingNotificationRequests();
    for (final request in pending) {
      if (!activeIds.contains(request.id)) {
        await _plugin.cancel(request.id);
      }
    }
    for (final row in reminders) {
      if ((row['enabled'] as int? ?? 0) != 1 ||
          row['status'] == 'completed' || row['status'] == 'cancelled') {
        continue;
      }
      try {
        final until = DateTime.tryParse(row['snoozed_until'] as String? ?? '');
        if (!(row['recurrence_rule'] == null && until != null)) {
          await schedule(
          id: row['id'] as String,
          title: row['title'] as String,
          body: row['note'] as String?,
          at: DateTime.parse(row['remind_at_utc'] as String).toLocal(),
          recurrence: row['recurrence_rule'] as String?,
          documentId: row['document_id'] as String?,
        );
        }
        final snoozedUntil = row['snoozed_until'] as String?;
        if (snoozedUntil != null) {
          final snoozeAt = DateTime.parse(snoozedUntil).toLocal();
          if (snoozeAt.isAfter(DateTime.now())) {
            await scheduleSnooze(
              id: row['id'] as String,
              title: row['title'] as String,
              body: row['note'] as String?,
              at: snoozeAt,
              documentId: row['document_id'] as String?,
            );
          } else {
            await _plugin.cancel(_snoozeId(row['id'] as String));
          }
        }
      } catch (_) {
        // Keep the database reminder even if the OS refuses this schedule.
      }
    }
  }

  Future<void> schedule({
    required String id,
    required String title,
    String? body,
    required DateTime at,
    String? recurrence,
    String? documentId,
  }) async {
    await initialize();
    final scheduledAt = nextScheduledOccurrence(
      at: at,
      now: DateTime.now(),
      recurrence: recurrence,
    );
    if (scheduledAt == null) {
      await cancel(id);
      return;
    }
    final match = recurrence == 'daily'
        ? DateTimeComponents.time
        : recurrence == 'weekly'
            ? DateTimeComponents.dayOfWeekAndTime
            : recurrence == 'monthly'
                ? DateTimeComponents.dayOfMonthAndTime
                : null;
    await _withScheduleMode((mode) => _plugin.zonedSchedule(
      _id(id),
      title,
      body,
      tz.TZDateTime.from(scheduledAt, tz.local),
      const NotificationDetails(
        android: AndroidNotificationDetails(
          // Versioned channel ID: Android does not allow changing sound
          // behaviour on an already-created notification channel.
          'docsgrid_reminders_v4',
          'Document reminders',
          channelDescription: 'Audible local reminders for your documents',
          importance: Importance.max,
          priority: Priority.high,
          playSound: true,
          enableVibration: true,
        ),
        iOS: DarwinNotificationDetails(
          presentAlert: true,
          presentBadge: true,
          presentSound: true,
        ),
      ),
      androidScheduleMode: mode,
      matchDateTimeComponents: match,
      payload: documentId,
    ));
  }

  Future<void> scheduleSnooze({
    required String id,
    required String title,
    String? body,
    required DateTime at,
    String? documentId,
  }) async {
    await initialize();
    if (!at.isAfter(DateTime.now())) {
      await _plugin.cancel(_snoozeId(id));
      return;
    }
    await _withScheduleMode((mode) => _plugin.zonedSchedule(
      _snoozeId(id),
      title,
      body,
      tz.TZDateTime.from(at, tz.local),
      const NotificationDetails(
        android: AndroidNotificationDetails(
          'docsgrid_reminders_v4',
          'Document reminders',
          channelDescription: 'Audible local reminders for your documents',
          importance: Importance.max,
          priority: Priority.high,
          playSound: true,
          enableVibration: true,
        ),
        iOS: DarwinNotificationDetails(
          presentAlert: true,
          presentBadge: true,
          presentSound: true,
        ),
      ),
      androidScheduleMode: mode,
      payload: documentId,
    ));
  }

  Future<void> cancel(String id) async {
    await initialize();
    await _plugin.cancel(_id(id));
    await _plugin.cancel(_snoozeId(id));
  }
}
