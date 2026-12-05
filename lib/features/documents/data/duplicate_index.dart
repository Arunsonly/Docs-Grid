import 'dart:convert';
import 'package:flutter/services.dart';
import 'package:sqflite/sqflite.dart';
import '../../../core/database/app_database.dart';

class DuplicateFile {
  const DuplicateFile({required this.id, required this.uri, required this.name,
    required this.path, required this.size, required this.grid,
    this.generation = ''});
  final String id, uri, name, path, generation;
  final int size;
  final bool grid;

  Map<String, Object?> toJson() => {
    'id': id, 'uri': uri, 'name': name, 'path': path,
    'size': size, 'grid': grid, 'generation': generation,
  };
  factory DuplicateFile.fromJson(Map<String, Object?> row) => DuplicateFile(
    id: row['id'] as String, uri: row['uri'] as String,
    name: row['name'] as String, path: row['path'] as String,
    size: (row['size'] as num).toInt(), grid: row['grid'] == true,
    generation: row['generation'] as String? ?? '',
  );

  static DuplicateFile? phone(Map<String, Object?> row) {
    final uri = row['uri'];
    final name = row['name'];
    if (row['isDirectory'] == true || row['isInaccessible'] == true ||
        uri is! String || uri.isEmpty || name is! String ||
        !name.toLowerCase().endsWith('.pdf')) return null;
    return DuplicateFile(id: 'phone:$uri', uri: uri, name: name,
      path: (row['folderPath'] ?? row['path'] ?? '').toString(),
      size: (row['sizeBytes'] as num?)?.toInt() ?? 0, grid: false,
      generation: '${row['volumeName'] ?? ''}:${row['generationModified'] ?? ''}:${row['lastModified'] ?? ''}');
  }
}

class DuplicateStamp {
  const DuplicateStamp(this.identity, this.revision, this.size, {this.digest});
  final String identity, revision;
  final int size;
  final String? digest;
}

class DuplicateGroup {
  const DuplicateGroup(this.digest, this.files);
  final String digest;
  final List<DuplicateFile> files;
  bool get crossStorage => files.any((file) => file.grid);
}

class DuplicateScanResult {
  const DuplicateScanResult(this.groups, {required this.skipped,
    required this.completed, required this.checkedAt});
  final List<DuplicateGroup> groups;
  final int skipped;
  final bool completed;
  final DateTime? checkedAt;
}

/// Local derived cache only. No schema change during app startup, no PDF
/// bytes in SQLite, no portable backup event or modification to Grid records.
/// Hashes are reusable only for the same verified physical identity/revision.
/// Saved groups are informational; destructive actions must reverify bytes.
class DuplicateIndex {
  DuplicateIndex({AppDatabase? database,
    Future<DuplicateStamp> Function(String uri, bool hash)? probe})
      : _database = database ?? AppDatabase.instance,
        _probe = probe ?? nativeProbe;
  final AppDatabase _database;
  final Future<DuplicateStamp> Function(String uri, bool hash) _probe;
  static const _channel = MethodChannel('docsgrid/duplicates');
  static bool _running = false;

  static Future<DuplicateStamp> nativeProbe(String uri, bool hash) async {
    final row = await _channel.invokeMapMethod<String, dynamic>(
        'probe', {'uri': uri, 'hash': hash});
    if (row == null) throw StateError('PDF verification unavailable.');
    return DuplicateStamp(row['identity'] as String,
        row['revision'] as String, (row['size'] as num).toInt(),
        digest: row['digest'] as String?);
  }

  Future<Database> _db() async {
    final db = await _database.database;
    await db.execute('''CREATE TABLE IF NOT EXISTS duplicate_hash_cache_v1 (
      uri TEXT PRIMARY KEY, identity TEXT NOT NULL, revision TEXT NOT NULL,
      generation TEXT NOT NULL, digest TEXT NOT NULL, seen TEXT NOT NULL)''');
    await db.execute('''CREATE TABLE IF NOT EXISTS duplicate_saved_groups_v1 (
      digest TEXT PRIMARY KEY, members TEXT NOT NULL)''');
    await db.execute('''CREATE TABLE IF NOT EXISTS duplicate_scan_state_v1 (
      id INTEGER PRIMARY KEY CHECK (id = 1), checked_at TEXT NOT NULL,
      skipped INTEGER NOT NULL)''');
    return db;
  }

