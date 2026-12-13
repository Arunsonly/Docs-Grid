import 'package:uuid/uuid.dart';

import '../../../core/database/app_database.dart';
import '../../../core/storage/portable_snapshot_events.dart';
import 'reminder_notifications.dart';
import '../../history/data/history_repository.dart';

class ReminderRecord {
  const ReminderRecord({
    required this.id,
    required this.title,
    required this.note,
    required DateTime remindAt,
    required this.enabled,
    required this.status,
    required this.documentId,
    required this.documentName,
    required this.recurrenceRule,
    this.snoozedUntil,
  }) : scheduledAt = remindAt;

  final String id;
  final String title;
  final String? note;
  final DateTime scheduledAt;
  // Snoozing changes the displayed occurrence, never the recurrence anchor.
  DateTime get remindAt {
    final until = snoozedUntil;
    if (until == null) return scheduledAt;
    if (recurrenceRule == null || until.isAfter(DateTime.now())) return until;
    return ReminderNotifications.nextScheduledOccurrence(
        at: scheduledAt, now: DateTime.now(), recurrence: recurrenceRule) ?? scheduledAt;
  }
  final bool enabled;
  final String status;
  final String? documentId;
  final String? documentName;
  final String? recurrenceRule;
  final DateTime? snoozedUntil;

  factory ReminderRecord.fromMap(Map<String, Object?> row) => ReminderRecord(
    id: row['id'] as String,
    title: row['title'] as String,
    note: row['note'] as String?,
    remindAt: DateTime.parse(row['remind_at_utc'] as String).toLocal(),
    enabled: (row['enabled'] as int) == 1 &&
        row['status'] != 'completed' && row['status'] != 'cancelled',
    status: row['status'] as String,
    documentId: row['document_id'] as String?,
    documentName: row['document_name'] as String?,
    recurrenceRule: row['recurrence_rule'] as String?,
    snoozedUntil: DateTime.tryParse(row['snoozed_until'] as String? ?? '')?.toLocal(),
  );
}

class ReminderRepository {
  ReminderRepository({
    AppDatabase? database,
    Future<void> Function(List<Map<String, Object?>>)? reconcileNotifications,
  }) : _database = database ?? AppDatabase.instance,
       _reconcileNotifications = reconcileNotifications ?? ReminderNotifications.instance.reconcile;

  final Future<void> Function(List<Map<String, Object?>>) _reconcileNotifications;
  final AppDatabase _database;
  static const _uuid = Uuid();

  /// Keep the portable recovery snapshot in sync with reminder changes.
  /// SQLite remains the live source of truth; each snapshot contains the full
  /// reminders table together with folders, PDFs, tags, categories and history.
  void _refreshPortableSnapshot() {
    // SQLite v10 revision triggers record the durable change. The home-level
    // debouncer writes one verified snapshot for a burst of reminder edits.
    PortableSnapshotEvents.notifyDataChanged();
  }

  static String validateTitle(String title) {
    final clean = title.trim();
    if (clean.isEmpty) throw ArgumentError('Reminder title cannot be empty.');
    return clean;
  }

  Future<List<ReminderRecord>> list() async {
    final db = await _database.database;
    final rows = await db.rawQuery('''
      SELECT r.*, d.name AS document_name
      FROM reminders r LEFT JOIN documents d ON d.id = r.document_id
      WHERE r.document_id IS NULL OR d.deleted_at IS NULL
      ORDER BY COALESCE(r.snoozed_until, r.remind_at_utc) ASC
    ''');
    return rows.map(ReminderRecord.fromMap).toList();
  }

  /// Read only this document's matching expiry reminder. No scheduling or
  /// writes, and no full reminder list load for the profile screen.
  Future<ReminderRecord?> findExpiryReminder(String documentId, String title) async {
    final db = await _database.database;
    final rows = await db.rawQuery('''
      SELECT r.*, d.name AS document_name
      FROM reminders r JOIN documents d ON d.id = r.document_id
      WHERE r.document_id = ? AND r.title = ? AND d.deleted_at IS NULL
      ORDER BY COALESCE(r.snoozed_until, r.remind_at_utc) ASC, r.id ASC LIMIT 1
    ''', [documentId, title]);
    return rows.isEmpty ? null : ReminderRecord.fromMap(rows.first);
  }

