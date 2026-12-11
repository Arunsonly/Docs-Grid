import 'dart:io';
import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:docs_grid/core/database/app_database.dart';
import 'package:docs_grid/features/tools/backup_chain.dart';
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
    root = Directory(await (await Directory.systemTemp.createTemp('docsgrid_coverage_db_')).resolveSymbolicLinks());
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

  test('Interrupted restore removes only its owned pending copy', () async {
    final active = Directory('${root.path}/docsgrid/recovery/operations/active');
    await active.create(recursive: true);
    final journal = File('${active.path}/operation.jsonl');
    final target = File('${root.path}/12345678-1234-1234-1234-123456789abc_policy.pdf');
    await target.writeAsString('verified destination');
    final pending = File('${target.path}.pending');
    await pending.writeAsString('partial');
    final record = <String, Object?>{'format': 'DocsGridRestoreOperation', 'version': 1,
      'status': 'copying', 'destination': target.path, 'pending': pending.path};
    
    await journal.writeAsString(jsonEncode(record));
    await DocumentToolsService(database: database).recoverInterruptedRestore();
    expect(await target.readAsString(), 'verified destination');
    expect(await pending.exists(), false);
    expect(await journal.exists(), false);
    expect(await File('${active.parent.path}/operation.jsonl').exists(), true);
  });

  test('Interrupted restore preserves journal with unknown format', () async {
    final active = Directory('${root.path}/docsgrid/recovery/operations/active');
    await active.create(recursive: true);
    final journal = File('${active.path}/operation.jsonl');
    final target = File('${root.path}/12345678-1234-1234-1234-123456789abc_policy.pdf');
    await target.writeAsString('verified destination');
    final pending = File('${target.path}.pending');
    await pending.writeAsString('partial');
    final record = <String, Object?>{'format': 'DocsGridRestoreOperation', 'version': 1,
      'status': 'copying', 'destination': target.path, 'pending': pending.path};
    record['format'] = 'foreign';
    await journal.writeAsString(jsonEncode(record));
    await DocumentToolsService(database: database).recoverInterruptedRestore();
    expect(await target.readAsString(), 'verified destination');
    expect(await pending.exists(), true);
    expect(await journal.exists(), true);
    expect(await File('${active.parent.path}/operation.jsonl').exists(), false);
  });

  test('Interrupted restore preserves journal with unknown version', () async {
    final active = Directory('${root.path}/docsgrid/recovery/operations/active');
    await active.create(recursive: true);
    final journal = File('${active.path}/operation.jsonl');
    final target = File('${root.path}/12345678-1234-1234-1234-123456789abc_policy.pdf');
    await target.writeAsString('verified destination');
    final pending = File('${target.path}.pending');
    await pending.writeAsString('partial');
    final record = <String, Object?>{'format': 'DocsGridRestoreOperation', 'version': 1,
      'status': 'copying', 'destination': target.path, 'pending': pending.path};
    record['version'] = 2;
    await journal.writeAsString(jsonEncode(record));
    await DocumentToolsService(database: database).recoverInterruptedRestore();
    expect(await target.readAsString(), 'verified destination');
    expect(await pending.exists(), true);
    expect(await journal.exists(), true);
    expect(await File('${active.parent.path}/operation.jsonl').exists(), false);
  });

  test('Interrupted restore ignores non-copying completed entries', () async {
    final active = Directory('${root.path}/docsgrid/recovery/operations/active');
    await active.create(recursive: true);
    final journal = File('${active.path}/operation.jsonl');
    final target = File('${root.path}/12345678-1234-1234-1234-123456789abc_policy.pdf');
    await target.writeAsString('verified destination');
    final pending = File('${target.path}.pending');
    await pending.writeAsString('partial');
    final record = <String, Object?>{'format': 'DocsGridRestoreOperation', 'version': 1,
      'status': 'copying', 'destination': target.path, 'pending': pending.path};
    record['status'] = 'verified';
    await journal.writeAsString(jsonEncode(record));
    await DocumentToolsService(database: database).recoverInterruptedRestore();
    expect(await target.readAsString(), 'verified destination');
    expect(await pending.exists(), true);
    expect(await journal.exists(), false);
    expect(await File('${active.parent.path}/operation.jsonl').exists(), true);
  });

  test('Interrupted restore refuses mismatched pending path', () async {
    final active = Directory('${root.path}/docsgrid/recovery/operations/active');
    await active.create(recursive: true);
    final journal = File('${active.path}/operation.jsonl');
    final target = File('${root.path}/12345678-1234-1234-1234-123456789abc_policy.pdf');
    await target.writeAsString('verified destination');
    final pending = File('${target.path}.pending');
    await pending.writeAsString('partial');
    final record = <String, Object?>{'format': 'DocsGridRestoreOperation', 'version': 1,
      'status': 'copying', 'destination': target.path, 'pending': pending.path};
    record['pending'] = target.path;
    await journal.writeAsString(jsonEncode(record));
    await DocumentToolsService(database: database).recoverInterruptedRestore();
    expect(await target.readAsString(), 'verified destination');
    expect(await pending.exists(), true);
    expect(await journal.exists(), true);
    expect(await File('${active.parent.path}/operation.jsonl').exists(), false);
  });

  test('Interrupted restore refuses relative destination', () async {
    final active = Directory('${root.path}/docsgrid/recovery/operations/active');
    await active.create(recursive: true);
    final journal = File('${active.path}/operation.jsonl');
    final target = File('${root.path}/12345678-1234-1234-1234-123456789abc_policy.pdf');
    await target.writeAsString('verified destination');
    final pending = File('${target.path}.pending');
    await pending.writeAsString('partial');
    final record = <String, Object?>{'format': 'DocsGridRestoreOperation', 'version': 1,
      'status': 'copying', 'destination': target.path, 'pending': pending.path};
    record['destination'] = 'relative.pdf';
    await journal.writeAsString(jsonEncode(record));
    await DocumentToolsService(database: database).recoverInterruptedRestore();
    expect(await target.readAsString(), 'verified destination');
    expect(await pending.exists(), true);
    expect(await journal.exists(), true);
    expect(await File('${active.parent.path}/operation.jsonl').exists(), false);
  });

  test('Interrupted restore refuses unowned filename', () async {
    final active = Directory('${root.path}/docsgrid/recovery/operations/active');
    await active.create(recursive: true);
    final journal = File('${active.path}/operation.jsonl');
    final target = File('${root.path}/12345678-1234-1234-1234-123456789abc_policy.pdf');
    await target.writeAsString('verified destination');
    final pending = File('${target.path}.pending');
    await pending.writeAsString('partial');
    final record = <String, Object?>{'format': 'DocsGridRestoreOperation', 'version': 1,
      'status': 'copying', 'destination': target.path, 'pending': pending.path};
    record['destination'] = '${root.path}/other.pdf'; record['pending'] = '${root.path}/other.pdf.pending';
    await journal.writeAsString(jsonEncode(record));
    await DocumentToolsService(database: database).recoverInterruptedRestore();
    expect(await target.readAsString(), 'verified destination');
    expect(await pending.exists(), true);
    expect(await journal.exists(), true);
    expect(await File('${active.parent.path}/operation.jsonl').exists(), false);
  });

  test('Interrupted restore archives journal for already absent pending bytes', () async {
    final active = Directory('${root.path}/docsgrid/recovery/operations/active');
    await active.create(recursive: true);
    final journal = File('${active.path}/operation.jsonl');
    final target = File('${root.path}/12345678-1234-1234-1234-123456789abc_policy.pdf');
    await target.writeAsString('verified destination');
    final pending = File('${target.path}.pending');
    await pending.writeAsString('partial');
    final record = <String, Object?>{'format': 'DocsGridRestoreOperation', 'version': 1,
      'status': 'copying', 'destination': target.path, 'pending': pending.path};
    await pending.delete();
    await journal.writeAsString(jsonEncode(record));
    await DocumentToolsService(database: database).recoverInterruptedRestore();
    expect(await target.readAsString(), 'verified destination');
    expect(await pending.exists(), false);
    expect(await journal.exists(), false);
    expect(await File('${active.parent.path}/operation.jsonl').exists(), true);
  });

  test('Corrupt restore journal is retained without deleting unrelated pending data', () async {
    final active = Directory('${root.path}/docsgrid/recovery/operations/active');
    await active.create(recursive: true);
    final journal = File('${active.path}/operation.jsonl');
    final target = File('${root.path}/12345678-1234-1234-1234-123456789abc_policy.pdf');
    await target.writeAsString('verified destination');
    final pending = File('${target.path}.pending');
    await pending.writeAsString('partial');
    final record = <String, Object?>{'format': 'DocsGridRestoreOperation', 'version': 1,
      'status': 'copying', 'destination': target.path, 'pending': pending.path};
    await journal.writeAsString('broken JSON');
    await DocumentToolsService(database: database).recoverInterruptedRestore();
    expect(await journal.exists(), isTrue);
    expect(await pending.readAsString(), 'partial');
    expect(await target.readAsString(), 'verified destination');
    expect(record['destination'], target.path);
  });

  test('Full backup includes active and recycled bytes and verified metadata', () async {
    final a = await insertPdf('active', 'Active');
    final b = await insertPdf('trash', 'Recycled', deleted: true);
    final before = await db.query('documents', orderBy: 'id');
    final service = DocumentToolsService(database: database);
    final progress = <int>[];
    final stages = <String>[];
    final zip = await service.createStandaloneFullBackup(onProgress: (n, total) { expect(total, 2); progress.add(n); }, onStage: stages.add);
    expect(await service.validateBackup(zip), 2);
    expect(progress, [1, 2]);
    expect(stages, contains('Verifying ZIP and checksums…'));
    final manifest = await BackupChain.manifest(zip);
    expect(manifest['backupType'], 'full');
    expect((manifest['files'] as List).map((e) => e['documentId']).toSet(), {'active', 'trash'});
    expect(await db.query('documents', orderBy: 'id'), before);
    expect(await a.exists(), isTrue);
    expect(await b.exists(), isTrue);
  });

  test('Database-only backup remains valid when original PDF is offline', () async {
    final file = await insertPdf('offline', 'Offline');
    await file.delete();
    final service = DocumentToolsService(database: database);
    final zip = await service.createBackup(includePdfs: false);
    expect(await service.validateBackup(zip), 0);
    final manifest = await BackupChain.manifest(zip);
    expect(manifest['backupType'], 'database');
    expect(manifest['tables']['documents'], 1);
    expect((await db.query('documents')).single['storage_uri'], file.path);
  });

  test('Full backup rejects missing PDF without publishing a ZIP', () async {
    final file = await insertPdf('source', 'Policy');
    await file.delete();
    final before = await db.query('documents');
    final service = DocumentToolsService(database: database);
    await expectLater(service.createStandaloneFullBackup(), throwsStateError);
    final archives = await service.listPortableBackupArchives();
    expect(archives, isEmpty);
    expect(await db.query('documents'), before);
    expect(await file.exists(), false);
  });

  test('Full backup rejects checksum mismatch without changing live row', () async {
    final file = await insertPdf('source', 'Policy');
    await db.update('documents', {'sha256': List.filled(64, '0').join()});
    final before = await db.query('documents');
    final service = DocumentToolsService(database: database);
    await expectLater(service.createStandaloneFullBackup(), throwsStateError);
    final archives = await service.listPortableBackupArchives();
    expect(archives, isEmpty);
    expect(await db.query('documents'), before);
    expect(await file.exists(), true);
  });

  test('Full backup rejects missing storage reference without deleting source', () async {
    final file = await insertPdf('source', 'Policy');
    await db.update('documents', {'storage_uri': null});
    final before = await db.query('documents');
    final service = DocumentToolsService(database: database);
    await expectLater(service.createStandaloneFullBackup(), throwsStateError);
    final archives = await service.listPortableBackupArchives();
    expect(archives, isEmpty);
    expect(await db.query('documents'), before);
    expect(await file.exists(), true);
  });

  test('Full backup aborts if source metadata changes during PDF capture', () async {
    await insertPdf('source', 'Policy');
    final service = DocumentToolsService(database: database);
    // A stage callback runs outside the metadata read transaction. Mutate via
    // an awaited DB future before PDF processing completes.
    Future<int>? mutation;
    await expectLater(service.createStandaloneFullBackup(onStage: (stage) {
      if (stage == 'Checking PDF contents for this backup…') {
        mutation = db.update('documents', {'name': 'Concurrent edit'});
      }
    }), throwsStateError);
    expect(await mutation, 1);
    expect((await db.query('documents')).single['name'], 'Concurrent edit');
    expect(await service.listPortableBackupArchives(), isEmpty);
  });

  test('Restore cancellation after ZIP verification preserves the live library', () async {
    await insertPdf('source', 'Policy');
    final service = DocumentToolsService(database: database);
    final zip = await service.createStandaloneFullBackup();
    final before = await db.query('documents');
    var confirmations = 0;
    final result = await service.restoreBackup(zip, confirm: (count) async { confirmations++; expect(count, 1); return false; });
    expect(result, isNull);
    expect(confirmations, 1);
    expect(await db.query('documents'), before);
    expect(await zip.exists(), isTrue);
  });

  test('Selective restore refuses empty selection before mutating live library', () async {
    await insertPdf('source', 'Policy');
    final service = DocumentToolsService(database: database);
    final zip = await service.createStandaloneFullBackup();
    final before = await db.query('documents');
    await expectLater(service.restoreBackup(zip, mode: BackupRestoreMode.selective, selection: {}), throwsArgumentError);
    expect(await db.query('documents'), before);
    expect(await zip.exists(), isTrue);
  });

  test('Restore newest reports absent archives without touching existing PDFs', () async {
    final file = await insertPdf('source', 'Policy');
    final service = DocumentToolsService(database: database);
    await expectLater(service.restoreNewestPortableBackup(sourceLocations: {}), throwsStateError);
    expect(await file.exists(), isTrue);
    expect((await db.query('documents')).single['id'], 'source');
  });

  test('Archive discovery deduplicates locations and ignores unrelated files', () async {
    final full = Directory('${root.path}/Full');
    await full.create();
    final owned = File('${full.path}/DocsGrid_fixture.zip');
    await owned.writeAsString('fixture');
    await File('${full.path}/unrelated.zip').writeAsString('foreign');
    await File('${full.path}/DocsGrid_unfinished.zip.part').writeAsString('partial');
    final series = Directory('${full.path}/A001');
    await series.create();
    final member = File('${series.path}/A001.zip');
    await member.writeAsString('legacy');
    final service = DocumentToolsService(database: database);
    final result = await service.listPortableBackupArchives(sourceLocations: {'fullBackupsUri': full.uri.toString(), 'backupsUri': full.uri.toString()});
    expect(result.map((f) => f.path).toSet(), {owned.path, member.path});
  });

  test('Archive discovery includes legacy System backups and leaves unrelated directories alone', () async {
    final legacy = Directory('${root.path}/legacy/System/Backups/Database');
    await legacy.create(recursive: true);
    final archive = File('${legacy.path}/DocsGrid_legacy.ZIP');
    await archive.writeAsString('fixture');
    final foreign = Directory('${root.path}/legacy/unrelated');
    await foreign.create();
    await File('${foreign.path}/DocsGrid_other.zip').writeAsString('unrelated');
    final service = DocumentToolsService(database: database);
    final result = await service.listPortableBackupArchives(sourceLocations: {'legacyRootUri': Directory('${root.path}/legacy').uri.toString()});
    expect(result.map((f) => f.path), [archive.path]);
  });

  test('Verified duplicate search repairs stale hashes and excludes inaccessible or recycled rows', () async {
    final a = await insertPdf('a', 'One');
    final b = await insertPdf('b', 'Two');
    final c = await insertPdf('c', 'Offline');
    final d = await insertPdf('d', 'Trash', deleted: true);
    final bytes = await a.readAsBytes();
    await b.writeAsBytes(bytes);
    await d.writeAsBytes(bytes);
    await c.delete();
    await db.update('documents', {'sha256': 'stale'});
    final service = DocumentToolsService(database: database);
    final groups = await service.findExactDuplicates();
    expect(groups.single['copies'], 2);
    expect((groups.single['document_ids'] as String).split(',').toSet(), {'a', 'b'});
    expect((await db.query('documents', where: 'id = ?', whereArgs: ['a'])).single['sha256'], sha256.convert(bytes).toString());
    expect(await d.readAsBytes(), bytes);
  });

  test('Duplicate keep-one command refuses destructive automatic deletion', () async {
    final a = await insertPdf('a', 'One');
    final b = await insertPdf('b', 'Two');
    final bytes = await a.readAsBytes();
    await b.writeAsBytes(bytes);
    final service = DocumentToolsService(database: database);
    final groups = await service.findExactDuplicates();
    await expectLater(service.keepOneDuplicate(groups.single['sha256'] as String, 'a'), throwsStateError);
    expect(await db.query('documents', where: 'deleted_at IS NOT NULL'), isEmpty);
    expect(await a.readAsBytes(), bytes);
    expect(await b.readAsBytes(), bytes);
  });

  test('Share selection rejects mismatched lists before staging any files', () async {
    final service = DocumentToolsService(database: database);
    await expectLater(service.shareManyStoredPdfs([], ['Policy.pdf']), throwsArgumentError);
    expect(await db.query('documents'), isEmpty);
  });

  test('Share missing second PDF cleans staged copy while preserving first original', () async {
    final a = await insertPdf('a', 'Policy');
    final before = await a.readAsBytes();
    final service = DocumentToolsService(database: database);
    await expectLater(service.shareManyStoredPdfs([a.path, '${root.path}/missing.pdf'], ['Policy.pdf', 'Missing.pdf']), throwsStateError);
    expect(await a.readAsBytes(), before);
    expect(await db.query('documents'), hasLength(1));
  });

  test('Invalid or corrupt newest ZIP is rejected without changing live metadata', () async {
    await insertPdf('source', 'Policy');
    final full = Directory('${root.path}/Full');
    await full.create();
    final corrupt = File('${full.path}/DocsGrid_broken.zip');
    await corrupt.writeAsString('not a ZIP');
    final service = DocumentToolsService(database: database);
    final before = await db.query('documents');
    await expectLater(service.restoreNewestPortableBackup(sourceLocations: {'fullBackupsUri': full.uri.toString()}), throwsStateError);
    expect(await db.query('documents'), before);
    expect(await corrupt.readAsString(), 'not a ZIP');
  });
}