  Future<DuplicateScanResult> saved() async {
    final db = await _db();
    final state = await db.query('duplicate_scan_state_v1', limit: 1);
    final groups = <DuplicateGroup>[];
    for (final row in await db.query('duplicate_saved_groups_v1',
        orderBy: 'digest')) {
      try {
        final raw = jsonDecode(row['members'] as String) as List;
        final files = raw.map((v) => DuplicateFile.fromJson(
            Map<String, Object?>.from(v as Map))).toList();
        if (files.length >= 2 && files.any((f) => !f.grid)) {
          groups.add(DuplicateGroup(row['digest'] as String, files));
        }
      } catch (_) {
        // Derived cache corruption cannot affect the library.
      }
    }
    return DuplicateScanResult(groups, skipped: state.isEmpty ? 0 :
      state.first['skipped'] as int, completed: state.isNotEmpty,
      checkedAt: state.isEmpty ? null :
        DateTime.tryParse(state.first['checked_at'] as String));
  }

  Future<DuplicateScanResult> scan(
      List<Map<String, Object?>> phoneEntries, {
      required bool Function() cancelled,
      void Function(int checked, int total)? progress,
      Duration yieldDelay = const Duration(milliseconds: 35),
      bool force = false,
      String indexEpoch = '',
  }) async {
    if (_running) throw StateError('A duplicate scan is already active.');
    _running = true;
    try {
      final db = await _db();
      final gridRows = await db.query('documents', columns: [
        'id', 'name', 'storage_uri', 'size_bytes'
      ], where: "deleted_at IS NULL AND storage_uri IS NOT NULL AND storage_uri <> ''");
      final unique = <String, DuplicateFile>{};
      for (final row in gridRows) {
        final uri = row['storage_uri'] as String;
        final name = row['name'] as String;
        unique[uri] = DuplicateFile(id: row['id'] as String, uri: uri,
          name: name.toLowerCase().endsWith('.pdf') ? name : '$name.pdf',
          path: 'Grid Storage', size: (row['size_bytes'] as num?)?.toInt() ?? 0,
          grid: true);
      }
      for (final row in phoneEntries) {
        final file = DuplicateFile.phone(row);
        if (file != null) unique.putIfAbsent(file.uri, () => file);
      }
      final buckets = <int, List<DuplicateFile>>{};
      var skipped = 0;
      for (final file in unique.values) {
        if (file.size <= 0) { skipped++; continue; }
        (buckets[file.size] ??= []).add(file);
      }
      final candidates = buckets.values.where((files) =>
          files.length > 1 && files.any((file) => !file.grid)).toList();
      final total = candidates.fold<int>(0, (n, files) => n + files.length);
      final groups = <DuplicateGroup>[];
      final now = DateTime.now().toUtc().toIso8601String();
      var checked = 0;
      for (final files in candidates) {
        final byDigest = <String, Map<String, DuplicateFile>>{};
        for (final file in files) {
          if (cancelled()) return await saved();
          try {
            final stamp = await _probe(file.uri, false);
            if (cancelled()) return await saved();
            if (stamp.size != file.size) {
              throw StateError('Indexed size changed.');
            }
            final generation = file.grid ? '' : '$indexEpoch:${file.generation}';
            final cached = force ? <Map<String, Object?>>[] :
              await db.query('duplicate_hash_cache_v1',
                where: 'uri = ? AND identity = ? AND revision = ? AND generation = ?',
                whereArgs: [file.uri, stamp.identity, stamp.revision, generation],
                limit: 1);
            var digest = cached.isEmpty ? null : cached.first['digest'] as String?;
            var verified = stamp;
            if (digest == null || !RegExp(r'^[a-f0-9]{64}$').hasMatch(digest)) {
              if (cancelled()) return await saved();
              verified = await _probe(file.uri, true);
              if (verified.identity != stamp.identity ||
                  verified.revision != stamp.revision || verified.size != stamp.size) {
                throw StateError('PDF changed during scanning.');
              }
              digest = verified.digest;
            }
            if (digest == null || !RegExp(r'^[a-f0-9]{64}$').hasMatch(digest)) {
              throw StateError('Invalid content hash.');
            }
            // Persist each completed hash before checking cancellation.
            await db.insert('duplicate_hash_cache_v1', {
              'uri': file.uri, 'identity': verified.identity,
              'revision': verified.revision, 'generation': generation,
              'digest': digest, 'seen': now,
            }, conflictAlgorithm: ConflictAlgorithm.replace);
            final identities = byDigest[digest] ??= {};
            final existing = identities[verified.identity];
            if (existing == null || (!existing.grid && file.grid)) {
              identities[verified.identity] = file;
            }
          } catch (_) {
            skipped++;
          }
          checked++;
          progress?.call(checked, total);
          if (yieldDelay > Duration.zero) await Future<void>.delayed(yieldDelay);
        }
        for (final entry in byDigest.entries) {
          final copies = entry.value.values.toList();
          if (copies.length > 1 && copies.any((file) => !file.grid)) {
            groups.add(DuplicateGroup(entry.key, copies));
          }
        }
      }
      if (cancelled()) return await saved();
      await db.transaction((txn) async {
        await txn.delete('duplicate_saved_groups_v1');
        for (final group in groups) {
          await txn.insert('duplicate_saved_groups_v1', {
            'digest': group.digest,
            'members': jsonEncode(group.files.map((f) => f.toJson()).toList()),
          });
        }
        await txn.insert('duplicate_scan_state_v1', {
          'id': 1, 'checked_at': now, 'skipped': skipped,
        }, conflictAlgorithm: ConflictAlgorithm.replace);
        // Retain checkpoints for recent changes; bounded retention prevents
        // cache growth from permanently missing or repeatedly renamed files.
        await txn.delete('duplicate_hash_cache_v1', where: 'seen < ?',
          whereArgs: [DateTime.now().toUtc().subtract(const Duration(days: 30)).toIso8601String()]);
      });
      return DuplicateScanResult(groups, skipped: skipped,
        completed: true, checkedAt: DateTime.parse(now));
    } finally {
      _running = false;
    }
  }

