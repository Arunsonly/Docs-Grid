import 'package:docs_grid/features/reminders/data/reminder_notifications.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('standard and optional precise alarm timing remain distinct', () {
    expect(ReminderNotifications.scheduleModeFor(false), AndroidScheduleMode.inexactAllowWhileIdle);
    expect(ReminderNotifications.scheduleModeFor(true), AndroidScheduleMode.exactAllowWhileIdle);
  });
}
