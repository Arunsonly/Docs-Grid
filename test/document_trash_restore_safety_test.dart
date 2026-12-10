import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:docs_grid/core/database/app_database.dart';
import 'package:docs_grid/features/documents/data/document_repository.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter/services.dart';
import 'package:sqflite/sqflite.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() { sqfliteFfiInit(); databaseFactory = databaseFactoryFfi; });

  Future<Database> db() =>
      AppDatabase.instance.openProductionSchemaForTesting(inMemoryDatabasePath);

  Future<void> addTrash(Database database, String id, String uri, String? digest) =>
      database.insert('documents', {
        'id': id, 'name': 'Archived.pdf', 'storage_uri': uri,
        'mime_type': 'application/pdf', 'size_bytes': 4, 'sha256': digest,
        'created_at': '2026-11-18T00:00:00Z',
        'updated_at': '2026-11-18T00:00:00Z',
        'deleted_at': '2026-11-18T00:00:00Z',
      }).then((_) {});

  test('verified PDF survives trash and restore, then only explicit permanent deletion removes it', () async {
    final database = await db();
    addTearDown(database.close);
    final dir = await Directory.systemTemp.createTemp('docsgrid_trash_roundtrip_');
    addTearDown(() async { if (await dir.exists()) await dir.delete(recursive: true); });
    final file = File('${dir.path}/policy.pdf');
    const bytes = [1, 2, 3, 4];
    await file.writeAsBytes(bytes);
    final checksum = sha256.convert(bytes).toString();
    await addTrash(database, 'policy', file.path, checksum);
    final repo = DocumentRepository(database: AppDatabase.forTesting(() async => database));
    await repo.restoreFromTrash((await repo.listTrash()).single);
    final active = (await repo.getById('policy'))!;
    expect(active.sha256, checksum);
    expect(await repo.listTrash(), isEmpty);
    expect(await file.readAsBytes(), bytes);

    await expectLater(repo.permanentlyDelete(active), throwsStateError);
    expect(await file.exists(), isTrue);
    await repo.moveToTrash(active);
    expect(await file.readAsBytes(), bytes);
    final trashed = (await repo.listTrash()).single;
    expect(trashed.id, active.id);
    await repo.permanentlyDelete(trashed);
    expect(await file.exists(), isFalse);
    expect(await database.query('documents', where: 'id = ?', whereArgs: ['policy']), isEmpty);
    expect(await database.rawQuery('PRAGMA foreign_key_check'), isEmpty);
    expect(await database.query('file_operation_journal',
        where: "state != 'completed'"), isEmpty);
  });

  for (final otherActive in [true, false]) {
    test('permanent delete retains shared physical PDF (active: $otherActive)', () async {
      final database = await db();
      addTearDown(database.close);
      final dir = await Directory.systemTemp.createTemp('docsgrid_shared_trash_');
      addTearDown(() async { if (await dir.exists()) await dir.delete(recursive: true); });
      final file = File('${dir.path}/shared.pdf');
      const bytes = [1, 2, 3, 4];
      await file.writeAsBytes(bytes);
      final checksum = sha256.convert(bytes).toString();
      await addTrash(database, 'remove', file.path, checksum);
      await addTrash(database, 'retain', file.path, checksum);
      if (otherActive) {
        await database.update('documents', {'deleted_at': null},
            where: 'id = ?', whereArgs: ['retain']);
      }
      final repo = DocumentRepository(database: AppDatabase.forTesting(() async => database));
      await repo.permanentlyDelete((await repo.listTrash()).firstWhere((row) => row.id == 'remove'));
      expect(await file.readAsBytes(), bytes);
      expect(await database.query('documents', where: 'id = ?', whereArgs: ['remove']), isEmpty);
      expect(await database.query('documents', where: 'id = ?', whereArgs: ['retain']), hasLength(1));
      if (!otherActive) {
        await repo.permanentlyDelete((await repo.listTrash()).single);
        expect(await file.exists(), isFalse);
      }
    });
  }

  test('legacy path and file URI aliases keep a shared physical PDF safe', () async {
    final database = await db();
    addTearDown(database.close);
    final dir = await Directory.systemTemp.createTemp('docsgrid_alias_trash_');
    addTearDown(() => dir.delete(recursive: true));
    final file = File('${dir.path}/shared.pdf');
    const bytes = [1, 2, 3, 4];
    await file.writeAsBytes(bytes);
    final checksum = sha256.convert(bytes).toString();
    await addTrash(database, 'remove', file.path, checksum);
    await addTrash(database, 'retain', file.uri.toString(), checksum);
    await database.update('documents', {'deleted_at': null},
        where: 'id = ?', whereArgs: ['retain']);
    final repo = DocumentRepository(database: AppDatabase.forTesting(() async => database));
    await repo.permanentlyDelete((await repo.listTrash()).single);
    expect(await file.readAsBytes(), bytes);
    expect((await repo.getById('retain'))?.storagePath, file.uri.toString());
  });

  test('rename preserves bytes, identity and saved hash', () async {
    final database = await db();
    addTearDown(database.close);
    final dir = await Directory.systemTemp.createTemp('docsgrid_rename_roundtrip_');
    addTearDown(() async { if (await dir.exists()) await dir.delete(recursive: true); });
    final file = File('${dir.path}/policy.pdf');
    const bytes = [1, 2, 3, 4];
    await file.writeAsBytes(bytes);
    final checksum = sha256.convert(bytes).toString();
    await addTrash(database, 'rename', file.path, checksum);
    await database.update('documents', {'deleted_at': null}, where: 'id = ?', whereArgs: ['rename']);
    final repo = DocumentRepository(database: AppDatabase.forTesting(() async => database));
    final previous = (await repo.getById('rename'))!;
    await expectLater(repo.rename(previous, '   '), throwsArgumentError);
    await repo.rename(previous, 'Renewed.pdf');
    final renamed = (await repo.getById('rename'))!;
    expect(renamed.name, 'Renewed');
    expect(renamed.sha256, checksum);
    expect(renamed.id, previous.id);
    expect(await file.exists(), isFalse);
    expect(await File(renamed.storagePath).readAsBytes(), bytes);
    expect(await database.rawQuery('PRAGMA foreign_key_check'), isEmpty);
  });

  // Real repository, SQLite and file bytes; only the OS provider is simulated.
  for (final scenario in ['verified', 'bad checksum', 'shared original', 'deleted destination', 'storage full']) {
    test('provider move preserves data: $scenario', () async {
      final database = await db();
      addTearDown(database.close);
      final dir = await Directory.systemTemp.createTemp('docsgrid_move_safety_');
      addTearDown(() async { if (await dir.exists()) await dir.delete(recursive: true); });
      final original = File('${dir.path}/policy.pdf');
      final target = File('${dir.path}/moved.pdf');
      const bytes = [1, 2, 3, 4];
      await original.writeAsBytes(bytes);
      final checksum = sha256.convert(bytes).toString();
      await addTrash(database, 'move', original.path, checksum);
      await database.update('documents', {'deleted_at': null}, where: 'id = ?', whereArgs: ['move']);
      await database.insert('folders', {
        'id': 'target', 'name': 'Target',
        'created_at': '2026-11-18T00:00:00Z',
        'updated_at': '2026-11-18T00:00:00Z',
        'deleted_at': scenario == 'deleted destination' ? '2026-11-19T00:00:00Z' : null,
      });
      if (scenario == 'shared original') {
        await addTrash(database, 'other-reference', original.path, checksum);
      }

      final targetUri = target.uri.toString();
      const channel = MethodChannel('docsgrid/storage');
      final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
      messenger.setMockMethodCallHandler(channel, (call) async {
        final args = Map<String, Object?>.from(call.arguments as Map);
        switch (call.method) {
          case 'copyPdf':
            expect(args['sourceUri'], original.uri.toString());
            expect(args['parentUri'], 'content://fixture/destination');
            if (scenario == 'storage full') {
              throw PlatformException(code: 'ENOSPC', message: 'No space left on device');
            }
            if (scenario == 'bad checksum') {
              await target.writeAsBytes([5, 6, 7, 8]);
            } else {
              await original.copy(target.path);
            }
            return targetUri;
          case 'sha256Pdf':
            expect(args['uri'], targetUri);
            return (await sha256.bind(target.openRead()).first).toString();
          case 'deletePdf':
            expect(args['uri'], targetUri);
            await target.delete();
            return true;
          default:
            throw MissingPluginException('Unexpected storage method: ${call.method}');
        }
      });
      final repo = DocumentRepository(database: AppDatabase.forTesting(() async => database));
      final record = (await repo.getById('move'))!;
      final move = repo.moveToFolder(record, 'target', destinationUri: 'content://fixture/destination');
      if (scenario == 'bad checksum' || scenario == 'deleted destination' ||
          scenario == 'storage full') {
        await expectLater(move, scenario == 'storage full'
            ? throwsA(isA<PlatformException>())
            : throwsStateError);
        final preserved = (await repo.getById(record.id))!;
        expect(preserved.storagePath, original.path);
        expect(preserved.folderId, isNull);
        expect(await original.readAsBytes(), bytes);
        expect(await target.exists(), isFalse);
      } else {
        await move;
        final moved = (await repo.getById(record.id))!;
        expect(moved.folderId, 'target');
        expect(moved.storagePath, targetUri);
        expect(moved.sha256, checksum);
        expect(await target.readAsBytes(), bytes);
        expect(await original.exists(), scenario == 'shared original');
        if (scenario == 'shared original') {
          expect(await original.readAsBytes(), bytes);
          expect((await repo.listTrash()).single.storagePath, original.path);
        }
      }
      expect(await database.rawQuery('PRAGMA foreign_key_check'), isEmpty);
    });
  }

  test('favorite and recent history never modify PDF bytes or resurrect trash', () async {
    final database = await db();
    addTearDown(database.close);
    final dir = await Directory.systemTemp.createTemp('docsgrid_metadata_safety_');
    addTearDown(() async { if (await dir.exists()) await dir.delete(recursive: true); });
    final file = File('${dir.path}/policy.pdf');
    const bytes = [1, 2, 3, 4];
    await file.writeAsBytes(bytes);
    await addTrash(database, 'metadata', file.path, sha256.convert(bytes).toString());
    await database.update('documents', {'deleted_at': null, 'metadata_json': '{invalid'},
        where: 'id = ?', whereArgs: ['metadata']);
    final repo = DocumentRepository(database: AppDatabase.forTesting(() async => database));
    final record = (await repo.getById('metadata'))!;
    await repo.setFavorite(record, true);
    expect((await repo.listAllStarred()).single.id, record.id);
    await repo.markOpened(record);
    expect((await repo.getById(record.id))?.lastOpenedAt, isNotNull);
    await repo.clearOpenedHistory();
    expect((await repo.getById(record.id))?.lastOpenedAt, isNull);
    await repo.setFavorite(record, false);
    expect(await repo.listAllStarred(), isEmpty);
    await repo.moveToTrash(record);
    await repo.setFavorite(record, true);
    await repo.markOpened(record);
    expect(await repo.getById(record.id), isNull);
    expect((await repo.listTrash()).single.isFavorite, isFalse);
    expect(await file.readAsBytes(), bytes);
  });

  test('missing PDF remains in Recycle Bin', () async {
    final database = await db();
    addTearDown(database.close);
    final missing = '${Directory.systemTemp.path}/absent-${DateTime.now().microsecondsSinceEpoch}.pdf';
    await addTrash(database, 'missing', missing, null);
    final repo = DocumentRepository(database: AppDatabase.forTesting(() async => database));
    await expectLater(repo.restoreFromTrash((await repo.listTrash()).single), throwsStateError);
    expect((await database.query('documents', where: 'id = ?', whereArgs: ['missing']))
        .single['deleted_at'], isNotNull);
  });

  test('changed PDF with known checksum cannot be restored', () async {
    final database = await db();
    addTearDown(database.close);
    final dir = await Directory.systemTemp.createTemp('docsgrid-restore-');
    addTearDown(() async { if (await dir.exists()) await dir.delete(recursive: true); });
    final file = File('${dir.path}/different.pdf');
    await file.writeAsBytes([1, 2, 3, 4]);
    await addTrash(database, 'different', file.path,
        sha256.convert([5, 6, 7, 8]).toString());
    final repo = DocumentRepository(database: AppDatabase.forTesting(() async => database));
    await expectLater(repo.restoreFromTrash((await repo.listTrash()).single), throwsStateError);
    expect((await database.query('documents', where: 'id = ?', whereArgs: ['different']))
        .single['deleted_at'], isNotNull);
    expect(await file.exists(), isTrue);
  });
}
