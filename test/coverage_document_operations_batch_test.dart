import 'dart:io';
import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:docs_grid/core/database/app_database.dart';
import 'package:docs_grid/features/documents/data/document_repository.dart';
import 'package:flutter/services.dart';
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


  Future<void> folder(String id, {String? parent}) => db.insert('folders', {
    'id': id, 'name': id, 'parent_id': parent, 'created_at': stamp, 'updated_at': stamp,
  }).then((_) {});

  const storage = MethodChannel('docsgrid/storage');
  void mockProvider(File source, List<String> calls, {bool failCopy = false, bool failDelete = false}) {
    messenger.setMockMethodCallHandler(storage, (call) async {
      calls.add(call.method);
      final args = call.arguments as Map;
      if (call.method == 'copyPdfToPath') {
        if (failCopy) throw PlatformException(code: 'DENIED');
        await source.copy(args['destinationPath'] as String);
        return true;
      }
      if (call.method == 'sha256Pdf') {
        return sha256.convert(await source.readAsBytes()).toString();
      }
      if (call.method == 'deletePdf') {
        if (failDelete) throw PlatformException(code: 'DENIED');
        await source.delete();
        return true;
      }
      throw MissingPluginException(call.method);
    });
    addTearDown(() => messenger.setMockMethodCallHandler(storage, null));
  }
  test('Move PDF into private nested folder verifies bytes before removing source', () async {
    final file = await insertPdf('move', 'Policy');
    final bytes = await file.readAsBytes();
    await folder('Parent'); await folder('Child', parent: 'Parent');
    final repo = DocumentRepository(database: database);
    final before = (await repo.getById('move'))!;
    await repo.moveToFolder(before, 'Child');
    final after = (await repo.getById('move'))!;
    expect(after.id, before.id);
    expect(after.folderId, 'Child');
    expect(after.storagePath, endsWith('/Parent/Child/Policy.pdf'));
    expect(await File(after.storagePath).readAsBytes(), bytes);
    expect(await file.exists(), isFalse);
  });

  test('Move into root retains another record sharing the old physical source', () async {
    final file = await insertPdf('source', 'Policy');
    final bytes = await file.readAsBytes();
    await folder('Parent');
    await db.update('documents', {'folder_id': 'Parent'});
    final second = await insertPdf('alias', 'Alias');
    await db.update('documents', {'storage_uri': file.path}, where: 'id = ?', whereArgs: ['alias']);
    final repo = DocumentRepository(database: database);
    await repo.moveToFolder((await repo.getById('source'))!, null);
    expect(await file.readAsBytes(), bytes);
    expect(await second.exists(), isTrue);
    expect((await repo.getById('alias'))!.storagePath, file.path);
    expect((await repo.getById('source'))!.folderId, isNull);
  });

  test('Move to occupied private filename allocates a safe separate copy', () async {
    final file = await insertPdf('source', 'Policy');
    await folder('Target');
    final occupied = File('${root.path}/DocsGrid/PDFs/Target/Policy.pdf');
    await occupied.parent.create(recursive: true);
    await occupied.writeAsString('other bytes');
    final bytes = await file.readAsBytes();
    final repo = DocumentRepository(database: database);
    await repo.moveToFolder((await repo.getById('source'))!, 'Target');
    final moved = (await repo.getById('source'))!;
    expect(moved.storagePath, isNot(occupied.path));
    expect(await File(moved.storagePath).readAsBytes(), bytes);
    expect(await occupied.readAsString(), 'other bytes');
  });

  test('Move refuses stale storage reference before touching either source', () async {
    final file = await insertPdf('source', 'Policy');
    await folder('Target');
    final repo = DocumentRepository(database: database);
    final stale = (await repo.getById('source'))!;
    final replacement = File('${root.path}/new.pdf');
    await replacement.writeAsString('%PDF-1.4 new');
    await db.update('documents', {'storage_uri': replacement.path});
    await expectLater(repo.moveToFolder(stale, 'Target'), throwsStateError);
    expect(await file.exists(), isTrue);
    expect(await replacement.readAsString(), '%PDF-1.4 new');
    expect((await repo.getById('source'))!.storagePath, replacement.path);
  });

  test('Move refuses missing target folder without changing source', () async {
    final file = await insertPdf('source', 'Policy');
    final repo = DocumentRepository(database: database);
    final before = await db.query('documents');
    await expectLater(repo.moveToFolder((await repo.getById('source'))!, 'absent'), throwsStateError);
    expect(await db.query('documents'), before);
    expect(await file.exists(), isTrue);
  });

  test('Bulk move reports one missing PDF while successfully moving the other', () async {
    final a = await insertPdf('a', 'Alpha');
    final b = await insertPdf('b', 'Beta');
    final bytes = await a.readAsBytes();
    await b.delete();
    await folder('Target');
    final repo = DocumentRepository(database: database);
    final result = await repo.moveManyToFolder([(await repo.getById('a'))!, (await repo.getById('b'))!], 'Target');
    expect(result['moved'], 1);
    expect(result['failures'], ['Beta: Bad state: Original PDF is missing; it was not moved.']);
    expect((await repo.getById('b'))!.folderId, isNull);
    expect(await File((await repo.getById('a'))!.storagePath).readAsBytes(), bytes);
  });

  test('Recovery registers a provider PDF without deleting the shared original', () async {
    final source = File('${root.path}/external.pdf');
    await source.writeAsString('%PDF-1.4 external');
    final calls = <String>[];
    mockProvider(source, calls);
    final repo = DocumentRepository(database: database);
    expect(await repo.importExistingSharedPdf(storageUri: 'content://fixture/source', displayName: 'Recovered.pdf'), isTrue);
    final row = (await db.query('documents')).single;
    expect(row['storage_uri'], 'content://fixture/source');
    expect(row['source'], 'reinstall_recovery');
    expect(row['sha256'], sha256.convert(await source.readAsBytes()).toString());
    expect(calls, ['copyPdfToPath']);
    expect(await source.exists(), isTrue);
  });

  test('Recovery rejects invalid provider bytes and removes temporary staging', () async {
    final source = File('${root.path}/external.pdf');
    await source.writeAsString('invalid');
    final calls = <String>[];
    mockProvider(source, calls);
    final repo = DocumentRepository(database: database);
    await expectLater(repo.importExistingSharedPdf(storageUri: 'content://fixture/source', displayName: 'Invalid.pdf'), throwsStateError);
    expect(await db.query('documents'), isEmpty);
    expect(await source.readAsString(), 'invalid');
    expect(await root.list().where((e) => e.path.contains('/recover_')).toList(), isEmpty);
  });

  test('Recovery repairs a missing old URI while retaining existing document identity and metadata', () async {
    final source = await insertPdf('existing', 'Original');
    final bytes = await source.readAsBytes();
    await db.update('documents', {'storage_uri': null, 'sha256': sha256.convert(bytes).toString(),
      'metadata_json': jsonEncode({'docsGridRecoveryStatus': 'missing', 'custom': 'keep'})});
    final calls = <String>[];
    mockProvider(source, calls);
    final repo = DocumentRepository(database: database);
    expect(await repo.importExistingSharedPdf(storageUri: 'content://fixture/new', displayName: 'Recovered.pdf'), isTrue);
    final row = (await db.query('documents')).single;
    expect(row['id'], 'existing');
    expect(row['storage_uri'], 'content://fixture/new');
    expect(jsonDecode(row['metadata_json'] as String), {'custom': 'keep'});
    expect(await source.readAsBytes(), bytes);
  });

  test('Recovery does not replace an already verified local duplicate', () async {
    final source = await insertPdf('existing', 'Original');
    final bytes = await source.readAsBytes();
    await db.update('documents', {'sha256': sha256.convert(bytes).toString()});
    mockProvider(source, <String>[]);
    final repo = DocumentRepository(database: database);
    expect(await repo.importExistingSharedPdf(storageUri: 'content://fixture/duplicate', displayName: 'Duplicate.pdf'), isFalse);
    expect((await db.query('documents')).single['storage_uri'], source.path);
    expect(await source.readAsBytes(), bytes);
  });

  test('Recovery of the same verified provider URI does not duplicate metadata', () async {
    final source = await insertPdf('existing', 'Original');
    await db.update('documents', {'storage_uri': 'content://fixture/source', 'sha256': sha256.convert(await source.readAsBytes()).toString()});
    final calls = <String>[];
    mockProvider(source, calls);
    final repo = DocumentRepository(database: database);
    expect(await repo.importExistingSharedPdf(storageUri: 'content://fixture/source', displayName: 'Duplicate.pdf'), isFalse);
    expect(await db.query('documents'), hasLength(1));
    expect(calls, ['copyPdfToPath']);
  });

  test('Phone move commits verified Grid bytes before deleting provider original', () async {
    final source = File('${root.path}/external.pdf');
    await source.writeAsString('%PDF-1.4 external');
    final bytes = await source.readAsBytes();
    final calls = <String>[];
    mockProvider(source, calls);
    final repo = DocumentRepository(database: database);
    final result = await repo.moveExternalPdfToGrid(sourceUri: 'content://fixture/source', displayName: 'Policy.pdf');
    expect(result.added, 1);
    expect(calls, ['copyPdfToPath', 'deletePdf']);
    expect(await source.exists(), isFalse);
    final row = (await db.query('documents')).single;
    expect(await File(row['storage_uri'] as String).readAsBytes(), bytes);
  });

  test('Phone move leaves duplicate original untouched', () async {
    final source = await insertPdf('existing', 'Original');
    final bytes = await source.readAsBytes();
    await db.update('documents', {'sha256': sha256.convert(bytes).toString()});
    final calls = <String>[];
    mockProvider(source, calls);
    final repo = DocumentRepository(database: database);
    final result = await repo.moveExternalPdfToGrid(sourceUri: 'content://fixture/source', displayName: 'Policy.pdf');
    expect(result.duplicates, 1);
    expect(calls, ['copyPdfToPath']);
    expect(await source.readAsBytes(), bytes);
    expect(await db.query('documents'), hasLength(1));
  });

  test('Phone move keeps original when provider copy fails', () async {
    final source = File('${root.path}/external.pdf');
    await source.writeAsString('%PDF-1.4 external');
    final calls = <String>[];
    mockProvider(source, calls, failCopy: true);
    final repo = DocumentRepository(database: database);
    await expectLater(repo.moveExternalPdfToGrid(sourceUri: 'content://fixture/source', displayName: 'Policy.pdf'), throwsA(isA<PlatformException>()));
    expect(calls, ['copyPdfToPath']);
    expect(await source.exists(), isTrue);
    expect(await db.query('documents'), isEmpty);
  });

  test('Phone move retains committed Grid copy and original when provider delete fails', () async {
    final source = File('${root.path}/external.pdf');
    await source.writeAsString('%PDF-1.4 external');
    final bytes = await source.readAsBytes();
    final calls = <String>[];
    mockProvider(source, calls, failDelete: true);
    final repo = DocumentRepository(database: database);
    await expectLater(repo.moveExternalPdfToGrid(sourceUri: 'content://fixture/source', displayName: 'Policy.pdf'), throwsA(isA<PlatformException>()));
    expect(calls, ['copyPdfToPath', 'deletePdf']);
    expect(await source.readAsBytes(), bytes);
    final row = (await db.query('documents')).single;
    expect(await File(row['storage_uri'] as String).readAsBytes(), bytes);
  });


  test('Copy with stale source reference rolls back new file and retains replacement and old bytes', () async {
    final old = await insertPdf('stale-copy', 'Policy');
    final original = await old.readAsBytes();
    final repo = DocumentRepository(database: database);
    final stale = (await repo.getById('stale-copy'))!;
    final replacement = File('${root.path}/replacement.pdf')..writeAsStringSync('%PDF-1.4 replacement');
    await db.update('documents', {'storage_uri':replacement.path});
    final before = await db.query('documents');
    await expectLater(repo.copyDocument(stale), throwsStateError);
    expect(await db.query('documents'), before);
    expect(await old.readAsBytes(), original);
    expect(await replacement.readAsString(), '%PDF-1.4 replacement');
    expect(root.listSync(recursive:true).whereType<File>().where((f) => f.path.endsWith('Policy copy.pdf')), isEmpty);
  });

  test('Provider-backed copy with no writable destination refuses to invoke a physical copy', () async {
    await insertPdf('provider-copy','Policy');
    await db.update('documents', {'storage_uri':'content://fixture/source'});
    final calls = <String>[];
    messenger.setMockMethodCallHandler(storage, (call) async {
      calls.add(call.method);
      throw MissingPluginException(call.method);
    });
    addTearDown(() => messenger.setMockMethodCallHandler(storage,null));
    final repo = DocumentRepository(database: database);
    final before = await db.query('documents');
    await expectLater(repo.copyDocument((await repo.getById('provider-copy'))!), throwsStateError);
    expect(calls, isNot(contains('copyPdf')));
    expect(await db.query('documents'), before);
  });



  group('Seven-file audit: durable rename and permanent-delete boundaries', () {
    test('Same-name rename is a true no-op', () async {
      final file = await insertPdf('same-name', 'Policy');
      final repo = DocumentRepository(database: database);
      final before = await db.query('documents');
      final bytes = await file.readAsBytes();
      await repo.rename((await repo.getById('same-name'))!, 'Policy');
      expect(await db.query('documents'), before);
      expect(await file.readAsBytes(), bytes);
      expect(await db.query('history'), isEmpty);
    });

    test('Blank rename cannot modify metadata or physical PDF', () async {
      final file = await insertPdf('blank-name', 'Policy');
      final repo = DocumentRepository(database: database);
      final before = await db.query('documents');
      final bytes = await file.readAsBytes();
      await expectLater(repo.rename((await repo.getById('blank-name'))!, '   '),
          throwsArgumentError);
      expect(await db.query('documents'), before);
      expect(await file.readAsBytes(), bytes);
    });

    test('Rename collision never overwrites a different PDF', () async {
      final file = await insertPdf('collision-name', 'Policy');
      final target = File('${root.path}/Existing.pdf')..writeAsStringSync('other bytes');
      final repo = DocumentRepository(database: database);
      final before = await db.query('documents');
      final bytes = await file.readAsBytes();
      await expectLater(repo.rename((await repo.getById('collision-name'))!, 'Existing'),
          throwsStateError);
      expect(await db.query('documents'), before);
      expect(await file.readAsBytes(), bytes);
      expect(await target.readAsString(), 'other bytes');
    });

    test('Stale name rejected before changing the original bytes', () async {
      final file = await insertPdf('stale-name', 'Policy');
      final repo = DocumentRepository(database: database);
      final stale = (await repo.getById('stale-name'))!;
      await db.update('documents', {'name': 'Changed'});
      final before = await db.query('documents');
      final bytes = await file.readAsBytes();
      await expectLater(repo.rename(stale, 'Different'), throwsStateError);
      expect(await db.query('documents'), before);
      expect(await file.readAsBytes(), bytes);
      expect(await File('${root.path}/Different.pdf').exists(), isFalse);
    });

    test('Missing private PDF does not get a false renamed record', () async {
      final file = await insertPdf('missing-rename', 'Policy');
      await file.delete();
      final repo = DocumentRepository(database: database);
      final before = await db.query('documents');
      await expectLater(repo.rename((await repo.getById('missing-rename'))!, 'Renewed'),
          throwsStateError);
      expect(await db.query('documents'), before);
      expect(await File('${root.path}/Renewed.pdf').exists(), isFalse);
    });

    test('Database failure after physical rename restores original path and bytes', () async {
      final file = await insertPdf('rollback-name', 'Policy');
      final repo = DocumentRepository(database: database);
      final before = await db.query('documents');
      final bytes = await file.readAsBytes();
      await db.execute("CREATE TRIGGER reject_rename BEFORE UPDATE OF name ON documents "
          "WHEN NEW.id = 'rollback-name' BEGIN SELECT RAISE(ABORT, 'fixture rollback'); END");
      await expectLater(repo.rename((await repo.getById('rollback-name'))!, 'Renewed'),
          throwsA(isA<DatabaseException>()));
      expect(await db.query('documents'), before);
      expect(await file.readAsBytes(), bytes);
      expect(await File('${root.path}/Renewed.pdf').exists(), isFalse);
      expect(await db.query('history', where: "action = 'renamed'"), isEmpty);
    });

    for (final accepted in [true, false]) {
      test('Provider rename uses returned locator and preserves identity: $accepted', () async {
        final file = await insertPdf('provider-rename', 'Policy');
        await db.update('documents', {'storage_uri': 'content://fixture/original'});
        final calls = <MethodCall>[];
        messenger.setMockMethodCallHandler(storage, (call) async {
          calls.add(call);
          if (call.method == 'renamePdf' && accepted) {
            return 'content://fixture/renewed';
          }
          throw PlatformException(code: 'DENIED');
        });
        addTearDown(() => messenger.setMockMethodCallHandler(storage, null));
        final repo = DocumentRepository(database: database);
        final before = await db.query('documents');
        final future = repo.rename((await repo.getById('provider-rename'))!, 'Renewed');
        if (accepted) {
          await future;
          final row = (await db.query('documents')).single;
          expect(row['id'], 'provider-rename');
          expect(row['name'], 'Renewed');
          expect(row['storage_uri'], 'content://fixture/renewed');
        } else {
          await expectLater(future, throwsA(isA<PlatformException>()));
          expect(await db.query('documents'), before);
        }
        final rename = calls.where((call) => call.method == 'renamePdf').single;
        expect(rename.arguments, {'uri': 'content://fixture/original', 'name': 'Renewed.pdf'});
        expect(calls.map((call) => call.method), isNot(contains('deletePdf')));
        expect(await file.exists(), isTrue);
      });
    }

    test('Permanent delete refuses an active record without touching bytes', () async {
      final file = await insertPdf('active-delete', 'Policy');
      final repo = DocumentRepository(database: database);
      final before = await db.query('documents');
      final bytes = await file.readAsBytes();
      await expectLater(repo.permanentlyDelete((await repo.getById('active-delete'))!),
          throwsStateError);
      expect(await db.query('documents'), before);
      expect(await file.readAsBytes(), bytes);
    });

    test('Permanent delete rejects stale recycled location', () async {
      final file = await insertPdf('stale-delete', 'Policy', deleted: true);
      final replacement = File('${root.path}/replacement.pdf')..writeAsStringSync('replacement');
      final repo = DocumentRepository(database: database);
      final stale = (await repo.listTrash()).single;
      await db.update('documents', {'storage_uri': replacement.path});
      final before = await db.query('documents');
      await expectLater(repo.permanentlyDelete(stale), throwsStateError);
      expect(await db.query('documents'), before);
      expect(await file.exists(), isTrue);
      expect(await replacement.readAsString(), 'replacement');
    });

    test('Permanent delete keeps bytes shared by a bare path and file URI record', () async {
      final file = await insertPdf('recycled-alias', 'Recycled', deleted: true);
      final bytes = await file.readAsBytes();
      await insertPdf('active-alias', 'Active');
      await db.update('documents', {'storage_uri': file.uri.toString()},
          where: 'id = ?', whereArgs: ['active-alias']);
      final repo = DocumentRepository(database: database);
      await repo.permanentlyDelete((await repo.listTrash()).single);
      final row = (await db.query('documents')).single;
      expect(row['id'], 'active-alias');
      expect(row['storage_uri'], file.uri.toString());
      expect(await file.readAsBytes(), bytes);
    });

    test('Provider permanent-delete denial retains recycled record', () async {
      final file = await insertPdf('denied-delete', 'Policy', deleted: true);
      await db.update('documents', {'storage_uri': 'content://fixture/denied'});
      final calls = <MethodCall>[];
      messenger.setMockMethodCallHandler(storage, (call) async {
        calls.add(call);
        throw PlatformException(code: 'DENIED');
      });
      addTearDown(() => messenger.setMockMethodCallHandler(storage, null));
      final repo = DocumentRepository(database: database);
      final before = await db.query('documents');
      await expectLater(repo.permanentlyDelete((await repo.listTrash()).single),
          throwsA(isA<PlatformException>()));
      expect(await db.query('documents'), before);
      expect(calls.where((c) => c.method == 'deletePdf').single.arguments,
          {'uri': 'content://fixture/denied'});
      expect(await file.exists(), isTrue);
    });
  });

}
