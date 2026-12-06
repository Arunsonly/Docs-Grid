import 'dart:convert';
import 'package:sqflite/sqflite.dart';

import '../../../core/database/app_database.dart';
import '../../../core/storage/portable_snapshot_events.dart';

/// Reuse the existing portable document columns. Never replace the document
/// record or its PDF bytes, and never discard other metadata keys.
class DocumentProfileRepository {
  DocumentProfileRepository({AppDatabase? database})
      : _database = database ?? AppDatabase.instance;
  final AppDatabase _database;
  static const notesKey = 'personal_notes_v1';
  static const linksKey = 'linked_documents_v1';
  static const versionsKey = 'document_versions_v1';

  static List<String> ids(Object? value) => value is List
      ? value.whereType<String>().where((id) => id.isNotEmpty).toSet().toList()
      : <String>[];

  /// The restore caller supplies the authoritative old -> new PDF mapping.
  /// Never retain an unmapped ID: it may refer to an unrelated local PDF.
  /// Preserve all unrelated metadata, including malformed legacy data.
  static Object? remapMetadata(Object? raw, Map<String, String> documentIds,
      String newId) {
    Map<String, dynamic> metadata;
    try { metadata = decodeMetadata(raw); } catch (_) { return raw; }
    if (!metadata.containsKey(linksKey) && !metadata.containsKey(versionsKey)) {
      return raw;
    }
    for (final key in [linksKey, versionsKey]) {
      if (!metadata.containsKey(key)) continue;
      final mapped = ids(metadata[key]).map((id) => documentIds[id])
          .whereType<String>().toSet().toList();
      if (key == linksKey) mapped.remove(newId);
      if (key == versionsKey && (!mapped.contains(newId) || mapped.length < 2)) {
        metadata.remove(key);
      } else if (mapped.isEmpty) {
        metadata.remove(key);
      } else {
        metadata[key] = mapped;
      }
    }
    return jsonEncode(metadata);
  }

  Future<Map<String, dynamic>> _activeMetadata(DatabaseExecutor db, String id) async {
    final rows = await db.query('documents', columns: ['metadata_json'],
        where: 'id = ? AND deleted_at IS NULL', whereArgs: [id], limit: 1);
    if (rows.isEmpty) throw StateError('PDF is no longer available');
    return decodeMetadata(rows.single['metadata_json']);
  }

  Future<void> _writeMetadata(DatabaseExecutor db, String id,
      Map<String, dynamic> metadata) async {
    final count = await db.update('documents', {'metadata_json': jsonEncode(metadata)},
        where: 'id = ? AND deleted_at IS NULL', whereArgs: [id]);
    if (count != 1) throw StateError('PDF is no longer available');
  }

  Future<void> setLink(String source, String target, {required bool linked}) async {
    if (source == target) throw ArgumentError('Cannot link a PDF to itself');
    final db = await _database.database;
    await db.transaction((txn) async {
      final metadata = await _activeMetadata(txn, source);
      if (linked) await _activeMetadata(txn, target);
      final links = ids(metadata[linksKey]);
      links.remove(target);
      if (linked) links.add(target);
      if (links.length > 200) throw StateError('Maximum 200 linked documents');
      if (links.isEmpty) { metadata.remove(linksKey); }
      else { metadata[linksKey] = links; }
      await _writeMetadata(txn, source, metadata);
    });
    _changed();
  }

  /// Ordered newest to oldest. A document cannot belong to two unrelated
  /// version sets. Update all members atomically, without touching PDF bytes.
  Future<void> addVersion(String source, String target, {required bool newer}) async {
    if (source == target) throw ArgumentError('Cannot add the same PDF');
    final db = await _database.database;
    await db.transaction((txn) async {
      final sourceMetadata = await _activeMetadata(txn, source);
      final targetMetadata = await _activeMetadata(txn, target);
      final group = ids(sourceMetadata[versionsKey]);
      if (group.isEmpty) group.add(source);
      if (!group.contains(source)) throw StateError('Invalid version group');
      if (group.contains(target)) throw StateError('PDF is already a version');
      if (ids(targetMetadata[versionsKey]).isNotEmpty) {
        throw StateError('PDF already belongs to a version history');
      }
      if (group.length >= 100) throw StateError('Maximum 100 versions');
      if (newer) { group.insert(0, target); } else { group.add(target); }
      for (final id in group) {
        final metadata = await _activeMetadata(txn, id);
        final existing = ids(metadata[versionsKey]);
        if (existing.any((other) => !group.contains(other))) {
          throw StateError('Conflicting version history');
        }
        metadata[versionsKey] = group;
        await _writeMetadata(txn, id, metadata);
      }
    });
    _changed();
  }

