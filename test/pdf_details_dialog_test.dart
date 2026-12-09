import 'dart:io';

import 'package:docs_grid/features/documents/presentation/pdf_details_dialog.dart';
import 'package:docs_grid/features/documents/data/document_repository.dart';
import 'package:docs_grid/features/documents/data/quick_access_repository.dart';
import 'package:docs_grid/features/folders/domain/folder.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

class _FolderPaths extends QuickAccessRepository {
  _FolderPaths({this.fail = false});
  final bool fail;
  final requestedIds = <String>[];

  @override
  Future<List<Folder>> folderPath(String id) async {
    requestedIds.add(id);
    if (fail) throw StateError('Missing folder');
    return [
      Folder(id: 'insurance', name: 'Insurance',
        createdAt: DateTime(2026), updatedAt: DateTime(2026)),
      Folder(id: 'literature', parentId: 'insurance', name: 'Literature',
        createdAt: DateTime(2026), updatedAt: DateTime(2026)),
    ];
  }
}

void main(){
  late Directory fixture;
  late FileStat missingStat;
  late FileStat existingStat;
  setUp(() {
    fixture = Directory.systemTemp.createTempSync('docsgrid_details_');
    missingStat = File('${fixture.path}/missing.pdf').statSync();
    final file = File('${fixture.path}/actual.pdf')
      ..writeAsBytesSync(List<int>.filled(2048, 0))
      ..setLastModifiedSync(DateTime(2026, 11, 25, 9));
    existingStat = file.statSync();
  });
  tearDown(() => fixture.deleteSync(recursive: true));

  test('full name, physical path and unavailable values',(){
    expect(PdfDetailsDialog.fullName('Policy.pdf'),'Policy.pdf');
    expect(PdfDetailsDialog.fullName('Policy'),'Policy.pdf');
    expect(PdfDetailsDialog.location('file:///storage/Policy%20A.pdf',null,'Policy A'),'/storage/Policy A.pdf');
    expect(PdfDetailsDialog.location('content://pdf','Internal/Download','Policy.pdf'),'Internal/Download/Policy.pdf');
    expect(PdfDetailsDialog.sizeLabel(null),'Unavailable');
    expect(PdfDetailsDialog.location('content://pdf',null,'Policy.pdf'),'Unavailable');
  });
  Future<void> openGridDetails(WidgetTester tester, _FolderPaths folders,
      String? folderId, String storagePath,
      {Future<FileStat> Function(String path)? statFile}) async {
    final doc = DocumentRecord(
      id: 'policy', name: 'Policy.pdf', storagePath: storagePath,
      sizeBytes: 1024, createdAt: DateTime(2026, 11, 24),
      updatedAt: DateTime(2026, 11, 24, 8), isFavorite: false,
      folderId: folderId, categoryName: 'Urgent', tagNames: ['Urgent'],
    );
    await tester.pumpWidget(MaterialApp(home: Scaffold(body: Builder(
      builder: (ctx) => TextButton(
        onPressed: () => PdfDetailsDialog.showGrid(ctx, doc, folderPaths: folders,
          statFile: statFile ?? ((_) async => missingStat)),
        child: const Text('Open details'),
      ),
    ))));
    await tester.tap(find.text('Open details'));
    await tester.pumpAndSettle();
    expect(find.text('Details'), findsOneWidget);
  }

  testWidgets('Grid Details uses logical folder names instead of device path or tag',
      (tester) async {
    final folders = _FolderPaths();
    const physicalPath = '/storage/emulated/0/DocsGrid/My Files/Folders/Insurance/Literature/Policy.pdf';
    final statPaths = <String>[];
    await openGridDetails(tester, folders, 'literature', physicalPath,
      statFile: (path) async { statPaths.add(path); return missingStat; });
    expect(statPaths, [physicalPath]);
    expect(folders.requestedIds, ['literature']);
    expect(find.text('Grid Storage'), findsOneWidget);
    expect(find.text('Grid / Insurance / Literature'), findsOneWidget);
    expect(find.text('Policy.pdf'), findsOneWidget);
    expect(find.textContaining('1.0 KB'), findsOneWidget);
    expect(find.text('Last updated'), findsOneWidget);
    expect(find.textContaining('/storage/emulated'), findsNothing);
    expect(find.textContaining('Urgent'), findsNothing);
  });

  testWidgets('Grid root has Grid path and never resolves a folder or shows provider URI',
      (tester) async {
    final folders = _FolderPaths();
    final statPaths = <String>[];
    await openGridDetails(tester, folders, null, 'content://provider/policy',
      statFile: (path) async { statPaths.add(path); return missingStat; });
    expect(statPaths, isEmpty);
    expect(folders.requestedIds, isEmpty);
    expect(find.text('Grid'), findsOneWidget);
    expect(find.textContaining('content://'), findsNothing);
  });

  testWidgets('Unavailable Grid hierarchy keeps other details and never leaks storage URI',
      (tester) async {
    final folders = _FolderPaths(fail: true);
    final statPaths = <String>[];
    await openGridDetails(tester, folders, 'missing', 'file:///storage/private/Policy.pdf',
      statFile: (path) async { statPaths.add(path); throw FileSystemException('Access denied'); });
    expect(statPaths, ['/storage/private/Policy.pdf']);
    expect(folders.requestedIds, ['missing']);
    expect(find.text('Unavailable'), findsOneWidget);
    expect(find.text('Policy.pdf'), findsOneWidget);
    expect(find.textContaining('/storage/private'), findsNothing);
  });

  testWidgets('Phone Details preserves absolute device path even when folder metadata exists',
      (tester) async {
    final statPaths = <String>[];
    await tester.pumpWidget(MaterialApp(home: Scaffold(body: Builder(
      builder: (ctx) => TextButton(onPressed: () => PdfDetailsDialog.showPhone(ctx, {
        'name': 'Policy.pdf', 'uri': '/storage/emulated/0/Download/Policy.pdf',
        'sizeBytes': 1024, 'lastModified': '2026-11-24T08:00:00',
        'folderPath': 'Internal/Download',
      }, statFile: (path) async { statPaths.add(path); return existingStat; }),
        child: const Text('Open details')),
    ))));
    await tester.tap(find.text('Open details'));
    await tester.pumpAndSettle();
    expect(statPaths, ['/storage/emulated/0/Download/Policy.pdf']);
    expect(find.text('Phone Storage'), findsOneWidget);
    expect(find.text('2.0 KB (2048 bytes)'), findsOneWidget);
    expect(find.text('25/11/2026 · 09:00'), findsOneWidget);
    expect(find.text('/storage/emulated/0/Download/Policy.pdf'), findsOneWidget);
    expect(find.text('Grid'), findsNothing);
  });

  testWidgets('Grid uses actual file metadata without showing its file URI',
      (tester) async {
    final folders = _FolderPaths();
    final statPaths = <String>[];
    await openGridDetails(tester, folders, 'literature',
      'file:///storage/private/Policy%20A.pdf',
      statFile: (path) async { statPaths.add(path); return existingStat; });
    expect(statPaths, ['/storage/private/Policy A.pdf']);
    expect(find.text('Grid / Insurance / Literature'), findsOneWidget);
    expect(find.text('2.0 KB (2048 bytes)'), findsOneWidget);
    expect(find.text('25/11/2026 · 09:00'), findsOneWidget);
    expect(find.textContaining('/storage/private'), findsNothing);
  });

  testWidgets('Phone Details shows name, size, updated and path',(tester) async {
    await tester.pumpWidget(MaterialApp(home:Scaffold(body:Builder(builder:(ctx)=>TextButton(
      onPressed:()=>PdfDetailsDialog.showPhone(ctx,{
        'name':'Policy.pdf','uri':'content://pdf','sizeBytes':1024,
        'lastModified':'2026-11-24T08:00:00','folderPath':'Internal/Download',
      }),child:const Text('Open details'),
    )))));
    await tester.tap(find.text('Open details'));
    await tester.pumpAndSettle();
    expect(find.text('Full PDF name'),findsOneWidget);
    expect(find.text('Policy.pdf'),findsOneWidget);
    expect(find.textContaining('1.0 KB'),findsOneWidget);
    expect(find.text('Last updated'),findsOneWidget);
    expect(find.text('Internal/Download/Policy.pdf'),findsOneWidget);
    expect(find.text('Storage URI'),findsNothing);
    expect(find.text('content://pdf'),findsNothing);
  });
}
