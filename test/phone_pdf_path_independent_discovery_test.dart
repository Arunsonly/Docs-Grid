import 'dart:convert';
import 'dart:io';

import 'package:docs_grid/core/storage/grid_storage_boundary.dart';
import 'package:docs_grid/features/documents/data/phone_whatsapp_pdf_discovery.dart';
import 'package:docs_grid/features/documents/data/phone_resource_policy.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  late Directory root;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    root = await Directory.systemTemp.createTemp('docsgrid_discovery_');
    root = Directory(await root.resolveSymbolicLinks());
  });

  tearDown(() async {
    await root.delete(recursive: true);
  });

  Future<File> pdf(String relative) async {
    final file = File('${root.path}/$relative');
    await file.parent.create(recursive: true);
    await file.writeAsString('%PDF-1.4\n');
    return file;
  }

  Future<List<Map<String, Object?>>> scan({
    List<Map<String, Object?>> indexed = const [],
    GridStorageBoundary? boundary,
  }) => PhoneWhatsAppPdfDiscovery.supplement(
    roots: [{'uri': root.uri.toString(), 'name': 'Internal'}],
    volumes: const {},
    indexed: indexed,
    boundary: boundary ?? GridStorageBoundary(),
  );

  test('pressure-limited scan discovers every PDF and reconciles a move', () async {
    final policy = PhoneResourcePolicy();
    addTearDown(policy.dispose);
    final files = <File>[];
    for (var i = 0; i < 100; i++) {
      files.add(await pdf('hidden/source/f$i.pdf'));
    }
    await File('${root.path}/hidden/.nomedia').writeAsString('');
    Future<PhonePdfDiscoverySnapshot> run() =>
        PhoneWhatsAppPdfDiscovery.scan(
          roots: [{'uri': root.uri.toString(), 'name': 'Internal'}],
          volumes: const {}, indexed: const [],
          boundary: GridStorageBoundary(), resources: policy,
        );
    final first = run();
    policy.didHaveMemoryPressure();
    final observed = await first;
    expect(observed.complete, isTrue);
    expect(observed.rows.map((row) => row['uri']),
        unorderedEquals(files.map((file) => file.uri.toString())));
    await Directory('${root.path}/hidden/destination').create();
    files[0] = await files[0].rename('${root.path}/hidden/destination/moved.pdf');
    final after = await run();
    expect(after.complete, isTrue);
    expect(after.rows.map((row) => row['uri']),
        unorderedEquals(files.map((file) => file.uri.toString())));
    expect(await files[0].readAsString(), '%PDF-1.4\n');
  });

  test('discovers actual nomedia descendants in arbitrary and hidden paths', () async {
    final a = await pdf('unknown/.hidden/deep/a.PDF');
    final b = await pdf('renamed-messenger/Private/b.pdf');
    await File('${root.path}/unknown/.nomedia').writeAsString('');
    await File('${root.path}/unknown/.hidden/deep/not-pdf.txt').writeAsString('text');
    expect((await scan()).map((row) => row['uri']),
        unorderedEquals([a.uri.toString(), b.uri.toString()]));
  });

  test('known Sent and Private nested folders remain discoverable', () async {
    final a = await pdf('WhatsApp/Media/WhatsApp Documents/Sent/a.pdf');
    final b = await pdf('WhatsApp/Media/WhatsApp Documents/Private/nested/b.pdf');
    await File('${root.path}/WhatsApp/Media/WhatsApp Documents/.nomedia').writeAsString('');
    expect((await scan()).map((row) => row['uri']),
        unorderedEquals([a.uri.toString(), b.uri.toString()]));
  });

  test('reconciliation detects creation, rename, modification and deletion', () async {
    final a = await pdf('arbitrary/a.pdf');
    expect((await scan()).single['uri'], a.uri.toString());
    final b = await a.rename('${root.path}/arbitrary/b.pdf');
    await b.writeAsString('%PDF-1.4\nchanged');
    final changed = (await scan()).single;
    expect(changed['uri'], b.uri.toString());
    expect(changed['sizeBytes'], await b.length());
    await b.delete();
    expect(await scan(), isEmpty);
  });

  test('delayed MediaStore registration does not duplicate the physical PDF', () async {
    await pdf('unknown/a.pdf');
    final direct = await scan();
    expect(direct, hasLength(1));
    final indexed = <String, Object?>{
      ...direct.single,
      'uri': 'content://media/external_primary/file/42',
      'whatsappDirect': false,
    };
    expect(await scan(indexed: [indexed]), isEmpty);
  });

  test('managed Grid subtree is excluded while sibling PDFs remain visible', () async {
    await pdf('managed/a.pdf');
    final b = await pdf('unmanaged/b.pdf');
    final boundary = GridStorageBoundary(
      activeRootUri: Directory('${root.path}/managed').uri.toString(),
    );
    expect((await scan(boundary: boundary)).map((row) => row['uri']),
        [b.uri.toString()]);
  });
  test('root-level PDFs use the same folder identity as MediaStore', () async {
    final a = await pdf('root.pdf');
    final rows = await scan();
    expect(rows.single['uri'], a.uri.toString());
    expect(rows.single['folderPath'], 'Internal');
    expect(await scan(indexed: [
      {'name': 'root.pdf', 'folderPath': 'Internal', 'isDirectory': false},
    ]), isEmpty);
  });

  test('large directory traversal does not truncate after 50000 entries', () async {
    final directory = Directory('${root.path}/large');
    await directory.create();
    for (var start = 0; start < 50001; start += 128) {
      await Future.wait([
        for (var i = start; i < start + 128 && i < 50001; i++)
          File('${directory.path}/entry_$i.txt').writeAsString('')
      ]);
    }
    final a = await pdf('large/last.pdf');
    expect((await scan()).map((row) => row['uri']), [a.uri.toString()]);
  }, timeout: const Timeout(Duration(minutes: 5)));

  test('does not traverse directory aliases outside the granted root', () async {
    if (Platform.isWindows) return;
    final outside = await Directory.systemTemp.createTemp('docsgrid_outside_');
    try {
      await File('${outside.path}/outside.pdf').writeAsString('%PDF-1.4');
      await Link('${root.path}/alias').create(outside.path);
      final a = await pdf('inside.pdf');
      expect((await scan()).map((row) => row['uri']), [a.uri.toString()]);
    } finally {
      await outside.delete(recursive: true);
    }
  }, skip: Platform.isWindows ? 'POSIX symlink fixture' : false);


  test('identical concurrent requests join one discovery pass', () async {
    await pdf('arbitrary/a.pdf');
    final boundary = GridStorageBoundary();
    Future<PhonePdfDiscoverySnapshot> request() =>
        PhoneWhatsAppPdfDiscovery.scan(
          roots: [{'uri': root.uri.toString(), 'name': 'Internal'}],
          volumes: const {}, indexed: const [], boundary: boundary,
        );
    final a = request();
    final b = request();
    expect(identical(a, b), isTrue);
    expect((await a).rows, hasLength(1));
    final next = request();
    expect(identical(a, next), isFalse);
    await next;
  });

  test('actual nomedia gets watcher priority without excluding fallback directories', () async {
    final low = await pdf('Private/z.pdf');
    final high = await pdf('arbitrary/a.pdf');
    await File('${high.parent.path}/.nomedia').writeAsString('');
    final snapshot = await PhoneWhatsAppPdfDiscovery.scan(
      roots: [{'uri': root.uri.toString(), 'name': 'Internal'}],
      volumes: const {}, indexed: const [], boundary: GridStorageBoundary(),
    );
    expect(snapshot.complete, isTrue);
    expect(snapshot.watchCoverageComplete, isTrue);
    expect(snapshot.rows.map((row) => row['uri']),
        unorderedEquals([high.uri.toString(), low.uri.toString()]));
    expect(snapshot.watchDirectories.first, high.parent.path);
    expect(snapshot.watchDirectories, containsAll([root.path, high.parent.path, low.parent.path]));
    expect(snapshot.watchDirectories.length,
        lessThanOrEqualTo(PhoneWhatsAppPdfDiscovery.maxWatchDirectories));
  });

  test('missing granted root marks the pass incomplete', () async {
    final snapshot = await PhoneWhatsAppPdfDiscovery.scan(
      roots: [{'uri': Directory('${root.path}/missing').uri.toString()}],
      volumes: const {}, indexed: const [], boundary: GridStorageBoundary(),
    );
    expect(snapshot.complete, isFalse);
    expect(snapshot.rows, isEmpty);
  });

  test('different index sets never share a discovery pass', () async {
    await pdf('a.pdf');
    final boundary = GridStorageBoundary();
    Future<PhonePdfDiscoverySnapshot> request(List<Map<String, Object?>> rows) =>
        PhoneWhatsAppPdfDiscovery.scan(
          roots: [{'uri': root.uri.toString(), 'name': 'Internal'}],
          volumes: const {}, indexed: rows, boundary: boundary,
        );
    final a = request([]);
    final b = request([{'name': 'a.pdf', 'folderPath': 'Internal'}]);
    expect(identical(a, b), isFalse);
    expect((await a).rows, hasLength(1));
    expect((await b).rows, isEmpty);
  });

  test('watcher budget does not truncate PDF discovery', () async {
    for (var i = 0; i < 140; i++) {
      await pdf('folder_$i/a.pdf');
    }
    final snapshot = await PhoneWhatsAppPdfDiscovery.scan(
      roots: [{'uri': root.uri.toString(), 'name': 'Internal'}],
      volumes: const {}, indexed: const [], boundary: GridStorageBoundary(),
    );
    expect(snapshot.complete, isTrue);
    expect(snapshot.rows, hasLength(140));
    expect(snapshot.watchDirectories, hasLength(128));
    expect(snapshot.watchCoverageComplete, isFalse);
  });

  test('partial scan retains missing direct rows without duplicating verified aliases', () {
    final previous = <Map<String, Object?>>[
      {'name': 'old.pdf', 'folderPath': 'Internal/Private',
        'uri': 'file:///root/Private/old.pdf', 'whatsappDirect': true},
      {'name': 'indexed.pdf', 'folderPath': 'Internal/Private',
        'uri': 'file:///root/Private/indexed.pdf', 'whatsappDirect': true},
    ];
    final fresh = <Map<String, Object?>>[
      {'name': 'indexed.pdf', 'folderPath': 'Internal/Private',
        'uri': 'content://media/external_primary/file/1'},
    ];
    final merged = PhoneWhatsAppPdfDiscovery.retainUnverifiedDirectRows(
      fresh: fresh, previous: previous, boundary: GridStorageBoundary(),
    );
    expect(merged, hasLength(2));
    expect(merged.first, fresh.first);
    expect(merged.last['name'], 'old.pdf');
    expect(merged.last['isUnverified'], isTrue);
    expect(previous.first.containsKey('isUnverified'), isFalse);
  });

  test('overlapping granted roots retain a single physical PDF and correct volume', () async {
    final internal = await pdf('ordinary/a.pdf');
    final removable = await pdf('sd/ordinary/a.pdf');
    final sd = Directory('${root.path}/sd');
    final snapshot = await PhoneWhatsAppPdfDiscovery.scan(
      roots: [
        {'uri': root.uri.toString(), 'name': 'Internal'},
        {'uri': sd.uri.toString(), 'name': 'Removable'},
        {'uri': sd.uri.toString(), 'name': 'Duplicate grant'},
      ],
      volumes: {'sd': {'label': 'Removable'}},
      indexed: const [], boundary: GridStorageBoundary(),
    );
    expect(snapshot.complete, isTrue);
    expect(snapshot.rows.map((r) => r['uri']),
        unorderedEquals([internal.uri.toString(), removable.uri.toString()]));
    final row = snapshot.rows.singleWhere((r) => r['uri'] == removable.uri.toString());
    expect(row['volumeName'], 'sd');
    expect(row['folderPath'], 'Removable/ordinary');
  });
  test('healthy MediaStore reads PDFs only under actual nomedia markers', () async {
    final regular = await pdf('normal/a.pdf');
    final excluded = await pdf('random/deep/b.pdf');
    await File('${root.path}/random/.nomedia').writeAsString('');
    await File('${root.path}/normal/.nomedia.txt').writeAsString('');
    final snapshot = await PhoneWhatsAppPdfDiscovery.scanSelective(
      roots: [{'uri': root.uri.toString(), 'name': 'Internal'}],
      volumes: const {}, indexed: const [], boundary: GridStorageBoundary(),
    );
    expect(snapshot.rows.map((row) => row['uri']), [excluded.uri.toString()]);
    expect(snapshot.noMediaRoots, ['${root.path}/random']);
    expect(snapshot.watchDirectories, contains(regular.parent.path));
    expect(snapshot.watchDirectories.first, excluded.parent.path);
  });

  test('cold discovery revalidates a persisted empty registry after offline creation', () async {
    final boundary = GridStorageBoundary();
    final roots = [{'uri': root.uri.toString(), 'name': 'Internal'}];
    final scope = jsonEncode([boundary.signature,
      for (final entry in roots) [entry['uri'], entry['name']]]);
    // Represents the previous process's successful empty-storage scan.
    SharedPreferences.setMockInitialValues({
      'docsgrid_nomedia_registry_v1': jsonEncode({
        'scope': scope, 'roots': <String>[], 'watches': <String>[],
        'complete': true,
      }),
    });
    // A new folder arrives while the app is stopped, so no live hint exists.
    final added = await pdf('offline/Sent/Private/deep/new.pdf');
    await File('${root.path}/offline/.nomedia').writeAsString('');
    final snapshot = await PhoneWhatsAppPdfDiscovery.scanSelective(
      roots: roots, volumes: const {}, indexed: const [], boundary: boundary,
    );
    expect(snapshot.complete, isTrue);
    expect(snapshot.rows.map((row) => row['uri']), [added.uri.toString()]);
    expect(snapshot.noMediaRoots, ['${root.path}/offline']);
  });

  test('known registry avoids whole-tree search until an explicit hint', () async {
    final boundary = GridStorageBoundary();
    Future<PhonePdfDiscoverySnapshot> request() =>
        PhoneWhatsAppPdfDiscovery.scanSelective(
          roots: [{'uri': root.uri.toString(), 'name': 'Internal'}],
          volumes: const {}, indexed: const [], boundary: boundary,
        );
    final first = await pdf('existing/a.pdf');
    await File('${first.parent.path}/.nomedia').writeAsString('');
    expect((await request()).rows.single['uri'], first.uri.toString());
    final added = await pdf('new_folder/deep/b.pdf');
    await File('${root.path}/new_folder/.nomedia').writeAsString('');
    expect((await request()).rows.single['uri'], first.uri.toString());
    PhoneWhatsAppPdfDiscovery.noteDiscoveryHints(
        directories: ['${root.path}/new_folder']);
    expect((await request()).rows.map((row) => row['uri']),
        unorderedEquals([first.uri.toString(), added.uri.toString()]));
    final next = await pdf('installation/c.pdf');
    await File('${next.parent.path}/.nomedia').writeAsString('');
    PhoneWhatsAppPdfDiscovery.noteDiscoveryHints(rediscover: true);
    expect((await request()).rows.map((row) => row['uri']),
        unorderedEquals([first.uri.toString(), added.uri.toString(), next.uri.toString()]));
  });

  test('precise normal PDF event survives an unscoped index refresh', () async {
    final boundary = GridStorageBoundary();
    Future<PhonePdfDiscoverySnapshot> request({
      List<Map<String, Object?>> indexed = const [],
    }) => PhoneWhatsAppPdfDiscovery.scanSelective(
      roots: [{'uri': root.uri.toString(), 'name': 'Internal'}],
      volumes: const {}, indexed: indexed, boundary: boundary,
    );
    await pdf('ordinary/unobserved.pdf');
    expect((await request()).rows, isEmpty);
    final observed = await pdf('ordinary/observed.pdf');
    PhoneWhatsAppPdfDiscovery.noteDiscoveryHints(pdfPaths: [observed.path]);
    final snapshot = await request();
    expect(snapshot.rows.single['uri'], observed.uri.toString());
    expect(snapshot.rows.single['sizeBytes'], await observed.length());
    expect((await request(indexed: [{
      ...snapshot.rows.single, 'uri': 'content://media/external_primary/file/42',
      'whatsappDirect': false,
    }])).rows, isEmpty);
    await observed.delete();
    expect((await request()).rows, isEmpty);
  });

}
