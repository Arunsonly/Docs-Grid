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
}
