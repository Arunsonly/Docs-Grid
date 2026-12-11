import 'dart:io';
import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:docs_grid/core/database/app_database.dart';
import 'package:flutter/services.dart';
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


  const native = MethodChannel('docsgrid/storage');
  const parent = 'content://fixture/database';
  final dirs = <String, List<Map<String, Object?>>>{};
  final contents = <String, String>{};
  final calls = <String>[];
  final denied = <String>{};
  Map<String, Object?> entry(String name, String uri, bool directory) =>
      {'name': name, 'uri': uri, 'isDirectory': directory};

  void install() {
    dirs.clear(); contents.clear(); calls.clear(); denied.clear();
    dirs[parent] = [];
    messenger.setMockMethodCallHandler(native, (call) async {
      calls.add(call.method);
      final a = call.arguments as Map;
      final uri = a['uri'] as String?;
      if (denied.contains(uri)) throw PlatformException(code: 'DENIED');
      if (call.method == 'listDirectory') {
        if (!dirs.containsKey(uri)) throw PlatformException(code: 'NOT_FOUND');
        return dirs[uri];
      }
      if (call.method == 'readTextFile') return contents[uri];
      if (call.method == 'createDirectory') {
        final p = a['parentUri'] as String;
        final n = a['name'] as String;
        final child = '$p/$n';
        dirs[p]!.add(entry(n, child, true));
        dirs[child] = [];
        return child;
      }
      if (call.method == 'writeTextFile') {
        final p = a['parentUri'] as String;
        final n = a['name'] as String;
        final child = '$p/$n';
        dirs[p]!.removeWhere((e) => e['name'] == n);
        dirs[p]!.add(entry(n, child, false));
        contents[child] = a['contents'] as String;
        return child;
      }
      throw MissingPluginException(call.method);
    });
    addTearDown(() => messenger.setMockMethodCallHandler(native, null));
  }

  String snapshot(String name, Map<String, List<Map<String, Object?>>> rows,
      {String at = stamp}) {
    final uri = '$parent/$name';
    dirs[parent]!.add(entry(name, uri, true));
    final files = <Map<String, Object?>>[];
    final tables = <String, int>{};
    dirs[uri] = [];
    final all = <String, List<Map<String, Object?>>>{'folders': [], 'documents': [], ...rows};
    for (final item in all.entries) {
      final filename = '${item.key}.json';
      final text = jsonEncode(item.value);
      final bytes = utf8.encode(text);
      contents['$uri/$filename'] = text;
      dirs[uri]!.add(entry(filename, '$uri/$filename', false));
      files.add({'path': filename, 'sizeBytes': bytes.length,
        'sha256': sha256.convert(bytes).toString(), 'recordCount': item.value.length});
      tables[item.key] = item.value.length;
    }
    final manifest = <String, Object?>{'format': 'DocsGridPortableData', 'formatVersion': 1,
      'databaseSchemaVersion': 1, 'snapshotId': name, 'createdAtUtc': at,
      'app': 'DocsGrid', 'files': files, 'tables': tables};
    contents['$uri/manifest.json'] = jsonEncode(manifest);
    dirs[uri]!.add(entry('manifest.json', '$uri/manifest.json', false));
    return uri;
  }
  DocumentToolsService service() => DocumentToolsService(database: database,
      snapshotLocations: () async => {'databaseUri': parent, 'libraryUri': 'content://fixture/library'});
  Future<String?> verify() => service().verifyLatestPortableMetadataSnapshot(
      sourceLocations: {'databaseUri': parent});
  test('Snapshot discovery prefers a populated recovery point over an empty newer one', () async {
    install();
    snapshot('snapshot_old', {'documents': [{'id': 'policy'}]});
    snapshot('snapshot_new', {}, at: '2026-02-01T00:00:00Z');
    expect(await verify(), 'snapshot_old');
    expect(calls, isNot(contains('deletePdf')));
  });

  test('Snapshot discovery uses total records to break equal document counts', () async {
    install();
    snapshot('snapshot_a', {'documents': [{'id': 'policy'}]});
    snapshot('snapshot_b', {'documents': [{'id': 'policy'}], 'settings': [{'key': 'choice', 'value': 'x'}]});
    expect(await verify(), 'snapshot_b');
  });

  test('Snapshot discovery uses manifest time rather than directory ordering for equal counts', () async {
    install();
    snapshot('snapshot_z', {}, at: '2026-01-01T00:00:00Z');
    snapshot('snapshot_a', {}, at: '2026-02-01T00:00:00Z');
    expect(await verify(), 'snapshot_a');
  });

  test('Snapshot discovery reports no recovery point for an inaccessible root', () async {
    install();
    denied.add(parent);
    expect(await verify(), isNull);
    expect(calls, ['listDirectory']);
  });

  test('Snapshot discovery skips unowned names and non-directory entries', () async {
    install();
    dirs[parent]!.add(entry('other', 'content://fixture/other', true));
    dirs[parent]!.add(entry('snapshot_file', 'content://fixture/file', false));
    expect(await verify(), isNull);
    expect(calls, ['listDirectory']);
  });

  test('Snapshot discovery rejects duplicate document identity without mutating either recovery point', () async {
    install();
    snapshot('snapshot_good', {});
    final bad = snapshot('snapshot_z_bad', {'documents': [{'id': 'a'}, {'id': 'a'}]});
    final before = Map<String, String>.from(contents);
    expect(await verify(), 'snapshot_good');
    expect(contents, before);
    expect(dirs.containsKey(bad), isTrue);
    expect(calls, isNot(contains('deletePdf')));
  });

  test('Snapshot discovery rejects blank document identity without mutating either recovery point', () async {
    install();
    snapshot('snapshot_good', {});
    final bad = snapshot('snapshot_z_bad', {'documents': [{'id': ' '}]});
    final before = Map<String, String>.from(contents);
    expect(await verify(), 'snapshot_good');
    expect(contents, before);
    expect(dirs.containsKey(bad), isTrue);
    expect(calls, isNot(contains('deletePdf')));
  });

  test('Snapshot discovery rejects orphan document folder without mutating either recovery point', () async {
    install();
    snapshot('snapshot_good', {});
    final bad = snapshot('snapshot_z_bad', {'documents': [{'id': 'a', 'folder_id': 'missing'}]});
    final before = Map<String, String>.from(contents);
    expect(await verify(), 'snapshot_good');
    expect(contents, before);
    expect(dirs.containsKey(bad), isTrue);
    expect(calls, isNot(contains('deletePdf')));
  });

  test('Snapshot discovery rejects orphan document category without mutating either recovery point', () async {
    install();
    snapshot('snapshot_good', {});
    final bad = snapshot('snapshot_z_bad', {'documents': [{'id': 'a', 'category_id': 'missing'}]});
    final before = Map<String, String>.from(contents);
    expect(await verify(), 'snapshot_good');
    expect(contents, before);
    expect(dirs.containsKey(bad), isTrue);
    expect(calls, isNot(contains('deletePdf')));
  });

  test('Snapshot discovery rejects duplicate category identity without mutating either recovery point', () async {
    install();
    snapshot('snapshot_good', {});
    final bad = snapshot('snapshot_z_bad', {'categories': [{'id': 'a'}, {'id': 'a'}]});
    final before = Map<String, String>.from(contents);
    expect(await verify(), 'snapshot_good');
    expect(contents, before);
    expect(dirs.containsKey(bad), isTrue);
    expect(calls, isNot(contains('deletePdf')));
  });

  test('Snapshot discovery rejects duplicate tag identity without mutating either recovery point', () async {
    install();
    snapshot('snapshot_good', {});
    final bad = snapshot('snapshot_z_bad', {'tags': [{'id': 'a'}, {'id': 'a'}]});
    final before = Map<String, String>.from(contents);
    expect(await verify(), 'snapshot_good');
    expect(contents, before);
    expect(dirs.containsKey(bad), isTrue);
    expect(calls, isNot(contains('deletePdf')));
  });

  test('Snapshot discovery rejects orphan tag assignment without mutating either recovery point', () async {
    install();
    snapshot('snapshot_good', {});
    final bad = snapshot('snapshot_z_bad', {'document_tags': [{'document_id': 'missing', 'tag_id': 'missing'}]});
    final before = Map<String, String>.from(contents);
    expect(await verify(), 'snapshot_good');
    expect(contents, before);
    expect(dirs.containsKey(bad), isTrue);
    expect(calls, isNot(contains('deletePdf')));
  });

  test('Snapshot discovery rejects orphan reminder reference without mutating either recovery point', () async {
    install();
    snapshot('snapshot_good', {});
    final bad = snapshot('snapshot_z_bad', {'reminders': [{'id': 'r', 'document_id': 'missing'}]});
    final before = Map<String, String>.from(contents);
    expect(await verify(), 'snapshot_good');
    expect(contents, before);
    expect(dirs.containsKey(bad), isTrue);
    expect(calls, isNot(contains('deletePdf')));
  });

  test('Snapshot discovery rejects orphan activity reference without mutating either recovery point', () async {
    install();
    snapshot('snapshot_good', {});
    final bad = snapshot('snapshot_z_bad', {'history': [{'id': 'h', 'document_id': 'missing'}]});
    final before = Map<String, String>.from(contents);
    expect(await verify(), 'snapshot_good');
    expect(contents, before);
    expect(dirs.containsKey(bad), isTrue);
    expect(calls, isNot(contains('deletePdf')));
  });

  test('Snapshot discovery rejects orphan text index without mutating either recovery point', () async {
    install();
    snapshot('snapshot_good', {});
    final bad = snapshot('snapshot_z_bad', {'document_text_index': [{'document_id': 'missing'}]});
    final before = Map<String, String>.from(contents);
    expect(await verify(), 'snapshot_good');
    expect(contents, before);
    expect(dirs.containsKey(bad), isTrue);
    expect(calls, isNot(contains('deletePdf')));
  });

  test('Snapshot discovery rejects duplicate setting key without mutating either recovery point', () async {
    install();
    snapshot('snapshot_good', {});
    final bad = snapshot('snapshot_z_bad', {'settings': [{'key': 'a'}, {'key': 'a'}]});
    final before = Map<String, String>.from(contents);
    expect(await verify(), 'snapshot_good');
    expect(contents, before);
    expect(dirs.containsKey(bad), isTrue);
    expect(calls, isNot(contains('deletePdf')));
  });

  test('Snapshot discovery rejects cyclic folder graph without mutating either recovery point', () async {
    install();
    snapshot('snapshot_good', {});
    final bad = snapshot('snapshot_z_bad', {'folders': [{'id': 'f', 'name': 'Folder', 'parent_id': 'f'}]});
    final before = Map<String, String>.from(contents);
    expect(await verify(), 'snapshot_good');
    expect(contents, before);
    expect(dirs.containsKey(bad), isTrue);
    expect(calls, isNot(contains('deletePdf')));
  });

  test('Snapshot discovery rejects unsupported table without mutating either recovery point', () async {
    install();
    snapshot('snapshot_good', {});
    final bad = snapshot('snapshot_z_bad', {'foreign_table': [{'id': 'x'}]});
    final before = Map<String, String>.from(contents);
    expect(await verify(), 'snapshot_good');
    expect(contents, before);
    expect(dirs.containsKey(bad), isTrue);
    expect(calls, isNot(contains('deletePdf')));
  });

  test('Snapshot discovery skips altered table bytes and retains intact older snapshot', () async {
    install();
    snapshot('snapshot_good', {});
    final bad = snapshot('snapshot_z_bad', {'documents': [{'id': 'a'}]});
    contents['$bad/documents.json'] = '[]';
    expect(await verify(), 'snapshot_good');
    expect(contents['$bad/documents.json'], '[]');
  });

  test('Snapshot discovery skips manifest presented as a directory', () async {
    install();
    snapshot('snapshot_good', {});
    final bad = snapshot('snapshot_z_bad', {'documents': [{'id': 'a'}]});
    dirs[bad]!.singleWhere((e) => e['name'] == 'manifest.json')['isDirectory'] = true;
    expect(await verify(), 'snapshot_good');
  });

  test('Snapshot discovery skips provider read failure and verifies another candidate', () async {
    install();
    snapshot('snapshot_good', {});
    final bad = snapshot('snapshot_z_bad', {'documents': [{'id': 'a'}]});
    denied.add('$bad/documents.json');
    expect(await verify(), 'snapshot_good');
  });

  test('Snapshot publication without configured database fails without writing metadata', () async {
    install();
    final s = DocumentToolsService(database: database, snapshotLocations: () async => {});
    await expectLater(s.createPortableMetadataSnapshot(), throwsStateError);
    expect(calls, isEmpty);
    expect(DocumentToolsService.snapshotDiagnostics['lastCreationResult'], 'failed');
  });

  test('Snapshot publication writes verified manifest last and leaves source PDF unchanged', () async {
    install();
    final pdf = await insertPdf('policy', 'Policy');
    final bytes = await pdf.readAsBytes();
    final name = await service().createPortableMetadataSnapshot();
    final uri = '$parent/$name';
    expect(dirs[uri]!.last['name'], 'manifest.json');
    expect(await verify(), name);
    expect(await pdf.readAsBytes(), bytes);
    expect(DocumentToolsService.snapshotDiagnostics['lastCreationResult'], 'verified');
  });

  test('Snapshot publication reuses verified clean revision rather than duplicating directory', () async {
    install();
    await insertPdf('policy', 'Policy');
    final s = service();
    final first = await s.createPortableMetadataSnapshot();
    final second = await s.createPortableMetadataSnapshot();
    expect(second, first);
    expect(dirs[parent], hasLength(1));
  });

  test('Snapshot publication makes fresh recovery point when prior manifest was damaged', () async {
    install();
    await insertPdf('policy', 'Policy');
    final s = service();
    final first = await s.createPortableMetadataSnapshot();
    contents['$parent/$first/manifest.json'] = '{}';
    final second = await s.createPortableMetadataSnapshot();
    expect(second, isNot(first));
    expect(await verify(), second);
    expect(contents['$parent/$first/manifest.json'], '{}');
  });


  group('Seven-file audit: verified legacy snapshot selection', () {
    for (final relative in ['Database', 'System/Database']) {
      test('Legacy $relative remains eligible if the active provider is inaccessible', () async {
        install();
        final uri = snapshot('snapshot_legacy', {'documents': [{'id': 'legacy-policy'}]});
        final legacyRoot = Directory('${root.path}/legacy');
        final legacyDb = Directory('${legacyRoot.path}/$relative')..createSync(recursive: true);
        dirs[legacyDb.uri.toString()] = [entry('snapshot_legacy', uri, true)];
        denied.add(parent);
        final original = Map<String, String>.of(contents);
        expect(await service().verifyLatestPortableMetadataSnapshot(
            sourceLocations: {'databaseUri': parent, 'legacyRootUri': legacyRoot.uri.toString()}),
            'snapshot_legacy');
        expect(contents, original);
        expect(calls, isNot(contains('writeTextFile')));
      });
    }

    test('Invalid legacy metadata is skipped without losing a valid active recovery point', () async {
      install();
      snapshot('snapshot_active', {'documents': [{'id': 'active-policy'}]});
      final invalid = snapshot('snapshot_legacy_bad', {'documents': [{'id': 'duplicate'}, {'id': 'duplicate'}]});
      final legacyRoot = Directory('${root.path}/legacy');
      final legacyDb = Directory('${legacyRoot.path}/Database')..createSync(recursive: true);
      dirs[legacyDb.uri.toString()] = [entry('snapshot_legacy_bad', invalid, true)];
      final original = Map<String, String>.of(contents);
      expect(await service().verifyLatestPortableMetadataSnapshot(
          sourceLocations: {'databaseUri': parent, 'legacyRootUri': legacyRoot.uri.toString()}),
          'snapshot_active');
      expect(contents, original);
    });

    test('Missing legacy directories never trigger directory creation during discovery', () async {
      install();
      final legacyRoot = Directory('${root.path}/missing-legacy');
      expect(await service().verifyLatestPortableMetadataSnapshot(
          sourceLocations: {'databaseUri': parent, 'legacyRootUri': legacyRoot.uri.toString()}),
          isNull);
      expect(await legacyRoot.exists(), isFalse);
      expect(calls, ['listDirectory']);
    });
  });

}
