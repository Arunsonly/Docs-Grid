import 'package:docs_grid/features/documents/data/duplicate_index.dart';
import 'package:docs_grid/features/documents/presentation/duplicate_files_screen.dart';
import 'package:flutter/material.dart';
import 'package:docs_grid/features/documents/presentation/document_thumbnail.dart';
import 'package:flutter_test/flutter_test.dart';

class _SavedIndex extends DuplicateIndex {
  int scans = 0;
  bool slow=false;
  bool stopped=false;
  static const first = DuplicateFile(id:'p1',uri:'one',name:'Motor.pdf',
    path:'Internal/Download',size:100,grid:false);
  static const second = DuplicateFile(id:'p2',uri:'two',name:'Motor Copy.pdf',
    path:'Internal/Insurance',size:100,grid:false);
  static const grid = DuplicateFile(id:'g1',uri:'grid',name:'Claim.pdf',
    path:'Grid Storage',size:150,grid:true);
  static const claim = DuplicateFile(id:'p3',uri:'three',name:'Claim Copy.pdf',
    path:'Internal/Claims',size:150,grid:false);
  List<DuplicateGroup> groups = [
    const DuplicateGroup('first',[first,second]),
    const DuplicateGroup('second',[grid,claim]),
  ];
  final checkedPairs = <(String,String)>[];
  final invalidKeepers = <String>{};
  bool lastForce=false;
  bool allCopiesValid = true;
  @override
  Future<bool> verifyAllCopies(DuplicateGroup group) async => allCopiesValid;
  @override
  Future<bool> verifyPair(DuplicateFile target, DuplicateFile keeper, String digest) async {
    checkedPairs.add((target.uri, keeper.uri));
    return target.uri != keeper.uri && !invalidKeepers.contains(keeper.uri);
  }
  @override
  Future<void> removeSavedCopy(DuplicateGroup group, DuplicateFile file) async {
    final remaining = group.files.where((f) => f.uri != file.uri).toList();
    groups.removeWhere((g) => g.digest == group.digest);
    if (remaining.length >= 2 && remaining.any((f) => !f.grid)) {
      groups.add(DuplicateGroup(group.digest,remaining));
    }
  }
  @override
  Future<DuplicateScanResult> saved() async => DuplicateScanResult(
    List<DuplicateGroup>.of(groups),
    skipped:0,completed:true,checkedAt:DateTime(2026,12,4));
  @override
  Future<DuplicateScanResult> scan(List<Map<String,Object?>> phoneEntries,{
    required bool Function() cancelled,void Function(int,int)? progress,
    Duration yieldDelay = const Duration(milliseconds:35),bool force=false,
    String indexEpoch=''}) async {
    if(slow){
      await Future<void>.delayed(const Duration(seconds:2));
      stopped=cancelled();
    }
    lastForce=force;
    scans++;
    return saved();
  }
}

