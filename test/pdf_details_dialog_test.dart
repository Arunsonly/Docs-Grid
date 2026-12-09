import 'dart:async';

import 'package:docs_grid/features/documents/presentation/pdf_details_dialog.dart';
import 'package:docs_grid/features/documents/data/document_repository.dart';
import 'package:docs_grid/features/documents/data/quick_access_repository.dart';
import 'package:docs_grid/features/folders/domain/folder.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

// Real file stat completes outside the widget test's fake clock. Wait for
// the actual dialog route to be pushed, not an arbitrary pump or sleep.
class _DetailsRouteObserver extends NavigatorObserver {
  final opened = Completer<void>();

  @override
  void didPush(Route<dynamic> route, Route<dynamic>? previousRoute) {
    super.didPush(route, previousRoute);
    if (route is DialogRoute<void> && !opened.isCompleted) opened.complete();
  }
}

Future<void> tapDetails(WidgetTester tester, _DetailsRouteObserver observer) async {
  await tester.runAsync(() async {
    await tester.tap(find.text('Open details'));
    await observer.opened.future.timeout(const Duration(seconds: 5));
  });
  await tester.pumpAndSettle();
  expect(find.text('Details'), findsOneWidget);
}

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
  test('full name, physical path and unavailable values',(){
    expect(PdfDetailsDialog.fullName('Policy.pdf'),'Policy.pdf');
    expect(PdfDetailsDialog.fullName('Policy'),'Policy.pdf');
    expect(PdfDetailsDialog.location('file:///storage/Policy%20A.pdf',null,'Policy A'),'/storage/Policy A.pdf');
    expect(PdfDetailsDialog.location('content://pdf','Internal/Download','Policy.pdf'),'Internal/Download/Policy.pdf');
    expect(PdfDetailsDialog.sizeLabel(null),'Unavailable');
    expect(PdfDetailsDialog.location('content://pdf',null,'Policy.pdf'),'Unavailable');
  });
  Future<void> openGridDetails(WidgetTester tester, _FolderPaths folders,
      String? folderId, String storagePath) async {
    final doc = DocumentRecord(
      id: 'policy', name: 'Policy.pdf', storagePath: storagePath,
      sizeBytes: 1024, createdAt: DateTime(2026, 11, 24),
      updatedAt: DateTime(2026, 11, 24, 8), isFavorite: false,
      folderId: folderId, categoryName: 'Urgent', tagNames: ['Urgent'],
    );
    final observer = _DetailsRouteObserver();
    await tester.pumpWidget(MaterialApp(navigatorObservers: [observer], home: Scaffold(body: Builder(
      builder: (ctx) => TextButton(
        onPressed: () => PdfDetailsDialog.showGrid(ctx, doc, folderPaths: folders),
        child: const Text('Open details'),
      ),
    ))));
    await tapDetails(tester, observer);
  }

  testWidgets('Grid Details uses logical folder names instead of device path or tag',
      (tester) async {
    final folders = _FolderPaths();
    await openGridDetails(tester, folders, 'literature',
      '/storage/emulated/0/DocsGrid/My Files/Folders/Insurance/Literature/Policy.pdf');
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
    await openGridDetails(tester, folders, null, 'content://provider/policy');
    expect(folders.requestedIds, isEmpty);
    expect(find.text('Grid'), findsOneWidget);
    expect(find.textContaining('content://'), findsNothing);
  });

  testWidgets('Unavailable Grid hierarchy keeps other details and never leaks storage URI',
      (tester) async {
    final folders = _FolderPaths(fail: true);
    await openGridDetails(tester, folders, 'missing', 'file:///storage/private/Policy.pdf');
    expect(folders.requestedIds, ['missing']);
    expect(find.text('Unavailable'), findsOneWidget);
    expect(find.text('Policy.pdf'), findsOneWidget);
    expect(find.textContaining('/storage/private'), findsNothing);
  });

  testWidgets('Phone Details preserves absolute device path even when folder metadata exists',
      (tester) async {
    final observer = _DetailsRouteObserver();
    await tester.pumpWidget(MaterialApp(navigatorObservers: [observer], home: Scaffold(body: Builder(
      builder: (ctx) => TextButton(onPressed: () => PdfDetailsDialog.showPhone(ctx, {
        'name': 'Policy.pdf', 'uri': '/storage/emulated/0/Download/Policy.pdf',
        'sizeBytes': 1024, 'lastModified': '2026-11-24T08:00:00',
        'folderPath': 'Internal/Download',
      }), child: const Text('Open details')),
    ))));
    await tapDetails(tester, observer);
    expect(find.text('Phone Storage'), findsOneWidget);
    expect(find.text('/storage/emulated/0/Download/Policy.pdf'), findsOneWidget);
    expect(find.text('Grid'), findsNothing);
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