  /// Rebuilds pending OS notifications from the durable reminder records.
  /// Safe to call at startup and whenever the app returns to the foreground.
  Future<void> rescheduleEnabled() async {
    final db = await _database.database;
    final scheduleRows = await db.transaction((txn) async {
      final rows = await txn.rawQuery('''
        SELECT r.*
        FROM reminders r
        LEFT JOIN documents d ON d.id = r.document_id
        WHERE r.enabled = 1
          AND r.status NOT IN (?, ?)
          AND (r.document_id IS NULL OR d.deleted_at IS NULL)
        ORDER BY COALESCE(r.snoozed_until, r.remind_at_utc) ASC
      ''', ['completed', 'cancelled']);
      final now = DateTime.now();
      final scheduleRows = <Map<String, Object?>>[];
      for (final row in rows) {
        final copy = Map<String, Object?>.from(row);
        final recurrence = row['recurrence_rule'] as String?;
        if (recurrence != null) {
          final storedAt = DateTime.parse(row['remind_at_utc'] as String).toLocal();
          final next = ReminderNotifications.nextScheduledOccurrence(
            at: storedAt,
            now: now,
            recurrence: recurrence,
          );
          final storedNext = DateTime.tryParse(row['next_fire_at_utc'] as String? ?? '');
          final snooze = DateTime.tryParse(row['snoozed_until'] as String? ?? '');
          final effectiveNext = snooze != null && snooze.isAfter(now) ? snooze : next;
          if (effectiveNext != null && !(storedNext?.isAtSameMomentAs(effectiveNext) ?? false)) {
            final nextUtc = effectiveNext.toUtc().toIso8601String();
            await txn.update(
              'reminders',
              {'next_fire_at_utc': nextUtc, 'updated_at': DateTime.now().toUtc().toIso8601String()},
              where: 'id = ?',
              whereArgs: [row['id']],
            );
            copy['next_fire_at_utc'] = nextUtc;
          }
        }
        scheduleRows.add(copy);
      }
      return scheduleRows;
    });
    await _reconcileNotifications(scheduleRows);
  }

  Future<void> _ensureDocumentIsActive(String? documentId) async {
    if (documentId == null) return;
    final db = await _database.database;
    final rows = await db.query(
      'documents',
      columns: ['id'],
      where: 'id = ? AND deleted_at IS NULL',
      whereArgs: [documentId],
      limit: 1,
    );
    if (rows.isEmpty) {
      throw StateError('The linked PDF is in the Recycle Bin or no longer exists.');
    }
  }

  Future<void> create({
    required String title,
    String? note,
    required DateTime remindAt,
    String? recurrenceRule,
    String? documentId,
    bool requestPermission = false,
  }) async {
    final cleanTitle = validateTitle(title);
    if (!remindAt.isAfter(DateTime.now())) {
      throw ArgumentError('Reminder date and time must be in the future.');
    }
    if (recurrenceRule != null && !const {'daily', 'weekly', 'monthly'}.contains(recurrenceRule)) {
      throw ArgumentError('Unsupported reminder recurrence.');
    }
    await _ensureDocumentIsActive(documentId);
    final db = await _database.database;
    final id = _uuid.v4();
    final now = DateTime.now().toUtc().toIso8601String();
    final when = remindAt.toUtc().toIso8601String();
    final cleanNote = note?.trim();
    await db.insert('reminders', {
      'id': id,
      'document_id': documentId,
      'title': cleanTitle,
      'note': cleanNote == null || cleanNote.isEmpty ? null : cleanNote,
      'remind_at_utc': when,
      'timezone_id': DateTime.now().timeZoneName,
      'enabled': 1,
      'status': 'scheduled',
      'next_fire_at_utc': when,
      'recurrence_rule': recurrenceRule,
      'created_at': now,
      'updated_at': now,
    });
    await ActivityLog.record(_database, 'reminder_created',
        name: cleanTitle, details: {'reminder_id': id, 'remind_at_utc': when});
    _refreshPortableSnapshot();
    try {
      if (requestPermission &&
          !await ReminderNotifications.instance.areNotificationsEnabled()) {
        await ReminderNotifications.instance.requestPermission();
      }
      await ReminderNotifications.instance.schedule(
        id: id, title: cleanTitle, body: cleanNote, at: remindAt,
        recurrence: recurrenceRule, documentId: documentId,
      );
    } catch (_) {
      // The durable reminder is saved. Startup/resume reconciliation retries
      // OS scheduling without losing the user's reminder record.
    }
  }

  Future<void> update({
    required String id,
    required String title,
    String? note,
    required DateTime remindAt,
    String? recurrenceRule,
  }) async {
    final cleanTitle = validateTitle(title);
    if (!remindAt.isAfter(DateTime.now())) {
      throw ArgumentError('Reminder date and time must be in the future.');
    }
    if (recurrenceRule != null && !const {'daily', 'weekly', 'monthly'}.contains(recurrenceRule)) {
      throw ArgumentError('Unsupported reminder recurrence.');
    }
    final db = await _database.database;
    final existing = await db.query(
      'reminders',
      columns: ['document_id'],
      where: 'id = ?',
      whereArgs: [id],
      limit: 1,
    );
    if (existing.isEmpty) throw StateError('Reminder no longer exists.');
    await _ensureDocumentIsActive(existing.first['document_id'] as String?);
    final when = remindAt.toUtc().toIso8601String();
    final cleanNote = note?.trim();
    final updated = await db.update('reminders', {
      'title': cleanTitle,
      'note': cleanNote == null || cleanNote.isEmpty ? null : cleanNote,
      'remind_at_utc': when,
      'next_fire_at_utc': when,
      'recurrence_rule': recurrenceRule,
      'status': 'scheduled',
      'snoozed_until': null,
      'completed_at': null,
      'updated_at': DateTime.now().toUtc().toIso8601String(),
    }, where: 'id = ?', whereArgs: [id]);
    if (updated > 0) {
      await ActivityLog.record(_database, 'reminder_updated',
          name: cleanTitle, details: {'reminder_id': id, 'remind_at_utc': when});
    }
    _refreshPortableSnapshot();
    try {
      await ReminderNotifications.instance.cancel(id);
      await ReminderNotifications.instance.schedule(
        id: id, title: cleanTitle, body: cleanNote, at: remindAt,
        recurrence: recurrenceRule, documentId: existing.first['document_id'] as String?,
      );
    } catch (_) {
      // SQLite remains authoritative; a later reconciliation repairs the queue.
    }
  }

