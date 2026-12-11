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
  final pdfDigests = <String, String>{};
  Map<String, Object?> entry(String name, String uri, bool directory) =>
      {'name': name, 'uri': uri, 'isDirectory': directory};

  void install() {
    dirs.clear(); contents.clear(); calls.clear(); denied.clear(); pdfDigests.clear();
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
      if (call.method == 'sha256Pdf') {
        final digest = pdfDigests[uri];
        if (digest == null) {
          throw PlatformException(code: 'NOT_FOUND');
        }
        return digest;
      }
      if (call.method == 'deletePdf') {
        if (dirs[uri]?.isNotEmpty == true || pdfDigests.containsKey(uri)) {
          throw StateError('Fixture refuses to delete retained content');
        }
        dirs.remove(uri);
        for (final children in dirs.values) {
          children.removeWhere((row) => row['uri'] == uri);
        }
        return true;
      }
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



  group('Verified portable snapshot restore using actual database and provider boundary', () {
    const library = 'content://fixture/library';
    const documents = 'content://fixture/documents';
    const sourcePdf = 'content://fixture/retained-policy';
    final bytes = '%PDF-1.4\nportable recovery fixture\n%%EOF'.codeUnits;
    final digest = sha256.convert(bytes).toString();
    final missingDigest = sha256.convert('absent PDF'.codeUnits).toString();

    DocumentToolsService restoreService() => DocumentToolsService(
      database: database,
      snapshotLocations: () async => {
        'databaseUri': parent, 'libraryUri': library, 'documentsUri': documents,
      },
    );

    void provider({bool found = true}) {
      install();
      dirs[library] = [];
      dirs[documents] = [
        if (found) entry('Original.pdf', sourcePdf, false),
        entry('unrelated.txt', 'content://fixture/unrelated', false),
      ];
      if (found) {
        pdfDigests[sourcePdf] = digest;
      }
    }

    Map<String, Object?> folderRow(String id, String name, {String? parentId}) => {
      'id': id, 'name': name, 'parent_id': parentId,
      'created_at': stamp, 'updated_at': stamp,
    };

    Map<String, Object?> docRow(String id, String hash, {String? folderId, String? categoryId}) => {
      'id': id, 'name': 'Restored policy', 'original_name': 'Original.pdf',
      'storage_uri': 'file:///old-device/Original.pdf',
      'relative_path': 'Original.pdf', 'size_bytes': bytes.length,
      'sha256': hash, 'folder_id': folderId, 'category_id': categoryId,
      'created_at': stamp, 'updated_at': stamp, 'is_favorite': 1,
      'metadata_json': '{"audit_note":"retain"}',
    };

    Map<String, List<Map<String, Object?>>> relatedRows() => {
      'folders': [
        folderRow('old-child', 'Renewals', parentId: 'old-parent'),
        folderRow('old-parent', 'Policies'),
      ],
      'documents': [
        docRow('old-policy', digest, folderId: 'old-child', categoryId: 'old-category'),
        docRow('missing-policy', missingDigest),
      ],
      'categories': [
        {'id': 'old-category', 'name': 'Audit policies', 'created_at': stamp, 'is_builtin': 0},
      ],
      'tags': [
        {'id': 'old-tag', 'name': 'Audit renewals', 'created_at': stamp},
      ],
      'document_tags': [
        {'document_id': 'old-policy', 'tag_id': 'old-tag'},
      ],
      'reminders': [
        {'id': 'old-reminder', 'document_id': 'old-policy', 'title': 'Renew',
          'remind_at_utc': '2035-01-01T00:00:00Z', 'timezone_id': 'UTC',
          'next_fire_at_utc': '2035-01-01T00:00:00Z', 'enabled': 0,
          'status': 'scheduled', 'created_at': stamp, 'updated_at': stamp},
      ],
      'history': [
        {'id': 'old-history', 'document_id': 'old-policy', 'action': 'imported',
          'details_json': '{}', 'created_at': stamp},
      ],
      'settings': [
        {'key': 'audit_snapshot_setting', 'value_json': '"saved"', 'updated_at': stamp},
      ],
      'document_text_index': [
        {'document_id': 'old-policy', 'extracted_text': 'Verified policy',
          'indexed_at': stamp, 'page_count': 1},
      ],
      'smart_collections': [
        {'id': 'old-collection', 'name': 'Audit policies collection',
          'query_text': 'policy', 'favorites_only': 1,
          'created_at': stamp, 'updated_at': stamp},
      ],
    };

    Future<Map<String, int>> restore() => restoreService().restoreLatestPortableMetadataSnapshot(
        sourceLocations: {'databaseUri': parent});

    test('Full portable restore relinks original PDF by hash, recreates hierarchy and preserves all metadata', () async {
      provider();
      final rows = relatedRows();
      snapshot('snapshot_restore', rows);
      final originalMetadata = Map<String, String>.of(contents);
      final result = await restore();
      expect(result['documentsAdded'], 2);
      expect(result['documentsLinked'], 1);
      expect(result['pdfsMissing'], 1);
      expect(result['folders'], 2);
      final restored = (await db.query('documents', where: 'id = ?', whereArgs: ['old-policy'])).single;
      expect(restored['storage_uri'], sourcePdf);
      expect(restored['sha256'], digest);
      expect(restored['is_favorite'], 1);
      final folders = await db.query('folders');
      final parentRow = folders.singleWhere((row) => row['name'] == 'Policies');
      final child = folders.singleWhere((row) => row['name'] == 'Renewals');
      expect(child['parent_id'], parentRow['id']);
      expect(restored['folder_id'], child['id']);
      expect(child['storage_uri_or_relative_path'], '$library/Policies/Renewals');
      expect(restored['category_id'], 'old-category');
      expect((await db.query('document_tags')).single['tag_id'], 'old-tag');
      expect((await db.query('reminders')).single['document_id'], 'old-policy');
      expect((await db.query('history', where: 'id = ?', whereArgs: ['old-history'])).single['document_id'], 'old-policy');
      expect((await db.query('document_text_index')).single['extracted_text'], 'Verified policy');
      expect((await db.query('settings', where: 'key = ?', whereArgs: ['audit_snapshot_setting'])).single['value_json'], '"saved"');
      expect((await db.query('smart_collections', where: 'id = ?', whereArgs: ['old-collection'])).single['query_text'], 'policy');
      final missing = (await db.query('documents', where: 'id = ?', whereArgs: ['missing-policy'])).single;
      expect(jsonDecode(missing['metadata_json'] as String)['docsGridRecoveryStatus'], 'pdf_missing_relink_required');
      expect(await db.rawQuery('PRAGMA foreign_key_check'), isEmpty);
      expect(pdfDigests[sourcePdf], digest);
      expect(contents, originalMetadata);
      expect(calls, isNot(contains('deletePdf')));
    });

    test('Repeated snapshot restore reuses existing document and folder identities instead of adding duplicate records', () async {
      provider();
      snapshot('snapshot_repeat', relatedRows());
      await restore();
      final folderIds = (await db.query('folders')).map((r) => r['id']).toSet();
      final result = await restore();
      expect(result['documentsAdded'], 0);
      expect(result['documentsLinked'], 1);
      expect(result['pdfsMissing'], 1);
      expect(await db.query('documents'), hasLength(2));
      expect((await db.query('folders')).map((r) => r['id']).toSet(), folderIds);
      expect(await db.query('document_tags'), hasLength(1));
      expect(await db.query('reminders'), hasLength(1));
      expect(await db.query('history', where: 'id = ?', whereArgs: ['old-history']), hasLength(1));
      expect(pdfDigests[sourcePdf], digest);
      expect(await db.rawQuery('PRAGMA foreign_key_check'), isEmpty);
    });

    test('Existing matching hash clears missing marker and preserves unrelated personal metadata', () async {
      provider();
      final file = await insertPdf('existing-policy', 'Live policy');
      await db.update('documents', {'sha256': digest, 'storage_uri': 'missing://existing-policy',
        'metadata_json': '{"docsGridRecoveryStatus":"pdf_missing_relink_required","personal":"keep"}'});
      snapshot('snapshot_repair', {'documents': [docRow('old-policy', digest)]});
      final before = await file.readAsBytes();
      final result = await restore();
      expect(result['documentsAdded'], 0);
      expect(result['documentsLinked'], 1);
      final row = (await db.query('documents')).single;
      expect(row['id'], 'existing-policy');
      expect(row['name'], 'Live policy');
      expect(row['storage_uri'], sourcePdf);
      expect(jsonDecode(row['metadata_json'] as String), {'personal': 'keep'});
      expect(await file.readAsBytes(), before);
      expect(pdfDigests[sourcePdf], digest);
    });

    test('Existing local PDF verified by its saved hash remains usable even without a matching provider entry', () async {
      provider(found: false);
      final file = await insertPdf('live-local', 'Live local');
      final original = await file.readAsBytes();
      final hash = sha256.convert(original).toString();
      await db.update('documents', {'sha256': hash,
        'metadata_json': '{"docsGridRecoveryStatus":"pdf_missing_relink_required","note":"keep"}'});
      snapshot('snapshot_local', {'documents': [docRow('snapshot-local', hash)]});
      final result = await restore();
      expect(result['documentsAdded'], 0);
      expect(result['documentsLinked'], 1);
      expect(result['pdfsMissing'], 0);
      final row = (await db.query('documents')).single;
      expect(row['id'], 'live-local');
      expect(row['storage_uri'], file.path);
      expect(jsonDecode(row['metadata_json'] as String), {'note': 'keep'});
      expect(await file.readAsBytes(), original);
    });

    test('Existing same-hash record with unavailable locator remains explicitly marked for relinking', () async {
      provider(found: false);
      final file = await insertPdf('live-missing', 'Live missing');
      await file.delete();
      await db.update('documents', {'sha256': digest, 'metadata_json': '{"personal":"keep"}'});
      snapshot('snapshot_missing', {'documents': [docRow('snapshot-policy', digest)]});
      final result = await restore();
      expect(result['documentsAdded'], 0);
      expect(result['documentsLinked'], 0);
      expect(result['pdfsMissing'], 1);
      final row = (await db.query('documents')).single;
      expect(row['id'], 'live-missing');
      expect(jsonDecode(row['metadata_json'] as String), {
        'personal': 'keep', 'docsGridRecoveryStatus': 'pdf_missing_relink_required',
      });
      expect(await file.exists(), isFalse);
    });

    test('Document ID collision remaps imported tag, OCR and reminder links without replacing current document', () async {
      provider();
      final file = await insertPdf('old-policy', 'Unrelated live PDF');
      final original = await file.readAsBytes();
      final liveHash = sha256.convert(original).toString();
      await db.update('documents', {'sha256': liveHash});
      snapshot('snapshot_collision', relatedRows());
      final result = await restore();
      expect(result['documentsAdded'], 2);
      final originalRow = (await db.query('documents', where: 'id = ?', whereArgs: ['old-policy'])).single;
      expect(originalRow['sha256'], liveHash);
      expect(originalRow['storage_uri'], file.path);
      final imported = (await db.query('documents', where: 'sha256 = ?', whereArgs: [digest])).single;
      expect(imported['id'], isNot('old-policy'));
      expect(imported['storage_uri'], sourcePdf);
      expect((await db.query('document_tags')).single['document_id'], imported['id']);
      expect((await db.query('reminders')).single['document_id'], imported['id']);
      expect((await db.query('document_text_index')).single['document_id'], imported['id']);
      expect(await file.readAsBytes(), original);
      expect(await db.rawQuery('PRAGMA foreign_key_check'), isEmpty);
    });

    test('Snapshot same-name label and folder remap preserves active identities and configured settings', () async {
      provider();
      dirs[library] = [entry('Policies', '$library/Policies', true)];
      dirs['$library/Policies'] = [];
      await db.insert('folders', folderRow('live-parent', 'Policies'));
      await db.insert('categories', {'id': 'live-category', 'name': 'Audit policies', 'created_at': stamp});
      await db.insert('tags', {'id': 'live-tag', 'name': 'Audit renewals', 'created_at': stamp});
      await db.insert('settings', {'key': 'audit_snapshot_setting', 'value_json': '"live"', 'updated_at': stamp});
      snapshot('snapshot_remap', relatedRows());
      await restore();
      final rows = await db.query('folders');
      expect(rows, hasLength(2));
      expect(rows.singleWhere((r) => r['name'] == 'Policies')['id'], 'live-parent');
      expect(rows.singleWhere((r) => r['name'] == 'Renewals')['parent_id'], 'live-parent');
      expect((await db.query('documents', where: 'id = ?', whereArgs: ['old-policy'])).single['category_id'], 'live-category');
      expect((await db.query('document_tags')).single['tag_id'], 'live-tag');
      expect((await db.query('settings', where: 'key = ?', whereArgs: ['audit_snapshot_setting'])).single['value_json'], '"live"');
      expect(await db.rawQuery('PRAGMA foreign_key_check'), isEmpty);
    });

    test('Provider hash read failure cannot falsely link a PDF that could not be verified', () async {
      provider();
      denied.add(sourcePdf);
      snapshot('snapshot_denied_hash', {'documents': [docRow('old-policy', digest)]});
      final result = await restore();
      expect(result['documentsAdded'], 1);
      expect(result['documentsLinked'], 0);
      expect(result['pdfsMissing'], 1);
      final row = (await db.query('documents')).single;
      expect(row['storage_uri'], isNull);
      expect(jsonDecode(row['metadata_json'] as String)['docsGridRecoveryStatus'], 'pdf_missing_relink_required');
      expect(pdfDigests[sourcePdf], digest);
      expect(calls, isNot(contains('deletePdf')));
    });

    test('Database rollback deletes only empty folders created during restore and retains provider PDF', () async {
      provider();
      await db.execute("CREATE TRIGGER reject_audit_restore BEFORE INSERT ON documents "
          "BEGIN SELECT RAISE(ABORT, 'fixture restore rollback'); END");
      snapshot('snapshot_rollback', relatedRows());
      final original = Map<String, String>.of(contents);
      await expectLater(restore(), throwsA(isA<DatabaseException>()));
      expect(await db.query('documents'), isEmpty);
      expect(await db.query('folders'), isEmpty);
      expect(await db.query('reminders'), isEmpty);
      expect(dirs[library], isEmpty);
      expect(dirs.containsKey('$library/Policies'), isFalse);
      expect(dirs.containsKey('$library/Policies/Renewals'), isFalse);
      expect(calls.where((name) => name == 'deletePdf'), hasLength(2));
      expect(contents, original);
      expect(pdfDigests[sourcePdf], digest);
    });

    test('Missing verified snapshot fails before any provider directory creation or database mutation', () async {
      provider();
      final file = await insertPdf('keep', 'Keep original');
      final original = await file.readAsBytes();
      final before = await db.query('documents');
      await expectLater(restore(), throwsStateError);
      expect(await db.query('documents'), before);
      expect(await file.readAsBytes(), original);
      expect(calls, isNot(contains('createDirectory')));
      expect(calls, isNot(contains('deletePdf')));
    });
  });

}
