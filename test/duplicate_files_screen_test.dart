import 'package:docs_grid/features/documents/data/duplicate_index.dart';
import 'package:docs_grid/features/documents/presentation/duplicate_files_screen.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

class _SavedIndex extends DuplicateIndex {
  int scans = 0;
  static const first = DuplicateFile(id:'p1',uri:'one',name:'Motor.pdf',
    path:'Internal/Download',size:100,grid:false);
  static const second = DuplicateFile(id:'p2',uri:'two',name:'Motor Copy.pdf',
    path:'Internal/Insurance',size:100,grid:false);
  static const grid = DuplicateFile(id:'g1',uri:'grid',name:'Claim.pdf',
    path:'Grid Storage',size:150,grid:true);
  static const claim = DuplicateFile(id:'p3',uri:'three',name:'Claim Copy.pdf',
    path:'Internal/Claims',size:150,grid:false);
  @override
  Future<DuplicateScanResult> saved() async => DuplicateScanResult(
    const [DuplicateGroup('first',[first,second]),DuplicateGroup('second',[grid,claim])],
    skipped:0,completed:true,checkedAt:DateTime(2026,12,4));
  @override
  Future<DuplicateScanResult> scan(List<Map<String,Object?>> phoneEntries,{
    required bool Function() cancelled,void Function(int,int)? progress,
    Duration yieldDelay = const Duration(milliseconds:35),bool force=false,
    String indexEpoch=''}) async {
    scans++;
    return saved();
  }
}

void main() {
  testWidgets('saved results render before Phone index and filters distinguish storage',
      (tester) async {
    final index = _SavedIndex();
    var ready = false;
    await tester.pumpWidget(MaterialApp(home:DuplicateFilesScreen(
      index:index,phoneEntries:()=>[],indexReady:()=>ready,indexEpoch:()=>'',
      onOpen:(_) async {},onLocation:(_) async {},onDetails:(_) async {},
      onTrash:(_,__,___) async => false,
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
}
