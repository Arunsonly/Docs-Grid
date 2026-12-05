import '../../../core/database/app_database.dart';
import '../../../core/database/document_defaults.dart';
import 'smart_collection_selection.dart';

enum OrganizationSection { categories, tags, collections }

class OrganizationGroup {
  const OrganizationGroup(this.id, this.name, {this.collection});
  final String id;
  final String name;
  final Map<String, Object?>? collection;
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
    if (section == OrganizationSection.collections) {
      final tags = await db.query('tags', columns: ['id', 'name']);
      final prefs = await db.query('settings', columns: ['value_json'],
          where: 'key = ?', whereArgs: [DocumentDefaults.hiddenKey], limit: 1);
      final hidden = SmartCollectionSelection.ids(
          prefs.isEmpty ? null : prefs.single['value_json']);
      final custom = await db.query('smart_collections',
          orderBy: 'name COLLATE NOCASE, id');
      return [
        for (final row in [...DocumentDefaults.collections(tags), ...custom])
          if (!hidden.contains(row['id']))
            OrganizationGroup(row['id'] as String, row['name'] as String,
                collection: row),
      ];
    }
    final rows = await db.query(
        section == OrganizationSection.categories ? 'categories' : 'tags',
        columns: ['id', 'name'], orderBy: 'name COLLATE NOCASE, id');
    return [
      const OrganizationGroup('', 'All'),
      for (final row in rows)
        OrganizationGroup(row['id'] as String, row['name'] as String),
    ];
  }

  Future<List<OrganizationPreview>> preview(
      OrganizationSection section, OrganizationGroup group) async {
    final db = await _database.database;
    final clauses = <String>["d.deleted_at IS NULL",
      "d.storage_uri IS NOT NULL", "d.storage_uri <> ''"];
    final args = <Object?>[];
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
      if (definition == null) return const [];
      final selection = SmartCollectionSelection(definition);
      final predicate = selection.predicate;
      // Preserve the existing manual/hybrid semantics without materializing
      // all document rows. SQL rule matches are evaluated in bounded pages.
      if (selection.mode == 'manual_v2' || selection.mode == 'hybrid_v2') {
        final result = <OrganizationPreview>[];
        String? lastId;
        while (result.length < previewLimit) {
          final rows = await db.rawQuery(
            'SELECT d.id, d.name, d.storage_uri, d.size_bytes, d.sha256, '
            'CASE WHEN (${predicate.sql}) THEN 1 ELSE 0 END AS rule_match '
            'FROM documents d WHERE ${clauses.join(" AND ")} '
            '${lastId == null ? "" : "AND d.id > ?"} ORDER BY d.id LIMIT 100',
            [...predicate.args, if (lastId != null) lastId],
          );
          if (rows.isEmpty) break;
          final chosen = selection.chosenIds(rows);
          result.addAll(rows.where((row) => chosen.contains(row['id']))
              .take(previewLimit - result.length)
              .map(OrganizationPreview.fromRow));
          if (rows.length < 100) break;
          lastId = rows.last['id'] as String;
        }
        return result;
      }
      clauses.add('(${predicate.sql})');
      args.addAll(predicate.args);
    }
    final rows = await db.rawQuery(
      'SELECT d.id, d.name, d.storage_uri, d.size_bytes, d.sha256 '
      'FROM documents d WHERE ${clauses.join(" AND ")} '
      'ORDER BY d.name COLLATE NOCASE, d.id LIMIT ?',
      [...args, previewLimit],
    );
    return rows.map(OrganizationPreview.fromRow).toList(growable: false);
  }
}
