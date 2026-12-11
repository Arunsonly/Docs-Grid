import 'dart:io';
import 'backup_chain_test.dart' as chain_fixture;
import 'dart:convert';
import 'package:archive/archive.dart';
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
  const provider = 'content://fixture/backups';
  final dirs = <String, List<Map<String, Object?>>>{};
  final sourceFiles = <String, File>{};
  final readUris = <String>[];
  final copiedUris = <String>[];
  final denied = <String>{};

  void install() {
    dirs.clear(); sourceFiles.clear(); readUris.clear(); copiedUris.clear(); denied.clear();
    messenger.setMockMethodCallHandler(native, (call) async {
      final a = call.arguments as Map;
      if (call.method == 'listDirectory') {
        final uri = a['uri'] as String;
        readUris.add(uri);
        if (!dirs.containsKey(uri)) throw PlatformException(code: 'DENIED');
        return dirs[uri];
      }
      if (call.method == 'copyStorageFileToPath') {
        final uri = a['sourceUri'] as String;
        copiedUris.add(uri);
        if (denied.contains(uri)) return false;
        await sourceFiles[uri]!.copy(a['destinationPath'] as String);
        return true;
      }
      throw MissingPluginException(call.method);
    });
    addTearDown(() => messenger.setMockMethodCallHandler(native, null));
  }
  Map<String, Object?> directory(String name, String uri) =>
      {'name': name, 'uri': uri, 'isDirectory': true};
  Future<Map<String, Object?>> archiveEntry(String parent, String name) async {
    final uri = '$parent/$name';
    final f = File('${root.path}/provider_${sourceFiles.length}.zip');
    await f.writeAsString('source $name');
    sourceFiles[uri] = f;
    return {'name': name, 'uri': uri, 'isDirectory': false};
  }
  DocumentToolsService service() => DocumentToolsService(database: database);
  Future<File> verifiedArchive() async {
    await insertPdf('policy', 'Policy');
    return service().createStandaloneFullBackup();
  }
  Future<File> rewrite(File original, void Function(Map<String, dynamic>, Map<String, List<int>>) mutate) async {
    final decoded = ZipDecoder().decodeBytes(await original.readAsBytes());
    final entries = <String, List<int>>{
      for (final e in decoded.files) e.name: List<int>.from(e.content as List<int>),
    };
    final manifest = jsonDecode(utf8.decode(entries['manifest.json']!)) as Map<String, dynamic>;
    mutate(manifest, entries);
    entries['manifest.json'] = utf8.encode(jsonEncode(manifest));
    final zip = Archive();
    for (final item in entries.entries) {
      zip.addFile(ArchiveFile(item.key, item.value.length, item.value));
    }
    final changed = File('${root.path}/changed.zip');
    await changed.writeAsBytes(ZipEncoder().encode(zip));
    return changed;
  }
  test('Provider archive discovery stages only owned ZIPs and keeps their originals', () async {
    install();
    dirs[provider] = [await archiveEntry(provider, 'DocsGrid_good.zip'), await archiveEntry(provider, 'Other.zip'), await archiveEntry(provider, 'DocsGrid_incomplete.zip.part'), directory('Random', '$provider/random')];
    final results = await service().listPortableBackupArchives(sourceLocations: {'fullBackupsUri': provider});
    expect(results, hasLength(1));
    expect(await results.single.readAsString(), 'source DocsGrid_good.zip');
    expect(copiedUris, ['$provider/DocsGrid_good.zip']);
    expect(await sourceFiles['$provider/DocsGrid_good.zip']!.exists(), isTrue);
  });

  test('Provider archive discovery continues after a single unreadable backup', () async {
    install();
    dirs[provider] = [await archiveEntry(provider, 'DocsGrid_denied.zip'), await archiveEntry(provider, 'DocsGrid_good.zip')];
    denied.add('$provider/DocsGrid_denied.zip');
    final results = await service().listPortableBackupArchives(sourceLocations: {'fullBackupsUri': provider});
    expect(results, hasLength(1));
    expect(await results.single.readAsString(), 'source DocsGrid_good.zip');
    expect(await sourceFiles['$provider/DocsGrid_denied.zip']!.exists(), isTrue);
  });

  test('Provider archive discovery searches only known legacy Full and Database children', () async {
    install();
    final full = '$provider/full';
    final databaseRoot = '$provider/db';
    dirs[provider] = [directory('Full', full), directory('Database', databaseRoot), directory('Unrelated', '$provider/unrelated')];
    dirs[full] = [await archiveEntry(full, 'DocsGrid_full.zip')];
    dirs[databaseRoot] = [await archiveEntry(databaseRoot, 'DocsGrid_db.zip')];
    final results = await service().listPortableBackupArchives(sourceLocations: {'backupsUri': provider});
    expect(results, hasLength(2));
    expect(readUris, isNot(contains('$provider/unrelated')));
    expect(results.map((f) => f.parent.path.split('/').last).toSet(), {'Full', 'Database'});
  });

  test('Inaccessible provider directory does not hide local verified archive', () async {
    install();
    final zip = await verifiedArchive();
    final results = await service().listPortableBackupArchives(sourceLocations: {'fullBackupsUri': provider});
    expect(results.map((f) => f.path), contains(zip.path));
    expect(readUris, [provider]);
  });

  test('Provider discovery deduplicates identical source URI in several roles', () async {
    install();
    dirs[provider] = [await archiveEntry(provider, 'DocsGrid_one.zip')];
    final results = await service().listPortableBackupArchives(sourceLocations: {'fullBackupsUri': provider, 'databaseBackupsUri': provider});
    expect(results, hasLength(1));
    expect(copiedUris, ['$provider/DocsGrid_one.zip']);
  });

  test('New provider discovery removes previous private staging without removing source', () async {
    install();
    dirs[provider] = [await archiveEntry(provider, 'DocsGrid_old.zip')];
    final first = await service().listPortableBackupArchives(sourceLocations: {'fullBackupsUri': provider});
    dirs[provider] = [await archiveEntry(provider, 'DocsGrid_new.zip')];
    final second = await service().listPortableBackupArchives(sourceLocations: {'fullBackupsUri': provider});
    expect(await first.single.exists(), isFalse);
    expect(await second.single.readAsString(), 'source DocsGrid_new.zip');
    expect(await sourceFiles['$provider/DocsGrid_old.zip']!.exists(), isTrue);
  });

  test('ZIP validation rejects non-integer database schema version and preserves live source', () async {
    final original = await verifiedArchive();
    final before = await db.query('documents');
    final changed = await rewrite(original, (m, entries) { m['databaseSchemaVersion'] = 'bad'; });
    await expectLater(service().validateBackup(changed), throwsA(isA<StateError>().having((error) => error.message, 'diagnostic', contains('database schema version is invalid'))));
    expect(await db.query('documents'), before);
    expect(await original.exists(), isTrue);
    expect(await File(before.single['storage_uri'] as String).exists(), isTrue);
  });

  test('ZIP validation rejects missing table counts and preserves live source', () async {
    final original = await verifiedArchive();
    final before = await db.query('documents');
    final changed = await rewrite(original, (m, entries) { m.remove('tables'); });
    await expectLater(service().validateBackup(changed), throwsA(isA<StateError>().having((error) => error.message, 'diagnostic', contains('missing table counts'))));
    expect(await db.query('documents'), before);
    expect(await original.exists(), isTrue);
    expect(await File(before.single['storage_uri'] as String).exists(), isTrue);
  });

  test('ZIP validation rejects invalid metadata checksum list and preserves live source', () async {
    final original = await verifiedArchive();
    final before = await db.query('documents');
    final changed = await rewrite(original, (m, entries) { m['metadataFiles'] = 'bad'; });
    await expectLater(service().validateBackup(changed), throwsA(isA<StateError>().having((error) => error.message, 'diagnostic', contains('metadata file checksums are invalid'))));
    expect(await db.query('documents'), before);
    expect(await original.exists(), isTrue);
    expect(await File(before.single['storage_uri'] as String).exists(), isTrue);
  });

  test('ZIP validation rejects duplicate metadata checksum entry and preserves live source', () async {
    final original = await verifiedArchive();
    final before = await db.query('documents');
    final changed = await rewrite(original, (m, entries) { final files = m['metadataFiles'] as List; files.add(files.first); });
    await expectLater(service().validateBackup(changed), throwsA(isA<StateError>().having((error) => error.message, 'diagnostic', contains('unsafe metadata checksum path'))));
    expect(await db.query('documents'), before);
    expect(await original.exists(), isTrue);
    expect(await File(before.single['storage_uri'] as String).exists(), isTrue);
  });

  test('ZIP validation rejects missing metadata checksum entry and preserves live source', () async {
    final original = await verifiedArchive();
    final before = await db.query('documents');
    final changed = await rewrite(original, (m, entries) { (m['metadataFiles'] as List).removeLast(); });
    await expectLater(service().validateBackup(changed), throwsA(isA<StateError>().having((error) => error.message, 'diagnostic', contains('missing a metadata checksum'))));
    expect(await db.query('documents'), before);
    expect(await original.exists(), isTrue);
    expect(await File(before.single['storage_uri'] as String).exists(), isTrue);
  });

  test('ZIP validation rejects incorrect metadata size and preserves live source', () async {
    final original = await verifiedArchive();
    final before = await db.query('documents');
    final changed = await rewrite(original, (m, entries) { final files = m['metadataFiles'] as List; files.first['sizeBytes'] = -1; });
    await expectLater(service().validateBackup(changed), throwsA(isA<StateError>().having((error) => error.message, 'diagnostic', contains('metadata integrity check failed'))));
    expect(await db.query('documents'), before);
    expect(await original.exists(), isTrue);
    expect(await File(before.single['storage_uri'] as String).exists(), isTrue);
  });

  test('ZIP validation rejects missing declared metadata file and preserves live source', () async {
    final original = await verifiedArchive();
    final before = await db.query('documents');
    final changed = await rewrite(original, (m, entries) { final files = m['metadataFiles'] as List; entries.remove(files.first['entry']); });
    await expectLater(service().validateBackup(changed), throwsA(isA<StateError>().having((error) => error.message, 'diagnostic', contains('metadata entry is missing'))));
    expect(await db.query('documents'), before);
    expect(await original.exists(), isTrue);
    expect(await File(before.single['storage_uri'] as String).exists(), isTrue);
  });

  test('ZIP validation rejects non-list payload manifest and preserves live source', () async {
    final original = await verifiedArchive();
    final before = await db.query('documents');
    final changed = await rewrite(original, (m, entries) { m['files'] = 'bad'; });
    await expectLater(service().validateBackup(changed), throwsA(isA<StateError>().having((error) => error.message, 'diagnostic', contains('file manifest is invalid'))));
    expect(await db.query('documents'), before);
    expect(await original.exists(), isTrue);
    expect(await File(before.single['storage_uri'] as String).exists(), isTrue);
  });

  test('ZIP validation rejects orphan payload identity and preserves live source', () async {
    final original = await verifiedArchive();
    final before = await db.query('documents');
    final changed = await rewrite(original, (m, entries) { (m['files'] as List).first['documentId'] = 'unrelated'; });
    await expectLater(service().validateBackup(changed), throwsA(isA<StateError>().having((error) => error.message, 'diagnostic', contains('orphaned PDF entries'))));
    expect(await db.query('documents'), before);
    expect(await original.exists(), isTrue);
    expect(await File(before.single['storage_uri'] as String).exists(), isTrue);
  });

  test('ZIP validation rejects duplicate payload identity and preserves live source', () async {
    final original = await verifiedArchive();
    final before = await db.query('documents');
    final changed = await rewrite(original, (m, entries) { final files = m['files'] as List; files.add(files.first); });
    await expectLater(service().validateBackup(changed), throwsA(isA<StateError>().having((error) => error.message, 'diagnostic', contains('duplicate PDF entries'))));
    expect(await db.query('documents'), before);
    expect(await original.exists(), isTrue);
    expect(await File(before.single['storage_uri'] as String).exists(), isTrue);
  });

  test('ZIP validation rejects unsafe payload locator and preserves live source', () async {
    final original = await verifiedArchive();
    final before = await db.query('documents');
    final changed = await rewrite(original, (m, entries) { (m['files'] as List).first['entry'] = 'outside.pdf'; });
    await expectLater(service().validateBackup(changed), throwsA(isA<StateError>().having((error) => error.message, 'diagnostic', contains('unsafe PDF entry path'))));
    expect(await db.query('documents'), before);
    expect(await original.exists(), isTrue);
    expect(await File(before.single['storage_uri'] as String).exists(), isTrue);
  });

  test('ZIP validation rejects unsupported backup payload type and preserves live source', () async {
    final original = await verifiedArchive();
    final before = await db.query('documents');
    final changed = await rewrite(original, (m, entries) { m['backupType'] = 'foreign'; });
    await expectLater(service().validateBackup(changed), throwsA(isA<StateError>().having((error) => error.message, 'diagnostic', contains('Unsupported backup payload type'))));
    expect(await db.query('documents'), before);
    expect(await original.exists(), isTrue);
    expect(await File(before.single['storage_uri'] as String).exists(), isTrue);
  });

  test('ZIP validation rejects database archive with PDF payload and preserves live source', () async {
    final original = await verifiedArchive();
    final before = await db.query('documents');
    final changed = await rewrite(original, (m, entries) { m['backupType'] = 'database'; });
    await expectLater(service().validateBackup(changed), throwsA(isA<StateError>().having((error) => error.message, 'diagnostic', contains('Database-only backup must not contain PDF'))));
    expect(await db.query('documents'), before);
    expect(await original.exists(), isTrue);
    expect(await File(before.single['storage_uri'] as String).exists(), isTrue);
  });

  test('ZIP validation rejects rescue archive missing ledger and preserves live source', () async {
    final original = await verifiedArchive();
    final before = await db.query('documents');
    final changed = await rewrite(original, (m, entries) { m['backupType'] = 'rescue'; });
    await expectLater(service().validateBackup(changed), throwsA(isA<StateError>().having((error) => error.message, 'diagnostic', contains('missing-PDF ledger'))));
    expect(await db.query('documents'), before);
    expect(await original.exists(), isTrue);
    expect(await File(before.single['storage_uri'] as String).exists(), isTrue);
  });


  test('External series picker rejects an unauthorized path before reading any file', () async {
    install();
    await expectLater(service().stageSelectedBackupChain('/untrusted/path'), throwsArgumentError);
    expect(readUris, isEmpty);
    expect(copiedUris, isEmpty);
  });

  test('External series picker rejects incremental-only folder before staging', () async {
    install();
    dirs[provider] = [await archiveEntry(provider, 'I001.zip')];
    await expectLater(service().stageSelectedBackupChain(provider), throwsStateError);
    expect(copiedUris, isEmpty);
    expect(await sourceFiles['$provider/I001.zip']!.exists(), isTrue);
  });

  test('External series picker rejects two Full roots without choosing one', () async {
    install();
    dirs[provider] = [await archiveEntry(provider, 'A001.zip'), await archiveEntry(provider, 'A002.zip')];
    await expectLater(service().stageSelectedBackupChain(provider), throwsStateError);
    expect(copiedUris, isEmpty);
    expect(sourceFiles, hasLength(2));
  });

  test('External series picker refuses unknown folder and removes private staging only', () async {
    install();
    dirs[provider] = [await archiveEntry(provider, 'A001.zip'), directory('Unexpected', '$provider/unexpected')];
    await expectLater(service().stageSelectedBackupChain(provider), throwsStateError);
    expect(await sourceFiles['$provider/A001.zip']!.readAsString(), 'source A001.zip');
    expect(root.listSync().whereType<Directory>().where((d) => d.path.contains('docsgrid_external_chain_')), isEmpty);
  });

  test('External series picker refuses unrelated file and preserves both originals', () async {
    install();
    dirs[provider] = [await archiveEntry(provider, 'A001.zip'), await archiveEntry(provider, 'unrelated.zip')];
    await expectLater(service().stageSelectedBackupChain(provider), throwsStateError);
    expect(copiedUris, ['$provider/A001.zip']);
    expect(await sourceFiles['$provider/unrelated.zip']!.readAsString(), 'source unrelated.zip');
    expect(root.listSync().whereType<Directory>().where((d) => d.path.contains('docsgrid_external_chain_')), isEmpty);
  });

  test('External series picker cleans partial copy after provider denies next member', () async {
    install();
    dirs[provider] = [await archiveEntry(provider, 'A001.zip'), await archiveEntry(provider, 'I001.zip')];
    denied.add('$provider/I001.zip');
    await expectLater(service().stageSelectedBackupChain(provider), throwsStateError);
    expect(copiedUris, ['$provider/A001.zip', '$provider/I001.zip']);
    expect(await sourceFiles['$provider/A001.zip']!.exists(), isTrue);
    expect(await sourceFiles['$provider/I001.zip']!.exists(), isTrue);
    expect(root.listSync().whereType<Directory>().where((d) => d.path.contains('docsgrid_external_chain_')), isEmpty);
  });

  test('External series picker stages verified Full and Incremental and retains provider originals', () async {
    install();
    final local = Directory('${root.path}/provider_series');
    final full = await chain_fixture.makeArchive(local, 'A001', 'A001',
        parent: null, documents: ['one'], payloadDocuments: ['one']);
    final inc = await chain_fixture.makeArchive(local, 'A001', 'I001',
        parent: 'A001', documents: ['one', 'two'], payloadDocuments: ['two']);
    sourceFiles['$provider/A001.zip'] = full;
    sourceFiles['$provider/I001.zip'] = inc;
    dirs[provider] = [
      {'name': 'A001.zip', 'uri': '$provider/A001.zip', 'isDirectory': false},
      {'name': 'I001.zip', 'uri': '$provider/I001.zip', 'isDirectory': false},
    ];
    final result = await service().stageSelectedBackupChain(provider);
    expect(result.path, endsWith('/A001/I001.zip'));
    expect(await result.readAsBytes(), await inc.readAsBytes());
    expect(await File('${result.parent.path}/A001.zip').readAsBytes(), await full.readAsBytes());
    expect(await full.exists(), isTrue);
    expect(await inc.exists(), isTrue);
    expect(await db.query('documents'), isEmpty);
  });

  test('External series picker rejects malformed base after copying and keeps source', () async {
    install();
    dirs[provider] = [await archiveEntry(provider, 'A001.zip')];
    await expectLater(service().stageSelectedBackupChain(provider), throwsA(isA<StateError>()));
    expect(copiedUris, ['$provider/A001.zip']);
    expect(await sourceFiles['$provider/A001.zip']!.readAsString(), 'source A001.zip');
    expect(root.listSync().whereType<Directory>().where((d) => d.path.contains('docsgrid_external_chain_')), isEmpty);
  });


  test('Full archive rejects negative folders count', () async {
    final original = await verifiedArchive();
    final before = await db.query('documents');
    final originalBytes = await original.readAsBytes();
    final changed = await rewrite(original, (m, entries) {
      (m['tables'] as Map)['folders'] = -1;
    });
    await expectLater(service().validateBackup(changed), throwsA(isA<StateError>().having((e) => e.message, 'diagnostic', contains('count mismatch for folders'))));
    expect(await db.query('documents'), before);
    expect(await original.readAsBytes(), originalBytes);
    expect(await File(before.single['storage_uri'] as String).exists(), isTrue);
  });

  test('Full archive rejects text folders count', () async {
    final original = await verifiedArchive();
    final before = await db.query('documents');
    final originalBytes = await original.readAsBytes();
    final changed = await rewrite(original, (m, entries) {
      (m['tables'] as Map)['folders'] = 'bad';
    });
    await expectLater(service().validateBackup(changed), throwsA(isA<StateError>().having((e) => e.message, 'diagnostic', contains('count mismatch for folders'))));
    expect(await db.query('documents'), before);
    expect(await original.readAsBytes(), originalBytes);
    expect(await File(before.single['storage_uri'] as String).exists(), isTrue);
  });

  test('Full archive rejects null folders count', () async {
    final original = await verifiedArchive();
    final before = await db.query('documents');
    final originalBytes = await original.readAsBytes();
    final changed = await rewrite(original, (m, entries) {
      (m['tables'] as Map)['folders'] = null;
    });
    await expectLater(service().validateBackup(changed), throwsA(isA<StateError>().having((e) => e.message, 'diagnostic', contains('count mismatch for folders'))));
    expect(await db.query('documents'), before);
    expect(await original.readAsBytes(), originalBytes);
    expect(await File(before.single['storage_uri'] as String).exists(), isTrue);
  });

  test('Full archive rejects wrong positive folders count', () async {
    final original = await verifiedArchive();
    final before = await db.query('documents');
    final originalBytes = await original.readAsBytes();
    final changed = await rewrite(original, (m, entries) {
      (m['tables'] as Map)['folders'] = 99999;
    });
    await expectLater(service().validateBackup(changed), throwsA(isA<StateError>().having((e) => e.message, 'diagnostic', contains('count mismatch for folders'))));
    expect(await db.query('documents'), before);
    expect(await original.readAsBytes(), originalBytes);
    expect(await File(before.single['storage_uri'] as String).exists(), isTrue);
  });

  test('Full archive refuses missing folders table', () async {
    final original = await verifiedArchive();
    final before = await db.query('documents');
    final originalBytes = await original.readAsBytes();
    final changed = await rewrite(original, (m, entries) {
      entries.remove('folders.json');
      (m['metadataFiles'] as List).removeWhere((e) => e['entry'] == 'folders.json');
    });
    await expectLater(service().validateBackup(changed), throwsA(isA<StateError>().having((e) => e.message, 'diagnostic', contains('missing folders metadata'))));
    expect(await db.query('documents'), before);
    expect(await original.readAsBytes(), originalBytes);
    expect(await File(before.single['storage_uri'] as String).exists(), isTrue);
  });

  test('Full archive refuses non-list folders metadata with valid checksum', () async {
    final original = await verifiedArchive();
    final before = await db.query('documents');
    final originalBytes = await original.readAsBytes();
    final changed = await rewrite(original, (m, entries) {
      final bytes = utf8.encode('{}');
      entries['folders.json'] = bytes;
      final record = (m['metadataFiles'] as List).singleWhere((e) => e['entry'] == 'folders.json') as Map;
      record['sizeBytes'] = bytes.length;
      record['sha256'] = sha256.convert(bytes).toString();
    });
    await expectLater(service().validateBackup(changed), throwsA(isA<StateError>().having((e) => e.message, 'diagnostic', contains('invalid folders metadata'))));
    expect(await db.query('documents'), before);
    expect(await original.readAsBytes(), originalBytes);
    expect(await File(before.single['storage_uri'] as String).exists(), isTrue);
  });

  test('Full archive rejects tampered folders checksum', () async {
    final original = await verifiedArchive();
    final before = await db.query('documents');
    final originalBytes = await original.readAsBytes();
    final changed = await rewrite(original, (m, entries) {
      final record = (m['metadataFiles'] as List).singleWhere((e) => e['entry'] == 'folders.json') as Map;
      record['sha256'] = List.filled(64, '0').join();
    });
    await expectLater(service().validateBackup(changed), throwsA(isA<StateError>().having((e) => e.message, 'diagnostic', contains('metadata integrity check failed'))));
    expect(await db.query('documents'), before);
    expect(await original.readAsBytes(), originalBytes);
    expect(await File(before.single['storage_uri'] as String).exists(), isTrue);
  });

  test('Full archive rejects negative documents count', () async {
    final original = await verifiedArchive();
    final before = await db.query('documents');
    final originalBytes = await original.readAsBytes();
    final changed = await rewrite(original, (m, entries) {
      (m['tables'] as Map)['documents'] = -1;
    });
    await expectLater(service().validateBackup(changed), throwsA(isA<StateError>().having((e) => e.message, 'diagnostic', contains('count mismatch for documents'))));
    expect(await db.query('documents'), before);
    expect(await original.readAsBytes(), originalBytes);
    expect(await File(before.single['storage_uri'] as String).exists(), isTrue);
  });

  test('Full archive rejects text documents count', () async {
    final original = await verifiedArchive();
    final before = await db.query('documents');
    final originalBytes = await original.readAsBytes();
    final changed = await rewrite(original, (m, entries) {
      (m['tables'] as Map)['documents'] = 'bad';
    });
    await expectLater(service().validateBackup(changed), throwsA(isA<StateError>().having((e) => e.message, 'diagnostic', contains('count mismatch for documents'))));
    expect(await db.query('documents'), before);
    expect(await original.readAsBytes(), originalBytes);
    expect(await File(before.single['storage_uri'] as String).exists(), isTrue);
  });

  test('Full archive rejects null documents count', () async {
    final original = await verifiedArchive();
    final before = await db.query('documents');
    final originalBytes = await original.readAsBytes();
    final changed = await rewrite(original, (m, entries) {
      (m['tables'] as Map)['documents'] = null;
    });
    await expectLater(service().validateBackup(changed), throwsA(isA<StateError>().having((e) => e.message, 'diagnostic', contains('count mismatch for documents'))));
    expect(await db.query('documents'), before);
    expect(await original.readAsBytes(), originalBytes);
    expect(await File(before.single['storage_uri'] as String).exists(), isTrue);
  });

  test('Full archive rejects wrong positive documents count', () async {
    final original = await verifiedArchive();
    final before = await db.query('documents');
    final originalBytes = await original.readAsBytes();
    final changed = await rewrite(original, (m, entries) {
      (m['tables'] as Map)['documents'] = 99999;
    });
    await expectLater(service().validateBackup(changed), throwsA(isA<StateError>().having((e) => e.message, 'diagnostic', contains('count mismatch for documents'))));
    expect(await db.query('documents'), before);
    expect(await original.readAsBytes(), originalBytes);
    expect(await File(before.single['storage_uri'] as String).exists(), isTrue);
  });

  test('Full archive refuses missing documents table', () async {
    final original = await verifiedArchive();
    final before = await db.query('documents');
    final originalBytes = await original.readAsBytes();
    final changed = await rewrite(original, (m, entries) {
      entries.remove('documents.json');
      (m['metadataFiles'] as List).removeWhere((e) => e['entry'] == 'documents.json');
    });
    await expectLater(service().validateBackup(changed), throwsA(isA<StateError>().having((e) => e.message, 'diagnostic', contains('missing documents metadata'))));
    expect(await db.query('documents'), before);
    expect(await original.readAsBytes(), originalBytes);
    expect(await File(before.single['storage_uri'] as String).exists(), isTrue);
  });

  test('Full archive refuses non-list documents metadata with valid checksum', () async {
    final original = await verifiedArchive();
    final before = await db.query('documents');
    final originalBytes = await original.readAsBytes();
    final changed = await rewrite(original, (m, entries) {
      final bytes = utf8.encode('{}');
      entries['documents.json'] = bytes;
      final record = (m['metadataFiles'] as List).singleWhere((e) => e['entry'] == 'documents.json') as Map;
      record['sizeBytes'] = bytes.length;
      record['sha256'] = sha256.convert(bytes).toString();
    });
    await expectLater(service().validateBackup(changed), throwsA(isA<StateError>().having((e) => e.message, 'diagnostic', contains('document metadata is invalid'))));
    expect(await db.query('documents'), before);
    expect(await original.readAsBytes(), originalBytes);
    expect(await File(before.single['storage_uri'] as String).exists(), isTrue);
  });

  test('Full archive rejects tampered documents checksum', () async {
    final original = await verifiedArchive();
    final before = await db.query('documents');
    final originalBytes = await original.readAsBytes();
    final changed = await rewrite(original, (m, entries) {
      final record = (m['metadataFiles'] as List).singleWhere((e) => e['entry'] == 'documents.json') as Map;
      record['sha256'] = List.filled(64, '0').join();
    });
    await expectLater(service().validateBackup(changed), throwsA(isA<StateError>().having((e) => e.message, 'diagnostic', contains('metadata integrity check failed'))));
    expect(await db.query('documents'), before);
    expect(await original.readAsBytes(), originalBytes);
    expect(await File(before.single['storage_uri'] as String).exists(), isTrue);
  });

  test('Full archive rejects negative categories count', () async {
    final original = await verifiedArchive();
    final before = await db.query('documents');
    final originalBytes = await original.readAsBytes();
    final changed = await rewrite(original, (m, entries) {
      (m['tables'] as Map)['categories'] = -1;
    });
    await expectLater(service().validateBackup(changed), throwsA(isA<StateError>().having((e) => e.message, 'diagnostic', contains('count mismatch for categories'))));
    expect(await db.query('documents'), before);
    expect(await original.readAsBytes(), originalBytes);
    expect(await File(before.single['storage_uri'] as String).exists(), isTrue);
  });

  test('Full archive rejects text categories count', () async {
    final original = await verifiedArchive();
    final before = await db.query('documents');
    final originalBytes = await original.readAsBytes();
    final changed = await rewrite(original, (m, entries) {
      (m['tables'] as Map)['categories'] = 'bad';
    });
    await expectLater(service().validateBackup(changed), throwsA(isA<StateError>().having((e) => e.message, 'diagnostic', contains('count mismatch for categories'))));
    expect(await db.query('documents'), before);
    expect(await original.readAsBytes(), originalBytes);
    expect(await File(before.single['storage_uri'] as String).exists(), isTrue);
  });

  test('Full archive rejects null categories count', () async {
    final original = await verifiedArchive();
    final before = await db.query('documents');
    final originalBytes = await original.readAsBytes();
    final changed = await rewrite(original, (m, entries) {
      (m['tables'] as Map)['categories'] = null;
    });
    await expectLater(service().validateBackup(changed), throwsA(isA<StateError>().having((e) => e.message, 'diagnostic', contains('count mismatch for categories'))));
    expect(await db.query('documents'), before);
    expect(await original.readAsBytes(), originalBytes);
    expect(await File(before.single['storage_uri'] as String).exists(), isTrue);
  });

  test('Full archive rejects wrong positive categories count', () async {
    final original = await verifiedArchive();
    final before = await db.query('documents');
    final originalBytes = await original.readAsBytes();
    final changed = await rewrite(original, (m, entries) {
      (m['tables'] as Map)['categories'] = 99999;
    });
    await expectLater(service().validateBackup(changed), throwsA(isA<StateError>().having((e) => e.message, 'diagnostic', contains('count mismatch for categories'))));
    expect(await db.query('documents'), before);
    expect(await original.readAsBytes(), originalBytes);
    expect(await File(before.single['storage_uri'] as String).exists(), isTrue);
  });

  test('Full archive refuses missing categories table', () async {
    final original = await verifiedArchive();
    final before = await db.query('documents');
    final originalBytes = await original.readAsBytes();
    final changed = await rewrite(original, (m, entries) {
      entries.remove('categories.json');
      (m['metadataFiles'] as List).removeWhere((e) => e['entry'] == 'categories.json');
    });
    await expectLater(service().validateBackup(changed), throwsA(isA<StateError>().having((e) => e.message, 'diagnostic', contains('missing categories metadata'))));
    expect(await db.query('documents'), before);
    expect(await original.readAsBytes(), originalBytes);
    expect(await File(before.single['storage_uri'] as String).exists(), isTrue);
  });

  test('Full archive refuses non-list categories metadata with valid checksum', () async {
    final original = await verifiedArchive();
    final before = await db.query('documents');
    final originalBytes = await original.readAsBytes();
    final changed = await rewrite(original, (m, entries) {
      final bytes = utf8.encode('{}');
      entries['categories.json'] = bytes;
      final record = (m['metadataFiles'] as List).singleWhere((e) => e['entry'] == 'categories.json') as Map;
      record['sizeBytes'] = bytes.length;
      record['sha256'] = sha256.convert(bytes).toString();
    });
    await expectLater(service().validateBackup(changed), throwsA(isA<StateError>().having((e) => e.message, 'diagnostic', contains('invalid categories metadata'))));
    expect(await db.query('documents'), before);
    expect(await original.readAsBytes(), originalBytes);
    expect(await File(before.single['storage_uri'] as String).exists(), isTrue);
  });

  test('Full archive rejects tampered categories checksum', () async {
    final original = await verifiedArchive();
    final before = await db.query('documents');
    final originalBytes = await original.readAsBytes();
    final changed = await rewrite(original, (m, entries) {
      final record = (m['metadataFiles'] as List).singleWhere((e) => e['entry'] == 'categories.json') as Map;
      record['sha256'] = List.filled(64, '0').join();
    });
    await expectLater(service().validateBackup(changed), throwsA(isA<StateError>().having((e) => e.message, 'diagnostic', contains('metadata integrity check failed'))));
    expect(await db.query('documents'), before);
    expect(await original.readAsBytes(), originalBytes);
    expect(await File(before.single['storage_uri'] as String).exists(), isTrue);
  });

  test('Full archive rejects negative tags count', () async {
    final original = await verifiedArchive();
    final before = await db.query('documents');
    final originalBytes = await original.readAsBytes();
    final changed = await rewrite(original, (m, entries) {
      (m['tables'] as Map)['tags'] = -1;
    });
    await expectLater(service().validateBackup(changed), throwsA(isA<StateError>().having((e) => e.message, 'diagnostic', contains('count mismatch for tags'))));
    expect(await db.query('documents'), before);
    expect(await original.readAsBytes(), originalBytes);
    expect(await File(before.single['storage_uri'] as String).exists(), isTrue);
  });

  test('Full archive rejects text tags count', () async {
    final original = await verifiedArchive();
    final before = await db.query('documents');
    final originalBytes = await original.readAsBytes();
    final changed = await rewrite(original, (m, entries) {
      (m['tables'] as Map)['tags'] = 'bad';
    });
    await expectLater(service().validateBackup(changed), throwsA(isA<StateError>().having((e) => e.message, 'diagnostic', contains('count mismatch for tags'))));
    expect(await db.query('documents'), before);
    expect(await original.readAsBytes(), originalBytes);
    expect(await File(before.single['storage_uri'] as String).exists(), isTrue);
  });

  test('Full archive rejects null tags count', () async {
    final original = await verifiedArchive();
    final before = await db.query('documents');
    final originalBytes = await original.readAsBytes();
    final changed = await rewrite(original, (m, entries) {
      (m['tables'] as Map)['tags'] = null;
    });
    await expectLater(service().validateBackup(changed), throwsA(isA<StateError>().having((e) => e.message, 'diagnostic', contains('count mismatch for tags'))));
    expect(await db.query('documents'), before);
    expect(await original.readAsBytes(), originalBytes);
    expect(await File(before.single['storage_uri'] as String).exists(), isTrue);
  });

  test('Full archive rejects wrong positive tags count', () async {
    final original = await verifiedArchive();
    final before = await db.query('documents');
    final originalBytes = await original.readAsBytes();
    final changed = await rewrite(original, (m, entries) {
      (m['tables'] as Map)['tags'] = 99999;
    });
    await expectLater(service().validateBackup(changed), throwsA(isA<StateError>().having((e) => e.message, 'diagnostic', contains('count mismatch for tags'))));
    expect(await db.query('documents'), before);
    expect(await original.readAsBytes(), originalBytes);
    expect(await File(before.single['storage_uri'] as String).exists(), isTrue);
  });

  test('Full archive refuses missing tags table', () async {
    final original = await verifiedArchive();
    final before = await db.query('documents');
    final originalBytes = await original.readAsBytes();
    final changed = await rewrite(original, (m, entries) {
      entries.remove('tags.json');
      (m['metadataFiles'] as List).removeWhere((e) => e['entry'] == 'tags.json');
    });
    await expectLater(service().validateBackup(changed), throwsA(isA<StateError>().having((e) => e.message, 'diagnostic', contains('missing tags metadata'))));
    expect(await db.query('documents'), before);
    expect(await original.readAsBytes(), originalBytes);
    expect(await File(before.single['storage_uri'] as String).exists(), isTrue);
  });

  test('Full archive refuses non-list tags metadata with valid checksum', () async {
    final original = await verifiedArchive();
    final before = await db.query('documents');
    final originalBytes = await original.readAsBytes();
    final changed = await rewrite(original, (m, entries) {
      final bytes = utf8.encode('{}');
      entries['tags.json'] = bytes;
      final record = (m['metadataFiles'] as List).singleWhere((e) => e['entry'] == 'tags.json') as Map;
      record['sizeBytes'] = bytes.length;
      record['sha256'] = sha256.convert(bytes).toString();
    });
    await expectLater(service().validateBackup(changed), throwsA(isA<StateError>().having((e) => e.message, 'diagnostic', contains('invalid tags metadata'))));
    expect(await db.query('documents'), before);
    expect(await original.readAsBytes(), originalBytes);
    expect(await File(before.single['storage_uri'] as String).exists(), isTrue);
  });

  test('Full archive rejects tampered tags checksum', () async {
    final original = await verifiedArchive();
    final before = await db.query('documents');
    final originalBytes = await original.readAsBytes();
    final changed = await rewrite(original, (m, entries) {
      final record = (m['metadataFiles'] as List).singleWhere((e) => e['entry'] == 'tags.json') as Map;
      record['sha256'] = List.filled(64, '0').join();
    });
    await expectLater(service().validateBackup(changed), throwsA(isA<StateError>().having((e) => e.message, 'diagnostic', contains('metadata integrity check failed'))));
    expect(await db.query('documents'), before);
    expect(await original.readAsBytes(), originalBytes);
    expect(await File(before.single['storage_uri'] as String).exists(), isTrue);
  });

  test('Full archive rejects negative document_tags count', () async {
    final original = await verifiedArchive();
    final before = await db.query('documents');
    final originalBytes = await original.readAsBytes();
    final changed = await rewrite(original, (m, entries) {
      (m['tables'] as Map)['document_tags'] = -1;
    });
    await expectLater(service().validateBackup(changed), throwsA(isA<StateError>().having((e) => e.message, 'diagnostic', contains('count mismatch for document_tags'))));
    expect(await db.query('documents'), before);
    expect(await original.readAsBytes(), originalBytes);
    expect(await File(before.single['storage_uri'] as String).exists(), isTrue);
  });

  test('Full archive rejects text document_tags count', () async {
    final original = await verifiedArchive();
    final before = await db.query('documents');
    final originalBytes = await original.readAsBytes();
    final changed = await rewrite(original, (m, entries) {
      (m['tables'] as Map)['document_tags'] = 'bad';
    });
    await expectLater(service().validateBackup(changed), throwsA(isA<StateError>().having((e) => e.message, 'diagnostic', contains('count mismatch for document_tags'))));
    expect(await db.query('documents'), before);
    expect(await original.readAsBytes(), originalBytes);
    expect(await File(before.single['storage_uri'] as String).exists(), isTrue);
  });

  test('Full archive rejects null document_tags count', () async {
    final original = await verifiedArchive();
    final before = await db.query('documents');
    final originalBytes = await original.readAsBytes();
    final changed = await rewrite(original, (m, entries) {
      (m['tables'] as Map)['document_tags'] = null;
    });
    await expectLater(service().validateBackup(changed), throwsA(isA<StateError>().having((e) => e.message, 'diagnostic', contains('count mismatch for document_tags'))));
    expect(await db.query('documents'), before);
    expect(await original.readAsBytes(), originalBytes);
    expect(await File(before.single['storage_uri'] as String).exists(), isTrue);
  });

  test('Full archive rejects wrong positive document_tags count', () async {
    final original = await verifiedArchive();
    final before = await db.query('documents');
    final originalBytes = await original.readAsBytes();
    final changed = await rewrite(original, (m, entries) {
      (m['tables'] as Map)['document_tags'] = 99999;
    });
    await expectLater(service().validateBackup(changed), throwsA(isA<StateError>().having((e) => e.message, 'diagnostic', contains('count mismatch for document_tags'))));
    expect(await db.query('documents'), before);
    expect(await original.readAsBytes(), originalBytes);
    expect(await File(before.single['storage_uri'] as String).exists(), isTrue);
  });

  test('Full archive refuses missing document_tags table', () async {
    final original = await verifiedArchive();
    final before = await db.query('documents');
    final originalBytes = await original.readAsBytes();
    final changed = await rewrite(original, (m, entries) {
      entries.remove('document_tags.json');
      (m['metadataFiles'] as List).removeWhere((e) => e['entry'] == 'document_tags.json');
    });
    await expectLater(service().validateBackup(changed), throwsA(isA<StateError>().having((e) => e.message, 'diagnostic', contains('missing document_tags metadata'))));
    expect(await db.query('documents'), before);
    expect(await original.readAsBytes(), originalBytes);
    expect(await File(before.single['storage_uri'] as String).exists(), isTrue);
  });

  test('Full archive refuses non-list document_tags metadata with valid checksum', () async {
    final original = await verifiedArchive();
    final before = await db.query('documents');
    final originalBytes = await original.readAsBytes();
    final changed = await rewrite(original, (m, entries) {
      final bytes = utf8.encode('{}');
      entries['document_tags.json'] = bytes;
      final record = (m['metadataFiles'] as List).singleWhere((e) => e['entry'] == 'document_tags.json') as Map;
      record['sizeBytes'] = bytes.length;
      record['sha256'] = sha256.convert(bytes).toString();
    });
    await expectLater(service().validateBackup(changed), throwsA(isA<StateError>().having((e) => e.message, 'diagnostic', contains('invalid document_tags metadata'))));
    expect(await db.query('documents'), before);
    expect(await original.readAsBytes(), originalBytes);
    expect(await File(before.single['storage_uri'] as String).exists(), isTrue);
  });

  test('Full archive rejects tampered document_tags checksum', () async {
    final original = await verifiedArchive();
    final before = await db.query('documents');
    final originalBytes = await original.readAsBytes();
    final changed = await rewrite(original, (m, entries) {
      final record = (m['metadataFiles'] as List).singleWhere((e) => e['entry'] == 'document_tags.json') as Map;
      record['sha256'] = List.filled(64, '0').join();
    });
    await expectLater(service().validateBackup(changed), throwsA(isA<StateError>().having((e) => e.message, 'diagnostic', contains('metadata integrity check failed'))));
    expect(await db.query('documents'), before);
    expect(await original.readAsBytes(), originalBytes);
    expect(await File(before.single['storage_uri'] as String).exists(), isTrue);
  });

  test('Full archive rejects negative reminders count', () async {
    final original = await verifiedArchive();
    final before = await db.query('documents');
    final originalBytes = await original.readAsBytes();
    final changed = await rewrite(original, (m, entries) {
      (m['tables'] as Map)['reminders'] = -1;
    });
    await expectLater(service().validateBackup(changed), throwsA(isA<StateError>().having((e) => e.message, 'diagnostic', contains('count mismatch for reminders'))));
    expect(await db.query('documents'), before);
    expect(await original.readAsBytes(), originalBytes);
    expect(await File(before.single['storage_uri'] as String).exists(), isTrue);
  });

  test('Full archive rejects text reminders count', () async {
    final original = await verifiedArchive();
    final before = await db.query('documents');
    final originalBytes = await original.readAsBytes();
    final changed = await rewrite(original, (m, entries) {
      (m['tables'] as Map)['reminders'] = 'bad';
    });
    await expectLater(service().validateBackup(changed), throwsA(isA<StateError>().having((e) => e.message, 'diagnostic', contains('count mismatch for reminders'))));
    expect(await db.query('documents'), before);
    expect(await original.readAsBytes(), originalBytes);
    expect(await File(before.single['storage_uri'] as String).exists(), isTrue);
  });

  test('Full archive rejects null reminders count', () async {
    final original = await verifiedArchive();
    final before = await db.query('documents');
    final originalBytes = await original.readAsBytes();
    final changed = await rewrite(original, (m, entries) {
      (m['tables'] as Map)['reminders'] = null;
    });
    await expectLater(service().validateBackup(changed), throwsA(isA<StateError>().having((e) => e.message, 'diagnostic', contains('count mismatch for reminders'))));
    expect(await db.query('documents'), before);
    expect(await original.readAsBytes(), originalBytes);
    expect(await File(before.single['storage_uri'] as String).exists(), isTrue);
  });

  test('Full archive rejects wrong positive reminders count', () async {
    final original = await verifiedArchive();
    final before = await db.query('documents');
    final originalBytes = await original.readAsBytes();
    final changed = await rewrite(original, (m, entries) {
      (m['tables'] as Map)['reminders'] = 99999;
    });
    await expectLater(service().validateBackup(changed), throwsA(isA<StateError>().having((e) => e.message, 'diagnostic', contains('count mismatch for reminders'))));
    expect(await db.query('documents'), before);
    expect(await original.readAsBytes(), originalBytes);
    expect(await File(before.single['storage_uri'] as String).exists(), isTrue);
  });

  test('Full archive refuses missing reminders table', () async {
    final original = await verifiedArchive();
    final before = await db.query('documents');
    final originalBytes = await original.readAsBytes();
    final changed = await rewrite(original, (m, entries) {
      entries.remove('reminders.json');
      (m['metadataFiles'] as List).removeWhere((e) => e['entry'] == 'reminders.json');
    });
    await expectLater(service().validateBackup(changed), throwsA(isA<StateError>().having((e) => e.message, 'diagnostic', contains('missing reminders metadata'))));
    expect(await db.query('documents'), before);
    expect(await original.readAsBytes(), originalBytes);
    expect(await File(before.single['storage_uri'] as String).exists(), isTrue);
  });

  test('Full archive refuses non-list reminders metadata with valid checksum', () async {
    final original = await verifiedArchive();
    final before = await db.query('documents');
    final originalBytes = await original.readAsBytes();
    final changed = await rewrite(original, (m, entries) {
      final bytes = utf8.encode('{}');
      entries['reminders.json'] = bytes;
      final record = (m['metadataFiles'] as List).singleWhere((e) => e['entry'] == 'reminders.json') as Map;
      record['sizeBytes'] = bytes.length;
      record['sha256'] = sha256.convert(bytes).toString();
    });
    await expectLater(service().validateBackup(changed), throwsA(isA<StateError>().having((e) => e.message, 'diagnostic', contains('invalid reminders metadata'))));
    expect(await db.query('documents'), before);
    expect(await original.readAsBytes(), originalBytes);
    expect(await File(before.single['storage_uri'] as String).exists(), isTrue);
  });

  test('Full archive rejects tampered reminders checksum', () async {
    final original = await verifiedArchive();
    final before = await db.query('documents');
    final originalBytes = await original.readAsBytes();
    final changed = await rewrite(original, (m, entries) {
      final record = (m['metadataFiles'] as List).singleWhere((e) => e['entry'] == 'reminders.json') as Map;
      record['sha256'] = List.filled(64, '0').join();
    });
    await expectLater(service().validateBackup(changed), throwsA(isA<StateError>().having((e) => e.message, 'diagnostic', contains('metadata integrity check failed'))));
    expect(await db.query('documents'), before);
    expect(await original.readAsBytes(), originalBytes);
    expect(await File(before.single['storage_uri'] as String).exists(), isTrue);
  });

  test('Full archive rejects negative history count', () async {
    final original = await verifiedArchive();
    final before = await db.query('documents');
    final originalBytes = await original.readAsBytes();
    final changed = await rewrite(original, (m, entries) {
      (m['tables'] as Map)['history'] = -1;
    });
    await expectLater(service().validateBackup(changed), throwsA(isA<StateError>().having((e) => e.message, 'diagnostic', contains('count mismatch for history'))));
    expect(await db.query('documents'), before);
    expect(await original.readAsBytes(), originalBytes);
    expect(await File(before.single['storage_uri'] as String).exists(), isTrue);
  });

  test('Full archive rejects text history count', () async {
    final original = await verifiedArchive();
    final before = await db.query('documents');
    final originalBytes = await original.readAsBytes();
    final changed = await rewrite(original, (m, entries) {
      (m['tables'] as Map)['history'] = 'bad';
    });
    await expectLater(service().validateBackup(changed), throwsA(isA<StateError>().having((e) => e.message, 'diagnostic', contains('count mismatch for history'))));
    expect(await db.query('documents'), before);
    expect(await original.readAsBytes(), originalBytes);
    expect(await File(before.single['storage_uri'] as String).exists(), isTrue);
  });

  test('Full archive rejects null history count', () async {
    final original = await verifiedArchive();
    final before = await db.query('documents');
    final originalBytes = await original.readAsBytes();
    final changed = await rewrite(original, (m, entries) {
      (m['tables'] as Map)['history'] = null;
    });
    await expectLater(service().validateBackup(changed), throwsA(isA<StateError>().having((e) => e.message, 'diagnostic', contains('count mismatch for history'))));
    expect(await db.query('documents'), before);
    expect(await original.readAsBytes(), originalBytes);
    expect(await File(before.single['storage_uri'] as String).exists(), isTrue);
  });

  test('Full archive rejects wrong positive history count', () async {
    final original = await verifiedArchive();
    final before = await db.query('documents');
    final originalBytes = await original.readAsBytes();
    final changed = await rewrite(original, (m, entries) {
      (m['tables'] as Map)['history'] = 99999;
    });
    await expectLater(service().validateBackup(changed), throwsA(isA<StateError>().having((e) => e.message, 'diagnostic', contains('count mismatch for history'))));
    expect(await db.query('documents'), before);
    expect(await original.readAsBytes(), originalBytes);
    expect(await File(before.single['storage_uri'] as String).exists(), isTrue);
  });

  test('Full archive refuses missing history table', () async {
    final original = await verifiedArchive();
    final before = await db.query('documents');
    final originalBytes = await original.readAsBytes();
    final changed = await rewrite(original, (m, entries) {
      entries.remove('history.json');
      (m['metadataFiles'] as List).removeWhere((e) => e['entry'] == 'history.json');
    });
    await expectLater(service().validateBackup(changed), throwsA(isA<StateError>().having((e) => e.message, 'diagnostic', contains('missing history metadata'))));
    expect(await db.query('documents'), before);
    expect(await original.readAsBytes(), originalBytes);
    expect(await File(before.single['storage_uri'] as String).exists(), isTrue);
  });

  test('Full archive refuses non-list history metadata with valid checksum', () async {
    final original = await verifiedArchive();
    final before = await db.query('documents');
    final originalBytes = await original.readAsBytes();
    final changed = await rewrite(original, (m, entries) {
      final bytes = utf8.encode('{}');
      entries['history.json'] = bytes;
      final record = (m['metadataFiles'] as List).singleWhere((e) => e['entry'] == 'history.json') as Map;
      record['sizeBytes'] = bytes.length;
      record['sha256'] = sha256.convert(bytes).toString();
    });
    await expectLater(service().validateBackup(changed), throwsA(isA<StateError>().having((e) => e.message, 'diagnostic', contains('invalid history metadata'))));
    expect(await db.query('documents'), before);
    expect(await original.readAsBytes(), originalBytes);
    expect(await File(before.single['storage_uri'] as String).exists(), isTrue);
  });

  test('Full archive rejects tampered history checksum', () async {
    final original = await verifiedArchive();
    final before = await db.query('documents');
    final originalBytes = await original.readAsBytes();
    final changed = await rewrite(original, (m, entries) {
      final record = (m['metadataFiles'] as List).singleWhere((e) => e['entry'] == 'history.json') as Map;
      record['sha256'] = List.filled(64, '0').join();
    });
    await expectLater(service().validateBackup(changed), throwsA(isA<StateError>().having((e) => e.message, 'diagnostic', contains('metadata integrity check failed'))));
    expect(await db.query('documents'), before);
    expect(await original.readAsBytes(), originalBytes);
    expect(await File(before.single['storage_uri'] as String).exists(), isTrue);
  });

  test('Full archive rejects negative settings count', () async {
    final original = await verifiedArchive();
    final before = await db.query('documents');
    final originalBytes = await original.readAsBytes();
    final changed = await rewrite(original, (m, entries) {
      (m['tables'] as Map)['settings'] = -1;
    });
    await expectLater(service().validateBackup(changed), throwsA(isA<StateError>().having((e) => e.message, 'diagnostic', contains('count mismatch for settings'))));
    expect(await db.query('documents'), before);
    expect(await original.readAsBytes(), originalBytes);
    expect(await File(before.single['storage_uri'] as String).exists(), isTrue);
  });

  test('Full archive rejects text settings count', () async {
    final original = await verifiedArchive();
    final before = await db.query('documents');
    final originalBytes = await original.readAsBytes();
    final changed = await rewrite(original, (m, entries) {
      (m['tables'] as Map)['settings'] = 'bad';
    });
    await expectLater(service().validateBackup(changed), throwsA(isA<StateError>().having((e) => e.message, 'diagnostic', contains('count mismatch for settings'))));
    expect(await db.query('documents'), before);
    expect(await original.readAsBytes(), originalBytes);
    expect(await File(before.single['storage_uri'] as String).exists(), isTrue);
  });

  test('Full archive rejects null settings count', () async {
    final original = await verifiedArchive();
    final before = await db.query('documents');
    final originalBytes = await original.readAsBytes();
    final changed = await rewrite(original, (m, entries) {
      (m['tables'] as Map)['settings'] = null;
    });
    await expectLater(service().validateBackup(changed), throwsA(isA<StateError>().having((e) => e.message, 'diagnostic', contains('count mismatch for settings'))));
    expect(await db.query('documents'), before);
    expect(await original.readAsBytes(), originalBytes);
    expect(await File(before.single['storage_uri'] as String).exists(), isTrue);
  });

  test('Full archive rejects wrong positive settings count', () async {
    final original = await verifiedArchive();
    final before = await db.query('documents');
    final originalBytes = await original.readAsBytes();
    final changed = await rewrite(original, (m, entries) {
      (m['tables'] as Map)['settings'] = 99999;
    });
    await expectLater(service().validateBackup(changed), throwsA(isA<StateError>().having((e) => e.message, 'diagnostic', contains('count mismatch for settings'))));
    expect(await db.query('documents'), before);
    expect(await original.readAsBytes(), originalBytes);
    expect(await File(before.single['storage_uri'] as String).exists(), isTrue);
  });

  test('Full archive refuses missing settings table', () async {
    final original = await verifiedArchive();
    final before = await db.query('documents');
    final originalBytes = await original.readAsBytes();
    final changed = await rewrite(original, (m, entries) {
      entries.remove('settings.json');
      (m['metadataFiles'] as List).removeWhere((e) => e['entry'] == 'settings.json');
    });
    await expectLater(service().validateBackup(changed), throwsA(isA<StateError>().having((e) => e.message, 'diagnostic', contains('missing settings metadata'))));
    expect(await db.query('documents'), before);
    expect(await original.readAsBytes(), originalBytes);
    expect(await File(before.single['storage_uri'] as String).exists(), isTrue);
  });

  test('Full archive refuses non-list settings metadata with valid checksum', () async {
    final original = await verifiedArchive();
    final before = await db.query('documents');
    final originalBytes = await original.readAsBytes();
    final changed = await rewrite(original, (m, entries) {
      final bytes = utf8.encode('{}');
      entries['settings.json'] = bytes;
      final record = (m['metadataFiles'] as List).singleWhere((e) => e['entry'] == 'settings.json') as Map;
      record['sizeBytes'] = bytes.length;
      record['sha256'] = sha256.convert(bytes).toString();
    });
    await expectLater(service().validateBackup(changed), throwsA(isA<StateError>().having((e) => e.message, 'diagnostic', contains('invalid settings metadata'))));
    expect(await db.query('documents'), before);
    expect(await original.readAsBytes(), originalBytes);
    expect(await File(before.single['storage_uri'] as String).exists(), isTrue);
  });

  test('Full archive rejects tampered settings checksum', () async {
    final original = await verifiedArchive();
    final before = await db.query('documents');
    final originalBytes = await original.readAsBytes();
    final changed = await rewrite(original, (m, entries) {
      final record = (m['metadataFiles'] as List).singleWhere((e) => e['entry'] == 'settings.json') as Map;
      record['sha256'] = List.filled(64, '0').join();
    });
    await expectLater(service().validateBackup(changed), throwsA(isA<StateError>().having((e) => e.message, 'diagnostic', contains('metadata integrity check failed'))));
    expect(await db.query('documents'), before);
    expect(await original.readAsBytes(), originalBytes);
    expect(await File(before.single['storage_uri'] as String).exists(), isTrue);
  });

  test('Full archive rejects negative document_text_index count', () async {
    final original = await verifiedArchive();
    final before = await db.query('documents');
    final originalBytes = await original.readAsBytes();
    final changed = await rewrite(original, (m, entries) {
      (m['tables'] as Map)['document_text_index'] = -1;
    });
    await expectLater(service().validateBackup(changed), throwsA(isA<StateError>().having((e) => e.message, 'diagnostic', contains('count mismatch for document_text_index'))));
    expect(await db.query('documents'), before);
    expect(await original.readAsBytes(), originalBytes);
    expect(await File(before.single['storage_uri'] as String).exists(), isTrue);
  });

  test('Full archive rejects text document_text_index count', () async {
    final original = await verifiedArchive();
    final before = await db.query('documents');
    final originalBytes = await original.readAsBytes();
    final changed = await rewrite(original, (m, entries) {
      (m['tables'] as Map)['document_text_index'] = 'bad';
    });
    await expectLater(service().validateBackup(changed), throwsA(isA<StateError>().having((e) => e.message, 'diagnostic', contains('count mismatch for document_text_index'))));
    expect(await db.query('documents'), before);
    expect(await original.readAsBytes(), originalBytes);
    expect(await File(before.single['storage_uri'] as String).exists(), isTrue);
  });

  test('Full archive rejects null document_text_index count', () async {
    final original = await verifiedArchive();
    final before = await db.query('documents');
    final originalBytes = await original.readAsBytes();
    final changed = await rewrite(original, (m, entries) {
      (m['tables'] as Map)['document_text_index'] = null;
    });
    await expectLater(service().validateBackup(changed), throwsA(isA<StateError>().having((e) => e.message, 'diagnostic', contains('count mismatch for document_text_index'))));
    expect(await db.query('documents'), before);
    expect(await original.readAsBytes(), originalBytes);
    expect(await File(before.single['storage_uri'] as String).exists(), isTrue);
  });

  test('Full archive rejects wrong positive document_text_index count', () async {
    final original = await verifiedArchive();
    final before = await db.query('documents');
    final originalBytes = await original.readAsBytes();
    final changed = await rewrite(original, (m, entries) {
      (m['tables'] as Map)['document_text_index'] = 99999;
    });
    await expectLater(service().validateBackup(changed), throwsA(isA<StateError>().having((e) => e.message, 'diagnostic', contains('count mismatch for document_text_index'))));
    expect(await db.query('documents'), before);
    expect(await original.readAsBytes(), originalBytes);
    expect(await File(before.single['storage_uri'] as String).exists(), isTrue);
  });

  test('Full archive refuses missing document_text_index table', () async {
    final original = await verifiedArchive();
    final before = await db.query('documents');
    final originalBytes = await original.readAsBytes();
    final changed = await rewrite(original, (m, entries) {
      entries.remove('document_text_index.json');
      (m['metadataFiles'] as List).removeWhere((e) => e['entry'] == 'document_text_index.json');
    });
    await expectLater(service().validateBackup(changed), throwsA(isA<StateError>().having((e) => e.message, 'diagnostic', contains('missing document_text_index metadata'))));
    expect(await db.query('documents'), before);
    expect(await original.readAsBytes(), originalBytes);
    expect(await File(before.single['storage_uri'] as String).exists(), isTrue);
  });

  test('Full archive refuses non-list document_text_index metadata with valid checksum', () async {
    final original = await verifiedArchive();
    final before = await db.query('documents');
    final originalBytes = await original.readAsBytes();
    final changed = await rewrite(original, (m, entries) {
      final bytes = utf8.encode('{}');
      entries['document_text_index.json'] = bytes;
      final record = (m['metadataFiles'] as List).singleWhere((e) => e['entry'] == 'document_text_index.json') as Map;
      record['sizeBytes'] = bytes.length;
      record['sha256'] = sha256.convert(bytes).toString();
    });
    await expectLater(service().validateBackup(changed), throwsA(isA<StateError>().having((e) => e.message, 'diagnostic', contains('invalid document_text_index metadata'))));
    expect(await db.query('documents'), before);
    expect(await original.readAsBytes(), originalBytes);
    expect(await File(before.single['storage_uri'] as String).exists(), isTrue);
  });

  test('Full archive rejects tampered document_text_index checksum', () async {
    final original = await verifiedArchive();
    final before = await db.query('documents');
    final originalBytes = await original.readAsBytes();
    final changed = await rewrite(original, (m, entries) {
      final record = (m['metadataFiles'] as List).singleWhere((e) => e['entry'] == 'document_text_index.json') as Map;
      record['sha256'] = List.filled(64, '0').join();
    });
    await expectLater(service().validateBackup(changed), throwsA(isA<StateError>().having((e) => e.message, 'diagnostic', contains('metadata integrity check failed'))));
    expect(await db.query('documents'), before);
    expect(await original.readAsBytes(), originalBytes);
    expect(await File(before.single['storage_uri'] as String).exists(), isTrue);
  });

  test('Full archive rejects negative smart_collections count', () async {
    final original = await verifiedArchive();
    final before = await db.query('documents');
    final originalBytes = await original.readAsBytes();
    final changed = await rewrite(original, (m, entries) {
      (m['tables'] as Map)['smart_collections'] = -1;
    });
    await expectLater(service().validateBackup(changed), throwsA(isA<StateError>().having((e) => e.message, 'diagnostic', contains('count mismatch for smart_collections'))));
    expect(await db.query('documents'), before);
    expect(await original.readAsBytes(), originalBytes);
    expect(await File(before.single['storage_uri'] as String).exists(), isTrue);
  });

  test('Full archive rejects text smart_collections count', () async {
    final original = await verifiedArchive();
    final before = await db.query('documents');
    final originalBytes = await original.readAsBytes();
    final changed = await rewrite(original, (m, entries) {
      (m['tables'] as Map)['smart_collections'] = 'bad';
    });
    await expectLater(service().validateBackup(changed), throwsA(isA<StateError>().having((e) => e.message, 'diagnostic', contains('count mismatch for smart_collections'))));
    expect(await db.query('documents'), before);
    expect(await original.readAsBytes(), originalBytes);
    expect(await File(before.single['storage_uri'] as String).exists(), isTrue);
  });

  test('Full archive rejects null smart_collections count', () async {
    final original = await verifiedArchive();
    final before = await db.query('documents');
    final originalBytes = await original.readAsBytes();
    final changed = await rewrite(original, (m, entries) {
      (m['tables'] as Map)['smart_collections'] = null;
    });
    await expectLater(service().validateBackup(changed), throwsA(isA<StateError>().having((e) => e.message, 'diagnostic', contains('count mismatch for smart_collections'))));
    expect(await db.query('documents'), before);
    expect(await original.readAsBytes(), originalBytes);
    expect(await File(before.single['storage_uri'] as String).exists(), isTrue);
  });

  test('Full archive rejects wrong positive smart_collections count', () async {
    final original = await verifiedArchive();
    final before = await db.query('documents');
    final originalBytes = await original.readAsBytes();
    final changed = await rewrite(original, (m, entries) {
      (m['tables'] as Map)['smart_collections'] = 99999;
    });
    await expectLater(service().validateBackup(changed), throwsA(isA<StateError>().having((e) => e.message, 'diagnostic', contains('count mismatch for smart_collections'))));
    expect(await db.query('documents'), before);
    expect(await original.readAsBytes(), originalBytes);
    expect(await File(before.single['storage_uri'] as String).exists(), isTrue);
  });

  test('Full archive refuses missing smart_collections table', () async {
    final original = await verifiedArchive();
    final before = await db.query('documents');
    final originalBytes = await original.readAsBytes();
    final changed = await rewrite(original, (m, entries) {
      entries.remove('smart_collections.json');
      (m['metadataFiles'] as List).removeWhere((e) => e['entry'] == 'smart_collections.json');
    });
    await expectLater(service().validateBackup(changed), throwsA(isA<StateError>().having((e) => e.message, 'diagnostic', contains('missing smart_collections metadata'))));
    expect(await db.query('documents'), before);
    expect(await original.readAsBytes(), originalBytes);
    expect(await File(before.single['storage_uri'] as String).exists(), isTrue);
  });

  test('Full archive refuses non-list smart_collections metadata with valid checksum', () async {
    final original = await verifiedArchive();
    final before = await db.query('documents');
    final originalBytes = await original.readAsBytes();
    final changed = await rewrite(original, (m, entries) {
      final bytes = utf8.encode('{}');
      entries['smart_collections.json'] = bytes;
      final record = (m['metadataFiles'] as List).singleWhere((e) => e['entry'] == 'smart_collections.json') as Map;
      record['sizeBytes'] = bytes.length;
      record['sha256'] = sha256.convert(bytes).toString();
    });
    await expectLater(service().validateBackup(changed), throwsA(isA<StateError>().having((e) => e.message, 'diagnostic', contains('invalid smart_collections metadata'))));
    expect(await db.query('documents'), before);
    expect(await original.readAsBytes(), originalBytes);
    expect(await File(before.single['storage_uri'] as String).exists(), isTrue);
  });

  test('Full archive rejects tampered smart_collections checksum', () async {
    final original = await verifiedArchive();
    final before = await db.query('documents');
    final originalBytes = await original.readAsBytes();
    final changed = await rewrite(original, (m, entries) {
      final record = (m['metadataFiles'] as List).singleWhere((e) => e['entry'] == 'smart_collections.json') as Map;
      record['sha256'] = List.filled(64, '0').join();
    });
    await expectLater(service().validateBackup(changed), throwsA(isA<StateError>().having((e) => e.message, 'diagnostic', contains('metadata integrity check failed'))));
    expect(await db.query('documents'), before);
    expect(await original.readAsBytes(), originalBytes);
    expect(await File(before.single['storage_uri'] as String).exists(), isTrue);
  });


  test('Portable backup discovery reads only recognized legacy and direct archive directories', () async {
    final legacy = Directory('${root.path}/legacy');
    final full = Directory('${root.path}/legacy/System/Backups/Full/A001');
    final database = Directory('${root.path}/legacy/Backups/Database');
    await full.create(recursive: true);
    await database.create(recursive: true);
    final a = File('${full.path}/A001.zip')..writeAsStringSync('full');
    final b = File('${database.path}/DocsGrid_database.zip')..writeAsStringSync('database');
    final ignored = File('${database.path}/unrelated.zip')..writeAsStringSync('unrelated');
    final now = DateTime.now();
    a.setLastModifiedSync(now.subtract(const Duration(days: 1)));
    b.setLastModifiedSync(now);
    final result = await service().listPortableBackupArchives(
        sourceLocations: {'legacyRootUri': legacy.uri.toString()});
    expect(result.map((f) => f.path), [b.path, a.path]);
    expect(await a.readAsString(), 'full');
    expect(await ignored.readAsString(), 'unrelated');
    expect(await db.query('documents'), isEmpty);
  });

  test('Portable SAF discovery isolates denied files and ignores unrelated nested directories', () async {
    install();
    final fullUri = '$provider/Full';
    final dbUri = '$provider/Database';
    dirs[provider] = [
      await archiveEntry(provider, 'DocsGrid_legacy.zip'),
      await archiveEntry(provider, 'unrelated.zip'),
      directory('Full', fullUri), directory('Database', dbUri),
      directory('Unrelated', '$provider/Other'),
    ];
    dirs[fullUri] = [await archiveEntry(fullUri, 'DocsGrid_full.zip'),
      await archiveEntry(fullUri, 'DocsGrid_denied.zip')];
    dirs[dbUri] = [await archiveEntry(dbUri, 'DocsGrid_db.zip')];
    denied.add('$fullUri/DocsGrid_denied.zip');
    final result = await service().listPortableBackupArchives(
        sourceLocations: {'backupsUri': provider});
    expect(await Future.wait(result.map((f) => f.readAsString())),
        unorderedEquals(['source DocsGrid_legacy.zip','source DocsGrid_full.zip','source DocsGrid_db.zip']));
    expect(readUris, isNot(contains('$provider/Other')));
    expect(copiedUris, isNot(contains('$provider/unrelated.zip')));
    expect(await sourceFiles['$fullUri/DocsGrid_denied.zip']!.exists(), isTrue);
    expect(await db.query('documents'), isEmpty);
  });

  test('Unavailable external archive root does not conceal accessible private backup', () async {
    install();
    final local = Directory('${root.path}/DocsGrid/Backups/Full')..createSync(recursive:true);
    final archive = File('${local.path}/DocsGrid_private.zip')..writeAsStringSync('private');
    final result = await service().listPortableBackupArchives(
        sourceLocations: {'fullBackupsUri': provider});
    expect(result.map((f) => f.path), [archive.path]);
    expect(readUris, [provider]);
    expect(await archive.readAsString(), 'private');
  });



  group('Seven-file audit: recovery export and sharing safety', () {
    test('Unsupported export URI is rejected before any provider request', () async {
      install();
      await expectLater(service().exportManualBackupSeries('A001', '/unapproved/folder'),
          throwsArgumentError);
      expect(readUris, isEmpty);
      expect(copiedUris, isEmpty);
      expect(await db.query('documents'), isEmpty);
    });

    test('Desktop backup export refuses unavailable managed root', () async {
      install();
      await expectLater(service().exportManualBackupSeries('A001', 'content://fixture/export'),
          throwsUnsupportedError);
      expect(readUris, isEmpty);
      expect(copiedUris, isEmpty);
    }, skip: !Platform.isLinux);

    test('Desktop sharing rejects unavailable managed archive root', () async {
      install();
      await expectLater(service().shareManualBackupSeries('A001'), throwsUnsupportedError);
      expect(readUris, isEmpty);
    }, skip: !Platform.isLinux);

    test('Desktop cleaning rejects unavailable managed archive root', () async {
      install();
      final original = await insertPdf('clean-source', 'Policy');
      final bytes = await original.readAsBytes();
      await expectLater(service().deleteManualBackupSeries('A001'), throwsUnsupportedError);
      expect(await original.readAsBytes(), bytes);
      expect(await db.query('documents'), hasLength(1));
      expect(readUris, isEmpty);
    }, skip: !Platform.isLinux);

    test('Desktop cannot publish an archive into iOS recovery storage', () async {
      install();
      final archive = await verifiedArchive();
      final bytes = await archive.readAsBytes();
      expect(await service().publishIosRecoveryArchive(archive), isFalse);
      expect(await archive.readAsBytes(), bytes);
      expect(copiedUris, isEmpty);
    }, skip: !Platform.isLinux);

    test('Share of missing private file fails without altering other documents', () async {
      final original = await insertPdf('share-original', 'Policy');
      final bytes = await original.readAsBytes();
      final before = await db.query('documents');
      await expectLater(service().shareFile('${root.path}/absent.zip'), throwsStateError);
      expect(await db.query('documents'), before);
      expect(await original.readAsBytes(), bytes);
    });

    test('Unknown provider cannot manufacture a successful staged share', () async {
      final original = await insertPdf('provider-share-source', 'Policy');
      final bytes = await original.readAsBytes();
      final calls = <MethodCall>[];
      messenger.setMockMethodCallHandler(native, (call) async {
        calls.add(call);
        if (call.method == 'copyPdfToPath') {
          return true;
        }
        throw MissingPluginException(call.method);
      });
      addTearDown(() => messenger.setMockMethodCallHandler(native, null));
      await expectLater(service().shareStoredPdf('content://fixture/absent', 'Absent.pdf'),
          throwsStateError);
      expect(calls.single.method, 'copyPdfToPath');
      expect(await original.readAsBytes(), bytes);
      expect(await db.query('documents'), hasLength(1));
    });

    test('Desktop loose-file recovery rejects unsupported scanning without data mutation', () async {
      final original = await insertPdf('loose-source', 'Policy');
      final bytes = await original.readAsBytes();
      final before = await db.query('documents');
      await expectLater(service().recoverLoosePortablePdfs(
          additionalFolderUri: 'content://fixture/recovery'), throwsUnsupportedError);
      expect(await db.query('documents'), before);
      expect(await original.readAsBytes(), bytes);
    }, skip: !Platform.isLinux);

    test('Restore conflict with different folder identity aborts before overwriting current library', () async {
      await db.insert('folders', {'id': 'source-folder', 'name': 'Insurance',
        'created_at': stamp, 'updated_at': stamp});
      final original = await insertPdf('conflict-source', 'Policy');
      await db.update('documents', {'folder_id': 'source-folder'});
      final archive = await service().createStandaloneFullBackup();
      final archiveBytes = await archive.readAsBytes();
      await db.update('documents', {'folder_id': null});
      await db.delete('folders');
      await db.insert('folders', {'id': 'live-folder', 'name': 'Insurance',
        'created_at': '2026-06-01T00:00:00.000Z', 'updated_at': stamp});
      final beforeDocuments = await db.query('documents');
      final beforeFolders = await db.query('folders');
      final sourceBytes = await original.readAsBytes();
      await expectLater(service().restoreBackup(archive), throwsStateError);
      expect(await db.query('documents'), beforeDocuments);
      expect(await db.query('folders'), beforeFolders);
      expect(await archive.readAsBytes(), archiveBytes);
      expect(await original.readAsBytes(), sourceBytes);
    });
  });

}
