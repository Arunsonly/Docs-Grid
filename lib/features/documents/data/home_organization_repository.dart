import 'dart:convert';
import '../../../core/storage/grid_external_index.dart';
import '../../../core/database/app_database.dart';
import '../../../core/database/document_defaults.dart';
import 'smart_collection_selection.dart';

enum OrganizationSection { categories, tags, collections }

class OrganizationGroup {
  const OrganizationGroup(this.id, this.name, {this.collection, this.count, this.members = const []});
  final String id;
  final String name;
  final Map<String, Object?>? collection;
  final int? count;
  final List<OrganizationGroup> members;
}

class OrganizationPreview {
  const OrganizationPreview({
    required this.id, required this.name, required this.uri,
    required this.sizeBytes, this.sha256,
  });
  final String id, name, uri;
  final int sizeBytes;
  final String? sha256;

  factory OrganizationPreview.fromRow(Map<String, Object?> row) =>
      OrganizationPreview(
        id: row['id'] as String,
        name: row['name'] as String,
        uri: row['storage_uri'] as String? ?? '',
        sizeBytes: row['size_bytes'] as int? ?? 0,
        sha256: row['sha256'] as String?,
      );
}

/// Read-only access to the existing library. Nothing is loaded until a
/// section is requested. Preview reads are bounded and never read PDF bytes.
class HomeOrganizationRepository {
  HomeOrganizationRepository({AppDatabase? database})
      : _database = database ?? AppDatabase.instance;
  final AppDatabase _database;
  static const previewLimit = 12;

  Future<List<OrganizationGroup>> groups(OrganizationSection section) async {
    final db = await _database.database;
    final definitions = <OrganizationGroup>[];
    if (section == OrganizationSection.collections) {
      final tags = await db.query('tags', columns: ['id', 'name']);
      final prefs = await db.query('settings', columns: ['value_json'],
          where: 'key = ?', whereArgs: [DocumentDefaults.hiddenKey], limit: 1);
      final hidden = SmartCollectionSelection.ids(
          prefs.isEmpty ? null : prefs.single['value_json']);
      final custom = await db.query('smart_collections',
          orderBy: 'name COLLATE NOCASE, id');
      for (final row in [...DocumentDefaults.collections(tags), ...custom]) {
        if (!hidden.contains(row['id'])) {
          definitions.add(OrganizationGroup(row['id'] as String,
              row['name'] as String, collection: row));
        }
      }
    } else {
      final rows = await db.query(
          section == OrganizationSection.categories ? 'categories' : 'tags',
          columns: ['id', 'name'], orderBy: 'name COLLATE NOCASE, id');
      for (final row in rows) {
        definitions.add(OrganizationGroup(row['id'] as String, row['name'] as String));
      }
    }
    final counted = <OrganizationGroup>[];
    for (final group in definitions) {
      counted.add(OrganizationGroup(group.id, group.name,
          collection: group.collection, count: await count(section, group)));
    }
    return [
      OrganizationGroup('', 'All', members: counted),
      ...counted,
    ];
  }

  // Counts, thumbnails and full results use the same eligibility and rule
  // evaluation. Missing storage references are not shown as openable PDFs.
  ({String where, List<Object?> args, SmartCollectionSelection? manual})
      _filter(OrganizationSection section, OrganizationGroup group, String search) {
    final clauses = <String>["d.deleted_at IS NULL", GridExternalIndex.visible('d'),
      "d.storage_uri IS NOT NULL", "d.storage_uri <> ''"];
    final args = <Object?>[];
    SmartCollectionSelection? manual;
    if (section == OrganizationSection.categories) {
      if (group.id.isEmpty) {
        clauses.add('d.category_id IS NOT NULL');
      } else {
        clauses.add('d.category_id = ?');
        args.add(group.id);
      }
    } else if (section == OrganizationSection.tags) {
      clauses.add('EXISTS (SELECT 1 FROM document_tags dt '
          'WHERE dt.document_id = d.id'
          '${group.id.isEmpty ? "" : " AND dt.tag_id = ?"})');
      if (group.id.isNotEmpty) args.add(group.id);
    } else {
      final definition = group.collection;
      if (definition == null) {
        clauses.add('0=1');
      } else {
        final selection = SmartCollectionSelection(definition);
        if (selection.mode == 'manual_v2' || selection.mode == 'hybrid_v2') {
          manual = selection;
        } else {
          final predicate = selection.predicate;
          clauses.add('(${predicate.sql})');
          args.addAll(predicate.args);
        }
      }
    }
    if (search.trim().isNotEmpty) {
      // Literal substring search, not SQL wildcard matching.
      clauses.add('instr(lower(d.name), lower(?)) > 0');
      args.add(search.trim());
    }
    return (where: clauses.join(' AND '), args: args, manual: manual);
  }

