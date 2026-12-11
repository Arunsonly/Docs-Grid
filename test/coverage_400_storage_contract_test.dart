import 'package:docs_grid/core/storage/storage_location_service.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final service = StorageLocationService.instance;
  const channel = MethodChannel('docsgrid/storage');
  final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  tearDown(() => messenger.setMockMethodCallHandler(channel, null));
  test('Restore destination: permission denied', () {
    expect(() => StorageLocationService.validateZipRestoreFileLocations(configured: <String,String>{'documentsUri':'file:///storage/Documents','libraryUri':'file:///storage/Folders'}, allFilesAccess: false), throwsStateError);
  });

  test('Restore destination: missing documents', () {
    expect(() => StorageLocationService.validateZipRestoreFileLocations(configured: <String,String>{'libraryUri':'file:///storage/Folders'}, allFilesAccess: true), throwsStateError);
  });

  test('Restore destination: missing library', () {
    expect(() => StorageLocationService.validateZipRestoreFileLocations(configured: <String,String>{'documentsUri':'file:///storage/Documents'}, allFilesAccess: true), throwsStateError);
  });

  test('Restore destination: empty documents', () {
    expect(() => StorageLocationService.validateZipRestoreFileLocations(configured: <String,String>{'documentsUri':'','libraryUri':'file:///storage/Folders'}, allFilesAccess: true), throwsStateError);
  });

  test('Restore destination: same directory', () {
    expect(() => StorageLocationService.validateZipRestoreFileLocations(configured: <String,String>{'documentsUri':'file:///storage/Documents','libraryUri':'file:///storage/Documents'}, allFilesAccess: true), throwsStateError);
  });

  test('Restore destination: unmapped provider', () {
    expect(() => StorageLocationService.validateZipRestoreFileLocations(configured: <String,String>{'documentsUri':'content://docs','libraryUri':'file:///storage/Folders'}, allFilesAccess: true), throwsStateError);
  });

  test('Restore destination: root directory', () {
    expect(() => StorageLocationService.validateZipRestoreFileLocations(configured: <String,String>{'documentsUri':'file:///','libraryUri':'file:///storage/Folders'}, allFilesAccess: true), throwsStateError);
  });

  test('Restore destination: remote file host', () {
    expect(() => StorageLocationService.validateZipRestoreFileLocations(configured: <String,String>{'documentsUri':'file://remote/storage/Documents','libraryUri':'file:///storage/Folders'}, allFilesAccess: true), throwsStateError);
  });

  test('Restore destination: fragment URI', () {
    expect(() => StorageLocationService.validateZipRestoreFileLocations(configured: <String,String>{'documentsUri':'file:///storage/Documents#fragment','libraryUri':'file:///storage/Folders'}, allFilesAccess: true), throwsStateError);
  });

  test('Restore destination: query URI', () {
    expect(() => StorageLocationService.validateZipRestoreFileLocations(configured: <String,String>{'documentsUri':'file:///storage/Documents?x=1','libraryUri':'file:///storage/Folders'}, allFilesAccess: true), throwsStateError);
  });

  test('Restore destination: local valid', () {
    expect(StorageLocationService.validateZipRestoreFileLocations(configured: <String,String>{'documentsUri':'file:///storage/Documents','libraryUri':'file:///storage/Folders'}, allFilesAccess: true), <String,String>{'documentsUri':'file:///storage/Documents','libraryUri':'file:///storage/Folders'});
  });

  test('Restore destination: authorized provider equivalent', () {
    expect(StorageLocationService.validateZipRestoreFileLocations(configured: <String,String>{'documentsUri':'content://docs','libraryUri':'content://folders'}, allFilesAccess: true, localEquivalent: <String,String>{'documentsUri':'file:///storage/Documents','libraryUri':'file:///storage/Folders'}), <String,String>{'documentsUri':'file:///storage/Documents','libraryUri':'file:///storage/Folders'});
  });

  test('Recovery grant: cancelled', () {
    expect(StorageLocationService.normalizeRecoverySource(null), isNull);
  });

  test('Recovery grant: invalid root type', () {
    expect(StorageLocationService.normalizeRecoverySource(<String,dynamic>{'uri':4}), isNull);
  });

  test('Recovery grant: unsafe scheme', () {
    expect(StorageLocationService.normalizeRecoverySource(<String,dynamic>{'uri':'https://outside','databaseUri':'content://provider/db','documentsUri':'content://provider/docs','libraryUri':'content://provider/library'}), isNull);
  });

  test('Recovery grant: missing database', () {
    expect(() => StorageLocationService.normalizeRecoverySource(<String,dynamic>{'uri':'content://provider/tree/root','documentsUri':'content://provider/docs','libraryUri':'content://provider/library'}), throwsStateError);
  });

  test('Recovery grant: missing documents', () {
    expect(() => StorageLocationService.normalizeRecoverySource(<String,dynamic>{'uri':'content://provider/tree/root','databaseUri':'content://provider/db','libraryUri':'content://provider/library'}), throwsStateError);
  });

  test('Recovery grant: missing library', () {
    expect(() => StorageLocationService.normalizeRecoverySource(<String,dynamic>{'uri':'content://provider/tree/root','databaseUri':'content://provider/db','documentsUri':'content://provider/docs'}), throwsStateError);
  });

  test('Recovery grant: invalid database URI', () {
    expect(() => StorageLocationService.normalizeRecoverySource(<String,dynamic>{'uri':'content://provider/tree/root','databaseUri':'https://outside','documentsUri':'content://provider/docs','libraryUri':'content://provider/library'}), throwsStateError);
  });

  test('Recovery grant: invalid documents URI', () {
    expect(() => StorageLocationService.normalizeRecoverySource(<String,dynamic>{'uri':'content://provider/tree/root','databaseUri':'content://provider/db','documentsUri':'/untrusted','libraryUri':'content://provider/library'}), throwsStateError);
  });

  test('Recovery grant: invalid library URI', () {
    expect(() => StorageLocationService.normalizeRecoverySource(<String,dynamic>{'uri':'content://provider/tree/root','databaseUri':'content://provider/db','documentsUri':'content://provider/docs','libraryUri':'ftp://outside'}), throwsStateError);
  });

  test('Recovery grant: valid opaque grant', () {
    expect(StorageLocationService.normalizeRecoverySource(<String,dynamic>{'uri':'content://provider/tree/root','databaseUri':'content://provider/db','documentsUri':'content://provider/docs','libraryUri':'content://provider/library'}), <String,String>{'uri':'content://provider/tree/root','databaseUri':'content://provider/db','documentsUri':'content://provider/docs','libraryUri':'content://provider/library','name':'DocsGrid'});
  });

  test('sha256Pdf: success preserves exact provider identity', () async {
    var calls = 0;
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls++;
      expect(call.method, 'sha256Pdf');
      expect(call.arguments, {'uri':'content://fixture/pdf'});
      return 'verified-hash';
    });
    expect(await service.sha256Pdf('content://fixture/pdf'), 'verified-hash');
    expect(calls, 1);
  });

  test('sha256Pdf: missing preserves exact provider identity', () async {
    var calls = 0;
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls++;
      expect(call.method, 'sha256Pdf');
      expect(call.arguments, {'uri':'content://fixture/pdf'});
      return null;
    });
    await expectLater(service.sha256Pdf('content://fixture/pdf'), throwsStateError);
    expect(calls, 1);
  });

  test('sha256Pdf: denied preserves exact provider identity', () async {
    var calls = 0;
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls++;
      expect(call.method, 'sha256Pdf');
      expect(call.arguments, {'uri':'content://fixture/pdf'});
      throw PlatformException(code: 'PERMISSION_DENIED');
    });
    await expectLater(service.sha256Pdf('content://fixture/pdf'), throwsA(isA<PlatformException>().having((e) => e.code, 'code', 'PERMISSION_DENIED')));
    expect(calls, 1);
  });

  test('readPdf: success preserves exact provider identity', () async {
    var calls = 0;
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls++;
      expect(call.method, 'readPdf');
      expect(call.arguments, {'uri':'content://fixture/pdf'});
      return Uint8List.fromList([37,80,68,70]);
    });
    expect(await service.readPdf('content://fixture/pdf'), Uint8List.fromList([37,80,68,70]));
    expect(calls, 1);
  });

  test('readPdf: missing preserves exact provider identity', () async {
    var calls = 0;
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls++;
      expect(call.method, 'readPdf');
      expect(call.arguments, {'uri':'content://fixture/pdf'});
      return null;
    });
    await expectLater(service.readPdf('content://fixture/pdf'), throwsStateError);
    expect(calls, 1);
  });

  test('readPdf: denied preserves exact provider identity', () async {
    var calls = 0;
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls++;
      expect(call.method, 'readPdf');
      expect(call.arguments, {'uri':'content://fixture/pdf'});
      throw PlatformException(code: 'PERMISSION_DENIED');
    });
    await expectLater(service.readPdf('content://fixture/pdf'), throwsA(isA<PlatformException>().having((e) => e.code, 'code', 'PERMISSION_DENIED')));
    expect(calls, 1);
  });

  test('readTextFile: success preserves exact provider identity', () async {
    var calls = 0;
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls++;
      expect(call.method, 'readTextFile');
      expect(call.arguments, {'uri':'content://fixture/meta'});
      return '{"version":1}';
    });
    expect(await service.readTextFile('content://fixture/meta'), '{"version":1}');
    expect(calls, 1);
  });

  test('readTextFile: missing preserves exact provider identity', () async {
    var calls = 0;
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls++;
      expect(call.method, 'readTextFile');
      expect(call.arguments, {'uri':'content://fixture/meta'});
      return null;
    });
    await expectLater(service.readTextFile('content://fixture/meta'), throwsStateError);
    expect(calls, 1);
  });

  test('readTextFile: denied preserves exact provider identity', () async {
    var calls = 0;
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls++;
      expect(call.method, 'readTextFile');
      expect(call.arguments, {'uri':'content://fixture/meta'});
      throw PlatformException(code: 'PERMISSION_DENIED');
    });
    await expectLater(service.readTextFile('content://fixture/meta'), throwsA(isA<PlatformException>().having((e) => e.code, 'code', 'PERMISSION_DENIED')));
    expect(calls, 1);
  });

  test('writeTextFile: success preserves exact provider identity', () async {
    var calls = 0;
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls++;
      expect(call.method, 'writeTextFile');
      expect(call.arguments, {'parentUri':'content://fixture/root','name':'meta.json','contents':'{}'});
      return 'content://fixture/meta';
    });
    expect(await service.writeTextFile(parentUri: 'content://fixture/root', name: 'meta.json', contents: '{}'), 'content://fixture/meta');
    expect(calls, 1);
  });

  test('writeTextFile: missing preserves exact provider identity', () async {
    var calls = 0;
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls++;
      expect(call.method, 'writeTextFile');
      expect(call.arguments, {'parentUri':'content://fixture/root','name':'meta.json','contents':'{}'});
      return null;
    });
    await expectLater(service.writeTextFile(parentUri: 'content://fixture/root', name: 'meta.json', contents: '{}'), throwsStateError);
    expect(calls, 1);
  });

  test('writeTextFile: denied preserves exact provider identity', () async {
    var calls = 0;
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls++;
      expect(call.method, 'writeTextFile');
      expect(call.arguments, {'parentUri':'content://fixture/root','name':'meta.json','contents':'{}'});
      throw PlatformException(code: 'PERMISSION_DENIED');
    });
    await expectLater(service.writeTextFile(parentUri: 'content://fixture/root', name: 'meta.json', contents: '{}'), throwsA(isA<PlatformException>().having((e) => e.code, 'code', 'PERMISSION_DENIED')));
    expect(calls, 1);
  });

  test('copyPdf: success preserves exact provider identity', () async {
    var calls = 0;
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls++;
      expect(call.method, 'copyPdf');
      expect(call.arguments, {'sourceUri':'content://fixture/pdf','parentUri':'content://fixture/root','name':'Copy.pdf'});
      return 'content://fixture/copy';
    });
    expect(await service.copyPdf(sourceUri: 'content://fixture/pdf', parentUri: 'content://fixture/root', name: 'Copy.pdf'), 'content://fixture/copy');
    expect(calls, 1);
  });

  test('copyPdf: missing preserves exact provider identity', () async {
    var calls = 0;
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls++;
      expect(call.method, 'copyPdf');
      expect(call.arguments, {'sourceUri':'content://fixture/pdf','parentUri':'content://fixture/root','name':'Copy.pdf'});
      return null;
    });
    await expectLater(service.copyPdf(sourceUri: 'content://fixture/pdf', parentUri: 'content://fixture/root', name: 'Copy.pdf'), throwsStateError);
    expect(calls, 1);
  });

  test('copyPdf: denied preserves exact provider identity', () async {
    var calls = 0;
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls++;
      expect(call.method, 'copyPdf');
      expect(call.arguments, {'sourceUri':'content://fixture/pdf','parentUri':'content://fixture/root','name':'Copy.pdf'});
      throw PlatformException(code: 'PERMISSION_DENIED');
    });
    await expectLater(service.copyPdf(sourceUri: 'content://fixture/pdf', parentUri: 'content://fixture/root', name: 'Copy.pdf'), throwsA(isA<PlatformException>().having((e) => e.code, 'code', 'PERMISSION_DENIED')));
    expect(calls, 1);
  });

  test('samePhysicalPdf: success preserves exact provider identity', () async {
    var calls = 0;
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls++;
      expect(call.method, 'samePhysicalPdf');
      expect(call.arguments, {'sourceUri':'content://fixture/pdf','otherUri':'content://fixture/copy'});
      return false;
    });
    expect(await service.samePhysicalPdf(sourceUri: 'content://fixture/pdf', otherUri: 'content://fixture/copy'), false);
    expect(calls, 1);
  });

  test('samePhysicalPdf: missing preserves exact provider identity', () async {
    var calls = 0;
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls++;
      expect(call.method, 'samePhysicalPdf');
      expect(call.arguments, {'sourceUri':'content://fixture/pdf','otherUri':'content://fixture/copy'});
      return null;
    });
    await expectLater(service.samePhysicalPdf(sourceUri: 'content://fixture/pdf', otherUri: 'content://fixture/copy'), throwsStateError);
    expect(calls, 1);
  });

  test('samePhysicalPdf: denied preserves exact provider identity', () async {
    var calls = 0;
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls++;
      expect(call.method, 'samePhysicalPdf');
      expect(call.arguments, {'sourceUri':'content://fixture/pdf','otherUri':'content://fixture/copy'});
      throw PlatformException(code: 'PERMISSION_DENIED');
    });
    await expectLater(service.samePhysicalPdf(sourceUri: 'content://fixture/pdf', otherUri: 'content://fixture/copy'), throwsA(isA<PlatformException>().having((e) => e.code, 'code', 'PERMISSION_DENIED')));
    expect(calls, 1);
  });
}
