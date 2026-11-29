import 'package:docs_grid/core/storage/portable_snapshot_events.dart';
import 'package:docs_grid/features/documents/data/document_repository.dart';
import 'package:docs_grid/features/documents/presentation/document_thumbnail.dart';
import 'package:docs_grid/features/folders/data/folder_repository.dart';
import 'package:docs_grid/features/folders/domain/folder.dart';
import 'package:docs_grid/features/folders/presentation/folders_screen.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _Folders extends FolderRepository {
  _Folders(this.rootFolders);
  final List<Folder> rootFolders;
  final List<int?> requestedPreviewLimits = [];

  @override
  Future<List<Folder>> childrenOf(String? parentId, {int? previewLimit}) async {
    requestedPreviewLimits.add(previewLimit);
    final items = parentId == null ? rootFolders : const <Folder>[];
    return previewLimit == null ? items : items.take(previewLimit).toList();
  }

  @override
  Future<int> countDirectChildren(String? parentId) async =>
      parentId == null ? rootFolders.length : 0;
}

class _Documents extends DocumentRepository {
  _Documents(this.all);
  final List<DocumentRecord> all;
  int pageCalls = 0;
  int fullListCalls = 0;

  @override
  Future<FolderDocumentPage> listInFolderPage(String? folderId, {
    int pageSize = 60,
    String? afterName,
    String? afterId,
  }) async {
    pageCalls++;
    final records = all.where((item) => item.folderId == folderId).toList()
      ..sort((a, b) {
        final byName = a.name.toLowerCase().compareTo(b.name.toLowerCase());
        return byName != 0 ? byName : a.id.compareTo(b.id);
      });
    var start = 0;
    if (afterName != null) {
      start = records.indexWhere((item) =>
          item.name.toLowerCase().compareTo(afterName.toLowerCase()) > 0 ||
          (item.name.toLowerCase() == afterName.toLowerCase() &&
              item.id.compareTo(afterId!) > 0));
      if (start == -1) start = records.length;
    }
    final page = records.skip(start).take(pageSize + 1).toList();
    final hasMore = page.length > pageSize;
    final visible = page.take(pageSize).toList(growable: false);
    return FolderDocumentPage(
      records: visible,
      hasMore: hasMore,
      nextName: hasMore && visible.isNotEmpty ? visible.last.name : null,
      nextId: hasMore && visible.isNotEmpty ? visible.last.id : null,
    );
  }

  @override
  Future<List<DocumentRecord>> list({String query = '',
      bool favoritesOnly = false, bool recentOnly = false}) async =>
      all.where((item) => item.name.toLowerCase().contains(query.toLowerCase())).toList();

  @override
  Future<int> countInFolder(String? folderId) async =>
      all.where((item) => item.folderId == folderId).length;

  @override
  Future<List<DocumentRecord>> listInFolder(String? folderId) async {
    fullListCalls++;
    return all.where((item) => item.folderId == folderId).toList();
  }
}

Folder _folder(int index) => Folder(
  id: 'folder-$index',
  name: 'Folder ${index.toString().padLeft(3, '0')}',
  createdAt: DateTime(2026, 1, 1),
  updatedAt: DateTime(2026, 1, 1),
);