  Future<int> count(OrganizationSection section, OrganizationGroup group) async {
    final db = await _database.database;
    await GridExternalIndex.ensureSchema(db);
    final filter = _filter(section, group, '');
    if (filter.manual == null &&
        !(section == OrganizationSection.collections && group.id.isEmpty)) {
      final rows = await db.rawQuery(
          'SELECT COUNT(*) AS total FROM documents d WHERE ${filter.where}', filter.args);
      return (rows.single['total'] as num).toInt();
    }
    var total = 0;
    OrganizationPreview? cursor;
    while (true) {
      final rows = await page(section, group, after: cursor, limit: 100);
      total += rows.length;
      if (rows.length < 100) return total;
      cursor = rows.last;
    }
  }

  Future<List<OrganizationPreview>> preview(
      OrganizationSection section, OrganizationGroup group) =>
      page(section, group, limit: previewLimit);

  // Match SQLite's ASCII NOCASE and UTF-8 BINARY ordering for merging the
  // bounded member pages of All. Each document ID appears once.
  static int _compareText(String a, String b, {bool fold = false}) {
    List<int> key(String s) => utf8.encode(s).map((b) =>
        fold && b >= 65 && b <= 90 ? b + 32 : b).toList();
    final left = key(a), right = key(b);
    for (var i = 0; i < left.length && i < right.length; i++) {
      if (left[i] != right[i]) return left[i].compareTo(right[i]);
    }
    return left.length.compareTo(right.length);
  }

  Future<List<OrganizationPreview>> page(OrganizationSection section,
      OrganizationGroup group, {OrganizationPreview? after, String search = '',
      int limit = 60}) async {
    if (limit < 1 || limit > 100) throw ArgumentError.value(limit, 'limit');
    if (section == OrganizationSection.collections && group.id.isEmpty) {
      final unique = <String, OrganizationPreview>{};
      for (final member in group.members) {
        final rows = await page(section, member, after: after, search: search, limit: limit);
        for (final row in rows) {
          unique[row.id] = row;
        }
        // Retain only the smallest requested page; bounded even with many groups.
        if (unique.length > limit) {
          final sorted = unique.values.toList()..sort(_compare);
          unique.clear();
          for (final row in sorted.take(limit)) {
            unique[row.id] = row;
          }
        }
      }
      final sorted = unique.values.toList()..sort(_compare);
      return sorted.take(limit).toList(growable: false);
    }
    final db = await _database.database;
    await GridExternalIndex.ensureSchema(db);
    final filter = _filter(section, group, search);
    final selection = filter.manual;
    final predicate = selection?.predicate;
    final result = <OrganizationPreview>[];
    var cursor = after;
    while (result.length < limit) {
      final chunkSize = selection == null ? limit : 100;
      final rows = await db.rawQuery(
        'SELECT d.id, d.name, d.storage_uri, d.size_bytes, d.sha256 '
        '${predicate == null ? "" : ", CASE WHEN (${predicate.sql}) THEN 1 ELSE 0 END AS rule_match "}'
        'FROM documents d WHERE ${filter.where} '
        '${cursor == null ? "" : "AND (d.name COLLATE NOCASE > ? OR (d.name COLLATE NOCASE = ? AND d.id > ?)) "}'
        'ORDER BY d.name COLLATE NOCASE, d.id LIMIT ?',
        [if (predicate != null) ...predicate.args, ...filter.args,
          if (cursor != null) ...[cursor.name, cursor.name, cursor.id], chunkSize],
      );
      if (rows.isEmpty) break;
      final chosen = selection?.chosenIds(rows);
      for (final row in rows) {
        if (chosen == null || chosen.contains(row['id'])) {
          result.add(OrganizationPreview.fromRow(row));
          if (result.length == limit) break;
        }
      }
      if (rows.length < chunkSize || selection == null) break;
      cursor = OrganizationPreview.fromRow(rows.last);
    }
    return result;
  }

  static int _compare(OrganizationPreview a, OrganizationPreview b) {
    final names = _compareText(a.name, b.name, fold: true);
    return names == 0 ? _compareText(a.id, b.id) : names;
  }
}
