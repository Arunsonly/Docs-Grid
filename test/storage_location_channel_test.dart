import 'dart:async';
import 'dart:io';
import 'package:docs_grid/core/storage/storage_location_service.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const channel = MethodChannel('docsgrid/storage');
  final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

  tearDown(() {
    messenger.setMockMethodCallHandler(channel, null);
  });

  test('concurrent Phone and Home index queries share native IO but not row maps', () async {
    final storage = StorageLocationService.forTesting(TargetPlatform.android);
    final release = Completer<void>();
    var calls = 0;
    messenger.setMockMethodCallHandler(channel, (call) async {
      expect(call.method, 'queryPhonePdfIndex');
      calls++;
      await release.future;
      return {'complete': true, 'volumes': <String, Object?>{},
        'entries': [{'name': 'a.pdf', 'uri': 'content://media/external_primary/file/1'}]};
    });
    final a = storage.queryPhonePdfIndex(scope: 'grid-a');
    final b = storage.queryPhonePdfIndex(scope: 'grid-a');
    release.complete();
    final results = await Future.wait([a,b]);
    expect(calls, 1);
    final first = results[0]['entries'] as List<Map<String, Object?>>;
    final second = results[1]['entries'] as List<Map<String, Object?>>;
    first.single['name'] = 'changed.pdf';
    expect(second.single['name'], 'a.pdf');
    await storage.queryPhonePdfIndex(scope: 'grid-a');
    expect(calls, 2);
  });

  test('read-only Home and Phone consumers share immutable rows without copies', () async {
    final storage = StorageLocationService.forTesting(TargetPlatform.android);
    final release = Completer<void>();
    var calls = 0;
    messenger.setMockMethodCallHandler(channel, (call) async {
      expect(call.method, 'queryPhonePdfIndex');
      calls++;
      await release.future;
      return {'complete': true, 'volumes': <String, Object?>{},
        'entries': [{'name': 'a.pdf', 'uri': 'content://media/external_primary/file/1'}]};
    });
    final a = storage.queryPhonePdfIndex(scope: 'same', sharedReadOnly: true);
    final b = storage.queryPhonePdfIndex(scope: 'same', sharedReadOnly: true);
    final mutable = storage.queryPhonePdfIndex(scope: 'same');
    release.complete();
    final results = await Future.wait([a, b, mutable]);
    expect(calls, 1);
    expect(identical(results[0], results[1]), isTrue);
    final first = results[0]['entries'] as List<Map<String, Object?>>;
    final second = results[1]['entries'] as List<Map<String, Object?>>;
    expect(identical(first, second), isTrue);
    expect(identical(first.single, second.single), isTrue);
    expect(() => first.single['name'] = 'bad.pdf', throwsUnsupportedError);
    expect(() => first.clear(), throwsUnsupportedError);
    final independent = results[2]['entries'] as List<Map<String, Object?>>;
    independent.single['name'] = 'changed.pdf';
    expect(first.single['name'], 'a.pdf');
  });

  test('watch registration returns the native count and fails closed', () async {
    final storage = StorageLocationService.forTesting(TargetPlatform.android);
    final calls = <Object?>[];
    var fail = false;
    messenger.setMockMethodCallHandler(channel, (call) async {
      expect(call.method, 'updateLocalPdfWatchDirectories');
      calls.add(call.arguments);
      if (fail) throw PlatformException(code: 'DENIED');
      return 1;
    });
    expect(await storage.updateLocalPdfWatchDirectories(['/a', '/b']), 1);
    expect(calls.single, {'paths': ['/a', '/b']});
    fail = true;
    expect(await storage.updateLocalPdfWatchDirectories(['/a']), 0);
    final ios = StorageLocationService.forTesting(TargetPlatform.iOS);
    expect(await ios.updateLocalPdfWatchDirectories(['/a']), 0);
    expect(calls, hasLength(2));
  });

  test('cached storage metadata fails safely when absent or malformed', () async {
    SharedPreferences.setMockInitialValues({});
    final storage = StorageLocationService.instance;
    expect(await storage.cachedPortableDataLocations(), isEmpty);
    final prefs = await SharedPreferences.getInstance();
    for (final invalid in ['{invalid', '[]', 'null']) {
      await prefs.setString('docsgrid_portable_locations_v1', invalid);
      expect(await storage.cachedPortableDataLocations(), isEmpty);
    }
    await prefs.setString('docsgrid_portable_locations_v1',
        '{"databaseUri":"file:///fixture/Database","libraryUri":"file:///fixture/Folders"}');
    expect(await storage.cachedPortableDataLocations(), {
      'databaseUri': 'file:///fixture/Database',
      'libraryUri': 'file:///fixture/Folders',
    });
    SharedPreferences.setMockInitialValues({});
  });

  test('Grid storage references distinguish metadata-only, invalid and actual-address candidates', () {
    expect(StorageLocationService.gridPdfReferenceKind(null),
        GridPdfReferenceKind.missingFile);
    expect(StorageLocationService.gridPdfReferenceKind(''),
        GridPdfReferenceKind.missingFile);
    expect(StorageLocationService.gridPdfReferenceKind('missing://document-1'),
        GridPdfReferenceKind.missingFile);
    expect(StorageLocationService.gridPdfReferenceKind('backup-pdf://document-1'),
        GridPdfReferenceKind.unsupported);
    expect(StorageLocationService.gridPdfReferenceKind('content://provider/policy'),
        GridPdfReferenceKind.possibleFile);
    expect(StorageLocationService.gridPdfReferenceKind('file:///storage/Insurance/policy.pdf'),
        GridPdfReferenceKind.possibleFile);
    expect(StorageLocationService.gridPdfReferenceKind('/storage/Insurance/policy.pdf'),
        GridPdfReferenceKind.possibleFile);
    // A syntactically valid path is NOT proof of physical existence.
  });

  test('thumbnail revision uses a metadata-only channel and rejects absent stamps', () async {
    String? revision = 'v1:1:2:100:10:10:10000';
    messenger.setMockMethodCallHandler(channel, (call) async {
      expect(call.method, 'thumbnailSourceRevision');
      expect(call.arguments, {'uri': 'file:///storage/example.pdf'});
      return revision;
    });
    final storage = StorageLocationService.instance;
    expect(await storage.thumbnailSourceRevision('file:///storage/example.pdf'), revision);
    revision = null;
    expect(await storage.thumbnailSourceRevision('file:///storage/example.pdf'), isNull);
    revision = 'invalid';
    expect(await storage.thumbnailSourceRevision('file:///storage/example.pdf'), isNull);
  });

  test('copyFileToStorage forwards an app-staged archive and destination metadata', () async {
    messenger.setMockMethodCallHandler(channel, (call) async {
      expect(call.method, 'copyFileToStorage');
      expect(call.arguments, {
        'sourcePath': '/private/cache/backup.zip',
        'parentUri': 'content://tree/backups',
        'name': 'DocsGrid_Full.zip',
        'mimeType': 'application/zip',
      });
      return 'content://document/backup-1';
    });

    expect(
      await StorageLocationService.instance.copyFileToStorage(
        sourcePath: '/private/cache/backup.zip',
        parentUri: 'content://tree/backups',
        name: 'DocsGrid_Full.zip',
        mimeType: 'application/zip',
      ),
      'content://document/backup-1',
    );
  });

  test('Phone restore forwards the original modification time to native publication', () async {
    messenger.setMockMethodCallHandler(channel, (call) async {
      expect(call.method, 'copyFileToStorage');
      expect(call.arguments, {
        'sourcePath': '/private/cache/restored.pdf',
        'parentUri': 'file:///storage/emulated/0/Download',
        'name': 'Policy.pdf',
        'mimeType': 'application/pdf',
        'originalLastModifiedMillis': 1700000000123,
      });
      return 'file:///storage/emulated/0/Download/Policy.pdf';
    });
    expect(await StorageLocationService.instance.copyFileToStorage(
      sourcePath: '/private/cache/restored.pdf',
      parentUri: 'file:///storage/emulated/0/Download',
      name: 'Policy.pdf',
      mimeType: 'application/pdf',
      originalLastModifiedMillis: 1700000000123,
    ), 'file:///storage/emulated/0/Download/Policy.pdf');
  });

  test('copyFileToStorage rejects a missing published URI', () async {
    messenger.setMockMethodCallHandler(channel, (_) async => null);
    await expectLater(
      StorageLocationService.instance.copyFileToStorage(
        sourcePath: '/private/cache/backup.zip',
        parentUri: 'content://tree/backups',
        name: 'DocsGrid_Full.zip',
        mimeType: 'application/zip',
      ),
      throwsStateError,
    );
  });

  test('copyStorageFileToPath requires a verified native staging result', () async {
    messenger.setMockMethodCallHandler(channel, (call) async {
      expect(call.method, 'copyStorageFileToPath');
      expect(call.arguments, {
        'sourceUri': 'content://document/backup-1',
        'destinationPath': '/private/cache/restore.zip',
      });
      return true;
    });

    await StorageLocationService.instance.copyStorageFileToPath(
      sourceUri: 'content://document/backup-1',
      destinationPath: '/private/cache/restore.zip',
    );
  });

  test('copyStorageFileToPath fails closed when native verification fails', () async {
    messenger.setMockMethodCallHandler(channel, (_) async => false);
    await expectLater(
      StorageLocationService.instance.copyStorageFileToPath(
        sourceUri: 'content://document/backup-1',
        destinationPath: '/private/cache/restore.zip',
      ),
      throwsStateError,
    );
  });

  test('MediaStore response normalization preserves URI, folder path, date and generation metadata', () {
    final index = StorageLocationService.normalizePhonePdfIndexResponse({
      'complete': true,
      'entries': [
        {
          'name': 'Policy.pdf',
          'uri': 'content://media/external/file/41',
          'isDirectory': false,
          'sizeBytes': 4096,
          'sizeKnown': true,
          'lastModified': 1794425160000,
          'folderPath': 'Internal/Download',
          'volumeName': 'external_primary',
          'generationModified': 88,
        },
        {
          'name': 'Deleted-policy.pdf',
          'uri': 'content://media/external/file/42',
          'isDirectory': false,
          'folderPath': 'Internal/Android/.Trash/com.sec.android.app.myfiles',
        },
      ],
      'volumes': {
        'external_primary': {
          'version': 'volume-v1',
          'generation': 90,
          'label': 'Internal',
        },
      },
    });
    expect(index['complete'], isTrue);
    final entries = index['entries'] as List<Map<String, Object?>>;
    expect(entries, hasLength(1));
    expect(entries.single['uri'], 'content://media/external/file/41');
    expect(StorageLocationService.isAndroidTrashPath(
      'Internal/Android/.Trash/com.sec.android.app.myfiles',
    ), isTrue);
    expect(StorageLocationService.isAndroidTrashPath(
      'Internal/Download',
    ), isFalse);
    expect(entries.single['folderPath'], 'Internal/Download');
    expect(entries.single['lastModified'], 1794425160000);
    expect(entries.single['generationModified'], 88);
    expect((index['volumes'] as Map)['external_primary']['generation'], 90);
  });

  test('Phone folder paths discard synthetic volume labels before Grid recovery', () {
    expect(
      StorageLocationService.normalizePhoneFolderPath('Internal/Download'),
      'Download',
    );
    expect(
      StorageLocationService.normalizePhoneFolderPath(
        'External storage 1/WhatsApp/Media/WhatsApp Documents',
      ),
      'WhatsApp/Media/WhatsApp Documents',
    );
    expect(
      StorageLocationService.normalizePhoneFolderPath('Granted folder 2/Policies/2026'),
      'Policies/2026',
    );
    expect(
      StorageLocationService.normalizePhoneFolderPath('Insurance/Policies'),
      'Insurance/Policies',
    );
  });

  test('only explicit NOT_FOUND errors permit missing-child creation', () {
    expect(StorageLocationService.isNotFoundError(
      PlatformException(code: 'NOT_FOUND'),
    ), isTrue);
    expect(StorageLocationService.isNotFoundError(
      PlatformException(code: 'PERMISSION_DENIED'),
    ), isFalse);
    expect(StorageLocationService.isNotFoundError(StateError('provider unavailable')), isFalse);
  });

  test('savePdf forwards the opaque tree URI, filename and bytes', () async {
    final expectedBytes = Uint8List.fromList([37, 80, 68, 70]);
    messenger.setMockMethodCallHandler(channel, (call) async {
      expect(call.method, 'savePdf');
      expect(call.arguments['treeUri'], 'content://tree/root');
      expect(call.arguments['name'], 'policy.pdf');
      expect(call.arguments['bytes'], expectedBytes);
      return 'content://document/policy';
    });

    final result = await StorageLocationService.instance.savePdf(
      treeUri: 'content://tree/root',
      name: 'policy.pdf',
      bytes: expectedBytes,
    );

    expect(result, 'content://document/policy');
  });

  test('copyPdfToPath fails closed when native layer reports false', () async {
    messenger.setMockMethodCallHandler(channel, (_) async => false);

    await expectLater(
      StorageLocationService.instance.copyPdfToPath(
        sourceUri: 'content://document/source',
        destinationPath: '/private/docs/source.pdf',
      ),
      throwsStateError,
    );
  });

  test('findChildUri rejects a null native result', () async {
    messenger.setMockMethodCallHandler(channel, (_) async => null);

    await expectLater(
      StorageLocationService.instance.findChildUri(
        parentUri: 'content://tree/root',
        name: 'Documents',
      ),
      throwsStateError,
    );
  });

  test('listDirectory rejects incomplete native entries', () async {
    messenger.setMockMethodCallHandler(channel, (_) async => [
      {'name': 'Policy.pdf', 'uri': 'content://document/1'},
    ]);

    await expectLater(
      StorageLocationService.instance.listDirectory('content://tree/root'),
      throwsStateError,
    );
  });

  test('listDirectory preserves opaque URIs and validates valid entries', () async {
    messenger.setMockMethodCallHandler(channel, (_) async => [
      {
        'name': 'Policy.pdf',
        'uri': 'content://document/1',
        'isDirectory': false,
        'sizeBytes': 1024,
      },
    ]);

    final entries = await StorageLocationService.instance.listDirectory(
      'content://tree/root',
    );

    expect(entries, hasLength(1));
    expect(entries.single['uri'], 'content://document/1');
    expect(entries.single['isDirectory'], isFalse);
    expect(entries.single['sizeBytes'], 1024);
  });

  test('renamePdf forwards the original URI and returns the renamed URI', () async {
    messenger.setMockMethodCallHandler(channel, (call) async {
      expect(call.method, 'renamePdf');
      expect(call.arguments, {
        'uri': 'content://tree/original-policy',
        'name': 'Renewed Policy.pdf',
      });
      return 'content://tree/renamed-policy';
    });

    expect(
      await StorageLocationService.instance.renamePdf(
        uri: 'content://tree/original-policy',
        name: 'Renewed Policy.pdf',
      ),
      'content://tree/renamed-policy',
    );
  });

  test('renamePdf fails closed when Android returns no renamed URI', () async {
    messenger.setMockMethodCallHandler(channel, (_) async => null);
    await expectLater(
      StorageLocationService.instance.renamePdf(
        uri: 'content://tree/original-policy',
        name: 'Renewed Policy.pdf',
      ),
      throwsStateError,
    );
  });

  test('deletePdf forwards the exact source URI and requires confirmed deletion', () async {
    messenger.setMockMethodCallHandler(channel, (call) async {
      expect(call.method, 'deletePdf');
      expect(call.arguments, {'uri': 'content://tree/policy'});
      return true;
    });

    await expectLater(
      StorageLocationService.instance.deletePdf('content://tree/policy'),
      completes,
    );
  });

  test('deletePdf fails closed when Android cannot confirm deletion', () async {
    messenger.setMockMethodCallHandler(channel, (_) async => false);
    await expectLater(
      StorageLocationService.instance.deletePdf('content://tree/policy'),
      throwsStateError,
    );
  });

  test('createDirectory forwards parent and name and returns opaque URI', () async {
    messenger.setMockMethodCallHandler(channel, (call) async {
      expect(call.method, 'createDirectory');
      expect(call.arguments, {'parentUri': 'content://tree/root', 'name': 'Invoices'});
      return 'content://document/folder-7';
    });

    expect(
      await StorageLocationService.instance.createDirectory(
        parentUri: 'content://tree/root',
        name: 'Invoices',
      ),
      'content://document/folder-7',
    );
  });

  test('savePdf rejects a null native result', () async {
    messenger.setMockMethodCallHandler(channel, (_) async => null);

    await expectLater(
      StorageLocationService.instance.savePdf(
        treeUri: 'content://tree/root',
        name: 'empty.pdf',
        bytes: Uint8List(0),
      ),
      throwsStateError,
    );
  });


  test('system .Trash folders and their PDFs are excluded from storage scan', () async {
    final tree = <String, List<Map<String, Object?>>>{
      'content://tree/root': [
        {'name': 'Android', 'uri': 'content://tree/android', 'isDirectory': true},
        {'name': 'Documents', 'uri': 'content://tree/documents', 'isDirectory': true},
      ],
      'content://tree/android': [
        {'name': '.Trash', 'uri': 'content://tree/trash', 'isDirectory': true},
        {'name': 'media', 'uri': 'content://tree/media', 'isDirectory': true},
      ],
      'content://tree/trash': [
        {'name': 'Deleted-policy.pdf', 'uri': 'content://doc/deleted', 'isDirectory': false},
        {'name': 'nested', 'uri': 'content://tree/trash-nested', 'isDirectory': true},
      ],
      'content://tree/trash-nested': [
        {'name': 'Another-deleted.pdf', 'uri': 'content://doc/deleted-2', 'isDirectory': false},
      ],
      'content://tree/media': [],
      'content://tree/documents': [
        {'name': 'Current-policy.pdf', 'uri': 'content://doc/current', 'isDirectory': false},
      ],
    };
    final visited = <String>[];
    messenger.setMockMethodCallHandler(channel, (call) async {
      visited.add(call.arguments['uri'] as String);
      return tree[call.arguments['uri']]!;
    });

    final entries = await StorageLocationService.instance
        .listStorageTreeRecursively('content://tree/root');

    expect(visited, isNot(contains('content://tree/trash')));
    expect(visited, isNot(contains('content://tree/trash-nested')));
    expect(entries.where((entry) => entry['name'] == 'Deleted-policy.pdf'), isEmpty);
    expect(entries.where((entry) => entry['name'] == 'Another-deleted.pdf'), isEmpty);
    expect(entries.where((entry) => entry['name'] == 'Current-policy.pdf'), hasLength(1));
    expect(entries.where((entry) => entry['path'] == 'Android/.Trash'), isEmpty);

    // The reinstall recovery scanner uses this narrower PDF-only traversal.
    // It must apply the same trash exclusion as the Phone storage browser.
    final recoverablePdfs = await StorageLocationService.instance
        .listPdfFilesRecursively('content://tree/root');
    expect(recoverablePdfs.map((entry) => entry['name']), ['Current-policy.pdf']);
    expect(visited, isNot(contains('content://tree/trash')));
    expect(visited, isNot(contains('content://tree/trash-nested')));
  });

  test('recursive storage browser lists only folders with direct PDFs', () async {
    final tree = <String, List<Map<String, Object?>>>{
      'content://tree/root': [
        {'name': 'Empty', 'uri': 'content://tree/empty', 'isDirectory': true},
        {'name': 'Insurance', 'uri': 'content://tree/insurance', 'isDirectory': true},
      ],
      'content://tree/empty': [],
      'content://tree/insurance': [
        {'name': 'Archive', 'uri': 'content://tree/archive', 'isDirectory': true},
      ],
      'content://tree/archive': [
        {'name': 'Policy.pdf', 'uri': 'content://doc/policy', 'isDirectory': false},
      ],
    };
    messenger.setMockMethodCallHandler(channel, (call) async {
      expect(call.method, 'listDirectory');
      return tree[call.arguments['uri']]!;
    });
    final entries = await StorageLocationService.instance
        .listStorageTreeRecursively('content://tree/root');
    expect(entries.where((entry) => entry['isDirectory'] == true)
        .map((entry) => entry['path']).toSet(),
        {'Insurance/Archive'});
    expect(entries.where((entry) => entry['path'] == 'Insurance'), isEmpty);
    expect(entries.where((entry) => entry['isDirectory'] == false).single['uri'],
        'content://doc/policy');
  });

  test('Internal virtual folder counts only root-level PDFs, not nested PDFs', () async {
    final tree = <String, List<Map<String, Object?>>>{
      'content://tree/root': [
        {'name': 'Root.pdf', 'uri': 'content://doc/root', 'isDirectory': false, 'sizeBytes': 100},
        {'name': 'Android', 'uri': 'content://tree/android', 'isDirectory': true},
      ],
      'content://tree/android': [
        {'name': 'data', 'uri': 'content://tree/data', 'isDirectory': true},
      ],
      'content://tree/data': [
        {'name': 'Nested.pdf', 'uri': 'content://doc/nested', 'isDirectory': false, 'sizeBytes': 900},
      ],
    };
    messenger.setMockMethodCallHandler(channel, (call) async =>
        tree[call.arguments['uri']]!);
    final entries = await StorageLocationService.instance
        .listStorageTreeRecursively('content://tree/root', rootLabel: 'Internal');
    final internal = entries.singleWhere((entry) => entry['path'] == 'Internal');
    expect(internal['pdfCount'], 1);
    expect(internal['sizeBytes'], 100);
    expect(entries.where((entry) => entry['path'] == 'Internal/Android'), isEmpty);
    final nested = entries.singleWhere((entry) => entry['path'] == 'Internal/Android/data');
    expect(nested['pdfCount'], 1);
    expect(nested['sizeBytes'], 900);
  });

  test('phoneStorageUsage reads Android StatFs values rather than PDF totals', () async {
    messenger.setMockMethodCallHandler(channel, (call) async {
      expect(call.method, 'getStorageUsage');
      return {'usedBytes': 1200, 'totalBytes': 4000, 'availableBytes': 2800};
    });
    expect(await StorageLocationService.instance.phoneStorageUsage(), {
      'usedBytes': 1200,
      'totalBytes': 4000,
      'availableBytes': 2800,
    });
  });

  test('full phone browser can include empty SAF folders without changing PDF-focused default', () async {
    final tree = <String, List<Map<String, Object?>>>{
      'content://tree/root': [
        {'name': 'Empty', 'uri': 'content://tree/empty', 'isDirectory': true},
        {'name': 'HasPdf', 'uri': 'content://tree/has-pdf', 'isDirectory': true},
      ],
      'content://tree/empty': [],
      'content://tree/has-pdf': [
        {'name': 'Policy.pdf', 'uri': 'content://doc/policy', 'isDirectory': false},
      ],
    };
    messenger.setMockMethodCallHandler(channel, (call) async =>
        tree[call.arguments['uri']]!);

    final pdfFocused = await StorageLocationService.instance
        .listStorageTreeRecursively('content://tree/root');
    final fullTree = await StorageLocationService.instance
        .listStorageTreeRecursively('content://tree/root', includeEmptyFolders: true);

    expect(pdfFocused.where((entry) => entry['isDirectory'] == true)
        .map((entry) => entry['path']), ['HasPdf']);
    expect(fullTree.where((entry) => entry['isDirectory'] == true)
        .map((entry) => entry['path']).toSet(), {'Empty', 'HasPdf'});
    expect(fullTree.where((entry) => entry['isDirectory'] == false), hasLength(1));
  });

  test('listDirectory rejects a non-map native entry', () async {
    messenger.setMockMethodCallHandler(channel, (_) async => ['not-an-entry']);

    await expectLater(
      StorageLocationService.instance.listDirectory('content://tree/root'),
      throwsStateError,
    );
  });

  test('access status normalization preserves revoked native status', () {
    expect(
      StorageLocationService.normalizeAccessStatus({
        'status': 'revoked',
        'message': 'Permission was removed',
        'name': 'Documents',
      }),
      {
        'status': 'revoked',
        'message': 'Permission was removed',
        'name': 'Documents',
      },
    );
  });

  test('access status normalization fails closed for null native response', () {
    expect(
      StorageLocationService.normalizeAccessStatus(null),
      {
        'status': 'unknown',
        'message': 'Storage access could not be verified.',
      },
    );
  });

  test('native permission errors are propagated instead of treated as missing data', () async {
    messenger.setMockMethodCallHandler(channel, (_) async {
      throw PlatformException(code: 'PERMISSION_DENIED');
    });

    await expectLater(
      StorageLocationService.instance.readPdf('content://document/private'),
      throwsA(
        isA<PlatformException>().having(
          (error) => error.code,
          'code',
          'PERMISSION_DENIED',
        ),
      ),
    );
  });

  test('recursive PDF discovery returns folder paths and keeps provider URIs opaque', () async {
    final tree = <String, List<Map<String, Object?>>>{
      'content://tree/root': [
        {'name': 'Root.pdf', 'uri': 'content://doc/root-pdf', 'isDirectory': false},
        {'name': 'Insurance', 'uri': 'content://tree/insurance', 'isDirectory': true},
        {'name': 'Ignore.txt', 'uri': 'content://doc/text', 'isDirectory': false},
      ],
      'content://tree/insurance': [
        {'name': 'Policy.pdf', 'uri': 'content://doc/policy', 'isDirectory': false},
        {'name': '2026', 'uri': 'content://tree/2026', 'isDirectory': true},
      ],
      'content://tree/2026': [
        {'name': 'Renewal.PDF', 'uri': 'content://doc/renewal', 'isDirectory': false},
        {'name': 'Insurance', 'uri': 'content://tree/insurance', 'isDirectory': true},
      ],
    };
    messenger.setMockMethodCallHandler(channel, (call) async {
      expect(call.method, 'listDirectory');
      return tree[call.arguments['uri']]!;
    });

    final files = await StorageLocationService.instance
        .listPdfFilesRecursively('content://tree/root');

    expect(files.map((file) => file['name']).toList(),
        ['Root.pdf', 'Policy.pdf', 'Renewal.PDF']);
    expect(files[1]['folderPath'], 'Insurance');
    expect(files[2]['folderPath'], 'Insurance/2026');
    expect(files[2]['uri'], 'content://doc/renewal');
  });

  test('recursive PDF discovery stops safely at configured entry limit', () async {
    messenger.setMockMethodCallHandler(channel, (_) async => [
      {'name': 'A.pdf', 'uri': 'content://doc/a', 'isDirectory': false},
      {'name': 'B.pdf', 'uri': 'content://doc/b', 'isDirectory': false},
    ]);

    await expectLater(
      StorageLocationService.instance.listPdfFilesRecursively(
        'content://tree/root',
        maxEntries: 1,
      ),
      throwsStateError,
    );
  });

  test('recursive scan reports inaccessible nested folders without fabricating a root PDF folder', () async {
    messenger.setMockMethodCallHandler(channel, (call) async {
      final uri = call.arguments['uri'] as String;
      if (uri == 'content://root') {
        return [
          {'name':'Protected','uri':'content://protected','isDirectory':true,'sizeBytes':0},
          {'name':'Readable','uri':'content://readable','isDirectory':true,'sizeBytes':0},
        ];
      }
      if (uri == 'content://protected') {
        throw PlatformException(code:'PERMISSION_DENIED', message:'Access revoked');
      }
      if (uri == 'content://readable') {
        return [{'name':'Open.PDF','uri':'content://pdf','isDirectory':false,'sizeBytes':64}];
      }
      return <Map<String,Object?>>[];
    });
    final rows = await StorageLocationService.instance.listStorageTreeRecursively(
      'content://root', rootLabel: 'Phone Storage',
    );
    expect(rows.any((row) => row['isInaccessible'] == true), isTrue);
    expect(rows.any((row) => row['isInaccessibleSummary'] == true), isTrue);
    expect(rows.where((row) => row['isDirectory'] != true).map((row) => row['uri']),
      contains('content://pdf'));
    expect(rows.singleWhere((row) => row['path'] == 'Phone Storage/Protected')['isInaccessible'], isTrue);
    expect(rows.where((row) => row['path'] == 'Phone Storage'), isEmpty);
  });

  test('root permission failure is propagated and is not reported as empty storage', () async {
    messenger.setMockMethodCallHandler(channel, (_) async {
      throw PlatformException(code:'PERMISSION_DENIED', message:'Root access revoked');
    });
    await expectLater(
      StorageLocationService.instance.listStorageTreeRecursively('content://root'),
      throwsA(isA<PlatformException>()),
    );
  });

  test('accessibleStorageRoots normalizes native roots and removes duplicate grants', () {
    final roots = StorageLocationService.normalizeAccessibleStorageRoots([
      {'uri':'file:///storage/emulated/0','name':'Internal storage'},
      {'uri':'content://tree/removable','name':'Granted folder'},
      {'uri':'content://tree/removable','name':'Duplicate grant'},
      {'uri':'','name':'Invalid root'},
      'invalid entry',
    ]);
    expect(roots, hasLength(2));
    expect(roots.first['name'], 'Internal storage');
    expect(roots.last['name'], 'Granted folder');
  });

  test('recursive scan counts PDFs only in their direct folders case-insensitively', () async {
    final tree = <String, List<Map<String, Object?>>>{
      'content://root':[
        {'name':'Empty','uri':'content://empty','isDirectory':true,'sizeBytes':0},
        {'name':'Policies','uri':'content://policies','isDirectory':true,'sizeBytes':0},
      ],
      'content://empty':[],
      'content://policies':[
        {'name':'A.pdf','uri':'content://a','isDirectory':false,'sizeBytes':100},
        {'name':'Nested','uri':'content://nested','isDirectory':true,'sizeBytes':0},
      ],
      'content://nested':[
        {'name':'B.PDF','uri':'content://b','isDirectory':false,'sizeBytes':250},
      ],
    };
    messenger.setMockMethodCallHandler(channel,(call) async=>tree[call.arguments['uri']]??<Map<String,Object?>>[]);
    final rows=await StorageLocationService.instance.listStorageTreeRecursively('content://root');
    final folders=rows.where((r)=>r['isDirectory']==true).toList();
    expect(folders.map((r)=>r['path']),containsAll(['Policies','Policies/Nested']));
    expect(folders.map((r)=>r['path']),isNot(contains('Empty')));
    final parent=folders.singleWhere((r)=>r['path']=='Policies');
    final nested=folders.singleWhere((r)=>r['path']=='Policies/Nested');
    expect(parent['pdfCount'],1); expect(parent['sizeBytes'],100);
    expect(nested['pdfCount'],1); expect(nested['sizeBytes'],250);
  });

  test('recursive scan flags direct folder size totals when provider sizes are unavailable', () async {
    messenger.setMockMethodCallHandler(channel, (call) async {
      final uri = call.arguments['uri'] as String;
      if (uri == 'content://root') {
        return [{'name':'Policies','uri':'content://policies','isDirectory':true}];
      }
      if (uri == 'content://policies') {
        return [
          {'name':'Known.pdf','uri':'content://known','isDirectory':false,'sizeBytes':120,'sizeKnown':true},
          {'name':'Unknown.pdf','uri':'content://unknown','isDirectory':false,'sizeBytes':0,'sizeKnown':false},
        ];
      }
      return <Map<String,Object?>>[];
    });

    final rows = await StorageLocationService.instance.listStorageTreeRecursively(
      'content://root', rootLabel: 'Phone Storage',
    );
    final folder = rows.singleWhere((row) => row['path'] == 'Phone Storage/Policies');
    expect(rows.where((row) => row['path'] == 'Phone Storage'), isEmpty);
    expect(folder['pdfCount'], 2);
    expect(folder['sizeBytes'], 120);
    expect(folder['unknownSizeCount'], 1);
    expect(folder['isSizeIncomplete'], isTrue);

  });
  
  test('legacy DocsGrid paths are distinguished from the canonical shared root', () {
    expect(
      StorageLocationService.isLegacyDocsGridStorageLocation(
        'file:///storage/emulated/0/Android/media/DocsGrid/Documents/Policy.pdf',
      ),
      isTrue,
    );
    expect(
      StorageLocationService.isLegacyDocsGridStorageLocation(
        'content://com.android.externalstorage.documents/tree/primary%3AAndroid%2Fmedia%2FDocsGrid/document/primary%3AAndroid%2Fmedia%2FDocsGrid%2FFolders%2FPolicy.pdf',
      ),
      isTrue,
    );
    expect(
      StorageLocationService.isLegacyDocsGridStorageLocation(
        '/data/user/0/com.docsgrid.mobile/app_flutter/DocsGrid/PDFs/Policy.pdf',
      ),
      isTrue,
    );
    // The former package-less media root is now legacy, not canonical.
    expect(
      StorageLocationService.isLegacyDocsGridStorageLocation(
        'file:///storage/emulated/0/Android/media/com.docsgrid/My%20Files/Folders/Insurance/Policy.pdf',
      ),
      isTrue,
    );
    expect(
      StorageLocationService.isLegacyDocsGridStorageLocation(
        'file:///storage/emulated/0/Android/media/com.docsgrid.mobile/My%20Files/Folders/Insurance/Policy.pdf',
      ),
      isFalse,
    );
    expect(
      StorageLocationService.isCanonicalPortableRootUri(
        'file:///storage/emulated/0/Android/media/com.docsgrid',
      ),
      isFalse,
    );
    expect(
      StorageLocationService.isCanonicalPortableRootUri(
        'file:///storage/emulated/0/Android/media/com.docsgrid.mobile',
      ),
      isTrue,
    );
    expect(
      StorageLocationService.isCanonicalPortableRootUri(
        'content://com.android.externalstorage.documents/tree/primary%3AAndroid%2Fmedia%2Fcom.docsgrid.mobile',
      ),
      isTrue,
    );
    // Similar package names must never count as the DocsGrid media folder.
    expect(
      StorageLocationService.isCanonicalPortableRootUri(
        'file:///storage/emulated/0/Android/media/com.docsgrid.mobile.fake',
      ),
      isFalse,
    );
    expect(
      StorageLocationService.isCanonicalPortableRootUri(
        'content://com.android.externalstorage.documents/tree/primary%3AAndroid%2Fmedia%2FDocsGrid',
      ),
      isFalse,
    );
  });



  test('Phone storage refuses malformed capacity response instead of inventing free space', () async {
    messenger.setMockMethodCallHandler(channel, (call) async {
      expect(call.method, 'getStorageUsage');
      return {'usedBytes': 500, 'totalBytes': 1000};
    });
    await expectLater(StorageLocationService.instance.phoneStorageUsage(), throwsStateError);
  });

  test('MediaStore index refuses a malformed entries payload', () {
    expect(() => StorageLocationService.normalizePhonePdfIndexResponse({
      'complete': true, 'entries': 'invalid',
    }), throwsStateError);
  });

  test('MediaStore incomplete scan does not become a complete empty inventory', () {
    final response = StorageLocationService.normalizePhonePdfIndexResponse({
      'complete': false, 'entries': [false, {'uri': 'content://pdf/a', 'name': 'A.pdf'}],
      'volumes': 'unavailable',
    });
    expect(response['complete'], isFalse);
    expect(response['volumes'], isEmpty);
    expect((response['entries'] as List).single['uri'], 'content://pdf/a');
  });

  test('PDF storage copy refuses to claim success if no destination is returned', () async {
    final calls = <String>[];
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call.method);
      expect(call.arguments, {
        'sourceUri': 'content://source/policy',
        'parentUri': 'content://folder/destination',
        'name': 'Policy.pdf',
      });
      return null;
    });
    await expectLater(StorageLocationService.instance.copyPdf(
      sourceUri: 'content://source/policy',
      parentUri: 'content://folder/destination',
      name: 'Policy.pdf',
    ), throwsStateError);
    expect(calls, ['copyPdf']);
  });

  test('Grid cached boundary prevents a managed root from leaking into Phone results', () async {
    SharedPreferences.setMockInitialValues({
      'docsgrid_portable_locations_v1': '{"rootUri":"file:///storage/emulated/0/Android/media/com.docsgrid.mobile"}',
    });
    addTearDown(() => SharedPreferences.setMockInitialValues({}));
    final boundary = await StorageLocationService.instance.gridStorageBoundary();
    final entries = boundary.filterEntries([
      {'uri': 'file:///storage/emulated/0/Android/media/com.docsgrid.mobile/My%20Files/Unfiled/Policy.pdf'},
      {'uri': 'file:///storage/emulated/0/Download/Independent.pdf'},
    ]);
    expect(entries.map((row) => row['uri']), ['file:///storage/emulated/0/Download/Independent.pdf']);
  });

  test('Phone folder traversal fails closed on a depth overflow instead of returning a truncated library', () async {
    messenger.setMockMethodCallHandler(channel, (call) async {
      expect(call.method, 'listDirectory');
      return [{'name': 'Nested', 'uri': 'content://nested', 'isDirectory': true}];
    });
    await expectLater(StorageLocationService.instance.listStorageTreeRecursively(
      'content://root', maxDepth: 0,
    ), throwsStateError);
  });

  test('Phone folder traversal fails closed if entry limit is exceeded', () async {
    messenger.setMockMethodCallHandler(channel, (_) async => [
      {'name': 'A.pdf', 'uri': 'content://a', 'isDirectory': false},
      {'name': 'B.pdf', 'uri': 'content://b', 'isDirectory': false},
    ]);
    await expectLater(StorageLocationService.instance.listStorageTreeRecursively(
      'content://root', maxEntries: 1,
    ), throwsStateError);
  });


  test('Nested provider denial propagates incompleteness to every ancestor without deleting known PDFs', () async {
    final reads = <String>[];
    messenger.setMockMethodCallHandler(channel, (call) async {
      final uri = (call.arguments as Map)['uri'] as String;
      reads.add(uri);
      switch (uri) {
        case 'content://root':
          return [{'name':'Outer','uri':'content://outer','isDirectory':true},
            {'name':'Root.pdf','uri':'content://root-pdf','isDirectory':false,'sizeBytes':5,'sizeKnown':false}];
        case 'content://outer':
          return [{'name':'Inner','uri':'content://inner','isDirectory':true},
            {'name':'Known.pdf','uri':'content://known','isDirectory':false,'sizeBytes':12}];
        case 'content://inner':
          throw PlatformException(code:'DENIED');
        default:
          throw StateError('Unexpected read: $uri');
      }
    });
    final rows = await StorageLocationService.instance.listStorageTreeRecursively(
      'content://root', includeEmptyFolders:true, rootLabel:'Internal',
    );
    expect(reads.toSet(), {'content://root','content://outer','content://inner'});
    final outer = rows.singleWhere((r) => r['path'] == 'Internal/Outer');
    expect(outer['isIncomplete'], isTrue);
    expect(outer['isSizeIncomplete'], isTrue);
    expect(outer['sizeBytes'], 12);
    final root = rows.singleWhere((r) => r['path'] == 'Internal');
    expect(root['unknownSizeCount'], 1);
    expect(root['isIncomplete'], isTrue);
    expect(rows.where((r) => r['isInaccessibleSummary'] == true).single['inaccessibleCount'], 1);
    expect(rows.where((r) => r['isDirectory'] == false).map((r) => r['uri']).toSet(), {'content://root-pdf','content://known'});
  });

  test('Root provider denial never becomes an empty successful scan', () async {
    messenger.setMockMethodCallHandler(channel, (_) async => throw PlatformException(code:'DENIED'));
    await expectLater(StorageLocationService.instance.listStorageTreeRecursively('content://root'),
        throwsA(isA<PlatformException>().having((e) => e.code,'code','DENIED')));
  });



  group('Seven-file audit: physical identity and platform boundary', () {
    final storage = StorageLocationService.instance;
    test('Identical provider URI bypasses the native identity probe', () async {
      final calls = <String>[];
      messenger.setMockMethodCallHandler(channel, (call) async {
        calls.add(call.method);
        throw MissingPluginException(call.method);
      });
      expect(await storage.samePhysicalPdf(
          sourceUri: 'content://fixture/a', otherUri: 'content://fixture/a'), isTrue);
      expect(calls, isEmpty);
    });

    test('Normalized local path and file URI identify the same bytes without a provider call', () async {
      final calls = <String>[];
      messenger.setMockMethodCallHandler(channel, (call) async {
        calls.add(call.method);
        throw MissingPluginException(call.method);
      });
      expect(await storage.samePhysicalPdf(
          sourceUri: '/tmp/docsgrid/./policy.pdf',
          otherUri: 'file:///tmp/docsgrid/policy.pdf'), isTrue);
      expect(calls, isEmpty);
    });

    for (final result in <bool?>[true, false, null]) {
      test('Provider physical identity returns $result without assuming content equality', () async {
        final calls = <MethodCall>[];
        messenger.setMockMethodCallHandler(channel, (call) async {
          calls.add(call);
          return result;
        });
        final future = storage.samePhysicalPdf(
            sourceUri: 'content://fixture/a', otherUri: 'content://fixture/b');
        if (result == null) {
          await expectLater(future, throwsStateError);
        } else {
          expect(await future, result);
        }
        expect(calls.single.method, 'samePhysicalPdf');
        expect(calls.single.arguments, {
          'sourceUri': 'content://fixture/a', 'otherUri': 'content://fixture/b',
        });
      });
    }

    test('Provider identity permission denial never becomes independent-file confirmation', () async {
      messenger.setMockMethodCallHandler(channel, (call) async {
        throw PlatformException(code: 'DENIED');
      });
      await expectLater(storage.samePhysicalPdf(
          sourceUri: 'content://fixture/a', otherUri: 'content://fixture/b'),
          throwsA(isA<PlatformException>().having((e) => e.code, 'code', 'DENIED')));
    });

    for (final uri in ['/tmp/docsgrid/policy.pdf', 'file:///tmp/docsgrid/policy.pdf']) {
      for (final accepted in [true, false]) {
        test('Desktop Grid open forwards exact URI and requires native acceptance: $uri / $accepted', () async {
          final calls = <MethodCall>[];
          messenger.setMockMethodCallHandler(channel, (call) async {
            calls.add(call);
            return accepted;
          });
          final future = storage.openPdf(uri, gridPdf: true);
          if (accepted) {
            await future;
          } else {
            await expectLater(future, throwsStateError);
          }
          expect(calls.single.method, 'openPdf');
          expect(calls.single.arguments, {'uri': 'file:///tmp/docsgrid/policy.pdf'});
        }, skip: !Platform.isLinux);
      }
    }

    test('Desktop storage access never invokes Android or iOS folder pickers', () async {
      final calls = <String>[];
      messenger.setMockMethodCallHandler(channel, (call) async {
        calls.add(call.method);
        throw MissingPluginException(call.method);
      });
      expect(await storage.checkStorageAccess(), containsPair('status', 'unsupported'));
      expect(await storage.hasAllFilesAccess(), isFalse);
      expect(await storage.selectedFolder(), isNull);
      expect(await storage.accessibleStorageRoots(), isEmpty);
      expect(await storage.choosePhoneFolder(), isNull);
      expect(await storage.phonePdfVolumeSnapshot(), isEmpty);
      expect(await storage.phonePdfLastModifiedMillis('content://fixture/a'), isNull);
      expect(await storage.zipRestoreFileLocations(), isEmpty);
      expect(await storage.chooseIosRecoveryDestination(), isNull);
      expect(await storage.iosRecoveryDestination(), isNull);
      await storage.clearIosRecoveryDestination();
      expect(calls, isEmpty);
    }, skip: !Platform.isLinux);

    test('Desktop rejects unsupported storage mutation and discovery requests without invoking native methods', () async {
      final calls = <String>[];
      messenger.setMockMethodCallHandler(channel, (call) async {
        calls.add(call.method);
        throw MissingPluginException(call.method);
      });
      await expectLater(storage.chooseFolder(), throwsUnsupportedError);
      await expectLater(storage.chooseBackupExportFolder(), throwsUnsupportedError);
      await expectLater(storage.chooseBackupChainFolder(), throwsUnsupportedError);
      await expectLater(storage.choosePdfRecoveryFolder(), throwsUnsupportedError);
      await expectLater(storage.chooseRecoveryFolder(), throwsUnsupportedError);
      await expectLater(storage.requestAllFilesAccess(), throwsUnsupportedError);
      await expectLater(storage.queryPhonePdfIndex(), throwsUnsupportedError);
      await expectLater(storage.queryPhonePdfChanges(mediaUris: [], paths: []),
          throwsUnsupportedError);
      expect(calls, isEmpty);
    }, skip: !Platform.isLinux);

    test('Directory verification uses provider listing and propagates denial', () async {
      final calls = <MethodCall>[];
      messenger.setMockMethodCallHandler(channel, (call) async {
        calls.add(call);
        if (calls.length == 1) {
          return <Object?>[];
        }
        throw PlatformException(code: 'DENIED');
      });
      await storage.verifyGridDirectory('content://fixture/folder');
      await expectLater(storage.verifyGridDirectory('content://fixture/folder'),
          throwsA(isA<PlatformException>()));
      expect(calls.map((c) => c.method), ['listDirectory', 'listDirectory']);
      expect(calls.map((c) => c.arguments), [
        {'uri': 'content://fixture/folder'}, {'uri': 'content://fixture/folder'},
      ]);
    });

    test('Provider checksum missing result cannot be used to establish PDF integrity', () async {
      final calls = <MethodCall>[];
      messenger.setMockMethodCallHandler(channel, (call) async {
        calls.add(call);
        return null;
      });
      await expectLater(storage.sha256Pdf('content://fixture/a'), throwsStateError);
      expect(calls.single.method, 'sha256Pdf');
      expect(calls.single.arguments, {'uri': 'content://fixture/a'});
    });

    test('Missing native PDF bytes cannot be interpreted as an empty successful file', () async {
      final calls = <MethodCall>[];
      messenger.setMockMethodCallHandler(channel, (call) async {
        calls.add(call);
        return null;
      });
      await expectLater(storage.readPdf('content://fixture/a'), throwsStateError);
      expect(calls.single.method, 'readPdf');
      expect(calls.single.arguments, {'uri': 'content://fixture/a'});
    });
  });



  group('Pending storage discovery and restricted-path boundaries', () {
    test('First-launch storage inspection cannot succeed on desktop without native permission', () async {
      final calls = <String>[];
      messenger.setMockMethodCallHandler(channel, (call) async {
        calls.add(call.method);
        throw MissingPluginException(call.method);
      });
      await expectLater(StorageLocationService.instance.discoverFirstLaunchStorage(retryFailed: true),
          throwsStateError);
      expect(calls, isEmpty);
    }, skip: !Platform.isLinux);

    test('Desktop old-storage discovery never scans unrestricted directories', () async {
      final calls = <String>[];
      messenger.setMockMethodCallHandler(channel, (call) async {
        calls.add(call.method);
        throw MissingPluginException(call.method);
      });
      expect(await StorageLocationService.instance.discoverOldDocsGridStorage(), isNull);
      expect(calls, isEmpty);
    }, skip: !Platform.isLinux);

    test('Desktop portable data setup refuses to invent native writable destinations', () async {
      final calls = <String>[];
      messenger.setMockMethodCallHandler(channel, (call) async {
        calls.add(call.method);
        throw MissingPluginException(call.method);
      });
      await expectLater(StorageLocationService.instance.portableDataLocations(), throwsUnsupportedError);
      expect(calls, isEmpty);
    }, skip: !Platform.isLinux);

    test('Root virtual folder preserves incomplete capacity when file size is unknown', () async {
      const root = 'content://fixture/root';
      messenger.setMockMethodCallHandler(channel, (call) async {
        expect(call.method, 'listDirectory');
        expect(call.arguments, {'uri': root});
        return [
          {'name': 'unknown.pdf', 'uri': '$root/unknown', 'isDirectory': false,
            'sizeBytes': -1, 'sizeKnown': false},
          {'name': 'known.pdf', 'uri': '$root/known', 'isDirectory': false,
            'sizeBytes': 512, 'sizeKnown': true},
        ];
      });
      final rows = await StorageLocationService.instance.listStorageTreeRecursively(root, rootLabel: 'Internal');
      final summary = rows.singleWhere((r) => r['isDirectory'] == true);
      expect(summary['pdfCount'], 2);
      expect(summary['sizeBytes'], 512);
      expect(summary['unknownSizeCount'], 1);
      expect(summary['isSizeIncomplete'], isTrue);
      final unknown = rows.singleWhere((r) => r['name'] == 'unknown.pdf');
      expect(unknown['sizeBytes'], 0);
      expect(unknown['sizeKnown'], isFalse);
    });
  });



  group('Native platform contracts through isolated service instances', () {
    const paths = MethodChannel('plugins.flutter.io/path_provider');
    const rootUri = 'content://fixture/managed';
    const locations = <String, String>{
      'rootUri': rootUri,
      'databaseUri': 'content://fixture/database',
      'recoveryUri': 'content://fixture/recovery',
      'libraryUri': 'content://fixture/folders',
      'documentsUri': 'content://fixture/documents',
      'legacyRootUri': 'file:///old/DocsGrid',
      'sharedUri': 'content://fixture/shared',
      'backupsUri': 'content://fixture/backups',
      'fullBackupsUri': 'content://fixture/full',
      'databaseBackupsUri': 'content://fixture/database-backup',
      'restoreReportsUri': 'content://fixture/reports',
      'restoreCheckpointsUri': 'content://fixture/checkpoints',
      'tempUri': 'content://fixture/temp',
      'logsUri': 'content://fixture/logs',
      'exportsUri': 'content://fixture/exports',
      'thumbnailsUri': 'content://fixture/thumbnails',
      'cacheUri': 'content://fixture/cache',
      'pagePreviewsUri': 'content://fixture/previews',
      'searchIndexUri': 'content://fixture/search',
      'folderIndexUri': 'content://fixture/index',
    };
    StorageLocationService android() => StorageLocationService.forTesting(TargetPlatform.android);
    StorageLocationService ios() => StorageLocationService.forTesting(TargetPlatform.iOS);

    setUp(() => SharedPreferences.setMockInitialValues({
      'docsgrid_restore_prompt_shown': true,
    }));

    for (final value in <bool?>[true, false, null]) {
      test('Android permission query and request preserve native result: $value', () async {
        final calls = <String>[];
        messenger.setMockMethodCallHandler(channel, (call) async {
          calls.add(call.method);
          return value;
        });
        final storage = android();
        expect(await storage.hasAllFilesAccess(), value == true);
        expect(await storage.requestAllFilesAccess(), value == true);
        expect(calls, ['hasAllFilesAccess', 'requestAllFilesAccess']);
      });
    }

    test('Android portable locations persist all validated native fields and exclude unknown keys', () async {
      final calls = <String>[];
      messenger.setMockMethodCallHandler(channel, (call) async {
        calls.add(call.method);
        if (call.method == 'getPortableDataLocations') {
          return {...locations, 'unrecognized': 'must not persist'};
        }
        throw MissingPluginException(call.method);
      });
      final storage = android();
      expect(await storage.portableDataLocations(), locations);
      expect(await storage.cachedPortableDataLocations(), locations);
      expect(calls, ['getPortableDataLocations']);
    });

    for (final key in ['databaseUri', 'recoveryUri', 'libraryUri']) {
      test('Android portable configuration rejects missing $key without publishing cache', () async {
        messenger.setMockMethodCallHandler(channel, (call) async {
          expect(call.method, 'getPortableDataLocations');
          return Map<String, String>.of(locations)..remove(key);
        });
        final storage = android();
        await expectLater(storage.portableDataLocations(), throwsStateError);
        expect(await storage.cachedPortableDataLocations(), isEmpty);
      });
    }

    test('Android permission denial allows previously selected SAF tree, not guessed paths', () async {
      final calls = <String>[];
      messenger.setMockMethodCallHandler(channel, (call) async {
        calls.add(call.method);
        if (call.method == 'hasAllFilesAccess') {
          return false;
        }
        if (call.method == 'getPortableDataLocations') {
          return locations;
        }
        throw MissingPluginException(call.method);
      });
      expect(await android().portableDataLocationsIfAvailable(), locations);
      expect(calls, ['hasAllFilesAccess', 'getPortableDataLocations']);
    });

    test('Android explicit permission-disabled storage error falls back without inventing root', () async {
      messenger.setMockMethodCallHandler(channel, (call) async {
        if (call.method == 'hasAllFilesAccess') {
          return false;
        }
        throw PlatformException(code: 'STORAGE_ERROR', message: 'Allow Full internal storage access');
      });
      expect(await android().portableDataLocationsIfAvailable(), isEmpty);
    });

    test('Android unrelated storage failure is propagated rather than treated as permission denial', () async {
      messenger.setMockMethodCallHandler(channel, (call) async {
        if (call.method == 'hasAllFilesAccess') {
          return false;
        }
        throw PlatformException(code: 'STORAGE_ERROR', message: 'Provider disconnected');
      });
      await expectLater(android().portableDataLocationsIfAvailable(),
          throwsA(isA<PlatformException>().having((e) => e.message, 'message', 'Provider disconnected')));
    });

    test('iOS with no selected Files location never initializes portable folders', () async {
      final calls = <String>[];
      messenger.setMockMethodCallHandler(channel, (call) async {
        calls.add(call.method);
        return null;
      });
      expect(await ios().portableDataLocationsIfAvailable(), isEmpty);
      expect(calls, ['getSelectedFolder']);
    });

    test('iOS explicitly selected Files root is preserved and not replaced by Android permission checks', () async {
      final calls = <String>[];
      messenger.setMockMethodCallHandler(channel, (call) async {
        calls.add(call.method);
        if (call.method == 'getSelectedFolder') {
          return {'uri': rootUri, 'name': 'Selected Files'};
        }
        if (call.method == 'getPortableDataLocations') {
          return locations;
        }
        throw MissingPluginException(call.method);
      });
      expect(await ios().portableDataLocationsIfAvailable(), locations);
      expect(calls, ['getSelectedFolder', 'getPortableDataLocations']);
    });

    test('Android first-launch probe retries actual failure and discovers old PDF without modifying it', () async {
      final dir = await Directory.systemTemp.createTemp('docsgrid_old_root_');
      addTearDown(() => dir.delete(recursive: true));
      final documents = await Directory('${dir.path}/Documents').create();
      final pdf = await File('${documents.path}/old.pdf').writeAsString('%PDF-1.4 original');
      await pdf.setLastModified(DateTime.utc(2020, 1, 1));
      var granted = false;
      final calls = <String>[];
      messenger.setMockMethodCallHandler(channel, (call) async {
        calls.add(call.method);
        switch (call.method) {
          case 'hasAllFilesAccess':
            return granted;
          case 'getOldDocsGridRoots':
            return [dir.uri.toString(), dir.uri.toString()];
          case 'getDocsGridInstallTime':
            return DateTime.utc(2026, 1, 1).millisecondsSinceEpoch;
        }
        throw MissingPluginException(call.method);
      });
      final storage = android();
      await expectLater(storage.discoverFirstLaunchStorage(), throwsStateError);
      granted = true;
      final result = await storage.discoverFirstLaunchStorage(retryFailed: true);
      expect(result?['detectedPdfs'], 'true');
      expect(result?['rootUri'], dir.uri.toString());
      expect(await pdf.readAsString(), '%PDF-1.4 original');
      expect(await storage.discoverFirstLaunchStorage(), result);
      expect(calls.where((m) => m == 'getOldDocsGridRoots'), hasLength(1));
    });

    test('Android discovery with denied permission does not inspect old managed roots', () async {
      final calls = <String>[];
      messenger.setMockMethodCallHandler(channel, (call) async {
        calls.add(call.method);
        return false;
      });
      expect(await android().discoverOldDocsGridStorage(), isNull);
      expect(calls, ['hasAllFilesAccess']);
    });

    test('Strict discovery rejects non-file managed root while manual discovery skips it', () async {
      messenger.setMockMethodCallHandler(channel, (call) async {
        switch (call.method) {
          case 'hasAllFilesAccess':
            return true;
          case 'getOldDocsGridRoots':
            return ['content://fixture/unverified'];
          case 'getDocsGridInstallTime':
            return 100000;
        }
        throw MissingPluginException(call.method);
      });
      final storage = android();
      expect(await storage.discoverOldDocsGridStorage(), isNull);
      await expectLater(storage.discoverFirstLaunchStorage(), throwsStateError);
    });

    test('First-launch discovery rejects missing install identity before creating any portable tree', () async {
      final calls = <String>[];
      messenger.setMockMethodCallHandler(channel, (call) async {
        calls.add(call.method);
        if (call.method == 'hasAllFilesAccess') {
          return true;
        }
        if (call.method == 'getOldDocsGridRoots') {
          return ['file:///fixture/old'];
        }
        return 0;
      });
      final storage = android();
      await expectLater(storage.discoverFirstLaunchStorage(), throwsStateError);
      expect(await storage.discoverOldDocsGridStorage(), isNull);
      expect(calls, isNot(contains('getPortableDataLocations')));
    });

    test('First portable initialization inspects old storage before invoking destination setup', () async {
      SharedPreferences.setMockInitialValues({});
      final dir = await Directory.systemTemp.createTemp('docsgrid_empty_root_');
      addTearDown(() => dir.delete(recursive: true));
      final calls = <String>[];
      messenger.setMockMethodCallHandler(channel, (call) async {
        calls.add(call.method);
        switch (call.method) {
          case 'hasAllFilesAccess':
            return true;
          case 'getOldDocsGridRoots':
            return [dir.uri.toString()];
          case 'getDocsGridInstallTime':
            return DateTime.utc(2026, 1, 1).millisecondsSinceEpoch;
          case 'getPortableDataLocations':
            return locations;
        }
        throw MissingPluginException(call.method);
      });
      final storage = android();
      expect(await storage.portableDataLocations(), locations);
      expect(calls, ['hasAllFilesAccess', 'hasAllFilesAccess',
        'getOldDocsGridRoots', 'getDocsGridInstallTime', 'getPortableDataLocations']);
      expect(await storage.portableDataLocations(), locations);
      expect(calls.where((m) => m == 'getOldDocsGridRoots'), hasLength(1));
      expect(await dir.list().toList(), isEmpty);
    });

    for (final response in <Object?>[null, {'complete': false}, {'complete': true, 'volumes': []}]) {
      test('Android volume token query does not manufacture a baseline: $response', () async {
        messenger.setMockMethodCallHandler(channel, (call) async {
          expect(call.method, 'phonePdfVolumeSnapshot');
          return response;
        });
        expect(await android().phonePdfVolumeSnapshot(), isEmpty);
      });
    }

    test('Android MediaStore full and delta queries filter Trash and preserve exact affected locators', () async {
      final calls = <MethodCall>[];
      const volumes = {'external_primary': {'version': 'v1', 'generation': 99}};
      const entries = [
        {'uri': 'content://media/external/file/1', 'name': 'Keep.pdf', 'folderPath': 'Download'},
        {'uri': 'content://media/external/file/2', 'name': 'Trash.pdf', 'folderPath': 'Download/.Trash'},
      ];
      messenger.setMockMethodCallHandler(channel, (call) async {
        calls.add(call);
        switch (call.method) {
          case 'phonePdfVolumeSnapshot':
            return {'complete': true, 'volumes': volumes};
          case 'queryPhonePdfIndex':
            return {'complete': true, 'entries': entries, 'volumes': volumes};
          case 'queryPhonePdfChanges':
            return {'complete': true, 'entries': entries, 'volumes': volumes,
              'touchedUris': ['content://media/external/file/1', 3],
              'touchedPaths': ['/storage/emulated/0/Download/Keep.pdf', null],
              'mountedVolumes': ['external_primary', false]};
        }
        throw MissingPluginException(call.method);
      });
      final storage = android();
      expect(await storage.phonePdfVolumeSnapshot(), volumes);
      final index = await storage.queryPhonePdfIndex();
      expect(index['entries'], [entries.first]);
      expect(index['complete'], true);
      final delta = await storage.queryPhonePdfChanges(
        mediaUris: ['content://media/external/file/1'],
        paths: ['/storage/emulated/0/Download/Keep.pdf'],
      );
      expect(delta['entries'], [entries.first]);
      expect(delta['touchedMediaUris'], ['content://media/external/file/1']);
      expect(delta['touchedLocalPaths'], ['/storage/emulated/0/Download/Keep.pdf']);
      expect(delta['mountedVolumes'], ['external_primary']);
      expect(calls.last.arguments, {
        'mediaUris': ['content://media/external/file/1'],
        'paths': ['/storage/emulated/0/Download/Keep.pdf'],
      });
    });

    test('Android incomplete delta returns incomplete marker, never successful empty changes', () async {
      messenger.setMockMethodCallHandler(channel, (call) async => {'complete': false, 'entries': []});
      expect(await android().queryPhonePdfChanges(mediaUris: ['content://media/file/1'], paths: []),
          {'complete': false});
    });

    test('Android null MediaStore response fails full query and marks delta incomplete', () async {
      messenger.setMockMethodCallHandler(channel, (call) async => null);
      final storage = android();
      await expectLater(storage.queryPhonePdfIndex(), throwsStateError);
      expect(await storage.queryPhonePdfChanges(mediaUris: [], paths: []), {'complete': false});
    });

    test('Android full storage restore maps approved content URIs only through native resolver', () async {
      final calls = <MethodCall>[];
      messenger.setMockMethodCallHandler(channel, (call) async {
        calls.add(call);
        switch (call.method) {
          case 'hasAllFilesAccess':
            return true;
          case 'getPortableDataLocations':
            return locations;
          case 'resolveZipRestoreFileLocations':
            return {'documentsUri': 'file:///storage/Docs', 'libraryUri': 'file:///storage/Folders'};
        }
        throw MissingPluginException(call.method);
      });
      expect(await android().zipRestoreFileLocations(), {
        'documentsUri': 'file:///storage/Docs', 'libraryUri': 'file:///storage/Folders',
      });
      expect(calls.last.arguments, {
        'documentsUri': locations['documentsUri'], 'libraryUri': locations['libraryUri'],
      });
    });

    test('Android ZIP restore refuses unverified local mapping even when permission is granted', () async {
      messenger.setMockMethodCallHandler(channel, (call) async {
        switch (call.method) {
          case 'hasAllFilesAccess':
            return true;
          case 'getPortableDataLocations':
            return locations;
          case 'resolveZipRestoreFileLocations':
            return {'documentsUri': 'file:///storage/Docs'};
        }
        throw MissingPluginException(call.method);
      });
      await expectLater(android().zipRestoreFileLocations(), throwsStateError);
    });

    test('Android ZIP restore cannot resolve destinations without all-files permission', () async {
      final calls = <String>[];
      messenger.setMockMethodCallHandler(channel, (call) async {
        calls.add(call.method);
        if (call.method == 'hasAllFilesAccess') {
          return false;
        }
        if (call.method == 'getPortableDataLocations') {
          return locations;
        }
        throw MissingPluginException(call.method);
      });
      await expectLater(android().zipRestoreFileLocations(), throwsStateError);
      expect(calls, isNot(contains('resolveZipRestoreFileLocations')));
    });

    for (final platform in [TargetPlatform.android, TargetPlatform.iOS]) {
      test('Selected folder and read-only grants preserve opaque URI for $platform', () async {
        final calls = <String>[];
        messenger.setMockMethodCallHandler(channel, (call) async {
          calls.add(call.method);
          if (call.method == 'getAccessibleScanRoots') {
            return [{'uri': rootUri}, {'uri': rootUri, 'name': 'duplicate'}, {'uri': ''}];
          }
          if (call.method == 'checkStorageAccess') {
            return {'status': 'revoked', 'message': 'Grant revoked'};
          }
          return {'uri': rootUri};
        });
        final storage = StorageLocationService.forTesting(platform);
        expect(await storage.selectedFolder(), {'uri': rootUri, 'name': 'Selected folder'});
        expect(await storage.chooseFolder(), {'uri': rootUri, 'name': 'Selected folder'});
        expect(await storage.accessibleStorageRoots(), [{'uri': rootUri, 'name': 'Granted folder'}]);
        expect(await storage.checkStorageAccess(), {'status': 'revoked', 'message': 'Grant revoked'});
        expect(calls, ['getSelectedFolder', 'chooseFolder', 'getAccessibleScanRoots', 'checkStorageAccess']);
      });

      test('Cancelled storage, backup and recovery folder pickers retain existing preferences on $platform', () async {
        final calls = <String>[];
        messenger.setMockMethodCallHandler(channel, (call) async {
          calls.add(call.method);
          return null;
        });
        final storage = StorageLocationService.forTesting(platform);
        expect(await storage.selectedFolder(), isNull);
        expect(await storage.chooseFolder(), isNull);
        expect(await storage.chooseBackupExportFolder(), isNull);
        expect(await storage.chooseBackupChainFolder(), isNull);
        expect(await storage.choosePdfRecoveryFolder(), isNull);
        expect(calls, ['getSelectedFolder', 'chooseFolder', 'chooseBackupExportFolder',
          'chooseBackupChainFolder', 'choosePdfRecoveryFolder']);
        expect(await storage.cachedPortableDataLocations(), isEmpty);
      });

      test('Selected export, backup chain and PDF recovery folders stay independent on $platform', () async {
        messenger.setMockMethodCallHandler(channel, (call) async => {'uri': 'content://fixture/${call.method}'});
        final storage = StorageLocationService.forTesting(platform);
        expect(await storage.chooseBackupExportFolder(), {
          'uri': 'content://fixture/chooseBackupExportFolder', 'name': 'Selected export folder',
        });
        expect(await storage.chooseBackupChainFolder(), {
          'uri': 'content://fixture/chooseBackupChainFolder', 'name': 'Selected backup series',
        });
        expect(await storage.choosePdfRecoveryFolder(), {
          'uri': 'content://fixture/choosePdfRecoveryFolder', 'name': 'Selected PDF folder',
        });
        expect(await storage.cachedPortableDataLocations(), isEmpty);
      });
    }

    test('Android recovery selection retains explicitly validated source paths without rewriting active configuration', () async {
      messenger.setMockMethodCallHandler(channel, (call) async {
        expect(call.method, 'chooseRecoveryFolder');
        return {'uri': rootUri, ...locations};
      });
      final storage = android();
      final chosen = await storage.chooseRecoveryFolder();
      expect(chosen?['uri'], rootUri);
      expect(chosen?['databaseUri'], locations['databaseUri']);
      expect(chosen?['libraryUri'], locations['libraryUri']);
      expect(await storage.cachedPortableDataLocations(), isEmpty);
    });

    test('iOS Phone browsing and recovery protection choose independent destinations and support disconnect', () async {
      final calls = <String>[];
      messenger.setMockMethodCallHandler(channel, (call) async {
        calls.add(call.method);
        if (call.method == 'clearIosRecoveryDestination') {
          return true;
        }
        return {'uri': 'content://fixture/${call.method}'};
      });
      final storage = ios();
      expect(await storage.choosePhoneFolder(), {'uri': 'content://fixture/choosePhoneFolder', 'name': 'Files'});
      expect(await storage.chooseIosRecoveryDestination(), {
        'uri': 'content://fixture/chooseIosRecoveryDestination', 'name': 'Files',
      });
      expect(await storage.iosRecoveryDestination(), {
        'uri': 'content://fixture/getIosRecoveryDestination', 'name': 'Files',
      });
      await storage.clearIosRecoveryDestination();
      expect(calls, ['choosePhoneFolder', 'chooseIosRecoveryDestination',
        'getIosRecoveryDestination', 'clearIosRecoveryDestination']);
    });

    test('iOS rejected or cancelled Files selections do not become authorized locations', () async {
      messenger.setMockMethodCallHandler(channel, (call) async => {'uri': 42});
      final storage = ios();
      expect(await storage.choosePhoneFolder(), isNull);
      expect(await storage.chooseIosRecoveryDestination(), isNull);
      expect(await storage.iosRecoveryDestination(), isNull);
    });

    test('Android local directory verification and copy normalize exact filesystem locators', () async {
      final calls = <MethodCall>[];
      messenger.setMockMethodCallHandler(channel, (call) async {
        calls.add(call);
        if (call.method == 'checkLocalGridDirectory') {
          return true;
        }
        return 'content://fixture/new';
      });
      final storage = android();
      await storage.verifyGridDirectory('file:///storage/Grid');
      expect(await storage.copyPdf(sourceUri: 'content://fixture/pdf',
          parentUri: '/storage/Grid', name: 'Policy.pdf'), 'content://fixture/new');
      expect(calls.first.arguments, {'uri': 'file:///storage/Grid'});
      expect(calls.last.arguments, {'sourceUri': 'content://fixture/pdf',
        'parentUri': 'file:///storage/Grid', 'name': 'Policy.pdf'});
    });

    test('Android refused local directory verification never silently succeeds', () async {
      messenger.setMockMethodCallHandler(channel, (call) async => false);
      await expectLater(android().verifyGridDirectory('file:///storage/Grid'), throwsStateError);
    });

    test('Phone Move passes the precise source time to the Android copy', () async {
      messenger.setMockMethodCallHandler(channel, (call) async {
        expect(call.method, 'copyPdf');
        expect(call.arguments, {
          'sourceUri': 'content://media/external_primary/file/12',
          'parentUri': 'file:///storage/emulated/0/ad',
          'name': 'Policy.pdf',
          'originalLastModifiedMillis': 1700000000123,
        });
        return 'file:///storage/emulated/0/ad/Policy.pdf';
      });
      await android().copyPdf(
        sourceUri: 'content://media/external_primary/file/12',
        parentUri: '/storage/emulated/0/ad',
        name: 'Policy.pdf',
        originalLastModifiedMillis: 1700000000123,
      );
    });

    for (final value in <int?>[null, -1, 0, 12345]) {
      test('Android source modification time must be positive: $value', () async {
        messenger.setMockMethodCallHandler(channel, (call) async {
          expect(call.method, 'phonePdfLastModifiedMillis');
          expect(call.arguments, {'uri': 'content://fixture/original'});
          return value;
        });
        expect(await android().phonePdfLastModifiedMillis('content://fixture/original'),
          value != null && value > 0 ? value : null);
      });
    }

    test('Android metadata-only or unsupported Grid addresses never launch chooser', () async {
      final calls = <String>[];
      messenger.setMockMethodCallHandler(channel, (call) async {
        calls.add(call.method);
        throw MissingPluginException(call.method);
      });
      final storage = android();
      await expectLater(storage.openPdf('missing://policy', gridPdf: true), throwsStateError);
      await expectLater(storage.openPdf('backup-pdf://policy', gridPdf: true), throwsStateError);
      expect(calls, isEmpty);
    });

    for (final accepted in [true, false]) {
      test('Android Grid chooser stages verified copy and cleans failed launch only: $accepted', () async {
        final dir = await Directory.systemTemp.createTemp('docsgrid_chooser_fixture_');
        addTearDown(() => dir.delete(recursive: true));
        messenger.setMockMethodCallHandler(paths, (call) async => dir.path);
        addTearDown(() => messenger.setMockMethodCallHandler(paths, null));
        final original = await File('${dir.path}/original.pdf').writeAsString('%PDF-1.4 original');
        final cache = await Directory('${dir.path}/docsgrid_grid_pdf').create();
        final expired = await File('${cache.path}/grid_old.pdf').writeAsString('expired');
        await expired.setLastModified(DateTime.now().subtract(const Duration(hours: 73)));
        final unrelated = await File('${cache.path}/unrelated.pdf').writeAsString('retain');
        await unrelated.setLastModified(DateTime.now().subtract(const Duration(hours: 100)));
        final calls = <MethodCall>[];
        String? staged;
        messenger.setMockMethodCallHandler(channel, (call) async {
          calls.add(call);
          final args = call.arguments as Map;
          if (call.method == 'copyPdfToPath') {
            expect(args['sourceUri'], original.uri.toString());
            staged = args['destinationPath'] as String;
            await original.copy(staged!);
            return true;
          }
          if (call.method == 'openPdf') {
            expect(args['gridPdf'], true);
            expect(args['uri'], File(staged!).uri.toString());
            expect(await File(staged!).readAsString(), '%PDF-1.4 original');
            return accepted;
          }
          throw MissingPluginException(call.method);
        });
        final opening = android().openPdf(original.path, gridPdf: true);
        if (accepted) {
          await opening;
        } else {
          await expectLater(opening, throwsStateError);
        }
        expect(calls.map((c) => c.method), ['copyPdfToPath', 'openPdf']);
        expect(await expired.exists(), isFalse);
        expect(await unrelated.readAsString(), 'retain');
        expect(await File(staged!).exists(), accepted);
        expect(await original.readAsString(), '%PDF-1.4 original');
      });
    }

    test('Android Grid chooser refuses failed staging and removes only partial cache copy', () async {
      final dir = await Directory.systemTemp.createTemp('docsgrid_chooser_failure_');
      addTearDown(() => dir.delete(recursive: true));
      messenger.setMockMethodCallHandler(paths, (call) async => dir.path);
      addTearDown(() => messenger.setMockMethodCallHandler(paths, null));
      final source = await File('${dir.path}/source.pdf').writeAsString('%PDF-1.4 source');
      final calls = <String>[];
      String? staged;
      messenger.setMockMethodCallHandler(channel, (call) async {
        calls.add(call.method);
        final args = call.arguments as Map;
        staged = args['destinationPath'] as String;
        await File(staged!).writeAsString('partial bytes');
        return false;
      });
      await expectLater(android().openPdf(source.path, gridPdf: true), throwsStateError);
      expect(calls, ['copyPdfToPath']);
      expect(await File(staged!).exists(), isFalse);
      expect(await source.readAsString(), '%PDF-1.4 source');
    });
  });

  test('native discovery hints force reconciliation without losing directory paths', () {
    final notice = StorageChangeNotice.fromPlatform({
      'paths': ['/storage/a.pdf'],
      'discoveryPaths': ['/storage/new'],
      'rediscoverNoMedia': true,
      'requiresFullRefresh': false,
    });
    expect(notice.paths, ['/storage/a.pdf']);
    expect(notice.discoveryPaths, ['/storage/new']);
    expect(notice.rediscoverNoMedia, isTrue);
    expect(notice.requiresFullRefresh, isTrue);
  });

}
