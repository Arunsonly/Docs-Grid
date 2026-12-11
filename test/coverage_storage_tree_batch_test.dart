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


  final tree = <String, List<Map<String, Object?>>>{};
  Map<String, Object?> dir(String name, String uri) =>
      {'name': name, 'uri': uri, 'isDirectory': true};
  Map<String, Object?> pdf(String name, String uri, {int size = 100, bool known = true}) =>
      {'name': name, 'uri': uri, 'isDirectory': false, 'sizeBytes': size, 'sizeKnown': known};
  void installTree() {
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call);
      final uri = (call.arguments as Map)['uri'];
      final children = tree[uri];
      if (children == null) throw PlatformException(code: 'DENIED');
      return children;
    });
  }
  test('Tree keeps empty directories only when requested', () async {
    tree.clear();
    tree[root] = [dir('Empty', copied), pdf('Root.pdf', original)];
    tree[copied] = [];
    installTree();
    final normal = await storage.listStorageTreeRecursively(root);
    final all = await storage.listStorageTreeRecursively(root, includeEmptyFolders: true);
    expect(normal.map((e) => e['name']), ['Root.pdf']);
    expect(all.map((e) => e['name']), ['Empty', 'Root.pdf']);
    expect(all.first['pdfCount'], 0);
  });

  test('Tree counts only directly contained PDFs and aggregates their bytes', () async {
    tree.clear();
    tree[root] = [dir('Parent', copied)];
    tree[copied] = [dir('Child', '$copied/child'), pdf('A.pdf', original, size: 12), pdf('B.PDF', '$original/2', size: 8)];
    tree['$copied/child'] = [pdf('C.pdf', '$original/3', size: 50)];
    installTree();
    final result = await storage.listStorageTreeRecursively(root);
    final parent = result.singleWhere((e) => e['path'] == 'Parent');
    final child = result.singleWhere((e) => e['path'] == 'Parent/Child');
    expect(parent['pdfCount'], 2);
    expect(parent['sizeBytes'], 20);
    expect(child['pdfCount'], 1);
    expect(child['sizeBytes'], 50);
  });

  test('Unknown provider size is displayed as incomplete rather than authoritative zero', () async {
    tree.clear();
    tree[root] = [dir('Folder', copied)];
    tree[copied] = [pdf('Unknown.pdf', original, size: -1, known: false), pdf('Known.pdf', '$original/2', size: 9)];
    installTree();
    final result = await storage.listStorageTreeRecursively(root);
    final summary = result.singleWhere((e) => e['path'] == 'Folder');
    expect(summary['sizeBytes'], 9);
    expect(summary['unknownSizeCount'], 1);
    expect(summary['isSizeIncomplete'], isTrue);
    expect(result.singleWhere((e) => e['name'] == 'Unknown.pdf')['sizeBytes'], 0);
  });

  test('A denied child folder is reported without discarding readable siblings', () async {
    tree.clear();
    tree[root] = [dir('Denied', copied), pdf('Readable.pdf', original)];
    installTree();
    final result = await storage.listStorageTreeRecursively(root);
    expect(result.singleWhere((e) => e['name'] == 'Denied')['isInaccessible'], isTrue);
    expect(result.singleWhere((e) => e['isInaccessibleSummary'] == true)['inaccessibleCount'], 1);
    expect(result.singleWhere((e) => e['name'] == 'Readable.pdf')['uri'], original);
  });

  test('Denied root fails closed rather than reporting an empty library', () async {
    tree.clear();
    installTree();
    await expectLater(storage.listStorageTreeRecursively(root), throwsA(isA<PlatformException>()));
    expect(calls.single.arguments, {'uri': root});
  });

  test('Root label keeps direct counts distinct from nested folders', () async {
    tree.clear();
    tree[root] = [dir('Child', copied), pdf('Top.pdf', original, size: 5, known: false)];
    tree[copied] = [pdf('Nested.pdf', '$original/2', size: 90)];
    installTree();
    final result = await storage.listStorageTreeRecursively(root, rootLabel: 'Internal');
    final summary = result.singleWhere((e) => e['path'] == 'Internal');
    expect(summary['pdfCount'], 1);
    expect(summary['sizeBytes'], 5);
    expect(summary['unknownSizeCount'], 1);
    expect(result.singleWhere((e) => e['name'] == 'Nested.pdf')['folderPath'], 'Internal/Child');
  });

  test('Tree excludes system trash and avoids revisiting cyclic provider directories', () async {
    tree.clear();
    tree[root] = [dir('.Trash', '$root/trash'), dir('Loop', root), pdf('Keep.pdf', original)];
    installTree();
    final result = await storage.listStorageTreeRecursively(root);
    expect(result.map((e) => e['name']), ['Keep.pdf']);
    expect(calls, hasLength(1));
  });

  test('Tree entry cap rejects partial results', () async {
    tree.clear();
    tree[root] = [pdf('A.pdf', original), pdf('B.pdf', copied)];
    installTree();
    await expectLater(storage.listStorageTreeRecursively(root, maxEntries: 1), throwsStateError);
    expect(calls, hasLength(1));
  });

  test('Tree depth cap blocks overdeep traversal before reading next folder', () async {
    tree.clear();
    tree[root] = [dir('Child', copied)];
    tree[copied] = [pdf('Nested.pdf', original)];
    installTree();
    await expectLater(storage.listStorageTreeRecursively(root, maxDepth: 0), throwsStateError);
    expect(calls, hasLength(1));
  });

  test('Directory verification propagates revoked provider access', () async {
    tree.clear();
    installTree();
    await expectLater(storage.verifyGridDirectory(root), throwsA(isA<PlatformException>()));
    tree[root] = [];
    await storage.verifyGridDirectory(root);
    expect(calls.map((c) => c.method), ['listDirectory', 'listDirectory']);
  });
}
