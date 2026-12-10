import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:docs_grid/core/database/app_database.dart';
import 'package:docs_grid/features/categories/data/category_repository.dart';
import 'package:docs_grid/features/documents/data/document_repository.dart';
import 'package:docs_grid/features/history/data/history_repository.dart';
import 'package:docs_grid/features/folders/data/folder_repository.dart';
import 'package:docs_grid/features/documents/data/quick_access_repository.dart';
import 'package:flutter/services.dart';
import 'package:docs_grid/features/reminders/data/reminder_repository.dart';
import 'package:docs_grid/features/tools/document_tools_service.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory root;
  late AppDatabase database;
  late Database db;
  const stamp = '2026-01-01T00:00:00.000Z';
  const pathChannel = MethodChannel('plugins.flutter.io/path_provider');
  final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  });

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    root = await Directory.systemTemp.createTemp('docsgrid_coverage_db_');
    messenger.setMockMethodCallHandler(pathChannel, (call) async {
      if (call.method == 'getApplicationDocumentsDirectory' ||
          call.method == 'getApplicationSupportDirectory' ||
          call.method == 'getTemporaryDirectory') {
        return root.path;
      }
      throw MissingPluginException(call.method);
    });
    final schema = AppDatabase.forTesting(() => throw StateError('unused'));
    database = AppDatabase.forTesting(() =>
        schema.openProductionSchemaForTesting('${root.path}/library.db'));
    db = await database.database;
  });

  tearDown(() async {
    await db.close();
    messenger.setMockMethodCallHandler(pathChannel, null);
    await root.delete(recursive: true);
  });

  Future<File> insertPdf(String id, String name, {bool deleted = false,
      String? opened, bool favorite = false}) async {
    final pdf = File('${root.path}/$id.pdf');
    await pdf.writeAsString('%PDF-1.4\n$id\n%%EOF');
    await db.insert('documents', {
      'id': id, 'name': name, 'storage_uri': pdf.path,
      'size_bytes': await pdf.length(), 'created_at': stamp,
      'updated_at': stamp, 'deleted_at': deleted ? stamp : null,
      'last_opened_at': opened, 'is_favorite': favorite ? 1 : 0,
    });
    return pdf;
  }

  test('category and tag lifecycle never changes PDF bytes or stable identity', () async {
    final pdf = await insertPdf('active', 'Policy');
    final original = await pdf.readAsBytes();
    final repo = CategoryRepository(database: database);
    final category = await repo.createCategory('  Coverage category  ');
    final tag = await repo.createTag('  Coverage tag  ');
    expect(category.name, 'Coverage category');
    expect(tag.name, 'Coverage tag');
    await repo.setDocumentCategory('active', category.id);
    await repo.setDocumentTags('active', [tag.id, tag.id]);
    expect((await repo.tagsForDocument('active')).single.id, tag.id);
    await repo.renameCategory(category, 'Updated category');
    await repo.renameTag(tag, 'Updated tag');
    expect((await repo.listCategories()).singleWhere((r) => r.id == category.id).name, 'Updated category');
    expect((await repo.tagsForDocument('active')).single.name, 'Updated tag');
    final docs = DocumentRepository(database: database);
    expect((await docs.listPage(query: 'Updated tag')).items.single.id, 'active');
    expect((await docs.listPage(query: 'Updated category')).items.single.id, 'active');
    await repo.deleteCategory(category);
    await repo.deleteTag(tag);
    final row = (await db.query('documents', where: 'id = ?', whereArgs: ['active'])).single;
    expect(row['category_id'], isNull);
    expect(row['storage_uri'], pdf.path);
    expect(await repo.tagsForDocument('active'), isEmpty);
    expect(await pdf.readAsBytes(), original);
    expect(await db.rawQuery('PRAGMA foreign_key_check'), isEmpty);
  });

  test('invalid category and tag operations leave current assignments unchanged', () async {
    await insertPdf('active', 'Policy');
    await insertPdf('deleted', 'Deleted', deleted: true);
    final repo = CategoryRepository(database: database);
    final category = await repo.createCategory('Local category');
    final tag = await repo.createTag('Local tag');
    await repo.setDocumentCategory('active', category.id);
    await repo.setDocumentTags('active', [tag.id]);
    await expectLater(repo.createCategory('  '), throwsArgumentError);
    await expectLater(repo.createTag(List.filled(41, 'x').join()), throwsArgumentError);
    await expectLater(repo.setDocumentCategory('active', 'missing-category'), throwsStateError);
    await expectLater(repo.setDocumentCategory('deleted', category.id), throwsStateError);
    await expectLater(repo.setDocumentTags('deleted', [tag.id]), throwsStateError);
    final builtIn = (await repo.listCategories()).firstWhere((c) => c.isBuiltIn);
    await expectLater(repo.renameCategory(builtIn, 'Changed'), throwsStateError);
    await expectLater(repo.deleteCategory(builtIn), throwsStateError);
    final builtInTag = (await repo.listTags()).firstWhere((t) => t.isBuiltIn);
    await expectLater(repo.renameTag(builtInTag, 'Changed'), throwsStateError);
    await expectLater(repo.deleteTag(builtInTag), throwsStateError);
    await expectLater(repo.renameCategory(const CategoryRecord(id: 'absent', name: 'Missing', isBuiltIn: false), 'New'), throwsStateError);
    await expectLater(repo.deleteCategory(const CategoryRecord(id: 'absent', name: 'Missing', isBuiltIn: false)), throwsStateError);
    await expectLater(repo.renameTag(const TagRecord(id: 'absent', name: 'Missing'), 'New'), throwsStateError);
    await expectLater(repo.deleteTag(const TagRecord(id: 'absent', name: 'Missing')), throwsStateError);
    expect((await db.query('documents', where: 'id = ?', whereArgs: ['active'])).single['category_id'], category.id);
    expect((await repo.tagsForDocument('active')).single.id, tag.id);
    expect(await db.rawQuery('PRAGMA foreign_key_check'), isEmpty);
  });

  test('library paging, literal wildcard search, favorites and Recent preserve unique identities', () async {
    await insertPdf('a', 'Policy_100%', favorite: true, opened: '2026-02-01T00:00:00.000Z');
    await insertPdf('b', 'Policy_100%', opened: '2026-02-01T00:00:00.000Z');
    await insertPdf('c', 'PolicyX100A');
    await insertPdf('d', 'Policy_100%', deleted: true);
    final repo = DocumentRepository(database: database);
    final first = await repo.listPage(query: '_100%', pageSize: 1);
    expect(first.items.single.id, 'a');
    expect(first.hasMore, isTrue);
    final second = await repo.listPage(query: '_100%', pageSize: 1, cursor: first.nextCursor);
    expect(second.items.single.id, 'b');
    expect(second.hasMore, isFalse);
    expect(second.nextCursor, isNull);
    expect((await repo.listPage(favoritesOnly: true)).items.single.id, 'a');
    expect((await repo.recentActivity(since: DateTime.utc(2026, 1, 31))).map((d) => d.id), ['a', 'b']);
    expect((await repo.recentActivity(limit: 1)).single.id, 'a');
    await expectLater(repo.listPage(pageSize: 0), throwsArgumentError);
    await expectLater(repo.listPage(pageSize: 101), throwsArgumentError);
    await expectLater(repo.recentActivity(limit: 0), throwsArgumentError);
    await expectLater(repo.recentActivity(limit: 101), throwsArgumentError);
    expect((await db.query('documents')).length, 4);
  });

  test('reminder lifecycle retains data across native scheduling failure and logs actions', () async {
    final pdf = await insertPdf('policy', 'Policy');
    final before = await pdf.readAsBytes();
    final reconciled = <List<Map<String, Object?>>>[];
    final repo = ReminderRepository(database: database, reconcileNotifications: (rows) async {
      reconciled.add(rows);
    });
    final future = DateTime.now().add(const Duration(days: 10));
    await repo.create(title: '  Renewal  ', note: '  Review  ', remindAt: future,
        documentId: 'policy', recurrenceRule: 'weekly');
    var item = (await repo.list()).single;
    final id = item.id;
    expect(item.title, 'Renewal');
    expect(item.note, 'Review');
    expect(item.documentName, 'Policy');
    expect((await repo.findExpiryReminder('policy', 'Renewal'))?.id, id);
    expect(await repo.findExpiryReminder('policy', 'absent'), isNull);
    await repo.update(id: id, title: 'Renewal updated', note: ' ', remindAt: future,
        recurrenceRule: 'monthly');
    item = (await repo.list()).single;
    expect(item.id, id);
    expect(item.note, isNull);
    expect(item.recurrenceRule, 'monthly');
    await repo.snooze(item, duration: const Duration(hours: 2));
    item = (await repo.list()).single;
    expect(item.snoozedUntil, isNotNull);
    await repo.setEnabled(item, false);
    expect((await repo.list()).single.enabled, isFalse);
    await repo.rescheduleEnabled();
    expect(reconciled.last, isEmpty);
    await repo.setEnabled(item, true);
    expect(reconciled.last.single['id'], id);
    await repo.duplicate(item);
    final copy = (await repo.list()).singleWhere((r) => r.id != id);
    expect(copy.title, 'Renewal updated (copy)');
    expect(copy.documentId, 'policy');
    await repo.complete(id);
    final completed = (await repo.list()).singleWhere((r) => r.id == id);
    expect(completed.status, 'completed');
    expect(completed.enabled, isFalse);
    await repo.delete(copy.id);
    expect((await repo.list()).single.id, id);
    final history = await HistoryRepository(database: database).list();
    expect(history.map((r) => r.action), containsAll([
      'reminder_created', 'reminder_updated', 'reminder_snoozed',
      'reminder_disabled', 'reminder_enabled', 'reminder_completed', 'reminder_deleted',
    ]));
    expect(await pdf.readAsBytes(), before);
    expect(await db.rawQuery('PRAGMA foreign_key_check'), isEmpty);
  });

  test('reminder validation rejects missing or trashed documents and invalid time/rules', () async {
    await insertPdf('deleted', 'Deleted', deleted: true);
    final repo = ReminderRepository(database: database, reconcileNotifications: (_) async {});
    final future = DateTime.now().add(const Duration(days: 5));
    await expectLater(repo.create(title: '', remindAt: future), throwsArgumentError);
    await expectLater(repo.create(title: 'Past', remindAt: DateTime(2000)), throwsArgumentError);
    await expectLater(repo.create(title: 'Invalid', remindAt: future, recurrenceRule: 'hourly'), throwsArgumentError);
    for (final id in ['missing', 'deleted']) {
      await expectLater(repo.create(title: 'Invalid', remindAt: future, documentId: id), throwsStateError);
    }
    await expectLater(repo.update(id: 'missing', title: 'Invalid', remindAt: future), throwsStateError);
    expect(await repo.list(), isEmpty);
    expect(await db.query('reminders'), isEmpty);
  });

  test('history filters private activity and clear removes only history rows', () async {
    final pdf = await insertPdf('a', 'Policy');
    final before = await pdf.readAsBytes();
    await ActivityLog.record(database, 'opened', name: 'Hidden opening');
    await ActivityLog.record(database, 'backup_restored', name: 'Backup');
    await ActivityLog.record(database, 'reminder_created', name: 'Renewal');
    final repo = HistoryRepository(database: database);
    expect((await repo.list()).map((r) => r.action).toSet(),
        {'backup_restored', 'reminder_created'});
    expect(await repo.list(limit: 1), hasLength(1));
    expect(await db.query('history'), hasLength(3));
    await repo.clear();
    expect(await repo.list(), isEmpty);
    expect(await db.query('history'), isEmpty);
    expect((await db.query('documents')).single['id'], 'a');
    expect(await pdf.readAsBytes(), before);
  });

  test('full backup preview counts actual library metadata and does not modify it', () async {
    final a = await insertPdf('a', 'Active');
    final b = await insertPdf('b', 'Recycled', deleted: true);
    final before = await db.query('documents', orderBy: 'id');
    final service = DocumentToolsService(database: database);
    final preview = await service.fullBackupPreview();
    expect(preview['documents'], 2);
    expect(preview['pdfBytes'], await a.length() + await b.length());
    for (final table in ['folders', 'categories', 'tags', 'reminders']) {
      expect(preview[table], (await db.query(table)).length);
    }
    expect(await db.query('documents', orderBy: 'id'), before);
  });

  test('copy PDF into nested private folder preserves original bytes and allocates distinct identity', () async {
    final original = await insertPdf('source', 'Policy', favorite: true);
    final bytes = await original.readAsBytes();
    await db.insert('folders', {'id': 'parent', 'name': 'Parent',
      'created_at': stamp, 'updated_at': stamp});
    await db.insert('folders', {'id': 'child', 'name': 'Child', 'parent_id': 'parent',
      'created_at': stamp, 'updated_at': stamp});
    final repo = DocumentRepository(database: database);
    final source = (await repo.getById('source'))!;
    final copy = await repo.copyDocument(source, targetFolderId: 'child');
    expect(copy.id, isNot(source.id));
    expect(copy.name, 'Policy copy');
    expect(copy.folderId, 'child');
    expect(copy.isFavorite, isFalse);
    expect(copy.storagePath, isNot(original.path));
    expect(await File(copy.storagePath).readAsBytes(), bytes);
    expect(await original.readAsBytes(), bytes);
    final second = await repo.copyDocument(source, targetFolderId: 'child');
    expect(second.id, isNot(copy.id));
    expect(second.storagePath, isNot(copy.storagePath));
    expect(await File(second.storagePath).readAsBytes(), bytes);
    expect(await repo.countInFolder('child'), 2);
    expect((await repo.getById('source'))!.isFavorite, isTrue);
    expect(await db.rawQuery('PRAGMA foreign_key_check'), isEmpty);
  });

  test('copy rejects a stale source record and removes only its uncommitted target', () async {
    final original = await insertPdf('source', 'Policy');
    final repo = DocumentRepository(database: database);
    final source = (await repo.getById('source'))!;
    final bytes = await original.readAsBytes();
    await db.update('documents', {'deleted_at': stamp}, where: 'id = ?', whereArgs: ['source']);
    await expectLater(repo.copyDocument(source), throwsStateError);
    expect(await original.readAsBytes(), bytes);
    expect(await db.query('documents'), hasLength(1));
    final target = Directory('${root.path}/DocsGrid/PDFs');
    expect(await target.list().toList(), isEmpty);
  });

  test('renaming a private PDF keeps its stable ID and updates the physical locator', () async {
    final original = await insertPdf('source', 'Policy');
    final bytes = await original.readAsBytes();
    final repo = DocumentRepository(database: database);
    final before = (await repo.getById('source'))!;
    await expectLater(repo.rename(before, '  '), throwsArgumentError);
    await repo.rename(before, 'Renewal.pdf');
    final after = (await repo.getById('source'))!;
    expect(after.id, before.id);
    expect(after.name, 'Renewal');
    expect(after.storagePath, '${root.path}/Renewal.pdf');
    expect(await original.exists(), isFalse);
    expect(await File(after.storagePath).readAsBytes(), bytes);
    expect(await db.query('documents'), hasLength(1));
    expect(await db.rawQuery('PRAGMA foreign_key_check'), isEmpty);
  });

  test('renaming a private folder updates nested document locators without changing identities', () async {
    await db.insert('folders', {'id': 'parent', 'name': 'Original',
      'created_at': stamp, 'updated_at': stamp});
    await db.insert('folders', {'id': 'child', 'name': 'Child', 'parent_id': 'parent',
      'created_at': stamp, 'updated_at': stamp});
    final original = File('${root.path}/DocsGrid/PDFs/Original/Child/Policy.pdf');
    await original.parent.create(recursive: true);
    await original.writeAsString('%PDF-1.4\nfixture\n%%EOF');
    final bytes = await original.readAsBytes();
    await db.insert('documents', {'id': 'policy', 'name': 'Policy',
      'storage_uri': original.path, 'folder_id': 'child', 'size_bytes': bytes.length,
      'created_at': stamp, 'updated_at': stamp});
    final folders = FolderRepository(database: database);
    await folders.rename('parent', 'Renamed');
    final row = (await db.query('documents')).single;
    expect(row['id'], 'policy');
    expect(row['folder_id'], 'child');
    expect(row['storage_uri'], '${root.path}/DocsGrid/PDFs/Renamed/Child/Policy.pdf');
    expect(await original.exists(), isFalse);
    expect(await File(row['storage_uri'] as String).readAsBytes(), bytes);
    expect((await db.query('folders', where: 'id = ?', whereArgs: ['parent'])).single['name'], 'Renamed');
    final pins = QuickAccessRepository(database: database);
    expect((await pins.folderPath('child')).map((f) => f.name), ['Renamed', 'Child']);
    expect(await db.rawQuery('PRAGMA foreign_key_check'), isEmpty);
  });

  test('clearing Recent keeps favorites, recycled records and PDF contents intact', () async {
    final a = await insertPdf('a', 'Policy', favorite: true, opened: stamp);
    final b = await insertPdf('b', 'Recycled', deleted: true, opened: stamp);
    final bytesA = await a.readAsBytes();
    final bytesB = await b.readAsBytes();
    final repo = DocumentRepository(database: database);
    await repo.clearOpenedHistory();
    expect(await repo.listPage(recentOnly: true).then((p) => p.items), isEmpty);
    expect((await repo.listAllStarred()).single.id, 'a');
    final rows = await db.query('documents', orderBy: 'id');
    expect(rows.first['last_opened_at'], isNull);
    expect(rows.last['last_opened_at'], stamp);
    expect(rows.last['deleted_at'], stamp);
    expect(await a.readAsBytes(), bytesA);
    expect(await b.readAsBytes(), bytesB);
  });

  test('Quick Access rejects stale order and inaccessible folders without mutating saved shortcuts', () async {
    await db.insert('folders', {'id': 'a', 'name': 'Active', 'created_at': stamp, 'updated_at': stamp});
    await db.insert('folders', {'id': 'b', 'name': 'Deleted', 'created_at': stamp,
      'updated_at': stamp, 'deleted_at': stamp});
    final repo = QuickAccessRepository(database: database);
    const a = QuickPin(PinKind.folder, 'a');
    const b = QuickPin(PinKind.folder, 'b');
    const c = QuickPin(PinKind.category, 'insurance');
    await repo.pin(a);
    await repo.pin(c);
    await expectLater(repo.pin(b), throwsStateError);
    await expectLater(repo.reorder([a, a]), throwsStateError);
    await expectLater(repo.reorder([a]), throwsStateError);
    await expectLater(repo.reorder([a, b]), throwsStateError);
    expect((await repo.list()).map((p) => p.key), [a.key, c.key]);
    expect((await repo.choices(PinKind.folder)).map((p) => p.id), ['a']);
    await expectLater(repo.folderPath('b'), throwsStateError);
    expect(await db.query('folders'), hasLength(2));
  });


  test('Scanner import rejects invalid headers before creating any destination', () async {
    final source = File('${root.path}/invalid.pdf');
    await source.writeAsString('not a PDF');
    final repo = DocumentRepository(database: database);
    await expectLater(repo.importScannedPdf(source), throwsStateError);
    expect(await db.query('documents'), isEmpty);
    expect(await source.readAsString(), 'not a PDF');
    await expectLater(repo.importScannedPdf(File('${root.path}/absent.pdf')), throwsStateError);
    await expectLater(repo.importScannedPdf(source, sourceType: 'share', shareImportId: 'bad'), throwsArgumentError);
    expect(await db.query('documents'), isEmpty);
  });

  test('Scanner imports verified bytes exactly once and reports committed document identity', () async {
    final source = File('${root.path}/scanner.pdf');
    await source.writeAsString('%PDF-1.4\nscanner content\n%%EOF');
    final before = await source.readAsBytes();
    final repo = DocumentRepository(database: database);
    final ids = <String>[];
    final first = await repo.importScannedPdf(source, displayName: 'Imported policy', onImportedDocumentId: ids.add);
    expect(first.added, 1);
    expect(ids, hasLength(1));
    final row = (await db.query('documents')).single;
    expect(row['id'], ids.single);
    expect(row['name'], 'Imported policy');
    expect(row['sha256'], sha256.convert(before).toString());
    expect(await File(row['storage_uri'] as String).readAsBytes(), before);
    final second = await repo.importScannedPdf(source, onImportedDocumentId: ids.add);
    expect(second.duplicates, 1);
    expect(ids, hasLength(1));
    expect(await db.query('documents'), hasLength(1));
    expect(await source.readAsBytes(), before);
  });

  test('Trash restoration rejects altered bytes and preserves the archived record', () async {
    final source = await insertPdf('restore-check', 'Policy', deleted: true);
    final before = await source.readAsBytes();
    await db.update('documents', {'sha256': sha256.convert(before).toString()},
        where: 'id = ?', whereArgs: ['restore-check']);
    final repo = DocumentRepository(database: database);
    final record = (await repo.listTrash()).single;
    await source.writeAsString('%PDF-1.4 changed');
    await expectLater(repo.restoreFromTrash(record), throwsStateError);
    expect((await db.query('documents')).single['deleted_at'], stamp);
    expect(await repo.trashCount(), 1);
    expect(await source.readAsString(), '%PDF-1.4 changed');
    await source.writeAsBytes(before);
    await repo.restoreFromTrash(record);
    expect(await repo.trashCount(), 0);
    expect((await repo.getById('restore-check'))!.id, 'restore-check');
    expect(await source.readAsBytes(), before);
  });

  test('Opening or starring a stale recycled record cannot resurrect it', () async {
    final source = await insertPdf('stale-star', 'Policy');
    final repo = DocumentRepository(database: database);
    final active = (await repo.getById('stale-star'))!;
    await db.update('documents', {'deleted_at': stamp}, where: 'id = ?', whereArgs: ['stale-star']);
    await repo.setFavorite(active, true);
    await repo.markOpened(active);
    final row = (await db.query('documents')).single;
    expect(row['deleted_at'], stamp);
    expect(row['is_favorite'], 0);
    expect(row['last_opened_at'], isNull);
    expect(await repo.listAllStarred(), isEmpty);
    expect(await source.exists(), isTrue);
  });

}