  /// A cached result never authorizes removal. Check both copies afresh,
  /// including independent physical identities and active Grid references.
  Future<bool> verifyPair(DuplicateFile target, DuplicateFile keeper,
      String digest) async {
    try {
      final db = await _db();
      for (final file in [target, keeper]) {
        if (file.grid) {
          final rows = await db.query('documents', columns: ['id'],
            where: 'id = ? AND storage_uri = ? AND deleted_at IS NULL',
            whereArgs: [file.id, file.uri], limit: 1);
          if (rows.isEmpty) return false;
        }
      }
      final first = await _probe(target.uri, true);
      final second = await _probe(keeper.uri, true);
      return first.digest == digest && second.digest == digest &&
        first.size == second.size && first.identity != second.identity;
    } catch (_) {
      return false;
    }
  }

  /// Explicit all-copy removal has no retained active copy. Verify every
  /// requested file's current bytes and independent physical identity first.
  Future<DuplicateStamp?> _verifiedCopy(DuplicateFile file, String digest) async {
    try {
      if (!RegExp(r'^[a-f0-9]{64}
    final remaining = group.files.where((f) => f.id != file.id).toList();
    if (remaining.length < 2 || remaining.every((f) => f.grid)) {
      await invalidateGroup(group.digest);
      return;
    }
    final db = await _db();
    await db.update('duplicate_saved_groups_v1', {
      'members': jsonEncode(remaining.map((f) => f.toJson()).toList()),
    }, where: 'digest = ?', whereArgs: [group.digest]);
  }

  Future<void> invalidateGroup(String digest) async {
    final db = await _db();
    await db.delete('duplicate_saved_groups_v1', where: 'digest = ?', whereArgs: [digest]);
  }
}
).hasMatch(digest)) return null;
      if (file.grid) {
        final db = await _db();
        final rows = await db.query('documents', columns: ['id'],
          where: 'id = ? AND storage_uri = ? AND deleted_at IS NULL',
          whereArgs: [file.id, file.uri], limit: 1);
        if (rows.isEmpty) return null;
      }
      final stamp = await _probe(file.uri, true);
      return stamp.digest == digest && stamp.size == file.size &&
          stamp.identity.isNotEmpty ? stamp : null;
    } catch (_) {
      return null;
    }
  }

  Future<bool> verifyCopy(DuplicateFile file, String digest) async =>
      await _verifiedCopy(file, digest) != null;

  Future<bool> verifyAllCopies(DuplicateGroup group) async {
    if (group.files.length < 2) return false;
    final identities = <String>{};
    for (final file in group.files) {
      final stamp = await _verifiedCopy(file, group.digest);
      if (stamp == null || !identities.add(stamp.identity)) return false;
    }
    return true;
  }

  Future<void> removeSavedCopy(DuplicateGroup group, DuplicateFile file) async {
    final remaining = group.files.where((f) => f.id != file.id).toList();
    if (remaining.length < 2 || remaining.every((f) => f.grid)) {
      await invalidateGroup(group.digest);
      return;
    }
    final db = await _db();
    await db.update('duplicate_saved_groups_v1', {
      'members': jsonEncode(remaining.map((f) => f.toJson()).toList()),
    }, where: 'digest = ?', whereArgs: [group.digest]);
  }

  Future<void> invalidateGroup(String digest) async {
    final db = await _db();
    await db.delete('duplicate_saved_groups_v1', where: 'digest = ?', whereArgs: [digest]);
  }
}
