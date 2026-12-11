import 'dart:io';

import 'package:docs_grid/core/storage/grid_storage_boundary.dart';
import 'package:docs_grid/features/documents/data/phone_whatsapp_pdf_discovery.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  late Directory root;

  setUp(() async {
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
}
