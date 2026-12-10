import 'dart:io';
import 'dart:convert';
import 'package:archive/archive.dart';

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
}
