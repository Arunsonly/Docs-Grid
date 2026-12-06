import 'dart:convert';
import 'package:sqflite/sqflite.dart';
import '../../../core/database/app_database.dart';
import '../../../core/database/document_defaults.dart';
import '../../../core/storage/portable_snapshot_events.dart';
import '../../folders/domain/folder.dart';
import 'smart_collection_selection.dart';

enum PinKind { folder, category, tag, collection }

class QuickPin {
  const QuickPin(this.kind, this.id, {this.name, this.available = true});
  final PinKind kind;
  final String id;
  final String? name;
  final bool available;
  String get key => '${kind.name}:$id';
  Map<String, String> toJson() => {'kind': kind.name, 'id': id};
}

class QuickAccessRepository {
  QuickAccessRepository({AppDatabase? database}) : _database = database ?? AppDatabase.instance;
  final AppDatabase _database;
  static const settingsKey = 'quick_access_pins_v1';
  static const maxPins = 24;

  static List<QuickPin> decode(Object? raw) {
    if (raw is! String || raw.isEmpty) return [];
    final parsed = jsonDecode(raw);
    if (parsed is! List) throw const FormatException('Invalid Quick Access data');
    final pins = <QuickPin>[];
    final seen = <String>{};
    for (final item in parsed) {
      if (item is! Map || item['id'] is! String) continue;
      final kinds = PinKind.values.where((kind) => kind.name == item['kind']);
      if (kinds.isEmpty || (item['id'] as String).isEmpty) continue;
      final pin = QuickPin(kinds.first, item['id'] as String);
      if (seen.add(pin.key)) pins.add(pin);
      if (pins.length >= maxPins) break;
    }
    return pins;
  }

  static Map<String, Object?> remapSetting(Map<String, Object?> row, {
    required Map<String, String> folders, required Map<String, String> categories,
    required Map<String, String> tags, required Map<String, String> collections,
  }) {
    if (row['key'] != settingsKey) return row;
    List<QuickPin> pins;
    try { pins = decode(row['value_json']); } catch (_) { pins = []; }
    final builtin = DocumentDefaults.collections([]).map((row) => row['id']).toSet();
    final mapped = <QuickPin>[];
    final seen = <String>{};
    for (final pin in pins) {
      final id = switch (pin.kind) {
        PinKind.folder => folders[pin.id],
        PinKind.category => categories[pin.id],
        PinKind.tag => tags[pin.id],
        PinKind.collection => collections[pin.id] ?? (builtin.contains(pin.id) ? pin.id : null),
      };
      if (id != null) {
        final target = QuickPin(pin.kind, id);
        if (seen.add(target.key)) mapped.add(target);
      }
    }
    return {...row, 'value_json': jsonEncode(mapped.map((p) => p.toJson()).toList())};
  }

  Future<List<QuickPin>> _read(DatabaseExecutor db) async {
    final rows = await db.query('settings', columns: ['value_json'],
        where: 'key = ?', whereArgs: [settingsKey], limit: 1);
    return decode(rows.isEmpty ? null : rows.single['value_json']);
  }

  Future<void> _write(DatabaseExecutor db, List<QuickPin> pins) =>
      db.insert('settings', {'key': settingsKey,
        'value_json': jsonEncode(pins.map((p) => p.toJson()).toList()),
        'updated_at': DateTime.now().toUtc().toIso8601String()},
        conflictAlgorithm: ConflictAlgorithm.replace).then((_) {});

  Future<String?> _name(DatabaseExecutor db, QuickPin pin) async {
    final table = switch (pin.kind) {
      PinKind.folder => 'folders', PinKind.category => 'categories',
      PinKind.tag => 'tags', PinKind.collection => 'smart_collections',
    };
    if (pin.kind == PinKind.collection) {
      final prefs = await db.query('settings', columns: ['value_json'],
          where: 'key = ?', whereArgs: [DocumentDefaults.hiddenKey], limit: 1);
      final hidden = SmartCollectionSelection.ids(prefs.isEmpty ? null : prefs.single['value_json']);
      if (hidden.contains(pin.id)) return null;
      for (final row in DocumentDefaults.collections([])) {
        if (row['id'] == pin.id) return row['name'] as String;
      }
    }
    final rows = await db.query(table, columns: ['name'],
        where: 'id = ?${pin.kind == PinKind.folder ? ' AND deleted_at IS NULL' : ''}',
        whereArgs: [pin.id], limit: 1);
    return rows.isEmpty ? null : rows.single['name'] as String;
  }

  Future<List<QuickPin>> list() async {
    final db = await _database.database;
    final pins = await _read(db);
    final result = <QuickPin>[];
    for (final pin in pins) {
      final name = await _name(db, pin);
      result.add(QuickPin(pin.kind, pin.id, name: name, available: name != null));
    }
    return result;
  }

  Future<void> pin(QuickPin pin) async {
    final db = await _database.database;
    await db.transaction((txn) async {
      if (await _name(txn, pin) == null) throw StateError('Folder is unavailable');
      final pins = await _read(txn);
      if (pins.any((p) => p.key == pin.key)) return;
      if (pins.length >= maxPins) throw StateError('Maximum $maxPins shortcuts');
      await _write(txn, [...pins, pin]);
    });
    _changed();
  }

  Future<void> unpin(QuickPin pin) async {
    final db = await _database.database;
    await db.transaction((txn) async {
      final pins = await _read(txn);
      await _write(txn, pins.where((p) => p.key != pin.key).toList());
    });
    _changed();
  }

  Future<void> reorder(List<QuickPin> order) async {
    final db = await _database.database;
    await db.transaction((txn) async {
      final current = await _read(txn);
      final keys = current.map((p) => p.key).toSet();
      if (order.length != current.length ||
          order.map((p) => p.key).toSet().length != current.length ||
          order.any((p) => !keys.contains(p.key))) {
        throw StateError('Shortcuts changed; reopen Edit');
      }
      await _write(txn, order);
    });
    _changed();
  }

  /// Resolve active ancestors from the current database, not saved names or paths.
  Future<List<Folder>> folderPath(String id) async {
    final db = await _database.database;
    final path = <Folder>[];
    final seen = <String>{};
    String? current = id;
    while (current != null) {
      if (!seen.add(current) || path.length >= 128) throw StateError('Invalid folder hierarchy');
      final rows = await db.query('folders', where: 'id = ? AND deleted_at IS NULL',
          whereArgs: [current], limit: 1);
      if (rows.isEmpty) throw StateError('Folder is unavailable');
      final folder = Folder.fromMap(rows.single);
      path.insert(0, folder);
      current = folder.parentId;
    }
    return path;
  }

  Future<List<QuickPin>> choices(PinKind kind) async {
    final db = await _database.database;
    final table = switch (kind) {
      PinKind.folder => 'folders', PinKind.category => 'categories',
      PinKind.tag => 'tags', PinKind.collection => 'smart_collections',
    };
    final rows = await db.query(table, columns: ['id', 'name'],
        where: kind == PinKind.folder ? 'deleted_at IS NULL' : null,
        orderBy: 'name COLLATE NOCASE, id');
    final result = <QuickPin>[];
    final definitions = kind == PinKind.collection
        ? [...DocumentDefaults.collections([]), ...rows] : rows;
    for (final row in definitions) {
      final pin = QuickPin(kind, row['id'] as String, name: row['name'] as String);
      if (kind != PinKind.collection || await _name(db, pin) != null) result.add(pin);
    }
    return result;
  }

  static void _changed() =>
      PortableSnapshotEvents.notifyDataChanged(affectedFolderIds: const <String?>{});
}
