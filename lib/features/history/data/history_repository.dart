import 'dart:convert';
import 'package:uuid/uuid.dart';

import '../../../core/database/app_database.dart';

class ActivityRecord {
  const ActivityRecord({
    required this.id,
    required this.action,
    required this.documentName,
    required this.createdAt,
    required this.details,
  });

  final String id;
  final String action;
  final String? documentName;
  final DateTime createdAt;
  final Map<String, dynamic> details;

  factory ActivityRecord.fromMap(Map<String, Object?> row) {
    Map<String, dynamic> details;
    try {
      final decoded = jsonDecode((row['details_json'] as String?) ?? '{}');
      details = decoded is Map<String, dynamic> ? decoded : <String, dynamic>{};
    } catch (_) {
      details = <String, dynamic>{};
    }
    final rawCreatedAt = row['created_at'];
    final parsedCreatedAt = rawCreatedAt is String
        ? DateTime.tryParse(rawCreatedAt)
        : null;
    final rawDocumentName = row['document_name'];
    return ActivityRecord(
      id: row['id'] as String,
      action: row['action'] is String ? row['action'] as String : 'unknown',
      documentName: rawDocumentName is String ? rawDocumentName : null,
      createdAt: (parsedCreatedAt ?? DateTime.fromMillisecondsSinceEpoch(0)).toLocal(),
      details: details,
    );
  }
}

/// The Activity screen shows only these actions. Other history is retained.
class VisibleActivity {
  static const deleted = <String>[
    'moved_to_recycle_bin', 'permanently_deleted',
    'folder_trash_pdf_permanently_deleted', 'folder_tree_permanently_deleted',
    'category_deleted', 'tag_deleted',
  ];
  static const reminders = <String>[
    'reminder_created', 'reminder_updated', 'reminder_snoozed',
    'reminder_enabled', 'reminder_disabled', 'reminder_deleted',
    'reminder_completed',
  ];
  static const recovery = <String>[
    'restored', 'restored_to_phone', 'folder_tree_restored',
    'storage_migrated', 'relinked', 'relinked_after_reinstall',
    'recovered_after_reinstall', 'full_backup_created',
    'database_backup_created', 'backup_restored',
    'metadata_snapshot_restored', 'backup_deleted',
  ];
  static const actions = <String>[...deleted, ...reminders, ...recovery];
}

/// Non-critical activity logging, after the actual operation has succeeded.
/// A logging failure must never turn a successful reminder/backup into failure.
class ActivityLog {
  static Future<void> record(AppDatabase database, String action,
      {required String name, Map<String, Object?> details = const {}}) async {
    try {
      final db = await database.database;
      await db.insert('history', {
        'id': const Uuid().v4(),
        'document_id': null,
        'action': action,
        'details_json': jsonEncode({...details, 'name': name}),
        'created_at': DateTime.now().toUtc().toIso8601String(),
      });
    } catch (_) {
      // Logging is secondary to the already committed operation.
    }
  }
}

class HistoryRepository {
  HistoryRepository({AppDatabase? database})
      : _database = database ?? AppDatabase.instance;

  final AppDatabase _database;

  Future<List<ActivityRecord>> list({int limit = 200}) async {
    final db = await _database.database;
    final rows = await db.rawQuery('''
      SELECT h.*, d.name AS document_name
      FROM history h
      LEFT JOIN documents d ON d.id = h.document_id
      WHERE h.action IN (${List.filled(VisibleActivity.actions.length, '?').join(', ')})
      ORDER BY h.created_at DESC, h.id DESC
      LIMIT ?
    ''', [...VisibleActivity.actions, limit]);
    return rows.map(ActivityRecord.fromMap).toList();
  }

  Future<void> clear() async {
    final db = await _database.database;
    await db.delete('history');
  }
}