DocumentRecord _pdf(int index, {String? folderId}) => DocumentRecord(
  id: 'doc-$index',
  name: 'Policy_${index.toString().padLeft(3, '0')}',
  storagePath: 'content://media/$index',
  folderId: folderId,
  sizeBytes: 2048,
  createdAt: DateTime(2026, 1, 1),
  isFavorite: false,
);

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  void viewport(WidgetTester tester) {
    tester.view.physicalSize = const Size(800, 780);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
  }

  testWidgets('Phone to Grid commit refreshes an already visited hidden Grid tab',
      (tester) async {
    viewport(tester);
    final rows = <DocumentRecord>[];
    final documents = _Documents(rows);
    final folders = _Folders(<Folder>[]);
    Future<void> showGrid(bool active) => tester.pumpWidget(MaterialApp(
      home: Scaffold(body: FoldersScreen(
        key: const ValueKey('retained-grid'),
        active: active,
        folderRepository: folders,
        documentRepository: documents,
      )),
    ));
    await showGrid(true);
    await tester.pumpAndSettle();
    expect(find.text('Policy_001.pdf'), findsNothing);
    await showGrid(false);
    await tester.pumpAndSettle();
    final callsBefore = documents.pageCalls;

    // Same committed event emitted by importScannedPdf during Move to Grid.
    rows.add(_pdf(1));
    PortableSnapshotEvents.notifyDataChanged(affectedFolderIds: <String?>{null});
    await tester.pump(const Duration(milliseconds: 150));
    expect(documents.pageCalls, callsBefore);
    await showGrid(true);
    await tester.pumpAndSettle();
    expect(find.text('Policy_001.pdf'), findsOneWidget);
    expect(find.text('0 folders · 1 PDFs'), findsOneWidget);
    expect(documents.pageCalls, greaterThan(callsBefore));
    expect(documents.fullListCalls, 0);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('Grid refreshes child counts and the open destination on commit',
      (tester) async {
    viewport(tester);
    final root = <Folder>[_folder(0)];
    final rows = <DocumentRecord>[];
    final documents = _Documents(rows);
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(body: FoldersScreen(
        folderRepository: _Folders(root),
        documentRepository: documents,
      )),
    ));
    await tester.pumpAndSettle();
    expect(find.text('Folder · 0 PDFs'), findsOneWidget);
    final child = root.single;
    root[0] = Folder(id: child.id, name: child.name,
      createdAt: child.createdAt, updatedAt: child.updatedAt, pdfCount: 1);
    rows.add(_pdf(1, folderId: child.id));
    PortableSnapshotEvents.notifyDataChanged(affectedFolderIds: {child.id});
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 150));
    await tester.pumpAndSettle();
    expect(find.text('Folder · 1 PDFs'), findsOneWidget);
    await tester.tap(find.byKey(ValueKey('folder-${child.id}')));
    await tester.pumpAndSettle();
    expect(find.text('Policy_001.pdf'), findsOneWidget);

    rows.add(_pdf(2, folderId: child.id));
    PortableSnapshotEvents.notifyDataChanged(affectedFolderIds: {child.id});
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 150));
    await tester.pumpAndSettle();
    expect(find.text('Policy_002.pdf'), findsOneWidget);
    expect(find.text('0 folders · 2 PDFs'), findsOneWidget);
    expect(documents.fullListCalls, 0);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('transient focus loss keeps Grid reads, scroll and thumbnail state',
      (tester) async {
    viewport(tester);
    final binding = tester.binding;
    binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    final folders = _Folders(const []);
    final documents = _Documents(List.generate(25, _pdf));
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(body: FoldersScreen(
        folderRepository: folders,
        documentRepository: documents,
      )),
    ));
    await tester.pumpAndSettle();
    await tester.scrollUntilVisible(
      find.text('Policy_010.pdf'), 240,
      scrollable: find.byType(Scrollable).last,
      maxScrolls: 15,
    );
    await tester.pumpAndSettle();
    final list = find.byType(Scrollable).last;
    final offset = tester.state<ScrollableState>(list).position.pixels;
    expect(offset, greaterThan(0));
    final thumb = find.descendant(
      of: find.byKey(const ValueKey('grid-pdf-doc-10')),
      matching: find.byType(DocumentThumbnail),
    );
    final thumbnailState = tester.state(thumb);
    final folderReads = folders.requestedPreviewLimits.length;
    final pageReads = documents.pageCalls;
    for (var i = 0; i < 3; i++) {
      binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      await tester.pump();
      binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pumpAndSettle();
      expect(folders.requestedPreviewLimits.length, folderReads);
      expect(documents.pageCalls, pageReads);
      expect(tester.state<ScrollableState>(list).position.pixels, offset);
      expect(identical(tester.state(thumb), thumbnailState), isTrue);
    }
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('Grid still revalidates once after a real background return',
      (tester) async {
    viewport(tester);
    final binding = tester.binding;
    binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    final folders = _Folders(const []);
    final rows = <DocumentRecord>[];
    final documents = _Documents(rows);
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(body: FoldersScreen(
        folderRepository: folders,
        documentRepository: documents,
      )),
    ));
    await tester.pumpAndSettle();
    final folderReads = folders.requestedPreviewLimits.length;
    final pageReads = documents.pageCalls;
    binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
    binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    // Model a provider change made while another app/settings is open.
    rows.add(_pdf(1));
    binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
    binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pumpAndSettle();
    expect(folders.requestedPreviewLimits.length, folderReads + 1);
    expect(documents.pageCalls, pageReads + 1);
    expect(find.text('Policy_001.pdf'), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('Grid retains a committed mutation during transient inactivity',
      (tester) async {
    viewport(tester);
    final binding = tester.binding;
    binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    final folders = _Folders(const []);
    final rows = <DocumentRecord>[];
    final documents = _Documents(rows);
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(body: FoldersScreen(
        folderRepository: folders,
        documentRepository: documents,
      )),
    ));
    await tester.pumpAndSettle();
    final pageReads = documents.pageCalls;
    binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    rows.add(_pdf(1));
    PortableSnapshotEvents.notifyDataChanged(affectedFolderIds: <String?>{null});
    await tester.pump(const Duration(milliseconds: 150));
    expect(documents.pageCalls, pageReads);
    binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pumpAndSettle();
    expect(documents.pageCalls, pageReads + 1);
    expect(find.text('Policy_001.pdf'), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('Grid Back restores the exact parent folder scroll offset',
      (tester) async {
    viewport(tester);
    final folders = _Folders(List.generate(45, _folder));
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(body: FoldersScreen(
        folderRepository: folders,
        documentRepository: _Documents(const []),
      )),
    ));
    await tester.pumpAndSettle();
    final target = find.byKey(const ValueKey('folder-folder-32'));
    await tester.scrollUntilVisible(target, 450,
      scrollable: find.byType(Scrollable).last, maxScrolls: 25);
    await tester.pumpAndSettle();
    final offset = tester.state<ScrollableState>(
        find.byType(Scrollable).last).position.pixels;
    expect(offset, greaterThan(0));
    await tester.tap(target);
    await tester.pumpAndSettle();
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(target, findsOneWidget);
    expect(tester.state<ScrollableState>(
        find.byType(Scrollable).last).position.pixels, closeTo(offset, 1));
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('Grid Back clears search before returning Home',
      (tester) async {
    viewport(tester);
    var rootBacks = 0;
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(body: FoldersScreen(
        folderRepository: _Folders([_folder(0)]),
        documentRepository: _Documents(const []),
        onBackAtRoot: () => rootBacks++,
      )),
    ));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), 'unmatched');
    await tester.pumpAndSettle();
    FocusManager.instance.primaryFocus?.unfocus();
    await tester.pumpAndSettle();
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(tester.widget<TextField>(find.byType(TextField)).controller!.text, isEmpty);
    expect(find.byKey(const ValueKey('folder-folder-0')), findsOneWidget);
    expect(rootBacks, 0);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(rootBacks, 1);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('Grid virtualizes 220 folders, without eagerly building all Cards',
      (tester) async {
    viewport(tester);
    final folders = _Folders(List.generate(220, _folder));
    final documents = _Documents(const []);
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(body: FoldersScreen(
        folderRepository: folders,
        documentRepository: documents,
      )),
    ));
    await tester.pumpAndSettle();
    expect(find.text('220 folders · 0 PDFs'), findsOneWidget);
    expect(find.byKey(const ValueKey('folder-folder-0')), findsOneWidget);
    expect(find.byType(Card).evaluate().length, lessThan(50));
    expect(find.byKey(const ValueKey('folder-folder-219')), findsNothing);
    // Background metadata work is optional and strictly bounded.
    expect(folders.requestedPreviewLimits.whereType<int>().length,
        lessThanOrEqualTo(2));
    expect(documents.fullListCalls, 0);
  });

  testWidgets('Grid progressively loads a page ahead without changing totals',
      (tester) async {
    viewport(tester);
    final folders = _Folders(const []);
    final documents = _Documents(List.generate(155, _pdf));
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(body: FoldersScreen(
        folderRepository: folders,
        documentRepository: documents,
      )),
    ));
    await tester.pumpAndSettle();
    expect(find.text('0 folders · 155 PDFs'), findsOneWidget);
    expect(documents.pageCalls, greaterThanOrEqualTo(1));
    expect(documents.fullListCalls, 0);
    expect(find.byType(DocumentThumbnail).evaluate().length, lessThan(60));

    await tester.scrollUntilVisible(
      find.text('Policy_085.pdf'), 420,
      scrollable: find.byType(Scrollable).last,
      maxScrolls: 35,
    );
    await tester.pumpAndSettle();
    expect(find.text('Policy_085.pdf'), findsOneWidget);
    // Virtualization intentionally unmounts the off-screen header. Revisit
    // the top to verify the accurate total was retained after prefetch.
    tester.state<ScrollableState>(find.byType(Scrollable).last)
        .position.jumpTo(0);
    await tester.pumpAndSettle();
    expect(find.text('0 folders · 155 PDFs'), findsOneWidget);
    expect(documents.pageCalls, greaterThanOrEqualTo(2));
    expect(documents.fullListCalls, 0);
  });

  testWidgets('Select all still selects PDFs outside the visible page',
      (tester) async {
    viewport(tester);
    final documents = _Documents(List.generate(135, _pdf));
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(body: FoldersScreen(
        folderRepository: _Folders(const []),
        documentRepository: documents,
      )),
    ));
    await tester.pumpAndSettle();
    await tester.longPress(find.text('Policy_000.pdf'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Select all'));
    await tester.pumpAndSettle();
    expect(find.text('135 selected'), findsOneWidget);
    expect(documents.fullListCalls, 1);
  });
}