  Future<void> snooze(ReminderRecord reminder, {Duration duration = const Duration(days: 1)}) async {
    if (duration <= Duration.zero) throw ArgumentError('Snooze duration must be positive.');
    await _ensureDocumentIsActive(reminder.documentId);
    final when = DateTime.now().add(duration);
    final db = await _database.database;
    final updated = await db.update('reminders', {
      'next_fire_at_utc': when.toUtc().toIso8601String(),
      'status': 'scheduled',
      'enabled': 1,
      'snoozed_until': when.toUtc().toIso8601String(),
      'updated_at': DateTime.now().toUtc().toIso8601String(),
    }, where: 'id = ?', whereArgs: [reminder.id]);
    if (updated > 0) {
      await ActivityLog.record(_database, 'reminder_snoozed',
          name: reminder.title, details: {'reminder_id': reminder.id,
            'snoozed_until': when.toUtc().toIso8601String()});
    }
    _refreshPortableSnapshot();
    try {
      // A one-time reminder must not still alert at its original time.
      if (reminder.recurrenceRule == null) await ReminderNotifications.instance.cancel(reminder.id);
      await ReminderNotifications.instance.scheduleSnooze(
        id: reminder.id, title: reminder.title, body: reminder.note, at: when,
        documentId: reminder.documentId,
      );
    } catch (_) {
      // Keep the snoozed reminder in SQLite for the next reconciliation.
    }
  }

  Future<void> duplicate(ReminderRecord reminder) => create(
    title: '${reminder.title} (copy)',
    note: reminder.note,
    remindAt: reminder.scheduledAt.isAfter(DateTime.now())
      ? reminder.scheduledAt : DateTime.now().add(const Duration(days: 1)),
    recurrenceRule: reminder.recurrenceRule,
    documentId: reminder.documentId,
  );

  Future<void> setEnabled(ReminderRecord reminder, bool enabled) async {
    if (enabled) await _ensureDocumentIsActive(reminder.documentId);
    final db = await _database.database;
    final updated = await db.update('reminders', {
      'enabled': enabled ? 1 : 0,
      'updated_at': DateTime.now().toUtc().toIso8601String(),
    }, where: enabled ? "id = ? AND status NOT IN ('completed', 'cancelled')" : 'id = ?',
        whereArgs: [reminder.id]);
    if (updated == 0) return;
    await ActivityLog.record(_database,
        enabled ? 'reminder_enabled' : 'reminder_disabled',
        name: reminder.title, details: {'reminder_id': reminder.id});
    _refreshPortableSnapshot();
    try {
      if (enabled) {
        await rescheduleEnabled();
      } else {
        await ReminderNotifications.instance.cancel(reminder.id);
      }
    } catch (_) {
      // The enabled flag is saved; app resume reconciles the OS queue.
    }
  }

  Future<String> _activityTitle(String id) async {
    try {
      final db = await _database.database;
      final rows = await db.query('reminders', columns: ['title'],
          where: 'id = ?', whereArgs: [id], limit: 1);
      if (rows.isNotEmpty) return rows.first['title'] as String;
    } catch (_) {
      // Lookup is only for history; do not prevent the actual action.
    }
    return 'Reminder';
  }

  Future<void> delete(String id) async {
    final db = await _database.database;
    final title = await _activityTitle(id);
    final deleted = await db.delete('reminders', where: 'id = ?', whereArgs: [id]);
    if (deleted > 0) {
      await ActivityLog.record(_database, 'reminder_deleted',
          name: title, details: {'reminder_id': id});
    }
    _refreshPortableSnapshot();
    try { await ReminderNotifications.instance.cancel(id); } catch (_) {}
  }

  Future<void> complete(String id) async {
    final db = await _database.database;
    final now = DateTime.now().toUtc().toIso8601String();
    final title = await _activityTitle(id);
    final updated = await db.update('reminders', {
      'status': 'completed', 'completed_at': now, 'enabled': 0, 'updated_at': now,
    }, where: 'id = ?', whereArgs: [id]);
    if (updated > 0) {
      await ActivityLog.record(_database, 'reminder_completed',
          name: title, details: {'reminder_id': id});
    }
    _refreshPortableSnapshot();
    try { await ReminderNotifications.instance.cancel(id); } catch (_) {}
  }
}