  Future<void> removeVersion(String source, String target) async {
    final db = await _database.database;
    await db.transaction((txn) async {
      final metadata = await _activeMetadata(txn, source);
      final group = ids(metadata[versionsKey]);
      if (!group.contains(source) || !group.contains(target)) return;
      final remaining = group.where((id) => id != target).toList();
      for (final id in group) {
        final rows = await txn.query('documents', columns: ['metadata_json'],
            where: 'id = ?', whereArgs: [id], limit: 1);
        if (rows.isEmpty) continue;
        final other = decodeMetadata(rows.single['metadata_json']);
        if (ids(other[versionsKey]).any((member) => !group.contains(member))) {
          throw StateError('Conflicting version history');
        }
        if (id == target || remaining.length < 2) { other.remove(versionsKey); }
        else { other[versionsKey] = remaining; }
        await txn.update('documents', {'metadata_json': jsonEncode(other)},
            where: 'id = ?', whereArgs: [id]);
      }
    });
    _changed();
  }

  Future<List<({String id, String name})>> references(List<String> members) async {
    if (members.isEmpty) return [];
    final db = await _database.database;
    final result = <String, String>{};
    for (var offset = 0; offset < members.length; offset += 100) {
      final batch = members.skip(offset).take(100).toList();
      final rows = await db.query('documents', columns: ['id', 'name'],
          where: "deleted_at IS NULL AND id IN (${List.filled(batch.length, '?').join(',')})",
          whereArgs: batch);
      for (final row in rows) { result[row['id'] as String] = row['name'] as String; }
    }
    return [for (final id in members) if (result.containsKey(id)) (id: id, name: result[id]!)];
  }

  static void _changed() =>
      PortableSnapshotEvents.notifyDataChanged(affectedFolderIds: const <String?>{});

  static Map<String, dynamic> decodeMetadata(Object? raw) {
    if (raw == null || raw == '') return {};
    if (raw is! String) throw const FormatException('Invalid document metadata');
    final decoded = jsonDecode(raw);
    if (decoded is! Map<String, dynamic>) {
      throw const FormatException('Invalid document metadata');
    }
    return decoded;
  }

  Future<({String notes, DateTime? expiry, List<String> links, List<String> versions})> read(String id) async {
    final db = await _database.database;
    final rows = await db.query('documents', columns: ['metadata_json', 'expiry_date'],
        where: 'id = ? AND deleted_at IS NULL', whereArgs: [id], limit: 1);
    if (rows.isEmpty) throw StateError('PDF is no longer available');
    final row = rows.single;
    final metadata = decodeMetadata(row['metadata_json']);
    final notes = metadata[notesKey];
    final expiryRaw = row['expiry_date'];
    final expiry = daysUntil(expiryRaw, DateTime(2000)) == null ? null
        : DateTime.parse((expiryRaw as String).substring(0, 10));
    return (notes: notes is String ? notes : '',
        expiry: expiry,
        links: ids(metadata[linksKey]), versions: ids(metadata[versionsKey]));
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

  static int? daysUntil(Object? raw, DateTime today) {
    if (raw is! String) return null;
    // Preserve the calendar date represented by the source, not its UTC offset.
    final value = DateTime.tryParse(raw);
    if (value == null || raw.length < 10) return null;
    final day = DateTime.tryParse(raw.substring(0, 10));
    if (day == null || dateKey(day) != raw.substring(0, 10)) return null;
    return DateTime.utc(day.year, day.month, day.day)
        .difference(DateTime.utc(today.year, today.month, today.day)).inDays;
  }

  static String expiryStatus(Object? raw, DateTime today) {
    final days = daysUntil(raw, today);
    if (days == null) return 'unknown';
    return days < 0 ? 'expired' : days <= 30 ? 'soon' : 'active';
  }

  static DateTime? reminderDate(DateTime expiry, int leadDays, DateTime now) {
    if (!const [0, 7, 15, 30].contains(leadDays)) {
      throw ArgumentError.value(leadDays, 'leadDays');
    }
    final when = DateTime(expiry.year, expiry.month, expiry.day - leadDays, 9);
    return when.isAfter(now) ? when : null;
  }

  Future<int> upcomingCount(DateTime today) async {
    final db = await _database.database;
    // Exclusive upper bound includes legacy ISO timestamps on day 30.
    final end = DateTime(today.year, today.month, today.day + 31);
    final rows = await db.rawQuery(
        '''SELECT COUNT(*) AS total FROM documents
        WHERE deleted_at IS NULL AND expiry_date >= ? AND expiry_date < ?
        AND date(substr(expiry_date,1,10), '+0 days') = substr(expiry_date,1,10)''',
        [dateKey(today), dateKey(end)]);
    return (rows.single['total'] as int?) ?? 0;
  }

  Future<List<Map<String, Object?>>> expiries() async {
    final db = await _database.database;
    return db.query('documents', columns: ['id', 'name', 'expiry_date'],
        where: "deleted_at IS NULL AND expiry_date IS NOT NULL AND expiry_date <> ''",
        orderBy: 'expiry_date, name COLLATE NOCASE, id');
  }
}
