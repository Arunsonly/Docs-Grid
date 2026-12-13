import 'dart:io';
import 'dart:async';
import 'package:flutter/services.dart';
import 'package:docs_grid/core/database/app_database.dart';
import 'package:docs_grid/core/storage/grid_external_index.dart';
import 'package:docs_grid/core/storage/portable_snapshot_events.dart';
import 'package:docs_grid/features/documents/data/document_repository.dart';
import 'package:docs_grid/features/folders/data/folder_repository.dart';
import 'package:docs_grid/features/documents/data/smart_collection_selection.dart';
import 'package:docs_grid/features/documents/data/home_organization_repository.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  });
  const stamp = '2026-11-26T00:00:00Z';
  final hash = List.filled(64, 'a').join();
  const folder = 'folder-a';
  const oldPath = '/storage/emulated/0/DocsGrid/My Files/Folders/Policy/old.pdf';
  const newPath = '/storage/emulated/0/DocsGrid/My Files/Folders/Policy/new.pdf';
  late Database db;
  late GridExternalIndex index;
  late DocumentRepository documents;
  late FolderRepository folders;
  late Map<String, String> states;
  late Map<String, String> hashes;
  late List<String> probes;
  late List<String> hashed;

  setUp(() async {
    db = await AppDatabase.instance.openProductionSchemaForTesting(inMemoryDatabasePath);
    final appDb = AppDatabase.forTesting(() async => db);
    index = GridExternalIndex(db);
    documents = DocumentRepository(database: appDb);
    folders = FolderRepository(database: appDb);
    states = {};
    hashes = {};
    probes = [];
    hashed = [];
    await db.insert('folders', {'id': folder, 'name': 'Policy', 'created_at': stamp, 'updated_at': stamp});
    await db.insert('folders', {'id': 'intentionally-empty', 'name': 'Empty', 'created_at': stamp, 'updated_at': stamp});
  });

  tearDown(() async => db.close());

  Future<void> add(String id, String path, {String? digest}) async {
    await db.insert('documents', {
      'id': id, 'name': 'Policy $id', 'folder_id': folder,
      'storage_uri': Uri.file(path).toString(), 'size_bytes': 100,
      'sha256': digest ?? hash, 'is_favorite': 1,
      'metadata_json': '{"note":"preserve me"}',
      'created_at': stamp, 'updated_at': stamp,
    });
  }

  Future<GridExternalResult> apply(List<String> paths) => index.applyPaths(
    paths,
    probe: (path) async {
      probes.add(path);
      return {'state': states[path] ?? 'unknown', 'uri': Uri.file(path).toString(),
        'size': 100, 'modified': 42};
    },
    digest: (path) async {
      hashed.add(path);
      return hashes[path] ?? hash;
    },
  );

  test('missing Grid row consistent across all views', () async {
    await add('one', oldPath);
    expect((await documents.dashboardSummary()).documentCount, 1);
    states[oldPath] = 'missing';
    await apply([oldPath]);
    expect(
      [
        await documents.countInFolder(folder),
        (await documents.list(query: 'Policy')).length,
        (await documents.recentActivity()).length,
        (await documents.listAllStarred()).length,
        (await documents.list()).length,
        (await documents.listPage()).items.length,
        (await documents.listPage(favoritesOnly: true)).items.length,
        (await documents.dashboardSummary()).documentCount,
      ],
      [0, 0, 0, 0, 0, 0, 0, 0],
    );
    states[oldPath] = 'available';
    await apply([oldPath]);
    final summary = await documents.dashboardSummary();
    expect(summary.documentCount, 1);
    expect(summary.totalBytes, 100);
    expect(summary.favoriteCount, 1);
  });

  test('Missing PDFs disappear from collections, previews and selection totals', () async {
    await add('original', oldPath);
    final home = HomeOrganizationRepository(database: AppDatabase.forTesting(() async => db));
    const group = OrganizationGroup('all-pdfs', 'All PDFs', collection: {});
    final collection = SmartCollectionSelection({});
    final manual = SmartCollectionSelection({
      'selection_mode': 'manual_v2', 'included_ids_json': '["original"]',
    });
    for (final available in [true, false, true]) {
      states[oldPath] = available ? 'available' : 'missing';
      await apply([oldPath]);
      final count = available ? 1 : 0;
      expect(await collection.count(db), count);
      expect(await manual.results(db), hasLength(count));
      expect(await home.count(OrganizationSection.collections, group), count);
      expect(await home.preview(OrganizationSection.collections, group), hasLength(count));
      final details = await folders.selectionDetails({folder});
      expect(details.pdfCount, count);
      expect(details.totalPdfSizeBytes, count * 100);
    }
  });

  test('Directory reconciliation repairs size only after the hash matches', () async {
    await add('one', oldPath);
    await index.reconcileDirectory(
      directory: Uri.file(File(oldPath).parent.path).toString(),
      folderId: folder,
      snapshot: (_, _) async => {
        'complete': true, 'stamp': 'size-changed',
        'entries': [
          {'uri': Uri.file(oldPath).toString(), 'name': 'old.pdf',
           'size': 9000, 'sizeKnown': true, 'lastModified': 43},
        ],
      },
      digest: (path) async {
        hashed.add(path);
        return hash;
      },
    );
    expect(hashed, [oldPath]);
    expect((await documents.dashboardSummary()).totalBytes, 9000);
    expect((await documents.list()).single.sizeBytes, 9000);
  });
  test('size change in place picked up or flagged by Grid index', () async {
    await add('one', oldPath);
    await index.applyPaths(
      [oldPath],
      probe: (path) async => {
        'state': 'available',
        'uri': Uri.file(path).toString(),
        'size': 9000,
        'modified': 1234567,
      },
      digest: (_) async => 'b' * 64,
    );
    final rows = await documents.list(query: 'Policy');
    expect(rows, isEmpty);
    expect((await documents.getById('one'))!.sha256, hash);
    states[oldPath] = 'available';
    await apply([oldPath]);
    expect(await documents.list(query: 'Policy'), hasLength(1));
  });

  test('delete changes only derived visibility; restore preserves identity and metadata', () async {
    await add('original', oldPath);
    final original = (await db.query('documents', where: 'id = ?', whereArgs: ['original'])).single;
    states[oldPath] = 'missing';
    final change = await apply([oldPath]);
    expect(change.affected, {folder, null});
    expect(await documents.countInFolder(folder), 0);
    expect((await documents.listInFolderPage(folder)).records, isEmpty);
    expect(await documents.list(query: 'Policy'), isEmpty);
    final root = await folders.childrenOf(null);
    expect(root.singleWhere((f) => f.id == folder).externallyEmptied, isTrue);
    expect(root.singleWhere((f) => f.id == 'intentionally-empty').externallyEmptied, isFalse);
    expect((await db.query('documents', where: 'id = ?', whereArgs: ['original'])).single, original);
    expect(hashed, isEmpty);
    // A replacement at the same name must not inherit the original metadata.
    states[oldPath] = 'available';
    hashes[oldPath] = List.filled(64, 'b').join();
    expect((await apply([oldPath])).affected, isEmpty);
    expect(await documents.countInFolder(folder), 0);
    hashes[oldPath] = hash;
    await apply([oldPath]);
    expect(await documents.countInFolder(folder), 1);
    expect((await documents.listInFolder(folder)).single.id, 'original');
    expect((await db.query('documents', where: 'id = ?', whereArgs: ['original'])).single, original);
    expect((await folders.childrenOf(null)).singleWhere((f) => f.id == folder).externallyEmptied, isFalse);
  });

  test('external deletion and reappearance update Recent without erasing open history', () async {
    await add('original', oldPath);
    await db.update('documents', {'last_opened_at': stamp},
        where: 'id = ?', whereArgs: ['original']);
    expect((await documents.recentActivity()).single.id, 'original');
    expect((await documents.listPage(recentOnly: true)).items.single.id, 'original');
    var uiEvents = 0;
    var backupEvents = 0;
    final ui = PortableSnapshotEvents.libraryChanges.listen((_) => uiEvents++);
    final backup = PortableSnapshotEvents.changes.listen((_) => backupEvents++);
    addTearDown(ui.cancel);
    addTearDown(backup.cancel);
    states[oldPath] = 'missing';
    final deleted = await apply([oldPath]);
    PortableSnapshotEvents.notifyGridAvailabilityChanged(deleted.affected);
    expect(await documents.recentActivity(), isEmpty);
    expect((await documents.listPage(recentOnly: true)).items, isEmpty);
    expect(await documents.list(recentOnly: true), isEmpty);
    expect((await db.query('documents')).single['last_opened_at'], stamp);
    states[oldPath] = 'available';
    final restored = await apply([oldPath]);
    PortableSnapshotEvents.notifyGridAvailabilityChanged(restored.affected);
    expect((await documents.recentActivity()).single.id, 'original');
    expect((await documents.listPage(recentOnly: true)).items.single.id, 'original');
    expect(uiEvents, 2);
    expect(backupEvents, 0);
  });

  test('cold local reconciliation skips an unchanged directory and repairs missed delete and restore', () async {
    await add('original', oldPath);
    final directory = File(oldPath).parent.path;
    var stampNow = 'one';
    var available = true;
    var reads = 0;
    var skips = 0;
    Future<Map<String, Object?>> snapshot(String uri, String? known) async {
      expect(uri, directory);
      if (known == stampNow) {
        skips++;
        return {'complete': true, 'unchanged': true, 'stamp': stampNow};
      }
      reads++;
      return {'complete': true, 'stamp': stampNow, 'entries': [
        if (available) {'uri': Uri.file(oldPath).toString(), 'name': 'old.pdf',
          'size': 100, 'sizeKnown': true, 'lastModified': 42},
      ]};
    }
    Future<GridExternalResult> reconcile() => index.reconcileDirectory(
      directory: directory, folderId: folder, snapshot: snapshot,
      digest: (path) async { hashed.add(path); return hash; });
    expect((await reconcile()).affected, isEmpty);
    expect((await reconcile()).affected, isEmpty);
    expect(reads, 1);
    expect(skips, 1);
    stampNow = 'two';
    available = false;
    expect((await reconcile()).affected, {folder, null});
    expect(await documents.recentActivity(), isEmpty);
    expect(hashed, isEmpty);
    stampNow = 'three';
    available = true;
    expect((await reconcile()).affected, {folder, null});
    expect((await documents.recentActivity()).single.id, 'original');
    expect(hashed, [oldPath]);
  });

  test('SAF scoped snapshots hide only verified absent PDFs and preserve stable-ID renames', () async {
    const directory = 'content://provider/tree/root/document/folder';
    const uri = 'content://provider/tree/root/document/pdf-id';
    await add('original', oldPath);
    await db.update('documents', {'storage_uri': uri, 'name': 'old'},
        where: 'id = ?', whereArgs: ['original']);
    await add('unrelated', newPath);
    var name = 'old.pdf';
    var available = true;
    var complete = true;
    Future<Map<String, Object?>> snapshot(String requested, String? known) async {
      expect(requested, directory);
      return {'complete': complete, 'stamp': '', 'entries': [
        if (available) {'uri': uri, 'name': name, 'size': 100,
          'sizeKnown': true, 'lastModified': 42},
      ]};
    }
    Future<GridExternalResult> reconcile() => index.reconcileDirectory(
      directory: directory, folderId: folder, snapshot: snapshot,
      digest: (path) async { hashed.add(path); return hash; });
    await reconcile();
    available = false;
    complete = false;
    expect((await reconcile()).affected, isEmpty);
    expect(await documents.countInFolder(folder), 2);
    complete = true;
    expect((await reconcile()).affected, {folder, null});
    expect(await documents.countInFolder(folder), 1);
    expect((await documents.recentActivity()).single.id, 'unrelated');
    available = true;
    await reconcile();
    expect(await documents.countInFolder(folder), 2);
    name = 'renamed.pdf';
    final renamed = await reconcile();
    expect(renamed.renamed, isTrue);
    final row = (await db.query('documents', where: 'id = ?', whereArgs: ['original'])).single;
    expect(row['storage_uri'], uri);
    expect(row['name'], 'renamed');
    expect(row['sha256'], hash);
    expect((await reconcile()).renamed, isFalse);
  });

  test('permission or unknown errors never hide a PDF', () async {
    await add('original', oldPath);
    states[oldPath] = 'unknown';
    final result = await apply([oldPath]);
    expect(result.affected, isEmpty);
    expect(await documents.countInFolder(folder), 1);
    expect(hashed, isEmpty);
    expect(await db.query('grid_external_missing'), isEmpty);
  });

  test('same-folder rename requires matching hash and absent original; id is preserved', () async {
    await add('original', oldPath);
    states[oldPath] = 'missing';
    states[newPath] = 'available';
    final result = await apply([newPath, oldPath]);
    expect(result.renamed, isTrue);
    final row = (await db.query('documents', where: 'id = ?', whereArgs: ['original'])).single;
    expect(row['storage_uri'], Uri.file(newPath).toString());
    expect(row['name'], 'new');
    expect(row['folder_id'], folder);
    expect(row['sha256'], hash);
    expect(row['deleted_at'], isNull);
    expect(row['is_favorite'], 1);
    expect(row['metadata_json'], '{"note":"preserve me"}');
    expect(await documents.countInFolder(folder), 1);
    expect(await db.query('grid_external_missing'), isEmpty);
    expect(await db.query('history', where: 'document_id = ?', whereArgs: ['original']), hasLength(1));
  });

  test('an unrelated PDF cannot be relinked or silently imported', () async {
    await add('original', oldPath);
    states[oldPath] = 'missing';
    states[newPath] = 'available';
    hashes[newPath] = List.filled(64, 'c').join();
    final result = await apply([oldPath, newPath]);
    expect(result.renamed, isFalse);
    expect(await documents.countInFolder(folder), 0);
    expect(await db.query('documents'), hasLength(1));
  });

  test('4000-PDF folder: only the changed PDF is probed and no bytes are hashed for delete', () async {
    final batch = db.batch();
    for (var i = 0; i < 4000; i++) {
      batch.insert('documents', {
        'id': 'pdf-$i', 'name': 'PDF $i', 'folder_id': folder,
        'storage_uri': Uri.file('/storage/emulated/0/DocsGrid/My Files/Folders/Policy/$i.pdf').toString(),
        'size_bytes': 100, 'created_at': stamp, 'updated_at': stamp,
      });
    }
    await batch.commit(noResult: true);
    const changed = '/storage/emulated/0/DocsGrid/My Files/Folders/Policy/1200.pdf';
    states[changed] = 'missing';
    await apply([changed]);
    expect(probes, [changed, changed]);
    expect(hashed, isEmpty);
    final plan = await db.rawQuery(
      'EXPLAIN QUERY PLAN SELECT * FROM documents INDEXED BY idx_grid_storage_uri '
      'WHERE deleted_at IS NULL AND storage_uri IN (?, ?)',
      [changed, Uri.file(changed).toString()],
    );
    expect(plan.map((r) => r['detail']).join(' '), contains('idx_grid_storage_uri'));
    expect(await folders.countDirectChildren(null), 2);
    expect(await documents.countInFolder(folder), 3999);
    expect(await db.query('grid_external_missing'), hasLength(1));
    expect((await db.rawQuery('SELECT COUNT(*) AS n FROM documents')).single['n'], 4000);
  });

  test('ordinary app storage locator updates clear stale derived visibility', () async {
    await add('original', oldPath);
    states[oldPath] = 'missing';
    await apply([oldPath]);
    await db.update('documents', {'storage_uri': Uri.file(newPath).toString()},
      where: 'id = ?', whereArgs: ['original']);
    expect(await db.query('grid_external_missing'), isEmpty);
    expect(await documents.countInFolder(folder), 1);
  });

  test('native watcher uses existing folder paths; no PDF directory enumeration', () {
    final source = File('platform/android/MainActivity.kt').readAsStringSync();
    final start = source.indexOf('private fun setGridWatches(');
    final end = source.indexOf('private fun gridSafAllowed(', start);
    expect(start, greaterThanOrEqualTo(0));
    expect(end, greaterThan(start));
    final watcher = source.substring(start, end);
    expect(watcher, contains('FileObserver(path, gridWatchMask)'));
    expect(watcher, isNot(contains('listFiles(')));
    expect(watcher, isNot(contains('walkTopDown(')));
    expect(watcher, contains('"watchedPaths" to gridWatchers.keys.toList()'));
    final dart = File('lib/core/storage/grid_external_index.dart').readAsStringSync();
    expect(dart, contains('(reconcile && (!local || !watched.contains(directory)))'));
    final pause = source.substring(source.indexOf('override fun onPause()'), source.indexOf('private fun registerStorageChangeObservers()'));
    expect(pause, isNot(contains('stopGridWatches()')));
  });


  group('Actual external watcher reconciliation', () {
    const bridge = MethodChannel('docsgrid/grid_external');
    const storage = MethodChannel('docsgrid/storage');
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    final directory = File(oldPath).parent.path;
    late StreamController<dynamic> events;
    late GridExternalSync sync;
    late List<MethodCall> calls;
    late List<GridFolderChange> previews;
    late List<Map<String, Object?>> entries;
    var rejectWatch = false;
    var rejectSnapshot = false;
    var unknownProbe = false;
    var watchVersion = 0;
    var revision = 0;
    var libraryEvents = 0;
    var backupEvents = 0;

    Map<String, Object?> row(String path) => {'uri': Uri.file(path).toString(),
      'name': File(path).uri.pathSegments.last, 'size': 100, 'sizeKnown': true, 'lastModified': 42};
    int count(String method) => calls.where((c) => c.method == method).length;

    setUp(() async {
      await db.update('folders', {'storage_uri_or_relative_path': Uri.directory(directory).toString()},
          where: 'id = ?', whereArgs: [folder]);
      await add('original', oldPath);
      states[oldPath] = 'available';
      entries = [row(oldPath)];
      calls = [];
      previews = [];
      rejectWatch = false;
      rejectSnapshot = false;
      unknownProbe = false;
      watchVersion = 0;
      revision = 0;
      libraryEvents = 0;
      backupEvents = 0;
      events = StreamController<dynamic>.broadcast();
      sync = GridExternalSync(eventsForTesting: events.stream, databaseForTesting: db);
      final previewSub = PortableSnapshotEvents.gridPreviewChanges.listen(previews.add);
      final librarySub = PortableSnapshotEvents.libraryChanges.listen((_) => libraryEvents++);
      final backupSub = PortableSnapshotEvents.changes.listen((_) => backupEvents++);
      messenger.setMockMethodCallHandler(bridge, (call) async {
        calls.add(call);
        if (call.method == 'setWatches') {
          watchVersion++;
          if (rejectWatch) throw PlatformException(code: 'DENIED');
          expect(call.arguments, [directory]);
          return {'watchedPaths': [directory],
            'newlyWatchedPaths': watchVersion == 1 ? [directory] : <String>[]};
        }
        if (call.method == 'snapshotDirectory') {
          if (rejectSnapshot) throw PlatformException(code: 'DENIED');
          final args = call.arguments as Map;
          expect(args['directory'], directory);
          final stamp = 'r$revision';
          if (args['knownStamp'] == stamp) {
            return {'complete': true, 'unchanged': true, 'stamp': stamp};
          }
          return {'complete': true, 'stamp': stamp, 'entries': entries};
        }
        if (call.method == 'probe') {
          final path = call.arguments as String;
          if (unknownProbe) throw PlatformException(code: 'DENIED');
          return {'state': states[path] ?? 'unknown', 'uri': Uri.file(path).toString(),
            'size': 100, 'modified': 42};
        }
        throw MissingPluginException(call.method);
      });
      messenger.setMockMethodCallHandler(storage, (call) async {
        calls.add(call);
        if (call.method == 'sha256Pdf') return hash;
        throw MissingPluginException(call.method);
      });
      addTearDown(() async {
        sync.dispose();
        await events.close();
        await previewSub.cancel();
        await librarySub.cancel();
        await backupSub.cancel();
        messenger.setMockMethodCallHandler(bridge, null);
        messenger.setMockMethodCallHandler(storage, null);
      });
    });

    Future<void> until(FutureOr<bool> Function() condition) async {
      for (var i = 0; i < 100; i++) {
        if (await condition()) return;
        await Future<void>.delayed(const Duration(milliseconds: 30));
      }
      expect(await condition(), isTrue, reason: 'Watcher did not settle: ${calls.map((c) => c.method).toList()}');
    }
    Future<void> settle() => Future<void>.delayed(const Duration(milliseconds: 650));
    Future<void> start() async {
      sync.start();
      sync.start();
      await until(() => count('snapshotDirectory') > 0);
      await settle();
      expect(count('setWatches'), 1);
      expect(count('snapshotDirectory'), 1);
      expect(await documents.countInFolder(folder), 1);
    }

    test('Cold start registers one watch; warm resume never enumerates unchanged local folder', () async {
      await start();
      sync.refreshWatches(reconcile: true);
      sync.refreshWatches(reconcile: true);
      await until(() => count('setWatches') == 2);
      await settle();
      expect(count('snapshotDirectory'), 1);
      expect(count('sha256Pdf'), 0);
      expect(libraryEvents, 0);
      expect(backupEvents, 0);
    });

    test('Precise file disappearance updates derived visibility only and no directory scan', () async {
      await start();
      final before = await db.query('documents');
      states[oldPath] = 'missing';
      events.add(oldPath);
      await until(() async => (await db.query('grid_external_missing')).length == 1);
      await until(() => previews.isNotEmpty);
      expect(await db.query('documents'), before);
      expect(await documents.countInFolder(folder), 0);
      expect(count('probe'), 2);
      expect(count('snapshotDirectory'), 1);
      expect(count('sha256Pdf'), 0);
      expect(previews.single.affectedFolderIds, {folder, null});
      expect(previews.single.precise, isTrue);
      expect(libraryEvents, 1);
      expect(backupEvents, 0);
    });

    test('Verified directory event hides only absent indexed row; unrelated scopes ignored', () async {
      await start();
      final before = await db.query('documents');
      events.add({'directory': '/unrelated'});
      events.add(17);
      await settle();
      expect(count('snapshotDirectory'), 1);
      revision++;
      entries = [];
      events.add({'directory': directory});
      await until(() async => await documents.countInFolder(folder) == 0);
      await until(() => previews.isNotEmpty);
      expect(count('snapshotDirectory'), 3);
      expect(count('probe'), 0);
      expect(await db.query('documents'), before);
      expect(backupEvents, 0);
    });

    test('A native rename publishes metadata only after the new bytes match', () async {
      await start();
      states[oldPath] = 'missing';
      states[newPath] = 'available';
      events.add(oldPath);
      events.add(newPath);
      await until(() async => (await db.query('documents')).single['name'] == 'new');
      await until(() => backupEvents == 1);
      final saved = (await db.query('documents')).single;
      expect(saved['id'], 'original');
      expect(saved['storage_uri'], Uri.file(newPath).toString());
      expect(saved['metadata_json'], '{"note":"preserve me"}');
      expect(saved['sha256'], hash);
      expect(await db.query('grid_external_missing'), isEmpty);
      expect(count('sha256Pdf'), 1);
      expect(backupEvents, 1);
      expect(libraryEvents, 1);
    });

    test('Provider denial and invalid notification preserve database; dispose cancels further watches', () async {
      await start();
      final before = await db.query('documents');
      rejectSnapshot = true;
      unknownProbe = true;
      events.add(oldPath);
      events.add({'directory': directory});
      await until(() => count('snapshotDirectory') == 2);
      await settle();
      expect(await documents.countInFolder(folder), 1);
      expect(await db.query('documents'), before);
      expect(await db.query('grid_external_missing'), isEmpty);
      expect(backupEvents, 0);
      sync.dispose();
      final oldCount = calls.length;
      sync.refreshWatches(reconcile: true);
      events.add(oldPath);
      await settle();
      expect(calls, hasLength(oldCount));
    });

    test('Watch setup denial is retryable without modifying saved PDF', () async {
      rejectWatch = true;
      final before = await db.query('documents');
      sync.start();
      await until(() => count('setWatches') == 1);
      await settle();
      expect(count('snapshotDirectory'), 0);
      expect(await db.query('documents'), before);
      rejectWatch = false;
      sync.refreshWatches(reconcile: true);
      await until(() => count('snapshotDirectory') == 1);
      await settle();
      expect(await db.query('documents'), before);
      expect(await documents.countInFolder(folder), 1);
    });
  });

}
