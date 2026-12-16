import 'dart:io';
import 'dart:convert';

import 'support/audit_file_picker.dart';

import 'package:crypto/crypto.dart';
import 'package:docs_grid/core/database/app_database.dart';
import 'package:docs_grid/features/documents/data/document_repository.dart';
import 'package:docs_grid/features/folders/data/folder_repository.dart';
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
    // Real repository changes debounce persistent preview invalidation for
    // 120 ms. Let the cache work finish while its fixture directory and
    // path-provider handler are still valid, before removing the test data.
    await Future<void>.delayed(const Duration(milliseconds: 160));
    await db.close();
    messenger.setMockMethodCallHandler(pathChannel, null);
    for (var attempt = 0; ; attempt++) {
      try {
        if (await root.exists()) await root.delete(recursive: true);
        break;
      } on FileSystemException catch (error) {
        if (error.osError?.errorCode != 39 || attempt >= 4) rethrow;
        await Future<void>.delayed(const Duration(milliseconds: 50));
      }
    }
    expect(await root.exists(), isFalse);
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
        // The move must pass the exact archived revision to native deletion.
        expect(args['expectedSha256'], sha256.convert(await source.readAsBytes()).toString());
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
    expect(calls, ['copyPdfToPath', 'sha256Pdf', 'deletePdf']);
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
    expect(calls, ['copyPdfToPath', 'sha256Pdf', 'deletePdf']);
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



  group('Pending picker-driven repository paths', () {
    DocumentRepository repository() => DocumentRepository(database: database);
    Future<File> source(String id, {String? contents}) async {
      final file = File('${root.path}/picked_$id.pdf');
      await file.writeAsString(contents ?? '%PDF-1.4\npicked $id\n%%EOF');
      return file;
    }

    Iterable<File> importedFiles() {
      final directory = Directory('${root.path}/DocsGrid/PDFs');
      return directory.existsSync()
          ? directory.listSync(recursive: true).whereType<File>()
          : <File>[];
    }

    test('File picker cancellation has no library or history side effect', () async {
      final picker = AuditFilePicker.install([]);
      final result = await repository().importPdfs();
      expect(result.added, 0);
      expect(result.failed, 0);
      expect(result.duplicates, 0);
      expect(picker.requests.single, ['pdf']);
      expect(await db.query('documents'), isEmpty);
      expect(await db.query('history'), isEmpty);
      expect(importedFiles(), isEmpty);
    });

    test('Picker error propagates before any PDF or record is written', () async {
      AuditFilePicker.install([]).error = StateError('picker denied');
      await expectLater(repository().importPdfs(), throwsStateError);
      expect(await db.query('documents'), isEmpty);
      expect(importedFiles(), isEmpty);
    });

    for (final (name, category) in [
      ('Aadhaar card.pdf', 'identity'),
      ('Insurance policy.pdf', 'insurance'),
      ('Bank statement.pdf', 'finance'),
      ('Doctor prescription.pdf', 'medical'),
      ('Property registry.pdf', 'property'),
      ('Vehicle chassis.pdf', 'vehicle'),
      ('School marksheet.pdf', 'education'),
      ('Unsorted.pdf', null),
    ]) {
      test('Import identifies suggested category and verifies private bytes: $name', () async {
        final original = await source('category');
        final bytes = await original.readAsBytes();
        final picker = AuditFilePicker.install([AuditPickedFile.local(original, name)]);
        String? proposed;
        final result = await repository().importPdfs(
          review: (suggested, id, categories) async {
            proposed = id;
            expect(categories.map((c) => c.id), contains('insurance'));
            return ImportDecision(name: suggested, categoryId: id);
          },
        );
        expect(proposed, category);
        expect(result.added, 1);
        expect(result.failed, 0);
        expect(picker.requests.single, ['pdf']);
        final row = (await db.query('documents')).single;
        expect(row['category_id'], category);
        expect(row['original_name'], name);
        expect(row['source'], 'file_picker');
        expect(row['sha256'], sha256.convert(bytes).toString());
        expect(row['size_bytes'], bytes.length);
        expect(await File(row['storage_uri'] as String).readAsBytes(), bytes);
        expect(await original.readAsBytes(), bytes);
        expect(await db.query('history', where: "action = 'imported'"), hasLength(1));
      });
    }

    test('Import rejects non-PDF signature without creating metadata or removing source', () async {
      final original = await source('invalid', contents: 'not a valid document');
      AuditFilePicker.install([AuditPickedFile.local(original, 'Fake.pdf')]);
      final result = await repository().importPdfs();
      expect(result.failed, 1);
      expect(result.added, 0);
      expect(result.errors.single, contains('missing the %PDF- signature'));
      expect(await db.query('documents'), isEmpty);
      expect(await original.readAsString(), 'not a valid document');
      expect(importedFiles(), isEmpty);
    });

    test('Import verifies pathless stream, preserves exact bytes and removes temporary staging', () async {
      final bytes = '%PDF-1.4\nstreamed provider\n%%EOF'.codeUnits;
      AuditFilePicker.install([AuditPickedFile.stream('Provider.pdf', bytes)]);
      final result = await repository().importPdfs();
      expect(result.added, 1);
      final row = (await db.query('documents')).single;
      expect(await File(row['storage_uri'] as String).readAsBytes(), bytes);
      expect(row['sha256'], sha256.convert(bytes).toString());
      expect(root.listSync().whereType<File>().where((f) => f.path.contains('/import_')), isEmpty);
    });

    test('Empty provider stream is reported as failed and its staging file is removed', () async {
      AuditFilePicker.install([AuditPickedFile.stream('Empty.pdf', [])]);
      final result = await repository().importPdfs();
      expect(result.failed, 1);
      expect(result.added, 0);
      expect(result.errors.single, contains('could not be read'));
      expect(await db.query('documents'), isEmpty);
      expect(root.listSync().whereType<File>().where((f) => f.path.contains('/import_')), isEmpty);
    });

    test('Import review rejection is a skip, not a failure or a duplicate', () async {
      final original = await source('declined');
      final before = await original.readAsBytes();
      AuditFilePicker.install([AuditPickedFile.local(original, 'Policy.pdf')]);
      final result = await repository().importPdfs(review: (_, _, _) async => null);
      expect(result.skipped, 1);
      expect(result.failed, 0);
      expect(result.added, 0);
      expect(await db.query('documents'), isEmpty);
      expect(await original.readAsBytes(), before);
    });

    test('Import preserves original name but sanitizes reviewed display name', () async {
      final original = await source('safe-name');
      AuditFilePicker.install([AuditPickedFile.local(original, 'Original.pdf')]);
      final result = await repository().importPdfs(
          review: (_, _, _) async => const ImportDecision(name: 'Renewal:2027?'));
      expect(result.added, 1);
      final row = (await db.query('documents')).single;
      expect(row['original_name'], 'Original.pdf');
      expect(row['name'], 'Renewal_2027_');
      expect(row['storage_uri'], endsWith('/Renewal_2027_.pdf'));
      expect(await File(row['storage_uri'] as String).readAsBytes(), await original.readAsBytes());
    });

    for (final (chosen, expected) in [
      ('', 'Document'),
      (List.filled(160, 'a').join(), List.filled(120, 'a').join()),
      ('Policy.PDF', 'Policy'),
    ]) {
      test('Import normalizes empty, long or case-variant reviewed filename: $expected', () async {
        final original = await source('bounded-name');
        AuditFilePicker.install([AuditPickedFile.local(original, 'Original.pdf')]);
        final result = await repository().importPdfs(
            review: (_, _, _) async => ImportDecision(name: chosen));
        expect(result.added, 1);
        final row = (await db.query('documents')).single;
        expect(row['name'], expected);
        expect(await File(row['storage_uri'] as String).readAsBytes(), await original.readAsBytes());
      });
    }

    test('Unknown reviewed category cannot become an invalid foreign key', () async {
      final original = await source('unknown-category');
      AuditFilePicker.install([AuditPickedFile.local(original, 'Policy.pdf')]);
      final result = await repository().importPdfs(
        review: (_, _, _) async => const ImportDecision(name: 'Reviewed', categoryId: 'absent'),
      );
      expect(result.added, 1);
      expect((await db.query('documents')).single['category_id'], isNull);
      expect(await db.rawQuery('PRAGMA foreign_key_check'), isEmpty);
    });

    test('Duplicate PDF is rejected before review or creation of a second file', () async {
      final original = await source('duplicate');
      final bytes = await original.readAsBytes();
      final picker = AuditFilePicker.install([AuditPickedFile.local(original, 'Policy.pdf')]);
      final repo = repository();
      expect((await repo.importPdfs()).added, 1);
      final first = await db.query('documents');
      final second = await repo.importPdfs(review: (_, _, _) async {
        fail('Duplicate bytes must not reach the review dialog');
      });
      expect(second.duplicates, 1);
      expect(second.added, 0);
      expect(await db.query('documents'), first);
      expect(importedFiles(), hasLength(1));
      expect(picker.requests, hasLength(2));
      expect(await original.readAsBytes(), bytes);
    });

    test('Equal names with different bytes create separate files rather than overwriting', () async {
      final a = await source('first');
      final b = await source('second');
      AuditFilePicker.install([
        AuditPickedFile.local(a, 'Same.pdf'),
        AuditPickedFile.local(b, 'Same.pdf'),
      ]);
      final result = await repository().importPdfs(review: (_, _, _) async {
        fail('Multi-file import does not invoke single-file review');
      });
      expect(result.added, 2);
      final rows = await db.query('documents', orderBy: 'name');
      expect(rows.map((r) => r['name']), unorderedEquals(['Same', 'Same (1)']));
      expect(rows.map((r) => r['storage_uri']).toSet(), hasLength(2));
      expect(rows.map((r) => r['sha256']), unorderedEquals([
        sha256.convert(await a.readAsBytes()).toString(),
        sha256.convert(await b.readAsBytes()).toString(),
      ]));
      expect(importedFiles(), hasLength(2));
    });

    test('Mixed batch reports two successes, a duplicate and an invalid PDF independently', () async {
      final a = await source('mixed-a');
      final b = await source('mixed-b');
      final invalid = await source('mixed-invalid', contents: 'invalid');
      AuditFilePicker.install([
        AuditPickedFile.local(a, 'A.pdf'),
        AuditPickedFile.local(invalid, 'Bad.pdf'),
        AuditPickedFile.local(a, 'Duplicate.pdf'),
        AuditPickedFile.local(b, 'B.pdf'),
      ]);
      final result = await repository().importPdfs();
      expect(result.added, 2);
      expect(result.duplicates, 1);
      expect(result.failed, 1);
      expect(result.skipped, 0);
      expect(await db.query('documents'), hasLength(2));
      expect(importedFiles(), hasLength(2));
      expect(await invalid.readAsString(), 'invalid');
    });

    test('Insert failure rolls back imported metadata and deletes only the new private copy', () async {
      final original = await source('failed-insert');
      final bytes = await original.readAsBytes();
      AuditFilePicker.install([AuditPickedFile.local(original, 'Rejected.pdf')]);
      await db.execute("CREATE TRIGGER audit_reject_import BEFORE INSERT ON documents "
          "BEGIN SELECT RAISE(ABORT, 'fixture insert failure'); END");
      final result = await repository().importPdfs();
      expect(result.failed, 1);
      expect(result.added, 0);
      expect(await db.query('documents'), isEmpty);
      expect(await db.query('history', where: "action = 'imported'"), isEmpty);
      expect(importedFiles(), isEmpty);
      expect(await original.readAsBytes(), bytes);
    });

    test('Review-time duplicate collision preserves pre-existing record and cleans new copy', () async {
      final original = await source('race-duplicate');
      final bytes = await original.readAsBytes();
      AuditFilePicker.install([AuditPickedFile.local(original, 'Policy.pdf')]);
      final result = await repository().importPdfs(review: (name, _, _) async {
        await db.insert('documents', {
          'id': 'other-import', 'name': 'Other',
          'storage_uri': original.path, 'size_bytes': bytes.length,
          'sha256': sha256.convert(bytes).toString(),
          'created_at': stamp, 'updated_at': stamp,
        });
        return ImportDecision(name: name);
      });
      expect(result.duplicates, 1);
      expect(result.added, 0);
      expect((await db.query('documents')).single['id'], 'other-import');
      expect(importedFiles(), isEmpty);
      expect(await original.readAsBytes(), bytes);
    });

    test('Relink picker cancellation retains missing reference', () async {
      await insertPdf('relink-cancel', 'Policy');
      await db.update('documents', {'storage_uri': 'missing://relink-cancel'});
      final repo = repository();
      final before = await db.query('documents');
      AuditFilePicker.install([]);
      await repo.relinkDocument((await repo.getById('relink-cancel'))!);
      expect(await db.query('documents'), before);
      expect(importedFiles(), isEmpty);
    });

    for (final streamed in [false, true]) {
      test('Relink verified matching PDF preserves ID, category and original source: stream=$streamed', () async {
        final original = await source('relink-match');
        final bytes = await original.readAsBytes();
        await insertPdf('relink-match', 'Policy');
        await db.update('documents', {
          'storage_uri': 'missing://relink-match', 'category_id': 'insurance',
          'sha256': sha256.convert(bytes).toString(), 'is_favorite': 1,
        });
        AuditFilePicker.install([streamed
            ? AuditPickedFile.stream('Replacement.pdf', bytes)
            : AuditPickedFile.local(original, 'Replacement.pdf')]);
        final repo = repository();
        await repo.relinkDocument((await repo.getById('relink-match'))!);
        final row = (await db.query('documents')).single;
        expect(row['id'], 'relink-match');
        expect(row['category_id'], 'insurance');
        expect(row['is_favorite'], 1);
        expect(row['sha256'], sha256.convert(bytes).toString());
        expect(row['size_bytes'], bytes.length);
        expect(await File(row['storage_uri'] as String).readAsBytes(), bytes);
        expect(await original.readAsBytes(), bytes);
        expect(await db.query('history', where: "action = 'relinked'"), hasLength(1));
        expect(root.listSync().whereType<File>().where((f) => f.path.contains('/relink_')), isEmpty);
      });
    }

    test('Relink without recorded hash establishes hash from verified replacement', () async {
      final original = await source('relink-no-hash');
      await insertPdf('no-hash', 'Policy');
      await db.update('documents', {'storage_uri': 'missing://no-hash', 'sha256': null});
      AuditFilePicker.install([AuditPickedFile.local(original, 'Policy.pdf')]);
      final repo = repository();
      await repo.relinkDocument((await repo.getById('no-hash'))!);
      final row = (await db.query('documents')).single;
      expect(row['sha256'], sha256.convert(await original.readAsBytes()).toString());
      expect(row['id'], 'no-hash');
    });

    test('Relink refuses valid PDF with wrong SHA-256', () async {
      final original = await source('wrong-hash');
      await insertPdf('wrong-hash', 'Policy');
      await db.update('documents', {
        'storage_uri': 'missing://wrong-hash',
        'sha256': List.filled(64, 'a').join(),
      });
      AuditFilePicker.install([AuditPickedFile.local(original, 'Wrong.pdf')]);
      final repo = repository();
      final before = await db.query('documents');
      await expectLater(repo.relinkDocument((await repo.getById('wrong-hash'))!),
          throwsA(isA<StateError>().having((e) => e.toString(), 'message', contains('SHA-256 mismatch'))));
      expect(await db.query('documents'), before);
      expect(importedFiles(), isEmpty);
      expect(await original.exists(), isTrue);
    });

    test('Relink refuses malformed provider stream and removes staging without changing row', () async {
      await insertPdf('bad-relink', 'Policy');
      await db.update('documents', {'storage_uri': 'missing://bad-relink'});
      AuditFilePicker.install([AuditPickedFile.stream('Bad.pdf', [1, 2, 3])]);
      final repo = repository();
      final before = await db.query('documents');
      await expectLater(repo.relinkDocument((await repo.getById('bad-relink'))!), throwsStateError);
      expect(await db.query('documents'), before);
      expect(importedFiles(), isEmpty);
      expect(root.listSync().whereType<File>().where((f) => f.path.contains('/relink_')), isEmpty);
    });

    test('Relink selected path disappearing before read retains existing metadata', () async {
      final original = await source('lost-relink');
      await original.delete();
      await insertPdf('lost-relink', 'Policy');
      await db.update('documents', {'storage_uri': 'missing://lost-relink'});
      final before = await db.query('documents');
      AuditFilePicker.install([AuditPickedFile.local(original, 'Lost.pdf')]);
      final repo = repository();
      await expectLater(repo.relinkDocument((await repo.getById('lost-relink'))!), throwsStateError);
      expect(await db.query('documents'), before);
      expect(importedFiles(), isEmpty);
    });

    test('Relink stale deleted database row rejects verified selection before publishing', () async {
      final original = await source('removed-row');
      await insertPdf('removed-row', 'Policy');
      final repo = repository();
      final stale = (await repo.getById('removed-row'))!;
      await db.delete('documents');
      AuditFilePicker.install([AuditPickedFile.local(original, 'Policy.pdf')]);
      await expectLater(repo.relinkDocument(stale), throwsStateError);
      expect(await db.query('documents'), isEmpty);
      expect(importedFiles(), isEmpty);
      expect(await original.exists(), isTrue);
    });

    test('Relink database transaction failure cleans replacement but leaves missing record and source', () async {
      final original = await source('relink-rollback');
      final bytes = await original.readAsBytes();
      await insertPdf('relink-rollback', 'Policy');
      await db.update('documents', {'storage_uri': 'missing://relink-rollback'});
      final before = await db.query('documents');
      AuditFilePicker.install([AuditPickedFile.local(original, 'Policy.pdf')]);
      await db.execute("CREATE TRIGGER audit_reject_relink BEFORE UPDATE OF storage_uri ON documents "
          "BEGIN SELECT RAISE(ABORT, 'fixture relink failure'); END");
      final repo = repository();
      await expectLater(repo.relinkDocument((await repo.getById('relink-rollback'))!),
          throwsA(isA<DatabaseException>()));
      expect(await db.query('documents'), before);
      expect(importedFiles(), isEmpty);
      expect(await original.readAsBytes(), bytes);
    });

    test('Relink into nested private folder keeps logical folder and verified bytes', () async {
      final original = await source('nested-relink');
      await folder('Parent');
      await folder('Child', parent: 'Parent');
      await insertPdf('nested-relink', 'Policy');
      await db.update('documents', {
        'storage_uri': 'missing://nested-relink', 'folder_id': 'Child',
      });
      AuditFilePicker.install([AuditPickedFile.local(original, 'Replacement.pdf')]);
      final repo = repository();
      await repo.relinkDocument((await repo.getById('nested-relink'))!);
      final row = (await db.query('documents')).single;
      expect(row['folder_id'], 'Child');
      expect(row['storage_uri'], endsWith('/Parent/Child/Policy.pdf'));
      expect(await File(row['storage_uri'] as String).readAsBytes(), await original.readAsBytes());
    });
  });



  group('Provider folder identities and rollback through real SQLite', () {
    const parentUri = 'content://audit/parent';
    const childUri = 'content://audit/parent/Child';
    const rootOld = 'content://audit/Old';
    const rootNew = 'content://audit/New';
    late List<MethodCall> calls;
    late Map<String, String> children;
    late List<String> removed;
    bool rejectLookup = false;
    bool rejectRollback = false;

    void installFolders() {
      calls = [];
      removed = [];
      children = {};
      rejectLookup = false;
      rejectRollback = false;
      messenger.setMockMethodCallHandler(storage, (call) async {
        calls.add(call);
        final args = call.arguments as Map;
        switch (call.method) {
          case 'findChildUri':
            final key = '${args['parentUri']}/${args['name']}';
            if (rejectLookup) throw PlatformException(code: 'DENIED');
            final result = children[key];
            if (result == null) throw PlatformException(code: 'NOT_FOUND');
            return result;
          case 'createDirectory':
            final key = '${args['parentUri']}/${args['name']}';
            children[key] = key;
            return key;
          case 'listDirectory':
            return <Object?>[];
          case 'renamePdf':
            if (args['uri'] == rootOld && args['name'] == 'New') {
              return rootNew;
            }
            if (args['uri'] == rootNew && args['name'] == 'Old') {
              if (rejectRollback) throw PlatformException(code: 'DENIED');
              return rootOld;
            }
            throw PlatformException(code: 'UNEXPECTED_RENAME');
          case 'deletePdf':
            final uri = args['uri'] as String;
            removed.add(uri);
            children.removeWhere((_, value) => value == uri);
            return true;
        }
        throw MissingPluginException(call.method);
      });
      addTearDown(() => messenger.setMockMethodCallHandler(storage, null));
    }

    FolderRepository folders() => FolderRepository(database: database);

    Future<void> physical(String id, String uri, {String? parent, String? name}) async {
      await folder(id, parent: parent);
      await db.update('folders', {'storage_uri_or_relative_path': uri,
        'name': ?name}, where: 'id = ?', whereArgs: [id]);
    }

    test('Ensuring virtual nested folder reuses real provider child and persists exact locator', () async {
      installFolders();
      await physical('Parent', parentUri);
      await folder('Child', parent: 'Parent');
      children['$parentUri/Child'] = childUri;
      expect(await folders().ensurePhysicalStorageUri('Child'), childUri);
      final row = (await db.query('folders', where: 'id = ?', whereArgs: ['Child'])).single;
      expect(row['storage_uri_or_relative_path'], childUri);
      expect(calls.map((x) => x.method), ['findChildUri']);
      expect(await folders().ensurePhysicalStorageUri('Child'), childUri);
      expect(calls, hasLength(1));
      expect(await db.rawQuery('PRAGMA foreign_key_check'), isEmpty);
    });

    test('Ensuring nested folder creates only a provider-confirmed missing child', () async {
      installFolders();
      await physical('Parent', parentUri);
      await folder('Child', parent: 'Parent');
      expect(await folders().ensurePhysicalStorageUri('Child'), childUri);
      expect(calls.map((x) => x.method), ['findChildUri', 'createDirectory']);
      expect(children['$parentUri/Child'], childUri);
      expect((await db.query('folders', where: 'id = ?', whereArgs: ['Child'])).single['storage_uri_or_relative_path'], childUri);
      expect(removed, isEmpty);
    });

    test('Provider denial cannot be mistaken for a missing physical folder', () async {
      installFolders();
      await physical('Parent', parentUri);
      await folder('Child', parent: 'Parent');
      final before = await db.query('folders');
      rejectLookup = true;
      await expectLater(folders().ensurePhysicalStorageUri('Child'), throwsA(isA<PlatformException>()));
      expect(calls.map((x) => x.method), ['findChildUri']);
      expect(await db.query('folders'), before);
      expect(removed, isEmpty);
    });

    test('Recovery reuses an existing provider folder only after checking directory readability', () async {
      installFolders();
      await physical('Parent', parentUri);
      children['$parentUri/Child'] = childUri;
      final child = await folders().create(name: 'Child', parentId: 'Parent', reuseExistingPhysical: true);
      expect(child.storageUri, childUri);
      expect(child.parentId, 'Parent');
      expect(calls.map((x) => x.method), ['findChildUri', 'listDirectory']);
      expect((await db.query('folders', where: 'id = ?', whereArgs: [child.id])).single['storage_uri_or_relative_path'], childUri);
      expect(removed, isEmpty);
    });

    for (final reused in [false, true]) {
      test('Failed SQLite folder creation cleans only newly created provider directory: $reused', () async {
        installFolders();
        await physical('Parent', parentUri);
        if (reused) children['$parentUri/Child'] = childUri;
        await db.execute("CREATE TRIGGER reject_child BEFORE INSERT ON folders "
            "WHEN NEW.name = 'Child' BEGIN SELECT RAISE(ABORT, 'fixture failure'); END");
        final before = await db.query('folders');
        await expectLater(folders().create(name: 'Child', parentId: 'Parent', reuseExistingPhysical: reused),
            throwsA(anything));
        expect(await db.query('folders'), before);
        expect(removed, reused ? <String>[] : [childUri]);
        expect(children.containsKey('$parentUri/Child'), reused);
        expect(await db.rawQuery('PRAGMA foreign_key_check'), isEmpty);
      });
    }

    Future<void> nestedRenameFixture() async {
      await physical('root', rootOld, name: 'Old');
      await physical('child', '$rootOld/Child', parent: 'root', name: 'Child');
      await insertPdf('root-pdf', 'Root policy');
      await insertPdf('child-pdf', 'Child policy');
      await db.update('documents', {'folder_id': 'root', 'storage_uri': '$rootOld/Root policy.pdf'},
          where: 'id = ?', whereArgs: ['root-pdf']);
      await db.update('documents', {'folder_id': 'child', 'storage_uri': '$rootOld/Child/Child policy.pdf'},
          where: 'id = ?', whereArgs: ['child-pdf']);
      children['$rootNew/Child'] = '$rootNew/Child';
      children['$rootNew/Root policy.pdf'] = '$rootNew/Root policy.pdf';
      children['$rootNew/Child/Child policy.pdf'] = '$rootNew/Child/Child policy.pdf';
    }

    test('Provider ancestor rename updates nested folder and PDF locators in one transaction', () async {
      installFolders();
      await nestedRenameFixture();
      final before = await File('${root.path}/child-pdf.pdf').readAsBytes();
      await folders().rename('root', 'New');
      final rows = await db.query('folders');
      final parent = rows.singleWhere((r) => r['id'] == 'root');
      final child = rows.singleWhere((r) => r['id'] == 'child');
      expect(parent['name'], 'New');
      expect(parent['storage_uri_or_relative_path'], rootNew);
      expect(child['storage_uri_or_relative_path'], '$rootNew/Child');
      expect(child['parent_id'], 'root');
      final docs = await db.query('documents');
      expect(docs.singleWhere((r) => r['id'] == 'root-pdf')['storage_uri'], '$rootNew/Root policy.pdf');
      expect(docs.singleWhere((r) => r['id'] == 'child-pdf')['storage_uri'], '$rootNew/Child/Child policy.pdf');
      expect(await File('${root.path}/child-pdf.pdf').readAsBytes(), before);
      expect(calls.where((c) => c.method == 'renamePdf'), hasLength(1));
      expect(removed, isEmpty);
    });

    for (final databaseFailure in [false, true]) {
      test('Provider ancestor rename rollback preserves database and original identities: $databaseFailure', () async {
        installFolders();
        await nestedRenameFixture();
        final beforeFolders = await db.query('folders');
        final beforeDocs = await db.query('documents');
        final beforeBytes = await File('${root.path}/child-pdf.pdf').readAsBytes();
        if (databaseFailure) {
          await db.execute("CREATE TRIGGER reject_rename BEFORE UPDATE OF name ON folders "
              "WHEN NEW.name = 'New' BEGIN SELECT RAISE(ABORT, 'fixture failure'); END");
        } else {
          children.remove('$rootNew/Child/Child policy.pdf');
        }
        await expectLater(folders().rename('root', 'New'), throwsA(anything));
        expect(await db.query('folders'), beforeFolders);
        expect(await db.query('documents'), beforeDocs);
        expect(await File('${root.path}/child-pdf.pdf').readAsBytes(), beforeBytes);
        expect(calls.where((c) => c.method == 'renamePdf').map((c) => c.arguments).toList(), [
          {'uri': rootOld, 'name': 'New'}, {'uri': rootNew, 'name': 'Old'},
        ]);
        expect(removed, isEmpty);
      });
    }

    test('Failed rollback rename still preserves all stored references and performs no deletion', () async {
      installFolders();
      await nestedRenameFixture();
      children.clear();
      rejectRollback = true;
      final beforeFolders = await db.query('folders');
      final beforeDocs = await db.query('documents');
      await expectLater(folders().rename('root', 'New'), throwsA(anything));
      expect(await db.query('folders'), beforeFolders);
      expect(await db.query('documents'), beforeDocs);
      expect(calls.where((c) => c.method == 'renamePdf'), hasLength(2));
      expect(removed, isEmpty);
    });

    test('Private folder rename refuses pre-existing destination without mixing bytes', () async {
      await folder('Old');
      final old = File('${root.path}/DocsGrid/PDFs/Old/Policy.pdf');
      final occupied = File('${root.path}/DocsGrid/PDFs/New/Policy.pdf');
      await old.parent.create(recursive: true);
      await occupied.parent.create(recursive: true);
      await old.writeAsString('%PDF-1.4 original');
      await occupied.writeAsString('%PDF-1.4 other');
      await insertPdf('policy', 'Policy');
      await db.update('documents', {'folder_id': 'Old', 'storage_uri': old.path});
      final before = await db.query('documents');
      await expectLater(folders().rename('Old', 'New'), throwsStateError);
      expect(await old.readAsString(), '%PDF-1.4 original');
      expect(await occupied.readAsString(), '%PDF-1.4 other');
      expect(await db.query('documents'), before);
    });

    test('Folder recycle inspection describes nested paths without changing any bytes or rows', () async {
      await folder('Parent');
      await folder('Child', parent: 'Parent');
      final file = await insertPdf('policy', 'Policy', deleted: true);
      await db.update('documents', {'folder_id': 'Child', 'trash_operation_id': 'audit-trash'});
      await db.update('folders', {'deleted_at': stamp, 'trash_operation_id': 'audit-trash'});
      final bytes = await file.readAsBytes();
      final beforeFolders = await db.query('folders');
      final beforeDocs = await db.query('documents');
      final result = await folders().trashFolderContents('Parent');
      expect(result['rootName'], 'Parent');
      expect(result['folderCount'], 2);
      expect(result['pdfCount'], 1);
      expect((result['folders'] as List).map((r) => (r as Map)['path']),
          unorderedEquals(['Parent', 'Parent / Child']));
      expect(await db.query('folders'), beforeFolders);
      expect(await db.query('documents'), beforeDocs);
      expect(await file.readAsBytes(), bytes);
      await expectLater(folders().trashFolderContents('missing'), throwsStateError);
    });
  });


  group('Coverage closeout: migration and copy failure isolation', () {
    const dest = 'content://fixture/migration';
    for (final scenario in ['new', 'identical', 'different', 'checksum', 'database', 'denied']) {
      test('Migration $scenario preserves all original bytes and rolls back only newly copied destination', () async {
        final source = await insertPdf('migration', 'Policy');
        final bytes = await source.readAsBytes();
        final digest = sha256.convert(bytes).toString();
        final other = File('${root.path}/provider-copy.pdf');
        final calls = <String>[];
        final progress = <int>[];
        final uri = '$dest/Policy.pdf';
        if (scenario == 'identical') await other.writeAsBytes(bytes);
        if (scenario == 'different') await other.writeAsString('%PDF-1.4 different');
        if (scenario == 'database') {
          await db.execute("CREATE TRIGGER reject_migration BEFORE UPDATE OF storage_uri ON documents "
              "BEGIN SELECT RAISE(ABORT, 'fixture database failure'); END");
        }
        messenger.setMockMethodCallHandler(storage, (call) async {
          calls.add(call.method);
          final a = call.arguments as Map;
          switch (call.method) {
            case 'findChildUri':
              expect(a['parentUri'], dest);
              expect(a['name'], 'Policy.pdf');
              if (scenario == 'denied') throw PlatformException(code: 'DENIED');
              if (await other.exists()) return uri;
              throw PlatformException(code: 'NOT_FOUND');
            case 'copyPdf':
              expect(a['sourceUri'], source.uri.toString());
              expect(a['parentUri'], dest);
              await other.writeAsBytes(scenario == 'checksum' ? [1, 2, 3] : bytes);
              return uri;
            case 'sha256Pdf':
              expect(a['uri'], uri);
              return sha256.convert(await other.readAsBytes()).toString();
            case 'deletePdf':
              expect(a['uri'], uri);
              await other.delete();
              return true;
          }
          throw MissingPluginException(call.method);
        });
        addTearDown(() => messenger.setMockMethodCallHandler(storage, null));
        final repo = DocumentRepository(database: database);
        final before = await db.query('documents');
        final future = repo.migrateExistingLibraryToSelectedStorage(
          destinationRootUriOverride: dest,
          onProgress: (done, total, current) {
            progress.add(done);
            expect(total, 1);
          },
        );
        if (scenario == 'new' || scenario == 'identical') {
          expect(await future, 1);
          expect(progress, [0, 1]);
          expect((await db.query('documents')).single['storage_uri'], uri);
          expect(await other.readAsBytes(), bytes);
          expect(sha256.convert(await other.readAsBytes()).toString(), digest);
        } else {
          await expectLater(future, throwsA(anything));
          expect(await db.query('documents'), before);
          expect(progress, [0]);
        }
        expect(await source.readAsBytes(), bytes);
        expect(calls.where((c) => c == 'deletePdf').length,
          scenario == 'checksum' || scenario == 'database' ? 1 : 0);
        if (scenario == 'different') {
          expect(await other.readAsString(), '%PDF-1.4 different');
        }
        if (scenario == 'checksum' || scenario == 'database') {
          expect(await other.exists(), isFalse);
        }
        expect(await db.rawQuery('PRAGMA foreign_key_check'), isEmpty);
      });
    }

    test('Migration requires explicit destination on host and never mutates library on refusal', () async {
      final file = await insertPdf('no-root', 'Policy');
      final before = await db.query('documents');
      if (!Platform.isAndroid && !Platform.isIOS) {
        await expectLater(DocumentRepository(database: database)
            .migrateExistingLibraryToSelectedStorage(), throwsStateError);
      }
      expect(await db.query('documents'), before);
      expect(await file.exists(), isTrue);
    });

    for (final deleted in [false, true]) {
      test('Copy rejects a stale source and deletes only attempted private duplicate: deleted=$deleted', () async {
        final file = await insertPdf('copy-stale', 'Policy');
        final bytes = await file.readAsBytes();
        final repo = DocumentRepository(database: database);
        final record = (await repo.getById('copy-stale'))!;
        if (deleted) {
          await db.update('documents', {'deleted_at': stamp});
        } else {
          final other = File('${root.path}/new-source.pdf')..writeAsStringSync('%PDF-1.4 new source');
          await db.update('documents', {'storage_uri': other.path});
        }
        final before = await db.query('documents');
        await expectLater(repo.copyDocument(record), throwsStateError);
        expect(await db.query('documents'), before);
        expect(await file.readAsBytes(), bytes);
        final candidates = root.listSync(recursive: true).whereType<File>()
            .where((f) => f.path.endsWith('Policy copy.pdf'));
        expect(candidates, isEmpty);
      });
    }

    test('Copy transaction failure does not leave an untracked duplicate or overwrite original', () async {
      final file = await insertPdf('copy-error', 'Policy');
      final bytes = await file.readAsBytes();
      final repo = DocumentRepository(database: database);
      final record = (await repo.getById('copy-error'))!;
      await db.execute("CREATE TRIGGER reject_copy BEFORE INSERT ON documents "
          "WHEN NEW.source = 'copy' BEGIN SELECT RAISE(ABORT, 'fixture failure'); END");
      final before = await db.query('documents');
      await expectLater(repo.copyDocument(record), throwsA(anything));
      expect(await db.query('documents'), before);
      expect(await file.readAsBytes(), bytes);
      expect(root.listSync(recursive: true).whereType<File>()
          .where((f) => f.path.endsWith('Policy copy.pdf')), isEmpty);
    });

    for (final scenario in ['checksum', 'missing-ref', 'parent', 'group']) {
      test('Grid restore preflight refuses $scenario and leaves original and archive intact', () async {
        final file = await insertPdf('restore-safety', 'Policy', deleted: true);
        final bytes = await file.readAsBytes();
        if (scenario == 'checksum') {
          await db.update('documents', {'sha256': List.filled(64, 'a').join()});
        } else if (scenario == 'missing-ref') {
          await db.update('documents', {'storage_uri': 'missing://restore-safety'});
        } else if (scenario == 'parent') {
          await folder('Parent');
          await db.update('folders', {'deleted_at': stamp});
          await db.update('documents', {'folder_id': 'Parent'});
        } else {
          await db.update('documents', {'trash_operation_id': 'fixture-group'});
        }
        final repo = DocumentRepository(database: database);
        final before = await db.query('documents');
        if (scenario == 'group') {
          expect(await repo.listTrash(), isEmpty);
        }
        final record = DocumentRecord.fromMap(before.single);
        await expectLater(repo.restoreFromTrash(record), throwsStateError);
        expect(await db.query('documents'), before);
        expect(await file.readAsBytes(), bytes);
      });
    }
  });


  group('Provider copy and recovery integrity', () {
    const sourceUri = 'content://fixture/source';
    const targetUri = 'content://fixture/destination';
    const newUri = 'content://fixture/destination/Policy.pdf';
    for (final scenario in ['success','bad-copy','db-denial','delete-denial','alias','local']) {
      test('Physical provider move $scenario enforces checksum and committed ownership', () async {
        final original = await insertPdf('provider-move','Policy');
        final bytes = await original.readAsBytes();
        final copy = File('${root.path}/provider-target.pdf');
        final calls = <String>[];
        if (scenario != 'local') {
          await db.update('documents', {'storage_uri': sourceUri});
        }
        if (scenario == 'alias') {
          await insertPdf('alias','Alias');
          await db.update('documents', {'storage_uri':sourceUri}, where:'id = ?',whereArgs:['alias']);
        }
        if (scenario == 'db-denial') {
          await db.execute("CREATE TRIGGER reject_provider_move BEFORE UPDATE OF storage_uri ON documents "
              "BEGIN SELECT RAISE(ABORT, 'fixture denial'); END");
        }
        messenger.setMockMethodCallHandler(storage, (call) async {
          final a = call.arguments as Map;
          calls.add(call.method);
          switch(call.method) {
            case 'copyPdf':
              expect(a['sourceUri'], scenario=='local'?original.uri.toString():sourceUri);
              expect(a['parentUri'],targetUri);
              await copy.writeAsBytes(scenario=='bad-copy'?[0,1]:bytes);
              return newUri;
            case 'sha256Pdf':
              return sha256.convert(await (a['uri']==sourceUri?original:copy).readAsBytes()).toString();
            case 'deletePdf':
              if(a['uri']==newUri) {
                await copy.delete();
              } else {
                expect(a['uri'],sourceUri);
                if(scenario=='delete-denial') throw PlatformException(code:'DENIED');
                await original.delete();
              }
              return true;
          }
          throw MissingPluginException(call.method);
        });
        addTearDown(()=>messenger.setMockMethodCallHandler(storage,null));
        final repo=DocumentRepository(database:database);
        final record=(await repo.getById('provider-move'))!;
        final before=await db.query('documents');
        final operation=repo.moveToFolder(record,null,destinationUri:targetUri);
        if(['bad-copy','db-denial','delete-denial'].contains(scenario)) {
          await expectLater(operation,throwsA(anything));
        } else {
          await operation;
        }
        if(['bad-copy','db-denial'].contains(scenario)) {
          expect(await db.query('documents'),before);
          expect(await copy.exists(),isFalse);
          expect(await original.readAsBytes(),bytes);
        } else {
          expect((await repo.getById('provider-move'))!.storagePath,newUri);
          expect(await copy.readAsBytes(),bytes);
          expect(await original.exists(),['alias','delete-denial'].contains(scenario));
          if(scenario=='alias') {
            expect((await repo.getById('alias'))!.storagePath,sourceUri);
          }
        }
        expect(calls.first,'copyPdf');
        expect(await db.rawQuery('PRAGMA foreign_key_check'),isEmpty);
      });
    }

    for(final scenario in ['identical','collision','bad-copy','permission','missing-folder']) {
      test('Recovery to existing authorized folder $scenario never erases source or conflicting file', () async {
        final original=File('${root.path}/recovery-source.pdf')..writeAsStringSync('%PDF-1.4 recovery source');
        final bytes=original.readAsBytesSync();
        final existing=File('${root.path}/existing.pdf')..writeAsBytesSync(scenario=='identical'?bytes:[1,2,3]);
        final copied=File('${root.path}/new-recovery.pdf');
        const existingUri='$targetUri/Policy.pdf';
        const distinctUri='$targetUri/Policy_2.pdf';
        if(scenario!='missing-folder') {
          await folder('Target');
          await db.update('folders',{'storage_uri_or_relative_path':targetUri});
        }
        final calls=<String>[];
        messenger.setMockMethodCallHandler(storage,(call) async {
          calls.add(call.method);
          final a=call.arguments as Map;
          switch(call.method) {
            case 'copyPdfToPath':
              await original.copy(a['destinationPath'] as String);
              return true;
            case 'findChildUri':
              if(scenario=='permission') throw PlatformException(code:'DENIED');
              if(a['name']=='Policy.pdf') return existingUri;
              throw PlatformException(code:'NOT_FOUND');
            case 'sha256Pdf':
              return sha256.convert(await (a['uri']==existingUri?existing:copied).readAsBytes()).toString();
            case 'copyPdf':
              expect(a['sourceUri'],sourceUri);
              expect(a['name'],'Policy_2.pdf');
              await copied.writeAsBytes(scenario=='bad-copy'?[0]:bytes);
              return distinctUri;
            case 'deletePdf':
              expect(a['uri'],distinctUri);
              await copied.delete();
              return true;
          }
          throw MissingPluginException(call.method);
        });
        addTearDown(()=>messenger.setMockMethodCallHandler(storage,null));
        final repo=DocumentRepository(database:database);
        final operation=repo.importExistingSharedPdf(storageUri:sourceUri,displayName:'Policy.pdf',targetFolderId:'Target');
        if(scenario=='identical'||scenario=='collision') {
          expect(await operation,isTrue);
          final row=(await db.query('documents')).single;
          expect(row['folder_id'],'Target');
          expect(row['storage_uri'],scenario=='identical'?existingUri:distinctUri);
          if(scenario=='collision') expect(await copied.readAsBytes(),bytes);
        } else {
          await expectLater(operation,throwsA(anything));
          expect(await db.query('documents'),isEmpty);
          expect(await copied.exists(),isFalse);
        }
        expect(original.readAsBytesSync(),bytes);
        expect(existing.readAsBytesSync(),scenario=='identical'?bytes:[1,2,3]);
        expect(calls.where((x)=>x=='deletePdf').length,scenario=='bad-copy'?1:0);
      });
    }
  });

}
