import 'dart:convert';

import '../../../core/database/app_database.dart';
import '../../../core/storage/portable_snapshot_events.dart';

/// Reuse the existing portable document columns. Never replace the document
/// record or its PDF bytes, and never discard other metadata keys.
class DocumentProfileRepository {
  DocumentProfileRepository({AppDatabase? database})
      : _database = database ?? AppDatabase.instance;
  final AppDatabase _database;
  static const notesKey = 'personal_notes_v1';

  static Map<String, dynamic> decodeMetadata(Object? raw) {
    if (raw == null || raw == '') return {};
    if (raw is! String) throw const FormatException('Invalid document metadata');
    final decoded = jsonDecode(raw);
    if (decoded is! Map<String, dynamic>) {
      throw const FormatException('Invalid document metadata');
    }
    return decoded;
  }

  Future<({String notes, DateTime? expiry})> read(String id) async {
    final db = await _database.database;
    final rows = await db.query('documents', columns: ['metadata_json', 'expiry_date'],
        where: 'id = ? AND deleted_at IS NULL', whereArgs: [id], limit: 1);
    if (rows.isEmpty) throw StateError('PDF is no longer available');
    final row = rows.single;
    final notes = decodeMetadata(row['metadata_json'])[notesKey];
    return (notes: notes is String ? notes : '',
        expiry: DateTime.tryParse(row['expiry_date'] as String? ?? ''));
  }

  Future<void> saveNotes(String id, String notes) async {
    if (notes.length > 20000) throw ArgumentError('Notes are too long');
    final db = await _database.database;
    await db.transaction((txn) async {
      final rows = await txn.query('documents', columns: ['metadata_json'],
          where: 'id = ? AND deleted_at IS NULL', whereArgs: [id], limit: 1);
      if (rows.isEmpty) throw StateError('PDF is no longer available');
      final metadata = decodeMetadata(rows.single['metadata_json']);
      if (notes.trim().isEmpty) {
        metadata.remove(notesKey);
      } else {
        metadata[notesKey] = notes;
      }
      await txn.update('documents', {'metadata_json': jsonEncode(metadata)},
          where: 'id = ? AND deleted_at IS NULL', whereArgs: [id]);
    });
    PortableSnapshotEvents.notifyDataChanged(affectedFolderIds: const <String?>{});
  }

  // Store a date without timezone conversion: expiry is a calendar day.
  static String dateKey(DateTime day) =>
      '${day.year.toString().padLeft(4, '0')}-${day.month.toString().padLeft(2, '0')}-${day.day.toString().padLeft(2, '0')}';

  Future<void> saveExpiry(String id, DateTime? day) async {
    final db = await _database.database;
    final changed = await db.update('documents',
        {'expiry_date': day == null ? null : dateKey(day)},
        where: 'id = ? AND deleted_at IS NULL', whereArgs: [id]);
    if (changed == 0) throw StateError('PDF is no longer available');
    PortableSnapshotEvents.notifyDataChanged(affectedFolderIds: const <String?>{});
  }

  Future<List<Map<String, Object?>>> expiries() async {
    final db = await _database.database;
    return db.query('documents', columns: ['id', 'name', 'expiry_date'],
        where: "deleted_at IS NULL AND expiry_date IS NOT NULL AND expiry_date <> ''",
        orderBy: 'expiry_date, name COLLATE NOCASE, id');
  }
}
