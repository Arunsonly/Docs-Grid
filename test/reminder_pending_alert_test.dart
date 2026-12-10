import 'package:docs_grid/features/reminders/data/reminder_notifications.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  final now = DateTime(2030, 1, 1, 10);
  final future = now.add(const Duration(hours: 1));
  final past = now.subtract(const Duration(hours: 1));
  const id = 'policy';
  final normal = ReminderNotifications.stableNotificationId(id);
  final snooze = ReminderNotifications.stableSnoozeNotificationId(id);
  bool missing(Set<int> ids, {bool enabled = true, String status = 'scheduled',
    DateTime? at, String? repeat, DateTime? snoozedUntil}) =>
      ReminderNotifications.missingFutureAlert(
        id: id, enabled: enabled, status: status, at: at ?? future, now: now,
        pendingIds: ids, recurrence: repeat, snoozedUntil: snoozedUntil,
      );

  test('future alert must be present in OS queue', () {
    expect(missing({}), isTrue);
    expect(missing({normal}), isFalse);
    expect(missing({}, enabled: false), isFalse);
    expect(missing({}, status: 'completed'), isFalse);
    expect(missing({}, at: past), isFalse);
  });
  test('one-time snooze replaces the original alert; recurring snooze needs both', () {
    expect(missing({normal}, snoozedUntil: future), isTrue);
    expect(missing({snooze}, snoozedUntil: future), isFalse);
    expect(missing({snooze}, repeat: 'daily', snoozedUntil: future), isTrue);
    expect(missing({normal, snooze}, repeat: 'daily', snoozedUntil: future), isFalse);
  });
}
