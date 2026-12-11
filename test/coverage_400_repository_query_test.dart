import 'dart:io';

import 'package:docs_grid/core/database/app_database.dart';
import 'package:docs_grid/features/documents/data/document_repository.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory root;
  late Database db;
  late DocumentRepository repo;
  const stamp = '2026-01-01T00:00:00.000Z';
  const paths = MethodChannel('plugins.flutter.io/path_provider');
  final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  const ordered = ['i','f','e','b','a','h','j','k','c','d'];
  const favorites = {'a','c','f','i','j'};
  const opened = {'a','b','e','f','i'};
  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  });
  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    root = await Directory.systemTemp.createTemp('docsgrid_query_matrix_');
    messenger.setMockMethodCallHandler(paths, (call) async {
      if (call.method == 'getApplicationDocumentsDirectory' ||
          call.method == 'getTemporaryDirectory' ||
          call.method == 'getApplicationSupportDirectory') {
        return root.path;
      }
      throw MissingPluginException(call.method);
    });
    final schema = AppDatabase.forTesting(() => throw StateError('unused'));
    final database = AppDatabase.forTesting(() =>
        schema.openProductionSchemaForTesting('${root.path}/library.db'));
    db = await database.database;
    repo = DocumentRepository(database: database);
    await db.insert('categories', {'id':'cat-fixture','name':'Insurance%','created_at':stamp,'is_builtin':0});
    await db.insert('tags', {'id':'tag-fixture','name':'renewal_tag','created_at':stamp});
    await db.insert('folders', {'id':'folder-fixture','name':'Folder_A','created_at':stamp,'updated_at':stamp});
    final names = {
      'a':'Policy% 2026', 'b':'PolicyX 2026', 'c':'Invoice_2026',
      'd':'InvoiceA2026', 'e':'Annual', 'f':'Report',
      'g':'Policy% draft', 'h':r'Cash\Book', 'i':'CashBook',
      'j':'Duplicate', 'k':'Duplicate',
    };
    final times = {'a':1,'b':2,'e':3,'f':4,'i':6,'g':7};
    for (final entry in names.entries) {
      final id = entry.key;
      final file = File('${root.path}/$id.pdf');
      await file.writeAsString('%PDF-1.4 $id');
      final day = times[id];
      await db.insert('documents', {
        'id':id,'name':entry.value,'storage_uri':file.path,
        'size_bytes':await file.length(),'created_at':stamp,'updated_at':stamp,
        'last_opened_at':day == null ? null : DateTime.utc(2026,1,day).toIso8601String(),
        'deleted_at':id == 'g' ? stamp : null,
        'is_favorite':favorites.contains(id) || id == 'g' ? 1 : 0,
        'category_id': {'a','e'}.contains(id) ? 'cat-fixture' : null,
        'folder_id': {'a','f'}.contains(id) ? 'folder-fixture' : null,
      });
      if ({'a','b','c'}.contains(id)) {
        await db.insert('document_tags', {'document_id':id,'tag_id':'tag-fixture'});
      }
    }
  });
  tearDown(() async {
    await db.close();
    messenger.setMockMethodCallHandler(paths, null);
    await root.delete(recursive: true);
  });
  bool included(String id, bool favorite, bool recent) =>
      (!favorite || favorites.contains(id)) && (!recent || opened.contains(id));
  test('SQL literal search "" favorite=false recent=false', () async {
    final before = await db.query('documents');
    final expected = <String>['i','f','e','b','a','h','j','k','c','d'].where((id) => included(id, false, false)).toSet();
    final results = await repo.list(query: '', favoritesOnly: false, recentOnly: false);
    expect(results.map((d) => d.id).toSet(), expected);
    expect(results.length, expected.length);
    final page = await repo.listPage(query: '', favoritesOnly: false, recentOnly: false, pageSize: 100);
    expect(page.items.map((d) => d.id).toSet(), expected);
    expect(page.items.length, expected.length);
    expect(page.hasMore, isFalse);
    expect(await db.query('documents'), before);
  });

  test('SQL literal search "" favorite=false recent=true', () async {
    final before = await db.query('documents');
    final expected = <String>['i','f','e','b','a','h','j','k','c','d'].where((id) => included(id, false, true)).toSet();
    final results = await repo.list(query: '', favoritesOnly: false, recentOnly: true);
    expect(results.map((d) => d.id).toSet(), expected);
    expect(results.length, expected.length);
    final page = await repo.listPage(query: '', favoritesOnly: false, recentOnly: true, pageSize: 100);
    expect(page.items.map((d) => d.id).toSet(), expected);
    expect(page.items.length, expected.length);
    expect(page.hasMore, isFalse);
    expect(await db.query('documents'), before);
  });

  test('SQL literal search "" favorite=true recent=false', () async {
    final before = await db.query('documents');
    final expected = <String>['i','f','e','b','a','h','j','k','c','d'].where((id) => included(id, true, false)).toSet();
    final results = await repo.list(query: '', favoritesOnly: true, recentOnly: false);
    expect(results.map((d) => d.id).toSet(), expected);
    expect(results.length, expected.length);
    final page = await repo.listPage(query: '', favoritesOnly: true, recentOnly: false, pageSize: 100);
    expect(page.items.map((d) => d.id).toSet(), expected);
    expect(page.items.length, expected.length);
    expect(page.hasMore, isFalse);
    expect(await db.query('documents'), before);
  });

  test('SQL literal search "" favorite=true recent=true', () async {
    final before = await db.query('documents');
    final expected = <String>['i','f','e','b','a','h','j','k','c','d'].where((id) => included(id, true, true)).toSet();
    final results = await repo.list(query: '', favoritesOnly: true, recentOnly: true);
    expect(results.map((d) => d.id).toSet(), expected);
    expect(results.length, expected.length);
    final page = await repo.listPage(query: '', favoritesOnly: true, recentOnly: true, pageSize: 100);
    expect(page.items.map((d) => d.id).toSet(), expected);
    expect(page.items.length, expected.length);
    expect(page.hasMore, isFalse);
    expect(await db.query('documents'), before);
  });

  test('SQL literal search "Policy%" favorite=false recent=false', () async {
    final before = await db.query('documents');
    final expected = <String>['a'].where((id) => included(id, false, false)).toSet();
    final results = await repo.list(query: 'Policy%', favoritesOnly: false, recentOnly: false);
    expect(results.map((d) => d.id).toSet(), expected);
    expect(results.length, expected.length);
    final page = await repo.listPage(query: 'Policy%', favoritesOnly: false, recentOnly: false, pageSize: 100);
    expect(page.items.map((d) => d.id).toSet(), expected);
    expect(page.items.length, expected.length);
    expect(page.hasMore, isFalse);
    expect(await db.query('documents'), before);
  });

  test('SQL literal search "Policy%" favorite=false recent=true', () async {
    final before = await db.query('documents');
    final expected = <String>['a'].where((id) => included(id, false, true)).toSet();
    final results = await repo.list(query: 'Policy%', favoritesOnly: false, recentOnly: true);
    expect(results.map((d) => d.id).toSet(), expected);
    expect(results.length, expected.length);
    final page = await repo.listPage(query: 'Policy%', favoritesOnly: false, recentOnly: true, pageSize: 100);
    expect(page.items.map((d) => d.id).toSet(), expected);
    expect(page.items.length, expected.length);
    expect(page.hasMore, isFalse);
    expect(await db.query('documents'), before);
  });

  test('SQL literal search "Policy%" favorite=true recent=false', () async {
    final before = await db.query('documents');
    final expected = <String>['a'].where((id) => included(id, true, false)).toSet();
    final results = await repo.list(query: 'Policy%', favoritesOnly: true, recentOnly: false);
    expect(results.map((d) => d.id).toSet(), expected);
    expect(results.length, expected.length);
    final page = await repo.listPage(query: 'Policy%', favoritesOnly: true, recentOnly: false, pageSize: 100);
    expect(page.items.map((d) => d.id).toSet(), expected);
    expect(page.items.length, expected.length);
    expect(page.hasMore, isFalse);
    expect(await db.query('documents'), before);
  });

  test('SQL literal search "Policy%" favorite=true recent=true', () async {
    final before = await db.query('documents');
    final expected = <String>['a'].where((id) => included(id, true, true)).toSet();
    final results = await repo.list(query: 'Policy%', favoritesOnly: true, recentOnly: true);
    expect(results.map((d) => d.id).toSet(), expected);
    expect(results.length, expected.length);
    final page = await repo.listPage(query: 'Policy%', favoritesOnly: true, recentOnly: true, pageSize: 100);
    expect(page.items.map((d) => d.id).toSet(), expected);
    expect(page.items.length, expected.length);
    expect(page.hasMore, isFalse);
    expect(await db.query('documents'), before);
  });

  test('SQL literal search "Invoice_" favorite=false recent=false', () async {
    final before = await db.query('documents');
    final expected = <String>['c'].where((id) => included(id, false, false)).toSet();
    final results = await repo.list(query: 'Invoice_', favoritesOnly: false, recentOnly: false);
    expect(results.map((d) => d.id).toSet(), expected);
    expect(results.length, expected.length);
    final page = await repo.listPage(query: 'Invoice_', favoritesOnly: false, recentOnly: false, pageSize: 100);
    expect(page.items.map((d) => d.id).toSet(), expected);
    expect(page.items.length, expected.length);
    expect(page.hasMore, isFalse);
    expect(await db.query('documents'), before);
  });

  test('SQL literal search "Invoice_" favorite=false recent=true', () async {
    final before = await db.query('documents');
    final expected = <String>['c'].where((id) => included(id, false, true)).toSet();
    final results = await repo.list(query: 'Invoice_', favoritesOnly: false, recentOnly: true);
    expect(results.map((d) => d.id).toSet(), expected);
    expect(results.length, expected.length);
    final page = await repo.listPage(query: 'Invoice_', favoritesOnly: false, recentOnly: true, pageSize: 100);
    expect(page.items.map((d) => d.id).toSet(), expected);
    expect(page.items.length, expected.length);
    expect(page.hasMore, isFalse);
    expect(await db.query('documents'), before);
  });

  test('SQL literal search "Invoice_" favorite=true recent=false', () async {
    final before = await db.query('documents');
    final expected = <String>['c'].where((id) => included(id, true, false)).toSet();
    final results = await repo.list(query: 'Invoice_', favoritesOnly: true, recentOnly: false);
    expect(results.map((d) => d.id).toSet(), expected);
    expect(results.length, expected.length);
    final page = await repo.listPage(query: 'Invoice_', favoritesOnly: true, recentOnly: false, pageSize: 100);
    expect(page.items.map((d) => d.id).toSet(), expected);
    expect(page.items.length, expected.length);
    expect(page.hasMore, isFalse);
    expect(await db.query('documents'), before);
  });

  test('SQL literal search "Invoice_" favorite=true recent=true', () async {
    final before = await db.query('documents');
    final expected = <String>['c'].where((id) => included(id, true, true)).toSet();
    final results = await repo.list(query: 'Invoice_', favoritesOnly: true, recentOnly: true);
    expect(results.map((d) => d.id).toSet(), expected);
    expect(results.length, expected.length);
    final page = await repo.listPage(query: 'Invoice_', favoritesOnly: true, recentOnly: true, pageSize: 100);
    expect(page.items.map((d) => d.id).toSet(), expected);
    expect(page.items.length, expected.length);
    expect(page.hasMore, isFalse);
    expect(await db.query('documents'), before);
  });

  test('SQL literal search "Insurance%" favorite=false recent=false', () async {
    final before = await db.query('documents');
    final expected = <String>['e','a'].where((id) => included(id, false, false)).toSet();
    final results = await repo.list(query: 'Insurance%', favoritesOnly: false, recentOnly: false);
    expect(results.map((d) => d.id).toSet(), expected);
    expect(results.length, expected.length);
    final page = await repo.listPage(query: 'Insurance%', favoritesOnly: false, recentOnly: false, pageSize: 100);
    expect(page.items.map((d) => d.id).toSet(), expected);
    expect(page.items.length, expected.length);
    expect(page.hasMore, isFalse);
    expect(await db.query('documents'), before);
  });

  test('SQL literal search "Insurance%" favorite=false recent=true', () async {
    final before = await db.query('documents');
    final expected = <String>['e','a'].where((id) => included(id, false, true)).toSet();
    final results = await repo.list(query: 'Insurance%', favoritesOnly: false, recentOnly: true);
    expect(results.map((d) => d.id).toSet(), expected);
    expect(results.length, expected.length);
    final page = await repo.listPage(query: 'Insurance%', favoritesOnly: false, recentOnly: true, pageSize: 100);
    expect(page.items.map((d) => d.id).toSet(), expected);
    expect(page.items.length, expected.length);
    expect(page.hasMore, isFalse);
    expect(await db.query('documents'), before);
  });

  test('SQL literal search "Insurance%" favorite=true recent=false', () async {
    final before = await db.query('documents');
    final expected = <String>['e','a'].where((id) => included(id, true, false)).toSet();
    final results = await repo.list(query: 'Insurance%', favoritesOnly: true, recentOnly: false);
    expect(results.map((d) => d.id).toSet(), expected);
    expect(results.length, expected.length);
    final page = await repo.listPage(query: 'Insurance%', favoritesOnly: true, recentOnly: false, pageSize: 100);
    expect(page.items.map((d) => d.id).toSet(), expected);
    expect(page.items.length, expected.length);
    expect(page.hasMore, isFalse);
    expect(await db.query('documents'), before);
  });

  test('SQL literal search "Insurance%" favorite=true recent=true', () async {
    final before = await db.query('documents');
    final expected = <String>['e','a'].where((id) => included(id, true, true)).toSet();
    final results = await repo.list(query: 'Insurance%', favoritesOnly: true, recentOnly: true);
    expect(results.map((d) => d.id).toSet(), expected);
    expect(results.length, expected.length);
    final page = await repo.listPage(query: 'Insurance%', favoritesOnly: true, recentOnly: true, pageSize: 100);
    expect(page.items.map((d) => d.id).toSet(), expected);
    expect(page.items.length, expected.length);
    expect(page.hasMore, isFalse);
    expect(await db.query('documents'), before);
  });

  test('SQL literal search "renewal_tag" favorite=false recent=false', () async {
    final before = await db.query('documents');
    final expected = <String>['b','a','c'].where((id) => included(id, false, false)).toSet();
    final results = await repo.list(query: 'renewal_tag', favoritesOnly: false, recentOnly: false);
    expect(results.map((d) => d.id).toSet(), expected);
    expect(results.length, expected.length);
    final page = await repo.listPage(query: 'renewal_tag', favoritesOnly: false, recentOnly: false, pageSize: 100);
    expect(page.items.map((d) => d.id).toSet(), expected);
    expect(page.items.length, expected.length);
    expect(page.hasMore, isFalse);
    expect(await db.query('documents'), before);
  });

  test('SQL literal search "renewal_tag" favorite=false recent=true', () async {
    final before = await db.query('documents');
    final expected = <String>['b','a','c'].where((id) => included(id, false, true)).toSet();
    final results = await repo.list(query: 'renewal_tag', favoritesOnly: false, recentOnly: true);
    expect(results.map((d) => d.id).toSet(), expected);
    expect(results.length, expected.length);
    final page = await repo.listPage(query: 'renewal_tag', favoritesOnly: false, recentOnly: true, pageSize: 100);
    expect(page.items.map((d) => d.id).toSet(), expected);
    expect(page.items.length, expected.length);
    expect(page.hasMore, isFalse);
    expect(await db.query('documents'), before);
  });

  test('SQL literal search "renewal_tag" favorite=true recent=false', () async {
    final before = await db.query('documents');
    final expected = <String>['b','a','c'].where((id) => included(id, true, false)).toSet();
    final results = await repo.list(query: 'renewal_tag', favoritesOnly: true, recentOnly: false);
    expect(results.map((d) => d.id).toSet(), expected);
    expect(results.length, expected.length);
    final page = await repo.listPage(query: 'renewal_tag', favoritesOnly: true, recentOnly: false, pageSize: 100);
    expect(page.items.map((d) => d.id).toSet(), expected);
    expect(page.items.length, expected.length);
    expect(page.hasMore, isFalse);
    expect(await db.query('documents'), before);
  });

  test('SQL literal search "renewal_tag" favorite=true recent=true', () async {
    final before = await db.query('documents');
    final expected = <String>['b','a','c'].where((id) => included(id, true, true)).toSet();
    final results = await repo.list(query: 'renewal_tag', favoritesOnly: true, recentOnly: true);
    expect(results.map((d) => d.id).toSet(), expected);
    expect(results.length, expected.length);
    final page = await repo.listPage(query: 'renewal_tag', favoritesOnly: true, recentOnly: true, pageSize: 100);
    expect(page.items.map((d) => d.id).toSet(), expected);
    expect(page.items.length, expected.length);
    expect(page.hasMore, isFalse);
    expect(await db.query('documents'), before);
  });

  test('SQL literal search "Folder_A" favorite=false recent=false', () async {
    final before = await db.query('documents');
    final expected = <String>['f','a'].where((id) => included(id, false, false)).toSet();
    final results = await repo.list(query: 'Folder_A', favoritesOnly: false, recentOnly: false);
    expect(results.map((d) => d.id).toSet(), expected);
    expect(results.length, expected.length);
    final page = await repo.listPage(query: 'Folder_A', favoritesOnly: false, recentOnly: false, pageSize: 100);
    expect(page.items.map((d) => d.id).toSet(), expected);
    expect(page.items.length, expected.length);
    expect(page.hasMore, isFalse);
    expect(await db.query('documents'), before);
  });

  test('SQL literal search "Folder_A" favorite=false recent=true', () async {
    final before = await db.query('documents');
    final expected = <String>['f','a'].where((id) => included(id, false, true)).toSet();
    final results = await repo.list(query: 'Folder_A', favoritesOnly: false, recentOnly: true);
    expect(results.map((d) => d.id).toSet(), expected);
    expect(results.length, expected.length);
    final page = await repo.listPage(query: 'Folder_A', favoritesOnly: false, recentOnly: true, pageSize: 100);
    expect(page.items.map((d) => d.id).toSet(), expected);
    expect(page.items.length, expected.length);
    expect(page.hasMore, isFalse);
    expect(await db.query('documents'), before);
  });

  test('SQL literal search "Folder_A" favorite=true recent=false', () async {
    final before = await db.query('documents');
    final expected = <String>['f','a'].where((id) => included(id, true, false)).toSet();
    final results = await repo.list(query: 'Folder_A', favoritesOnly: true, recentOnly: false);
    expect(results.map((d) => d.id).toSet(), expected);
    expect(results.length, expected.length);
    final page = await repo.listPage(query: 'Folder_A', favoritesOnly: true, recentOnly: false, pageSize: 100);
    expect(page.items.map((d) => d.id).toSet(), expected);
    expect(page.items.length, expected.length);
    expect(page.hasMore, isFalse);
    expect(await db.query('documents'), before);
  });

  test('SQL literal search "Folder_A" favorite=true recent=true', () async {
    final before = await db.query('documents');
    final expected = <String>['f','a'].where((id) => included(id, true, true)).toSet();
    final results = await repo.list(query: 'Folder_A', favoritesOnly: true, recentOnly: true);
    expect(results.map((d) => d.id).toSet(), expected);
    expect(results.length, expected.length);
    final page = await repo.listPage(query: 'Folder_A', favoritesOnly: true, recentOnly: true, pageSize: 100);
    expect(page.items.map((d) => d.id).toSet(), expected);
    expect(page.items.length, expected.length);
    expect(page.hasMore, isFalse);
    expect(await db.query('documents'), before);
  });

  test('SQL literal search "Cash\\\\" favorite=false recent=false', () async {
    final before = await db.query('documents');
    final expected = <String>['h'].where((id) => included(id, false, false)).toSet();
    final results = await repo.list(query: 'Cash\\', favoritesOnly: false, recentOnly: false);
    expect(results.map((d) => d.id).toSet(), expected);
    expect(results.length, expected.length);
    final page = await repo.listPage(query: 'Cash\\', favoritesOnly: false, recentOnly: false, pageSize: 100);
    expect(page.items.map((d) => d.id).toSet(), expected);
    expect(page.items.length, expected.length);
    expect(page.hasMore, isFalse);
    expect(await db.query('documents'), before);
  });

  test('SQL literal search "Cash\\\\" favorite=false recent=true', () async {
    final before = await db.query('documents');
    final expected = <String>['h'].where((id) => included(id, false, true)).toSet();
    final results = await repo.list(query: 'Cash\\', favoritesOnly: false, recentOnly: true);
    expect(results.map((d) => d.id).toSet(), expected);
    expect(results.length, expected.length);
    final page = await repo.listPage(query: 'Cash\\', favoritesOnly: false, recentOnly: true, pageSize: 100);
    expect(page.items.map((d) => d.id).toSet(), expected);
    expect(page.items.length, expected.length);
    expect(page.hasMore, isFalse);
    expect(await db.query('documents'), before);
  });

  test('SQL literal search "Cash\\\\" favorite=true recent=false', () async {
    final before = await db.query('documents');
    final expected = <String>['h'].where((id) => included(id, true, false)).toSet();
    final results = await repo.list(query: 'Cash\\', favoritesOnly: true, recentOnly: false);
    expect(results.map((d) => d.id).toSet(), expected);
    expect(results.length, expected.length);
    final page = await repo.listPage(query: 'Cash\\', favoritesOnly: true, recentOnly: false, pageSize: 100);
    expect(page.items.map((d) => d.id).toSet(), expected);
    expect(page.items.length, expected.length);
    expect(page.hasMore, isFalse);
    expect(await db.query('documents'), before);
  });

  test('SQL literal search "Cash\\\\" favorite=true recent=true', () async {
    final before = await db.query('documents');
    final expected = <String>['h'].where((id) => included(id, true, true)).toSet();
    final results = await repo.list(query: 'Cash\\', favoritesOnly: true, recentOnly: true);
    expect(results.map((d) => d.id).toSet(), expected);
    expect(results.length, expected.length);
    final page = await repo.listPage(query: 'Cash\\', favoritesOnly: true, recentOnly: true, pageSize: 100);
    expect(page.items.map((d) => d.id).toSet(), expected);
    expect(page.items.length, expected.length);
    expect(page.hasMore, isFalse);
    expect(await db.query('documents'), before);
  });

  test('SQL literal search "not present" favorite=false recent=false', () async {
    final before = await db.query('documents');
    final expected = <String>[].where((id) => included(id, false, false)).toSet();
    final results = await repo.list(query: 'not present', favoritesOnly: false, recentOnly: false);
    expect(results.map((d) => d.id).toSet(), expected);
    expect(results.length, expected.length);
    final page = await repo.listPage(query: 'not present', favoritesOnly: false, recentOnly: false, pageSize: 100);
    expect(page.items.map((d) => d.id).toSet(), expected);
    expect(page.items.length, expected.length);
    expect(page.hasMore, isFalse);
    expect(await db.query('documents'), before);
  });

  test('SQL literal search "not present" favorite=false recent=true', () async {
    final before = await db.query('documents');
    final expected = <String>[].where((id) => included(id, false, true)).toSet();
    final results = await repo.list(query: 'not present', favoritesOnly: false, recentOnly: true);
    expect(results.map((d) => d.id).toSet(), expected);
    expect(results.length, expected.length);
    final page = await repo.listPage(query: 'not present', favoritesOnly: false, recentOnly: true, pageSize: 100);
    expect(page.items.map((d) => d.id).toSet(), expected);
    expect(page.items.length, expected.length);
    expect(page.hasMore, isFalse);
    expect(await db.query('documents'), before);
  });

  test('SQL literal search "not present" favorite=true recent=false', () async {
    final before = await db.query('documents');
    final expected = <String>[].where((id) => included(id, true, false)).toSet();
    final results = await repo.list(query: 'not present', favoritesOnly: true, recentOnly: false);
    expect(results.map((d) => d.id).toSet(), expected);
    expect(results.length, expected.length);
    final page = await repo.listPage(query: 'not present', favoritesOnly: true, recentOnly: false, pageSize: 100);
    expect(page.items.map((d) => d.id).toSet(), expected);
    expect(page.items.length, expected.length);
    expect(page.hasMore, isFalse);
    expect(await db.query('documents'), before);
  });

  test('SQL literal search "not present" favorite=true recent=true', () async {
    final before = await db.query('documents');
    final expected = <String>[].where((id) => included(id, true, true)).toSet();
    final results = await repo.list(query: 'not present', favoritesOnly: true, recentOnly: true);
    expect(results.map((d) => d.id).toSet(), expected);
    expect(results.length, expected.length);
    final page = await repo.listPage(query: 'not present', favoritesOnly: true, recentOnly: true, pageSize: 100);
    expect(page.items.map((d) => d.id).toSet(), expected);
    expect(page.items.length, expected.length);
    expect(page.hasMore, isFalse);
    expect(await db.query('documents'), before);
  });

  test('SQL keyset page size 1 favorite=false recent=false', () async {
    final before = await db.query('documents');
    final expected = ordered.where((id) => included(id, false, false)).toList();
    final actual = <String>[];
    DocumentPageCursor? cursor;
    for (var step = 0; step < 20; step++) {
      final page = await repo.listPage(pageSize: 1, favoritesOnly: false, recentOnly: false, cursor: cursor);
      expect(page.items.length, lessThanOrEqualTo(1));
      actual.addAll(page.items.map((d) => d.id));
      if (!page.hasMore) {
        expect(page.nextCursor, isNull);
        break;
      }
      expect(page.nextCursor, isNotNull);
      cursor = page.nextCursor;
    }
    expect(actual, expected);
    expect(actual.toSet().length, actual.length);
    expect(await db.query('documents'), before);
  });

  test('SQL keyset page size 1 favorite=false recent=true', () async {
    final before = await db.query('documents');
    final expected = ordered.where((id) => included(id, false, true)).toList();
    final actual = <String>[];
    DocumentPageCursor? cursor;
    for (var step = 0; step < 20; step++) {
      final page = await repo.listPage(pageSize: 1, favoritesOnly: false, recentOnly: true, cursor: cursor);
      expect(page.items.length, lessThanOrEqualTo(1));
      actual.addAll(page.items.map((d) => d.id));
      if (!page.hasMore) {
        expect(page.nextCursor, isNull);
        break;
      }
      expect(page.nextCursor, isNotNull);
      cursor = page.nextCursor;
    }
    expect(actual, expected);
    expect(actual.toSet().length, actual.length);
    expect(await db.query('documents'), before);
  });

  test('SQL keyset page size 1 favorite=true recent=false', () async {
    final before = await db.query('documents');
    final expected = ordered.where((id) => included(id, true, false)).toList();
    final actual = <String>[];
    DocumentPageCursor? cursor;
    for (var step = 0; step < 20; step++) {
      final page = await repo.listPage(pageSize: 1, favoritesOnly: true, recentOnly: false, cursor: cursor);
      expect(page.items.length, lessThanOrEqualTo(1));
      actual.addAll(page.items.map((d) => d.id));
      if (!page.hasMore) {
        expect(page.nextCursor, isNull);
        break;
      }
      expect(page.nextCursor, isNotNull);
      cursor = page.nextCursor;
    }
    expect(actual, expected);
    expect(actual.toSet().length, actual.length);
    expect(await db.query('documents'), before);
  });

  test('SQL keyset page size 1 favorite=true recent=true', () async {
    final before = await db.query('documents');
    final expected = ordered.where((id) => included(id, true, true)).toList();
    final actual = <String>[];
    DocumentPageCursor? cursor;
    for (var step = 0; step < 20; step++) {
      final page = await repo.listPage(pageSize: 1, favoritesOnly: true, recentOnly: true, cursor: cursor);
      expect(page.items.length, lessThanOrEqualTo(1));
      actual.addAll(page.items.map((d) => d.id));
      if (!page.hasMore) {
        expect(page.nextCursor, isNull);
        break;
      }
      expect(page.nextCursor, isNotNull);
      cursor = page.nextCursor;
    }
    expect(actual, expected);
    expect(actual.toSet().length, actual.length);
    expect(await db.query('documents'), before);
  });

  test('SQL keyset page size 2 favorite=false recent=false', () async {
    final before = await db.query('documents');
    final expected = ordered.where((id) => included(id, false, false)).toList();
    final actual = <String>[];
    DocumentPageCursor? cursor;
    for (var step = 0; step < 20; step++) {
      final page = await repo.listPage(pageSize: 2, favoritesOnly: false, recentOnly: false, cursor: cursor);
      expect(page.items.length, lessThanOrEqualTo(2));
      actual.addAll(page.items.map((d) => d.id));
      if (!page.hasMore) {
        expect(page.nextCursor, isNull);
        break;
      }
      expect(page.nextCursor, isNotNull);
      cursor = page.nextCursor;
    }
    expect(actual, expected);
    expect(actual.toSet().length, actual.length);
    expect(await db.query('documents'), before);
  });

  test('SQL keyset page size 2 favorite=false recent=true', () async {
    final before = await db.query('documents');
    final expected = ordered.where((id) => included(id, false, true)).toList();
    final actual = <String>[];
    DocumentPageCursor? cursor;
    for (var step = 0; step < 20; step++) {
      final page = await repo.listPage(pageSize: 2, favoritesOnly: false, recentOnly: true, cursor: cursor);
      expect(page.items.length, lessThanOrEqualTo(2));
      actual.addAll(page.items.map((d) => d.id));
      if (!page.hasMore) {
        expect(page.nextCursor, isNull);
        break;
      }
      expect(page.nextCursor, isNotNull);
      cursor = page.nextCursor;
    }
    expect(actual, expected);
    expect(actual.toSet().length, actual.length);
    expect(await db.query('documents'), before);
  });

  test('SQL keyset page size 2 favorite=true recent=false', () async {
    final before = await db.query('documents');
    final expected = ordered.where((id) => included(id, true, false)).toList();
    final actual = <String>[];
    DocumentPageCursor? cursor;
    for (var step = 0; step < 20; step++) {
      final page = await repo.listPage(pageSize: 2, favoritesOnly: true, recentOnly: false, cursor: cursor);
      expect(page.items.length, lessThanOrEqualTo(2));
      actual.addAll(page.items.map((d) => d.id));
      if (!page.hasMore) {
        expect(page.nextCursor, isNull);
        break;
      }
      expect(page.nextCursor, isNotNull);
      cursor = page.nextCursor;
    }
    expect(actual, expected);
    expect(actual.toSet().length, actual.length);
    expect(await db.query('documents'), before);
  });

  test('SQL keyset page size 2 favorite=true recent=true', () async {
    final before = await db.query('documents');
    final expected = ordered.where((id) => included(id, true, true)).toList();
    final actual = <String>[];
    DocumentPageCursor? cursor;
    for (var step = 0; step < 20; step++) {
      final page = await repo.listPage(pageSize: 2, favoritesOnly: true, recentOnly: true, cursor: cursor);
      expect(page.items.length, lessThanOrEqualTo(2));
      actual.addAll(page.items.map((d) => d.id));
      if (!page.hasMore) {
        expect(page.nextCursor, isNull);
        break;
      }
      expect(page.nextCursor, isNotNull);
      cursor = page.nextCursor;
    }
    expect(actual, expected);
    expect(actual.toSet().length, actual.length);
    expect(await db.query('documents'), before);
  });

  test('SQL keyset page size 3 favorite=false recent=false', () async {
    final before = await db.query('documents');
    final expected = ordered.where((id) => included(id, false, false)).toList();
    final actual = <String>[];
    DocumentPageCursor? cursor;
    for (var step = 0; step < 20; step++) {
      final page = await repo.listPage(pageSize: 3, favoritesOnly: false, recentOnly: false, cursor: cursor);
      expect(page.items.length, lessThanOrEqualTo(3));
      actual.addAll(page.items.map((d) => d.id));
      if (!page.hasMore) {
        expect(page.nextCursor, isNull);
        break;
      }
      expect(page.nextCursor, isNotNull);
      cursor = page.nextCursor;
    }
    expect(actual, expected);
    expect(actual.toSet().length, actual.length);
    expect(await db.query('documents'), before);
  });

  test('SQL keyset page size 3 favorite=false recent=true', () async {
    final before = await db.query('documents');
    final expected = ordered.where((id) => included(id, false, true)).toList();
    final actual = <String>[];
    DocumentPageCursor? cursor;
    for (var step = 0; step < 20; step++) {
      final page = await repo.listPage(pageSize: 3, favoritesOnly: false, recentOnly: true, cursor: cursor);
      expect(page.items.length, lessThanOrEqualTo(3));
      actual.addAll(page.items.map((d) => d.id));
      if (!page.hasMore) {
        expect(page.nextCursor, isNull);
        break;
      }
      expect(page.nextCursor, isNotNull);
      cursor = page.nextCursor;
    }
    expect(actual, expected);
    expect(actual.toSet().length, actual.length);
    expect(await db.query('documents'), before);
  });

  test('SQL keyset page size 3 favorite=true recent=false', () async {
    final before = await db.query('documents');
    final expected = ordered.where((id) => included(id, true, false)).toList();
    final actual = <String>[];
    DocumentPageCursor? cursor;
    for (var step = 0; step < 20; step++) {
      final page = await repo.listPage(pageSize: 3, favoritesOnly: true, recentOnly: false, cursor: cursor);
      expect(page.items.length, lessThanOrEqualTo(3));
      actual.addAll(page.items.map((d) => d.id));
      if (!page.hasMore) {
        expect(page.nextCursor, isNull);
        break;
      }
      expect(page.nextCursor, isNotNull);
      cursor = page.nextCursor;
    }
    expect(actual, expected);
    expect(actual.toSet().length, actual.length);
    expect(await db.query('documents'), before);
  });

  test('SQL keyset page size 3 favorite=true recent=true', () async {
    final before = await db.query('documents');
    final expected = ordered.where((id) => included(id, true, true)).toList();
    final actual = <String>[];
    DocumentPageCursor? cursor;
    for (var step = 0; step < 20; step++) {
      final page = await repo.listPage(pageSize: 3, favoritesOnly: true, recentOnly: true, cursor: cursor);
      expect(page.items.length, lessThanOrEqualTo(3));
      actual.addAll(page.items.map((d) => d.id));
      if (!page.hasMore) {
        expect(page.nextCursor, isNull);
        break;
      }
      expect(page.nextCursor, isNotNull);
      cursor = page.nextCursor;
    }
    expect(actual, expected);
    expect(actual.toSet().length, actual.length);
    expect(await db.query('documents'), before);
  });

  test('SQL keyset page size 4 favorite=false recent=false', () async {
    final before = await db.query('documents');
    final expected = ordered.where((id) => included(id, false, false)).toList();
    final actual = <String>[];
    DocumentPageCursor? cursor;
    for (var step = 0; step < 20; step++) {
      final page = await repo.listPage(pageSize: 4, favoritesOnly: false, recentOnly: false, cursor: cursor);
      expect(page.items.length, lessThanOrEqualTo(4));
      actual.addAll(page.items.map((d) => d.id));
      if (!page.hasMore) {
        expect(page.nextCursor, isNull);
        break;
      }
      expect(page.nextCursor, isNotNull);
      cursor = page.nextCursor;
    }
    expect(actual, expected);
    expect(actual.toSet().length, actual.length);
    expect(await db.query('documents'), before);
  });

  test('SQL keyset page size 4 favorite=false recent=true', () async {
    final before = await db.query('documents');
    final expected = ordered.where((id) => included(id, false, true)).toList();
    final actual = <String>[];
    DocumentPageCursor? cursor;
    for (var step = 0; step < 20; step++) {
      final page = await repo.listPage(pageSize: 4, favoritesOnly: false, recentOnly: true, cursor: cursor);
      expect(page.items.length, lessThanOrEqualTo(4));
      actual.addAll(page.items.map((d) => d.id));
      if (!page.hasMore) {
        expect(page.nextCursor, isNull);
        break;
      }
      expect(page.nextCursor, isNotNull);
      cursor = page.nextCursor;
    }
    expect(actual, expected);
    expect(actual.toSet().length, actual.length);
    expect(await db.query('documents'), before);
  });

  test('SQL keyset page size 4 favorite=true recent=false', () async {
    final before = await db.query('documents');
    final expected = ordered.where((id) => included(id, true, false)).toList();
    final actual = <String>[];
    DocumentPageCursor? cursor;
    for (var step = 0; step < 20; step++) {
      final page = await repo.listPage(pageSize: 4, favoritesOnly: true, recentOnly: false, cursor: cursor);
      expect(page.items.length, lessThanOrEqualTo(4));
      actual.addAll(page.items.map((d) => d.id));
      if (!page.hasMore) {
        expect(page.nextCursor, isNull);
        break;
      }
      expect(page.nextCursor, isNotNull);
      cursor = page.nextCursor;
    }
    expect(actual, expected);
    expect(actual.toSet().length, actual.length);
    expect(await db.query('documents'), before);
  });

  test('SQL keyset page size 4 favorite=true recent=true', () async {
    final before = await db.query('documents');
    final expected = ordered.where((id) => included(id, true, true)).toList();
    final actual = <String>[];
    DocumentPageCursor? cursor;
    for (var step = 0; step < 20; step++) {
      final page = await repo.listPage(pageSize: 4, favoritesOnly: true, recentOnly: true, cursor: cursor);
      expect(page.items.length, lessThanOrEqualTo(4));
      actual.addAll(page.items.map((d) => d.id));
      if (!page.hasMore) {
        expect(page.nextCursor, isNull);
        break;
      }
      expect(page.nextCursor, isNotNull);
      cursor = page.nextCursor;
    }
    expect(actual, expected);
    expect(actual.toSet().length, actual.length);
    expect(await db.query('documents'), before);
  });

  test('SQL keyset page size 5 favorite=false recent=false', () async {
    final before = await db.query('documents');
    final expected = ordered.where((id) => included(id, false, false)).toList();
    final actual = <String>[];
    DocumentPageCursor? cursor;
    for (var step = 0; step < 20; step++) {
      final page = await repo.listPage(pageSize: 5, favoritesOnly: false, recentOnly: false, cursor: cursor);
      expect(page.items.length, lessThanOrEqualTo(5));
      actual.addAll(page.items.map((d) => d.id));
      if (!page.hasMore) {
        expect(page.nextCursor, isNull);
        break;
      }
      expect(page.nextCursor, isNotNull);
      cursor = page.nextCursor;
    }
    expect(actual, expected);
    expect(actual.toSet().length, actual.length);
    expect(await db.query('documents'), before);
  });

  test('SQL keyset page size 5 favorite=false recent=true', () async {
    final before = await db.query('documents');
    final expected = ordered.where((id) => included(id, false, true)).toList();
    final actual = <String>[];
    DocumentPageCursor? cursor;
    for (var step = 0; step < 20; step++) {
      final page = await repo.listPage(pageSize: 5, favoritesOnly: false, recentOnly: true, cursor: cursor);
      expect(page.items.length, lessThanOrEqualTo(5));
      actual.addAll(page.items.map((d) => d.id));
      if (!page.hasMore) {
        expect(page.nextCursor, isNull);
        break;
      }
      expect(page.nextCursor, isNotNull);
      cursor = page.nextCursor;
    }
    expect(actual, expected);
    expect(actual.toSet().length, actual.length);
    expect(await db.query('documents'), before);
  });

  test('SQL keyset page size 5 favorite=true recent=false', () async {
    final before = await db.query('documents');
    final expected = ordered.where((id) => included(id, true, false)).toList();
    final actual = <String>[];
    DocumentPageCursor? cursor;
    for (var step = 0; step < 20; step++) {
      final page = await repo.listPage(pageSize: 5, favoritesOnly: true, recentOnly: false, cursor: cursor);
      expect(page.items.length, lessThanOrEqualTo(5));
      actual.addAll(page.items.map((d) => d.id));
      if (!page.hasMore) {
        expect(page.nextCursor, isNull);
        break;
      }
      expect(page.nextCursor, isNotNull);
      cursor = page.nextCursor;
    }
    expect(actual, expected);
    expect(actual.toSet().length, actual.length);
    expect(await db.query('documents'), before);
  });

  test('SQL keyset page size 5 favorite=true recent=true', () async {
    final before = await db.query('documents');
    final expected = ordered.where((id) => included(id, true, true)).toList();
    final actual = <String>[];
    DocumentPageCursor? cursor;
    for (var step = 0; step < 20; step++) {
      final page = await repo.listPage(pageSize: 5, favoritesOnly: true, recentOnly: true, cursor: cursor);
      expect(page.items.length, lessThanOrEqualTo(5));
      actual.addAll(page.items.map((d) => d.id));
      if (!page.hasMore) {
        expect(page.nextCursor, isNull);
        break;
      }
      expect(page.nextCursor, isNotNull);
      cursor = page.nextCursor;
    }
    expect(actual, expected);
    expect(actual.toSet().length, actual.length);
    expect(await db.query('documents'), before);
  });

  test('SQL keyset page size 7 favorite=false recent=false', () async {
    final before = await db.query('documents');
    final expected = ordered.where((id) => included(id, false, false)).toList();
    final actual = <String>[];
    DocumentPageCursor? cursor;
    for (var step = 0; step < 20; step++) {
      final page = await repo.listPage(pageSize: 7, favoritesOnly: false, recentOnly: false, cursor: cursor);
      expect(page.items.length, lessThanOrEqualTo(7));
      actual.addAll(page.items.map((d) => d.id));
      if (!page.hasMore) {
        expect(page.nextCursor, isNull);
        break;
      }
      expect(page.nextCursor, isNotNull);
      cursor = page.nextCursor;
    }
    expect(actual, expected);
    expect(actual.toSet().length, actual.length);
    expect(await db.query('documents'), before);
  });

  test('SQL keyset page size 7 favorite=false recent=true', () async {
    final before = await db.query('documents');
    final expected = ordered.where((id) => included(id, false, true)).toList();
    final actual = <String>[];
    DocumentPageCursor? cursor;
    for (var step = 0; step < 20; step++) {
      final page = await repo.listPage(pageSize: 7, favoritesOnly: false, recentOnly: true, cursor: cursor);
      expect(page.items.length, lessThanOrEqualTo(7));
      actual.addAll(page.items.map((d) => d.id));
      if (!page.hasMore) {
        expect(page.nextCursor, isNull);
        break;
      }
      expect(page.nextCursor, isNotNull);
      cursor = page.nextCursor;
    }
    expect(actual, expected);
    expect(actual.toSet().length, actual.length);
    expect(await db.query('documents'), before);
  });

  test('SQL keyset page size 7 favorite=true recent=false', () async {
    final before = await db.query('documents');
    final expected = ordered.where((id) => included(id, true, false)).toList();
    final actual = <String>[];
    DocumentPageCursor? cursor;
    for (var step = 0; step < 20; step++) {
      final page = await repo.listPage(pageSize: 7, favoritesOnly: true, recentOnly: false, cursor: cursor);
      expect(page.items.length, lessThanOrEqualTo(7));
      actual.addAll(page.items.map((d) => d.id));
      if (!page.hasMore) {
        expect(page.nextCursor, isNull);
        break;
      }
      expect(page.nextCursor, isNotNull);
      cursor = page.nextCursor;
    }
    expect(actual, expected);
    expect(actual.toSet().length, actual.length);
    expect(await db.query('documents'), before);
  });

  test('SQL keyset page size 7 favorite=true recent=true', () async {
    final before = await db.query('documents');
    final expected = ordered.where((id) => included(id, true, true)).toList();
    final actual = <String>[];
    DocumentPageCursor? cursor;
    for (var step = 0; step < 20; step++) {
      final page = await repo.listPage(pageSize: 7, favoritesOnly: true, recentOnly: true, cursor: cursor);
      expect(page.items.length, lessThanOrEqualTo(7));
      actual.addAll(page.items.map((d) => d.id));
      if (!page.hasMore) {
        expect(page.nextCursor, isNull);
        break;
      }
      expect(page.nextCursor, isNotNull);
      cursor = page.nextCursor;
    }
    expect(actual, expected);
    expect(actual.toSet().length, actual.length);
    expect(await db.query('documents'), before);
  });

  test('SQL keyset page size 10 favorite=false recent=false', () async {
    final before = await db.query('documents');
    final expected = ordered.where((id) => included(id, false, false)).toList();
    final actual = <String>[];
    DocumentPageCursor? cursor;
    for (var step = 0; step < 20; step++) {
      final page = await repo.listPage(pageSize: 10, favoritesOnly: false, recentOnly: false, cursor: cursor);
      expect(page.items.length, lessThanOrEqualTo(10));
      actual.addAll(page.items.map((d) => d.id));
      if (!page.hasMore) {
        expect(page.nextCursor, isNull);
        break;
      }
      expect(page.nextCursor, isNotNull);
      cursor = page.nextCursor;
    }
    expect(actual, expected);
    expect(actual.toSet().length, actual.length);
    expect(await db.query('documents'), before);
  });

  test('SQL keyset page size 10 favorite=false recent=true', () async {
    final before = await db.query('documents');
    final expected = ordered.where((id) => included(id, false, true)).toList();
    final actual = <String>[];
    DocumentPageCursor? cursor;
    for (var step = 0; step < 20; step++) {
      final page = await repo.listPage(pageSize: 10, favoritesOnly: false, recentOnly: true, cursor: cursor);
      expect(page.items.length, lessThanOrEqualTo(10));
      actual.addAll(page.items.map((d) => d.id));
      if (!page.hasMore) {
        expect(page.nextCursor, isNull);
        break;
      }
      expect(page.nextCursor, isNotNull);
      cursor = page.nextCursor;
    }
    expect(actual, expected);
    expect(actual.toSet().length, actual.length);
    expect(await db.query('documents'), before);
  });

  test('SQL keyset page size 10 favorite=true recent=false', () async {
    final before = await db.query('documents');
    final expected = ordered.where((id) => included(id, true, false)).toList();
    final actual = <String>[];
    DocumentPageCursor? cursor;
    for (var step = 0; step < 20; step++) {
      final page = await repo.listPage(pageSize: 10, favoritesOnly: true, recentOnly: false, cursor: cursor);
      expect(page.items.length, lessThanOrEqualTo(10));
      actual.addAll(page.items.map((d) => d.id));
      if (!page.hasMore) {
        expect(page.nextCursor, isNull);
        break;
      }
      expect(page.nextCursor, isNotNull);
      cursor = page.nextCursor;
    }
    expect(actual, expected);
    expect(actual.toSet().length, actual.length);
    expect(await db.query('documents'), before);
  });

  test('SQL keyset page size 10 favorite=true recent=true', () async {
    final before = await db.query('documents');
    final expected = ordered.where((id) => included(id, true, true)).toList();
    final actual = <String>[];
    DocumentPageCursor? cursor;
    for (var step = 0; step < 20; step++) {
      final page = await repo.listPage(pageSize: 10, favoritesOnly: true, recentOnly: true, cursor: cursor);
      expect(page.items.length, lessThanOrEqualTo(10));
      actual.addAll(page.items.map((d) => d.id));
      if (!page.hasMore) {
        expect(page.nextCursor, isNull);
        break;
      }
      expect(page.nextCursor, isNotNull);
      cursor = page.nextCursor;
    }
    expect(actual, expected);
    expect(actual.toSet().length, actual.length);
    expect(await db.query('documents'), before);
  });

  test('SQL keyset page size 100 favorite=false recent=false', () async {
    final before = await db.query('documents');
    final expected = ordered.where((id) => included(id, false, false)).toList();
    final actual = <String>[];
    DocumentPageCursor? cursor;
    for (var step = 0; step < 20; step++) {
      final page = await repo.listPage(pageSize: 100, favoritesOnly: false, recentOnly: false, cursor: cursor);
      expect(page.items.length, lessThanOrEqualTo(100));
      actual.addAll(page.items.map((d) => d.id));
      if (!page.hasMore) {
        expect(page.nextCursor, isNull);
        break;
      }
      expect(page.nextCursor, isNotNull);
      cursor = page.nextCursor;
    }
    expect(actual, expected);
    expect(actual.toSet().length, actual.length);
    expect(await db.query('documents'), before);
  });

  test('SQL keyset page size 100 favorite=false recent=true', () async {
    final before = await db.query('documents');
    final expected = ordered.where((id) => included(id, false, true)).toList();
    final actual = <String>[];
    DocumentPageCursor? cursor;
    for (var step = 0; step < 20; step++) {
      final page = await repo.listPage(pageSize: 100, favoritesOnly: false, recentOnly: true, cursor: cursor);
      expect(page.items.length, lessThanOrEqualTo(100));
      actual.addAll(page.items.map((d) => d.id));
      if (!page.hasMore) {
        expect(page.nextCursor, isNull);
        break;
      }
      expect(page.nextCursor, isNotNull);
      cursor = page.nextCursor;
    }
    expect(actual, expected);
    expect(actual.toSet().length, actual.length);
    expect(await db.query('documents'), before);
  });

  test('SQL keyset page size 100 favorite=true recent=false', () async {
    final before = await db.query('documents');
    final expected = ordered.where((id) => included(id, true, false)).toList();
    final actual = <String>[];
    DocumentPageCursor? cursor;
    for (var step = 0; step < 20; step++) {
      final page = await repo.listPage(pageSize: 100, favoritesOnly: true, recentOnly: false, cursor: cursor);
      expect(page.items.length, lessThanOrEqualTo(100));
      actual.addAll(page.items.map((d) => d.id));
      if (!page.hasMore) {
        expect(page.nextCursor, isNull);
        break;
      }
      expect(page.nextCursor, isNotNull);
      cursor = page.nextCursor;
    }
    expect(actual, expected);
    expect(actual.toSet().length, actual.length);
    expect(await db.query('documents'), before);
  });

  test('SQL keyset page size 100 favorite=true recent=true', () async {
    final before = await db.query('documents');
    final expected = ordered.where((id) => included(id, true, true)).toList();
    final actual = <String>[];
    DocumentPageCursor? cursor;
    for (var step = 0; step < 20; step++) {
      final page = await repo.listPage(pageSize: 100, favoritesOnly: true, recentOnly: true, cursor: cursor);
      expect(page.items.length, lessThanOrEqualTo(100));
      actual.addAll(page.items.map((d) => d.id));
      if (!page.hasMore) {
        expect(page.nextCursor, isNull);
        break;
      }
      expect(page.nextCursor, isNotNull);
      cursor = page.nextCursor;
    }
    expect(actual, expected);
    expect(actual.toSet().length, actual.length);
    expect(await db.query('documents'), before);
  });
}
