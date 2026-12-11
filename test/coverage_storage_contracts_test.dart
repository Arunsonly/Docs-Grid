import 'package:docs_grid/core/storage/storage_location_service.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('docsgrid/storage');
  final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  final storage = StorageLocationService.instance;
  final calls = <MethodCall>[];
  final replies = <String, Object?>{};
  final failures = <String, PlatformException>{};
  const root = 'content://provider/root';
  const original = 'content://provider/original';
  const copied = 'content://provider/copy';

  setUp(() {
    calls.clear();
    replies.clear();
    failures.clear();
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call);
      if (failures.containsKey(call.method)) throw failures[call.method]!;
      if (!replies.containsKey(call.method)) throw MissingPluginException(call.method);
      return replies[call.method];
    });
  });

  tearDown(() => messenger.setMockMethodCallHandler(channel, null));

  test('storage bridge forwards exact PDF bytes and provider locators', () async {
    final bytes = Uint8List.fromList([37, 80, 68, 70, 45]);
    replies.addAll({
      'savePdf': original, 'createDirectory': root, 'copyPdf': copied,
      'copyPdfToPath': true, 'sha256Pdf': 'fixture-digest',
      'readPdf': bytes, 'findChildUri': copied, 'renamePdf': copied,
      'deletePdf': true,
    });
    expect(await storage.savePdf(treeUri: root, name: 'Policy.pdf', bytes: bytes), original);
    expect(await storage.createDirectory(parentUri: root, name: 'Archive'), root);
    expect(await storage.copyPdf(sourceUri: original, parentUri: root, name: 'Copy.pdf'), copied);
    await storage.copyPdfToPath(sourceUri: copied, destinationPath: '/tmp/test.pdf');
    expect(await storage.sha256Pdf(copied), 'fixture-digest');
    expect(await storage.readPdf(copied), bytes);
    expect(await storage.findChildUri(parentUri: root, name: 'Copy.pdf'), copied);
    expect(await storage.renamePdf(uri: original, name: 'Renamed.pdf'), copied);
    await storage.deletePdf(copied);
    expect(calls.map((c) => c.method), ['savePdf', 'createDirectory', 'copyPdf',
      'copyPdfToPath', 'sha256Pdf', 'readPdf', 'findChildUri', 'renamePdf', 'deletePdf']);
    expect(calls.first.arguments, {'treeUri': root, 'name': 'Policy.pdf', 'bytes': bytes});
    expect(calls[2].arguments, {'sourceUri': original, 'parentUri': root, 'name': 'Copy.pdf'});
    expect(calls.last.arguments, {'uri': copied});
  });

  test('missing native results fail closed and do not trigger a fallback delete', () async {
    for (final method in ['savePdf', 'createDirectory', 'copyPdf', 'copyPdfToPath',
      'sha256Pdf', 'readPdf', 'findChildUri', 'renamePdf', 'deletePdf', 'samePhysicalPdf']) {
      replies[method] = null;
    }
    await expectLater(storage.savePdf(treeUri: root, name: 'a.pdf', bytes: Uint8List(1)), throwsStateError);
    await expectLater(storage.createDirectory(parentUri: root, name: 'a'), throwsStateError);
    await expectLater(storage.copyPdf(sourceUri: original, parentUri: root, name: 'a.pdf'), throwsStateError);
    await expectLater(storage.copyPdfToPath(sourceUri: original, destinationPath: '/tmp/a.pdf'), throwsStateError);
    await expectLater(storage.sha256Pdf(original), throwsStateError);
    await expectLater(storage.readPdf(original), throwsStateError);
    await expectLater(storage.findChildUri(parentUri: root, name: 'a.pdf'), throwsStateError);
    await expectLater(storage.renamePdf(uri: original, name: 'a.pdf'), throwsStateError);
    await expectLater(storage.samePhysicalPdf(sourceUri: original, otherUri: copied), throwsStateError);
    expect(calls.where((c) => c.method == 'deletePdf'), isEmpty);
    await expectLater(storage.deletePdf(copied), throwsStateError);
    expect(calls.where((c) => c.method == 'deletePdf'), hasLength(1));
  });

  test('physical identity never treats a provider error as independent copies', () async {
    expect(await storage.samePhysicalPdf(sourceUri: original, otherUri: original), isTrue);
    expect(await storage.samePhysicalPdf(sourceUri: '/tmp/a/../policy.pdf',
        otherUri: 'file:///tmp/policy.pdf'), isTrue);
    expect(calls, isEmpty);
    replies['samePhysicalPdf'] = false;
    expect(await storage.samePhysicalPdf(sourceUri: original, otherUri: copied), isFalse);
    replies['samePhysicalPdf'] = true;
    expect(await storage.samePhysicalPdf(sourceUri: original, otherUri: copied), isTrue);
    failures['samePhysicalPdf'] = PlatformException(code: 'DENIED');
    await expectLater(storage.samePhysicalPdf(sourceUri: original, otherUri: copied),
        throwsA(isA<PlatformException>()));
    expect(calls.map((c) => c.method).toSet(), {'samePhysicalPdf'});
  });

  test('only explicit NOT_FOUND authorizes absent-child classification', () async {
    for (final code in ['DENIED', 'IO_ERROR', 'NOT_FOUND']) {
      final error = PlatformException(code: code);
      failures['findChildUri'] = error;
      await expectLater(storage.findChildUri(parentUri: root, name: 'a'),
          throwsA(isA<PlatformException>()));
      expect(StorageLocationService.isNotFoundError(error), code == 'NOT_FOUND');
    }
    expect(StorageLocationService.isNotFoundError(StateError('NOT_FOUND')), isFalse);
    expect(calls.map((c) => c.method).toSet(), {'findChildUri'});
  });

  test('unknown access responses and malformed storage events require verification', () {
    expect(StorageLocationService.normalizeAccessStatus(null)['status'], 'unknown');
    expect(StorageLocationService.normalizeAccessStatus({'status': 'invented'})['status'], 'unknown');
    expect(StorageLocationService.normalizeAccessStatus({'status': 'revoked', 'name': 'Disk'})['name'], 'Disk');
    expect(StorageChangeNotice.fromPlatform(null).requiresFullRefresh, isTrue);
    expect(StorageChangeNotice.fromPlatform({'requiresFullRefresh': false}).requiresFullRefresh, isTrue);
    final delta = StorageChangeNotice.fromPlatform({
      'requiresFullRefresh': false, 'paths': ['/tmp/policy.pdf', 42],
      'mediaUris': [original, null],
    });
    expect(delta.requiresFullRefresh, isFalse);
    expect(delta.paths, ['/tmp/policy.pdf']);
    expect(delta.mediaUris, [original]);
  });

  test('Provider directory rejects missing and malformed entries instead of treating them as empty', () async {
    for (final result in <Object?>[null, [42], [{'name': 'bad', 'uri': original}], [{'name': 42, 'uri': original, 'isDirectory': false}]]) {
      replies['listDirectory'] = result;
      await expectLater(storage.listDirectory(root), throwsStateError);
    }
    replies['listDirectory'] = [];
    expect(await storage.listDirectory(root), isEmpty);
    replies['listDirectory'] = [{'name': 'Policy.pdf', 'uri': original, 'isDirectory': false, 'size': 42}];
    expect((await storage.listDirectory(root)).single['size'], 42);
  });

  test('Provider copy and metadata writes preserve exact argument values and fail closed', () async {
    replies.addAll({'copyFileToStorage': copied, 'copyStorageFileToPath': true,
      'writeTextFile': original, 'readTextFile': 'verified metadata'});
    expect(await storage.copyFileToStorage(sourcePath: '/fixture/backup.zip', parentUri: root,
        name: 'Backup.zip', mimeType: 'application/zip', originalLastModifiedMillis: 1234), copied);
    expect((calls.last.arguments as Map)['originalLastModifiedMillis'], 1234);
    await storage.copyFileToStorage(sourcePath: '/fixture/backup.zip', parentUri: root, name: 'Backup.zip', originalLastModifiedMillis: 0);
    expect((calls.last.arguments as Map).containsKey('originalLastModifiedMillis'), isFalse);
    await storage.copyStorageFileToPath(sourceUri: copied, destinationPath: '/fixture/backup.zip');
    expect(await storage.writeTextFile(parentUri: root, name: 'manifest.json', contents: 'verified metadata'), original);
    expect(await storage.readTextFile(original), 'verified metadata');
    replies.addAll({'copyFileToStorage': null, 'copyStorageFileToPath': false,
      'writeTextFile': null, 'readTextFile': null});
    await expectLater(storage.copyFileToStorage(sourcePath: '/fixture/a.zip', parentUri: root, name: 'A.zip'), throwsStateError);
    await expectLater(storage.copyStorageFileToPath(sourceUri: copied, destinationPath: '/fixture/a.zip'), throwsStateError);
    await expectLater(storage.writeTextFile(parentUri: root, name: 'manifest.json', contents: '{}'), throwsStateError);
    await expectLater(storage.readTextFile(original), throwsStateError);
    expect(calls.where((c) => c.method == 'deletePdf'), isEmpty);
  });

  test('Open dispatch accepts only confirmed native chooser success', () async {
    replies['openPdf'] = true;
    await storage.openPdf('/fixture/policy.pdf', gridPdf: true);
    expect(calls.last.arguments, {'uri': 'file:///fixture/policy.pdf'});
    await storage.openPdf('file:///fixture/policy.pdf', gridPdf: true);
    await storage.openPdf(original);
    expect(calls.last.arguments, {'uri': original});
    for (final result in [false, null]) {
      replies['openPdf'] = result;
      await expectLater(storage.openPdf('/fixture/policy.pdf', gridPdf: true), throwsStateError);
      await expectLater(storage.openPdf('file:///fixture/policy.pdf', gridPdf: true), throwsStateError);
      await expectLater(storage.openPdf(original), throwsStateError);
    }
  });

  test('Thumbnail native revisions require stable versioned provider response', () async {
    for (final revision in [null, '', 'unknown', 'v0:42']) {
      replies['thumbnailSourceRevision'] = revision;
      expect(await storage.thumbnailSourceRevision(original), isNull);
    }
    replies['thumbnailSourceRevision'] = 'v1:42';
    expect(await storage.thumbnailSourceRevision(original), 'v1:42');
    expect(calls.last.arguments, {'uri': original});
  });

  test('Recursive PDF discovery respects hierarchy, non-PDF filtering and cycle detection', () async {
    final tree = <String, List<Map<String, Object?>>>{
      root: [
        {'name': 'B.pdf', 'uri': '$root/b', 'isDirectory': false, 'size': 20},
        {'name': 'A.PDF', 'uri': '$root/a', 'isDirectory': false, 'size': 10},
        {'name': 'notes.txt', 'uri': '$root/t', 'isDirectory': false},
        {'name': 'Folder', 'uri': '$root/f', 'isDirectory': true},
        {'name': '.Trash', 'uri': '$root/trash', 'isDirectory': true},
      ],
      '$root/f': [
        {'name': 'Nested.pdf', 'uri': '$root/n', 'isDirectory': false},
        {'name': 'Loop', 'uri': root, 'isDirectory': true},
      ],
    };
    final visited = <String>[];
    messenger.setMockMethodCallHandler(channel, (call) async {
      final uri = (call.arguments as Map)['uri'] as String;
      expect(call.method, 'listDirectory');
      visited.add(uri);
      return tree[uri]!;
    });
    final folders = <String>[];
    final rows = await storage.listPdfFilesRecursively(root, onFolder: folders.add);
    expect(rows.map((r) => r['name']), ['A.PDF', 'B.pdf', 'Nested.pdf']);
    expect(rows.last['folderPath'], 'Folder');
    expect(rows.last['parentUri'], '$root/f');
    expect(rows.last['sizeBytes'], 0);
    expect(folders, ['Folder']);
    expect(visited, [root, '$root/f']);
    await expectLater(storage.listPdfFilesRecursively(root, maxEntries: 1), throwsStateError);
    await expectLater(storage.listPdfFilesRecursively(root, maxDepth: 0), throwsStateError);
  });

}