void main() {
  testWidgets('ABC duplicate refresh and checkbox cancellation preserve both files',
      (tester) async {
    final index = _SavedIndex()..groups.removeLast();
    var ready = true;
    await tester.pumpWidget(MaterialApp(home: DuplicateFilesScreen(
      index: index, phoneEntries: () => [], indexReady: () => ready, indexEpoch: () => '',
      onOpen: (_) async {}, onLocation: (_) async {}, onDetails: (_) async {},
      onTrash: (file, keeper, digest) async => file.uri == 'two' && keeper.uri == 'one',
      onTrashBatchFinished: () async { ready = false; },
    )));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 600));
    await tester.pumpAndSettle();
    expect(index.scans, 1);


    await tester.tap(find.byTooltip('Refresh'));
    await tester.pumpAndSettle();
    expect(index.scans,2);
    expect(index.lastForce,isFalse);
    await tester.longPress(find.text('Motor Copy.pdf'));
    await tester.pumpAndSettle();
    final check=find.descendant(of:find.byKey(const ValueKey('duplicate-copy-one')),matching:find.byType(Checkbox));
    await tester.tap(check);
    await tester.pumpAndSettle();
    expect(tester.widget<Checkbox>(check).value,true);
    await tester.tap(find.byTooltip('Clear selection'));
    await tester.pumpAndSettle();
    expect(check,findsNothing);
    expect(index.groups.single.files,hasLength(2));
  });

  testWidgets('ABC pause cancels the in-flight scan and preserves the saved copies',
      (tester) async {
    final index = _SavedIndex()..groups.removeLast()..slow=true;
    var ready = true;
    await tester.pumpWidget(MaterialApp(home: DuplicateFilesScreen(
      index: index, phoneEntries: () => [], indexReady: () => ready, indexEpoch: () => '',
      onOpen: (_) async {}, onLocation: (_) async {}, onDetails: (_) async {},
      onTrash: (file, keeper, digest) async => file.uri == 'two' && keeper.uri == 'one',
      onTrashBatchFinished: () async { ready = false; },
    )));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 600));

    await tester.pump();
    await tester.tap(find.text('Pause'));
    await tester.pump(const Duration(seconds:3));
    await tester.pumpAndSettle();
    expect(index.stopped,isTrue);
    expect(index.groups.single.files,hasLength(2));
    expect(find.text('Pause'),findsNothing);
  });

  testWidgets('ABC full recheck forces a new scan without removing copies',
      (tester) async {
    final index = _SavedIndex()..groups.removeLast();
    var ready = true;
    await tester.pumpWidget(MaterialApp(home: DuplicateFilesScreen(
      index: index, phoneEntries: () => [], indexReady: () => ready, indexEpoch: () => '',
      onOpen: (_) async {}, onLocation: (_) async {}, onDetails: (_) async {},
      onTrash: (file, keeper, digest) async => file.uri == 'two' && keeper.uri == 'one',
      onTrashBatchFinished: () async { ready = false; },
    )));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 600));
    await tester.pumpAndSettle();
    expect(index.scans, 1);

    await tester.tap(find.descendant(of:find.byType(AppBar),matching:find.byType(PopupMenuButton<String>)));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Full Duplicate Recheck'));
    await tester.pumpAndSettle();
    expect(index.scans,2);
    expect(index.lastForce,isTrue);
    expect(index.groups.single.files.length,2);
    expect(index.checkedPairs,isEmpty);
  });

  testWidgets('after trash, wait for queued Phone changes and recheck without a tap',
      (tester) async {
    final index = _SavedIndex()..groups.removeLast();
    var ready = true;
    await tester.pumpWidget(MaterialApp(home: DuplicateFilesScreen(
      index: index, phoneEntries: () => [], indexReady: () => ready, indexEpoch: () => '',
      onOpen: (_) async {}, onLocation: (_) async {}, onDetails: (_) async {},
      onTrash: (file, keeper, digest) async => file.uri == 'two' && keeper.uri == 'one',
      onTrashBatchFinished: () async { ready = false; },
    )));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 600));
    await tester.pumpAndSettle();
    expect(index.scans, 1);
    await tester.longPress(find.text('Motor Copy.pdf'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Move selected to Recycle Bin'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Verify and move'));
    await tester.pumpAndSettle();
    await tester.pump(const Duration(seconds: 1));
    expect(find.textContaining('Finding your Phone PDFs'), findsOneWidget);
    expect(index.scans, 1);
    ready = true;
    await tester.pump(const Duration(milliseconds: 600));
    await tester.pumpAndSettle();
    expect(find.textContaining('Finding your Phone PDFs'), findsNothing);
    expect(find.text('No verified duplicate groups in this view.'), findsOneWidget);
    expect(index.scans, 2);
    await tester.pump(const Duration(seconds: 1));
    expect(index.scans, 2);
    await tester.pumpWidget(const SizedBox());
  });
  testWidgets('saved results render before Phone index and filters distinguish storage',
      (tester) async {
    final index = _SavedIndex();
    var ready = false;
    await tester.pumpWidget(MaterialApp(home:DuplicateFilesScreen(
      index:index,phoneEntries:()=>[],indexReady:()=>ready,indexEpoch:()=>'',
      onOpen:(_) async {},onLocation:(_) async {},onDetails:(_) async {},
      onTrash:(_,_,_) async => false,
    )));
    await tester.pump();
    expect(find.text('Motor Copy.pdf'),findsOneWidget);
    expect(index.scans,0);
    await tester.tap(find.text('Phone vs Grid'));
    await tester.pump();
    expect(find.text('Motor Copy.pdf'),findsNothing);
    expect(find.text('Claim Copy.pdf'),findsOneWidget);
    expect(find.text('Grid Storage'),findsOneWidget);
    ready = true;
    await tester.pump(const Duration(milliseconds:600));
    await tester.pump();
    expect(index.scans,1);
    await tester.pumpWidget(const SizedBox());
    expect(tester.takeException(),isNull);
  });
  testWidgets('bulk select retains independent Grid and Phone survivors; confirmation once',
      (tester) async {
    tester.view.physicalSize = const Size(450,900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final index = _SavedIndex();
    final moved = <(String,String)>[];
    final opened = <String>[];
    var refreshed = 0;
    await tester.pumpWidget(MaterialApp(home:DuplicateFilesScreen(
      index:index,phoneEntries:()=>[],indexReady:()=>false,indexEpoch:()=>'',
      onOpen:(f) async { opened.add(f.uri); },
      onLocation:(_) async {},onDetails:(_) async {},
      onTrash:(f,k,d) async { moved.add((f.uri,k.uri)); return true; },
      onTrashBatchFinished:() async { refreshed++; },
    )));
    await tester.pumpAndSettle();
    expect(find.text('Check changes'),findsNothing);
    expect(find.byTooltip('Refresh'),findsOneWidget);
    await tester.longPress(find.text('Motor Copy.pdf'));
    await tester.pumpAndSettle();
    expect(find.text('1 selected'),findsOneWidget);
    final row = find.byKey(const ValueKey('duplicate-copy-two'));
    final thumb = find.descendant(of:row,matching:find.byType(DocumentThumbnail));
    expect(thumb,findsOneWidget);
    await tester.tap(thumb);
    await tester.pumpAndSettle();
    expect(opened,['two']);
    expect(find.text('1 selected'),findsOneWidget);
    await tester.tap(find.text('Motor.pdf').last);
    await tester.pumpAndSettle();
    expect(find.text('2 selected'),findsOneWidget);
    expect(find.textContaining('All copies selected.'),findsOneWidget);
    // Manually unselect the first copy again, then exercise the normal extras flow.
    await tester.tap(find.text('Motor.pdf').last);
    await tester.pumpAndSettle();
    expect(find.text('1 selected'),findsOneWidget);
    await tester.tap(find.byTooltip('Select extra copies'));
    await tester.pumpAndSettle();
    expect(find.text('2 selected'),findsOneWidget);
    await tester.tap(find.byTooltip('Move selected to Recycle Bin'));
    await tester.pumpAndSettle();
    expect(find.text('Move 2 copies to Recycle Bin?'),findsOneWidget);
    await tester.tap(find.text('Verify and move'));
    await tester.pumpAndSettle();
    expect(moved,unorderedEquals([('two','one'),('three','grid')]));
    expect(refreshed,1);
    expect(index.groups,isEmpty);
    expect(find.text('No verified duplicate groups in this view.'),findsOneWidget);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('stale survivor blocks target removal and partial failure stays selected',
      (tester) async {
    tester.view.physicalSize = const Size(450,900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final index = _SavedIndex()..invalidKeepers.add('one');
    final moved = <String>[];
    await tester.pumpWidget(MaterialApp(home:DuplicateFilesScreen(
      index:index,phoneEntries:()=>[],indexReady:()=>false,indexEpoch:()=>'',
      onOpen:(_) async {},onLocation:(_) async {},onDetails:(_) async {},
      onTrash:(f,k,d) async { moved.add(f.uri); return true; },
    )));
    await tester.pumpAndSettle();
    await tester.longPress(find.text('Motor Copy.pdf'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Select extra copies'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Move selected to Recycle Bin'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Verify and move'));
    await tester.pumpAndSettle();
    expect(moved,['three']);
    expect(find.text('1 selected'),findsOneWidget);
    expect(find.text('Motor Copy.pdf'),findsOneWidget);
    expect(index.groups.single.digest,'first');
    expect(find.textContaining('1 could not be safely verified'),findsOneWidget);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('full-group manual selection warns and moves both only after explicit confirmation',
      (tester) async {
    tester.view.physicalSize = const Size(450,900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final index = _SavedIndex();
    final moved = <String>[];
    await tester.pumpWidget(MaterialApp(home:DuplicateFilesScreen(
      index:index,phoneEntries:()=>[],indexReady:()=>false,indexEpoch:()=>'',
      onOpen:(_) async {},onLocation:(_) async {},onDetails:(_) async {},
      onTrash:(_,_,_) async => throw StateError('Unexpected keeper move'),
      onTrashAllCopy:(f,d) async { moved.add(f.uri); return true; },
    )));
    await tester.pumpAndSettle();
    await tester.longPress(find.text('Motor Copy.pdf'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Motor.pdf').last);
    await tester.pumpAndSettle();
    expect(find.text('2 selected'),findsOneWidget);
    expect(find.textContaining('All copies selected.'),findsOneWidget);
    expect(moved,isEmpty);
    await tester.tap(find.byTooltip('Move selected to Recycle Bin'));
    await tester.pumpAndSettle();
    expect(find.textContaining('No active copy'),findsOneWidget);
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    expect(moved,isEmpty);
    expect(find.text('2 selected'),findsOneWidget);
    await tester.tap(find.byTooltip('Move selected to Recycle Bin'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Move all selected copies'));
    await tester.pumpAndSettle();
    expect(moved,unorderedEquals(['one','two']));
    expect(index.groups.single.digest,'second');
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('full-group action refuses every move when verification fails',
      (tester) async {
    tester.view.physicalSize = const Size(450,900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final index = _SavedIndex()..allCopiesValid = false;
    var moved = 0;
    await tester.pumpWidget(MaterialApp(home:DuplicateFilesScreen(
      index:index,phoneEntries:()=>[],indexReady:()=>false,indexEpoch:()=>'',
      onOpen:(_) async {},onLocation:(_) async {},onDetails:(_) async {},
      onTrash:(_,_,_) async => false,
      onTrashAllCopy:(f,d) async { moved++; return true; },
    )));
    await tester.pumpAndSettle();
    await tester.longPress(find.text('Motor Copy.pdf'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Motor.pdf').last);
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Move selected to Recycle Bin'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Move all selected copies'));
    await tester.pumpAndSettle();
    expect(moved,0);
    expect(find.text('2 selected'),findsOneWidget);
    expect(find.textContaining('2 could not be safely verified'),findsOneWidget);
    expect(index.groups.length,2);
    await tester.pumpWidget(const SizedBox());
  });

}
