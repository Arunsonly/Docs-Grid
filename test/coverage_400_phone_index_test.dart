import 'dart:io';
import 'package:docs_grid/core/storage/grid_storage_boundary.dart';
import 'package:docs_grid/features/documents/data/phone_whatsapp_pdf_discovery.dart';
import 'package:docs_grid/core/storage/storage_location_service.dart';
import 'package:docs_grid/features/documents/data/phone_pdf_delta.dart';
import 'package:docs_grid/features/documents/data/phone_pdf_storage_summary.dart';
import 'package:docs_grid/features/documents/data/phone_refresh_queue.dart';
import 'package:flutter_test/flutter_test.dart';

Map<String,Object?> pdf(String uri, String name, {int bytes = 10, String volume = 'external_primary', String folder = 'Internal/Download'}) =>
    {'uri':uri,'name':name,'sizeBytes':bytes,'volumeName':volume,'folderPath':folder,'isDirectory':false};

void main() {
  test('Incremental index: unchanged update retains original instance', () {
    final a = pdf('content://a','A.pdf');
    final b = pdf('content://b','B.pdf');
    final existing = <Map<String,Object?>>[a,b];
    final result = PhonePdfDelta.apply(existing: existing, updates: <Map<String,Object?>>[Map<String,Object?>.from(a)], touchedMediaUris: <String>['content://a'], touchedLocalPaths: <String>[]);
    expect(result.entries.map((row) => row['uri']), ['content://a','content://b']);
    expect(result.changed, false);
    expect(result.removed, hasLength(0));
    expect(result.added, hasLength(0));
    expect(identical(result.entries, existing), isTrue);
    
    
  });

  test('Incremental index: changed checksum metadata replaces only matching row', () {
    final a = pdf('content://a','A.pdf');
    final b = pdf('content://b','B.pdf');
    final existing = <Map<String,Object?>>[a,b];
    final result = PhonePdfDelta.apply(existing: existing, updates: <Map<String,Object?>>[pdf('content://a','A.pdf',bytes: 15)], touchedMediaUris: <String>['content://a'], touchedLocalPaths: <String>[]);
    expect(result.entries.map((row) => row['uri']), ['content://a','content://b']);
    expect(result.changed, true);
    expect(result.removed, hasLength(1));
    expect(result.added, hasLength(1));
    
    
    
  });

  test('Incremental index: targeted URI deletion leaves unrelated row', () {
    final a = pdf('content://a','A.pdf');
    final b = pdf('content://b','B.pdf');
    final existing = <Map<String,Object?>>[a,b];
    final result = PhonePdfDelta.apply(existing: existing, updates: <Map<String,Object?>>[], touchedMediaUris: <String>['content://a'], touchedLocalPaths: <String>[]);
    expect(result.entries.map((row) => row['uri']), ['content://b']);
    expect(result.changed, true);
    expect(result.removed, hasLength(1));
    expect(result.added, hasLength(0));
    
    
    
  });

  test('Incremental index: a differently cased path cannot delete a PDF', () {
    final a = pdf('content://a','A.pdf');
    final b = pdf('content://b','B.pdf');
    final existing = <Map<String,Object?>>[a,b];
    final mismatched = PhonePdfDelta.apply(
      existing: existing, updates: <Map<String,Object?>>[],
      touchedMediaUris: <String>[],
      touchedLocalPaths: <String>['INTERNAL/DOWNLOAD/A.PDF'],
    );
    expect(mismatched.entries.map((row) => row['uri']), ['content://a','content://b']);
    expect(mismatched.changed, false);
    expect(mismatched.removed, isEmpty);
    expect(mismatched.added, isEmpty);
    final exact = PhonePdfDelta.apply(
      existing: existing, updates: <Map<String,Object?>>[],
      touchedMediaUris: <String>[],
      touchedLocalPaths: <String>['Internal/Download/A.pdf'],
    );
    expect(exact.entries.map((row) => row['uri']), ['content://b']);
    expect(exact.changed, true);
    expect(exact.removed, hasLength(1));
    expect(exact.added, isEmpty);
  });

  test('Incremental index: same path in independent cloud provider not deleted', () {
    final a = pdf('content://a','A.pdf');
    final cloud = pdf('content://cloud','A.pdf',volume:'cloud');
    final existing = <Map<String,Object?>>[a,cloud];
    final result = PhonePdfDelta.apply(existing: existing, updates: <Map<String,Object?>>[], touchedMediaUris: <String>[], touchedLocalPaths: <String>['Internal/Download/A.pdf']);
    expect(result.entries.map((row) => row['uri']), ['content://cloud']);
    expect(result.changed, true);
    expect(result.removed, hasLength(1));
    expect(result.added, hasLength(0));
    
    expect(result.entries.last['volumeName'], 'cloud');
    
  });

  test('Incremental index: empty update URI ignored', () {
    final a = pdf('content://a','A.pdf');
    final b = pdf('content://b','B.pdf');
    final existing = <Map<String,Object?>>[a,b];
    final result = PhonePdfDelta.apply(existing: existing, updates: <Map<String,Object?>>[pdf('','Empty.pdf')], touchedMediaUris: <String>[], touchedLocalPaths: <String>[]);
    expect(result.entries.map((row) => row['uri']), ['content://a','content://b']);
    expect(result.changed, false);
    expect(result.removed, hasLength(0));
    expect(result.added, hasLength(0));
    expect(identical(result.entries, existing), isTrue);
    
    
  });

  test('Incremental index: folder update ignored', () {
    final a = pdf('content://a','A.pdf');
    final b = pdf('content://b','B.pdf');
    final existing = <Map<String,Object?>>[a,b];
    final result = PhonePdfDelta.apply(existing: existing, updates: <Map<String,Object?>>[{'uri':'content://folder','isDirectory':true}], touchedMediaUris: <String>[], touchedLocalPaths: <String>[]);
    expect(result.entries.map((row) => row['uri']), ['content://a','content://b']);
    expect(result.changed, false);
    expect(result.removed, hasLength(0));
    expect(result.added, hasLength(0));
    expect(identical(result.entries, existing), isTrue);
    
    
  });

  test('Incremental index: new independent PDF appended', () {
    final a = pdf('content://a','A.pdf');
    final b = pdf('content://b','B.pdf');
    final cloud = pdf('content://cloud','A.pdf',volume:'cloud');
    final existing = <Map<String,Object?>>[a,b];
    final result = PhonePdfDelta.apply(existing: existing, updates: <Map<String,Object?>>[cloud], touchedMediaUris: <String>[], touchedLocalPaths: <String>[]);
    expect(result.entries.map((row) => row['uri']), ['content://a','content://b','content://cloud']);
    expect(result.changed, true);
    expect(result.removed, hasLength(0));
    expect(result.added, hasLength(1));
    
    expect(result.entries.last['volumeName'], 'cloud');
    
  });

  test('Incremental index: duplicate update is last authoritative row only', () {
    final a = pdf('content://a','A.pdf');
    final b = pdf('content://b','B.pdf');
    final existing = <Map<String,Object?>>[a,b];
    final result = PhonePdfDelta.apply(existing: existing, updates: <Map<String,Object?>>[pdf('content://a','A.pdf',bytes:12),pdf('content://a','A.pdf',bytes:13)], touchedMediaUris: <String>['content://a'], touchedLocalPaths: <String>[]);
    expect(result.entries.map((row) => row['uri']), ['content://a','content://b']);
    expect(result.changed, true);
    expect(result.removed, hasLength(1));
    expect(result.added, hasLength(1));
    
    
    expect(result.entries.first['sizeBytes'], 13);
  });

  test('Incremental index: duplicate touched old URI coalesced', () {
    final a = pdf('content://a','A.pdf');
    final b = pdf('content://b','B.pdf');
    final existing = <Map<String,Object?>>[a,a,b];
    final result = PhonePdfDelta.apply(existing: existing, updates: <Map<String,Object?>>[a], touchedMediaUris: <String>['content://a'], touchedLocalPaths: <String>[]);
    expect(result.entries.map((row) => row['uri']), ['content://a','content://b']);
    expect(result.changed, true);
    expect(result.removed, hasLength(1));
    expect(result.added, hasLength(0));
    
    
    
  });

  test('Incremental index: unknown change hint cannot remove existing PDF', () {
    final a = pdf('content://a','A.pdf');
    final b = pdf('content://b','B.pdf');
    final existing = <Map<String,Object?>>[a,b];
    final result = PhonePdfDelta.apply(existing: existing, updates: <Map<String,Object?>>[], touchedMediaUris: <String>['content://unknown'], touchedLocalPaths: <String>[]);
    expect(result.entries.map((row) => row['uri']), ['content://a','content://b']);
    expect(result.changed, false);
    expect(result.removed, hasLength(0));
    expect(result.added, hasLength(0));
    expect(identical(result.entries, existing), isTrue);
    
    
  });

  test('Incremental index: updated provider URI replaces matching row even without touched hint', () {
    final a = pdf('content://a','A.pdf');
    final b = pdf('content://b','B.pdf');
    final existing = <Map<String,Object?>>[a,b];
    final result = PhonePdfDelta.apply(existing: existing, updates: <Map<String,Object?>>[pdf('content://b','Renamed.pdf')], touchedMediaUris: <String>[], touchedLocalPaths: <String>[]);
    expect(result.entries.map((row) => row['uri']), ['content://a','content://b']);
    expect(result.changed, true);
    expect(result.removed, hasLength(1));
    expect(result.added, hasLength(1));
    
    
    
  });

  test('Phone storage summary: directory aggregate ignored', () {
    final result = PhonePdfStorageSummary.fromEntries(<Map<String,Object?>>[{'isDirectory':true,'name':'Folder','sizeBytes':500},pdf('a','A.pdf',bytes:25)]);
    expect(result.knownBytes, 25);
    expect(result.complete, true);
  });

  test('Phone storage summary: non-PDF omitted', () {
    final result = PhonePdfStorageSummary.fromEntries(<Map<String,Object?>>[pdf('a','A.txt',bytes:90),pdf('b','B.PDF',bytes:12)]);
    expect(result.knownBytes, 12);
    expect(result.complete, true);
  });

  test('Phone storage summary: unknown-size row marks summary incomplete', () {
    final result = PhonePdfStorageSummary.fromEntries(<Map<String,Object?>>[{'name':'Unknown.pdf','sizeKnown':false,'sizeBytes':99},pdf('a','A.pdf',bytes:20)]);
    expect(result.knownBytes, 20);
    expect(result.complete, false);
  });

  test('Phone storage summary: negative size refused', () {
    final result = PhonePdfStorageSummary.fromEntries(<Map<String,Object?>>[{'name':'Bad.pdf','sizeBytes':-5},pdf('a','A.pdf',bytes:7)]);
    expect(result.knownBytes, 7);
    expect(result.complete, false);
  });

  test('Phone storage summary: NaN size refused', () {
    final result = PhonePdfStorageSummary.fromEntries(<Map<String,Object?>>[{'name':'Bad.pdf','sizeBytes':double.nan}]);
    expect(result.knownBytes, 0);
    expect(result.complete, false);
  });

  test('Phone storage summary: infinite size refused', () {
    final result = PhonePdfStorageSummary.fromEntries(<Map<String,Object?>>[{'name':'Bad.pdf','sizeBytes':double.infinity}]);
    expect(result.knownBytes, 0);
    expect(result.complete, false);
  });

  test('Phone storage summary: inaccessible folder marks incomplete', () {
    final result = PhonePdfStorageSummary.fromEntries(<Map<String,Object?>>[{'name':'Folder','isDirectory':true,'isInaccessible':true},pdf('a','A.pdf',bytes:5)]);
    expect(result.knownBytes, 5);
    expect(result.complete, false);
  });

  test('Phone storage summary: inaccessible summary marks incomplete', () {
    final result = PhonePdfStorageSummary.fromEntries(<Map<String,Object?>>[{'isInaccessibleSummary':true,'isDirectory':true}]);
    expect(result.knownBytes, 0);
    expect(result.complete, false);
  });

  test('Phone storage summary: nested incomplete size flagged', () {
    final result = PhonePdfStorageSummary.fromEntries(<Map<String,Object?>>[{'isSizeIncomplete':true,'isDirectory':true}]);
    expect(result.knownBytes, 0);
    expect(result.complete, false);
  });

  test('Phone storage summary: missing provider size not fabricated', () {
    final result = PhonePdfStorageSummary.fromEntries(<Map<String,Object?>>[{'name':'Unknown.pdf'}]);
    expect(result.knownBytes, 0);
    expect(result.complete, false);
  });

  test('Volume baseline: same token valid', () {
    expect(PhonePdfDelta.volumesAreCompatible(previous: {'external_primary':{'version':'v1','generation':5,'label':'Internal'}}, observed: {'external_primary':{'version':'v1','generation':5,'label':'Internal'}}, mounted: <String>['external_primary']), true);
  });

  test('Volume baseline: advanced generation valid', () {
    expect(PhonePdfDelta.volumesAreCompatible(previous: {'external_primary':{'version':'v1','generation':5,'label':'Internal'}}, observed: {'external_primary':{'version':'v1','generation':6,'label':'Internal'}}, mounted: <String>['external_primary']), true);
  });

  test('Volume baseline: rollback invalid', () {
    expect(PhonePdfDelta.volumesAreCompatible(previous: {'external_primary':{'version':'v1','generation':5,'label':'Internal'}}, observed: {'external_primary':{'version':'v1','generation':4,'label':'Internal'}}, mounted: <String>['external_primary']), false);
  });

  test('Volume baseline: reset version invalid', () {
    expect(PhonePdfDelta.volumesAreCompatible(previous: {'external_primary':{'version':'v1','generation':5,'label':'Internal'}}, observed: {'external_primary':{'version':'v2','generation':6,'label':'Internal'}}, mounted: <String>['external_primary']), false);
  });

  test('Volume baseline: renamed volume invalid', () {
    expect(PhonePdfDelta.volumesAreCompatible(previous: {'external_primary':{'version':'v1','generation':5,'label':'Internal'}}, observed: {'external_primary':{'version':'v1','generation':6,'label':'External'}}, mounted: <String>['external_primary']), false);
  });

  test('Volume baseline: missing generation invalid', () {
    expect(PhonePdfDelta.volumesAreCompatible(previous: {'external_primary':{'version':'v1','generation':5,'label':'Internal'}}, observed: {'external_primary':{'version':'v1','label':'Internal'}}, mounted: <String>['external_primary']), false);
  });

  test('Volume baseline: text generation invalid', () {
    expect(PhonePdfDelta.volumesAreCompatible(previous: {'external_primary':{'version':'v1','generation':5,'label':'Internal'}}, observed: {'external_primary':{'version':'v1','generation':'6','label':'Internal'}}, mounted: <String>['external_primary']), false);
  });

  test('Volume baseline: unmounted volume invalid', () {
    expect(PhonePdfDelta.volumesAreCompatible(previous: {'external_primary':{'version':'v1','generation':5,'label':'Internal'}}, observed: {'external_primary':{'version':'v1','generation':6,'label':'Internal'}}, mounted: <String>[]), false);
  });

  test('Volume baseline: additional mounted volume invalid', () {
    expect(PhonePdfDelta.volumesAreCompatible(previous: {'external_primary':{'version':'v1','generation':5,'label':'Internal'}}, observed: {'external_primary':{'version':'v1','generation':6,'label':'Internal'}}, mounted: <String>['external_primary','external_sd']), false);
  });

  test('Volume baseline: malformed observed volume invalid', () {
    expect(PhonePdfDelta.volumesAreCompatible(previous: {'external_primary':{'version':'v1','generation':5,'label':'Internal'}}, observed: {'external_primary':'bad'}, mounted: <String>['external_primary']), false);
  });

  test('Phone refresh queue capacity 1, overflow=false', () {
    final queue = PhoneRefreshQueue(maxScopedChanges:1);
    for (var i = 0; i < 1; i++) {
      queue.add(StorageChangeNotice(mediaUris:['content://media/$i'], requiresFullRefresh:false));
      queue.add(StorageChangeNotice(mediaUris:['content://media/$i'], requiresFullRefresh:false));
    }
    expect(queue.hasPending, isTrue);
    final batch = queue.take();
    expect(batch.requiresFullRefresh, false);
    expect(batch.mediaUris, hasLength(1));
    expect(batch.paths, isEmpty);
    expect(queue.hasPending, isFalse);
    expect(queue.take().hasChanges, isFalse);
  });

  test('Phone refresh queue capacity 1, overflow=true', () {
    final queue = PhoneRefreshQueue(maxScopedChanges:1);
    for (var i = 0; i < 2; i++) {
      queue.add(StorageChangeNotice(mediaUris:['content://media/$i'], requiresFullRefresh:false));
      queue.add(StorageChangeNotice(mediaUris:['content://media/$i'], requiresFullRefresh:false));
    }
    expect(queue.hasPending, isTrue);
    final batch = queue.take();
    expect(batch.requiresFullRefresh, true);
    expect(batch.mediaUris, hasLength(0));
    expect(batch.paths, isEmpty);
    expect(queue.hasPending, isFalse);
    expect(queue.take().hasChanges, isFalse);
  });

  test('Phone refresh queue capacity 3, overflow=false', () {
    final queue = PhoneRefreshQueue(maxScopedChanges:3);
    for (var i = 0; i < 3; i++) {
      queue.add(StorageChangeNotice(mediaUris:['content://media/$i'], requiresFullRefresh:false));
      queue.add(StorageChangeNotice(mediaUris:['content://media/$i'], requiresFullRefresh:false));
    }
    expect(queue.hasPending, isTrue);
    final batch = queue.take();
    expect(batch.requiresFullRefresh, false);
    expect(batch.mediaUris, hasLength(3));
    expect(batch.paths, isEmpty);
    expect(queue.hasPending, isFalse);
    expect(queue.take().hasChanges, isFalse);
  });

  test('Phone refresh queue capacity 3, overflow=true', () {
    final queue = PhoneRefreshQueue(maxScopedChanges:3);
    for (var i = 0; i < 4; i++) {
      queue.add(StorageChangeNotice(mediaUris:['content://media/$i'], requiresFullRefresh:false));
      queue.add(StorageChangeNotice(mediaUris:['content://media/$i'], requiresFullRefresh:false));
    }
    expect(queue.hasPending, isTrue);
    final batch = queue.take();
    expect(batch.requiresFullRefresh, true);
    expect(batch.mediaUris, hasLength(0));
    expect(batch.paths, isEmpty);
    expect(queue.hasPending, isFalse);
    expect(queue.take().hasChanges, isFalse);
  });

  test('Phone refresh queue capacity 48, overflow=false', () {
    final queue = PhoneRefreshQueue(maxScopedChanges:48);
    for (var i = 0; i < 48; i++) {
      queue.add(StorageChangeNotice(mediaUris:['content://media/$i'], requiresFullRefresh:false));
      queue.add(StorageChangeNotice(mediaUris:['content://media/$i'], requiresFullRefresh:false));
    }
    expect(queue.hasPending, isTrue);
    final batch = queue.take();
    expect(batch.requiresFullRefresh, false);
    expect(batch.mediaUris, hasLength(48));
    expect(batch.paths, isEmpty);
    expect(queue.hasPending, isFalse);
    expect(queue.take().hasChanges, isFalse);
  });

  test('Phone refresh queue capacity 48, overflow=true', () {
    final queue = PhoneRefreshQueue(maxScopedChanges:48);
    for (var i = 0; i < 49; i++) {
      queue.add(StorageChangeNotice(mediaUris:['content://media/$i'], requiresFullRefresh:false));
      queue.add(StorageChangeNotice(mediaUris:['content://media/$i'], requiresFullRefresh:false));
    }
    expect(queue.hasPending, isTrue);
    final batch = queue.take();
    expect(batch.requiresFullRefresh, true);
    expect(batch.mediaUris, hasLength(0));
    expect(batch.paths, isEmpty);
    expect(queue.hasPending, isFalse);
    expect(queue.take().hasChanges, isFalse);
  });

  test('Phone refresh queue capacity 64, overflow=false', () {
    final queue = PhoneRefreshQueue(maxScopedChanges:64);
    for (var i = 0; i < 64; i++) {
      queue.add(StorageChangeNotice(mediaUris:['content://media/$i'], requiresFullRefresh:false));
      queue.add(StorageChangeNotice(mediaUris:['content://media/$i'], requiresFullRefresh:false));
    }
    expect(queue.hasPending, isTrue);
    final batch = queue.take();
    expect(batch.requiresFullRefresh, false);
    expect(batch.mediaUris, hasLength(64));
    expect(batch.paths, isEmpty);
    expect(queue.hasPending, isFalse);
    expect(queue.take().hasChanges, isFalse);
  });

  test('Phone refresh queue capacity 64, overflow=true', () {
    final queue = PhoneRefreshQueue(maxScopedChanges:64);
    for (var i = 0; i < 65; i++) {
      queue.add(StorageChangeNotice(mediaUris:['content://media/$i'], requiresFullRefresh:false));
      queue.add(StorageChangeNotice(mediaUris:['content://media/$i'], requiresFullRefresh:false));
    }
    expect(queue.hasPending, isTrue);
    final batch = queue.take();
    expect(batch.requiresFullRefresh, true);
    expect(batch.mediaUris, hasLength(0));
    expect(batch.paths, isEmpty);
    expect(queue.hasPending, isFalse);
    expect(queue.take().hasChanges, isFalse);
  });

  test('Phone refresh queue capacity 100, overflow=false', () {
    final queue = PhoneRefreshQueue(maxScopedChanges:100);
    for (var i = 0; i < 100; i++) {
      queue.add(StorageChangeNotice(mediaUris:['content://media/$i'], requiresFullRefresh:false));
      queue.add(StorageChangeNotice(mediaUris:['content://media/$i'], requiresFullRefresh:false));
    }
    expect(queue.hasPending, isTrue);
    final batch = queue.take();
    expect(batch.requiresFullRefresh, false);
    expect(batch.mediaUris, hasLength(100));
    expect(batch.paths, isEmpty);
    expect(queue.hasPending, isFalse);
    expect(queue.take().hasChanges, isFalse);
  });

  test('Phone refresh queue capacity 100, overflow=true', () {
    final queue = PhoneRefreshQueue(maxScopedChanges:100);
    for (var i = 0; i < 101; i++) {
      queue.add(StorageChangeNotice(mediaUris:['content://media/$i'], requiresFullRefresh:false));
      queue.add(StorageChangeNotice(mediaUris:['content://media/$i'], requiresFullRefresh:false));
    }
    expect(queue.hasPending, isTrue);
    final batch = queue.take();
    expect(batch.requiresFullRefresh, true);
    expect(batch.mediaUris, hasLength(0));
    expect(batch.paths, isEmpty);
    expect(queue.hasPending, isFalse);
    expect(queue.take().hasChanges, isFalse);
  });

  group('WhatsApp documents missing from MediaStore', () {
    late Directory root;
    setUp(() async { root = Directory(await (await Directory.systemTemp.createTemp('docsgrid_whatsapp_')).resolveSymbolicLinks()); });
    tearDown(() async { await root.delete(recursive:true); });

    File write(String path, String bytes) {
      final file=File('${root.path}/$path');
      file.parent.createSync(recursive:true);
      file.writeAsStringSync(bytes);
      return file;
    }
    Future<List<Map<String,Object?>>> scan({
      List<Map<String,Object?>> indexed=const [],
      GridStorageBoundary? boundary,
      List<Map<String,String>>? roots,
      Map<String,Object?> volumes=const {},
    }) => PhoneWhatsAppPdfDiscovery.supplement(
      roots:roots??[{'uri':root.uri.toString(),'name':'Internal storage'}],
      volumes:volumes,indexed:indexed,boundary:boundary??GridStorageBoundary());

    for(final folder in PhoneWhatsAppPdfDiscovery.documentFolders) {
      test('Find unindexed PDF in $folder, including Sent and nested uppercase files', () async {
        final original=write('$folder/Policy.pdf','%PDF-1.4 policy');
        final sent=write('$folder/Sent/Invoice.PDF','%PDF-1.4 invoice');
        write('$folder/.nomedia','');
        write('$folder/not-a-document.jpg','photo');
        write('$folder/.Trash/Removed.pdf','%PDF-1.4 trash');
        final result=await scan();
        expect(result.map((r)=>r['uri']),unorderedEquals([original.uri.toString(),sent.uri.toString()]));
        expect(result.singleWhere((r)=>r['name']=='Policy.pdf')['folderPath'],'Internal/$folder');
        expect(result.singleWhere((r)=>r['name']=='Invoice.PDF')['folderPath'],'Internal/$folder/Sent');
        expect(result.every((r)=>r['sizeKnown']==true && r['volumeName']=='external_primary'),isTrue);
        expect(result.singleWhere((r)=>r['name']=='Policy.pdf')['sizeBytes'],original.lengthSync());
        expect(original.readAsStringSync(),'%PDF-1.4 policy');
        expect(sent.readAsStringSync(),'%PDF-1.4 invoice');
      });
    }

    test('MediaStore locator wins only for the same folder and filename, not another PDF with the same name', () async {
      final folder=PhoneWhatsAppPdfDiscovery.documentFolders.first;
      final indexedFile=write('$folder/Policy.pdf','%PDF-1.4 indexed');
      final another=write('$folder/Sent/Policy.pdf','%PDF-1.4 independent');
      final indexed=pdf('content://media/external_primary/file/10','Policy.pdf',folder:'Internal/$folder');
      expect((await scan(indexed:[indexed])).single['uri'],another.uri.toString());
      expect(indexedFile.readAsStringSync(),'%PDF-1.4 indexed');
      expect((await scan()).map((r)=>r['uri']),unorderedEquals([indexedFile.uri.toString(),another.uri.toString()]));
    });

    test('Never expose managed Grid subfolder, non-granted SAF path or symbolic links', () async {
      final folder=PhoneWhatsAppPdfDiscovery.documentFolders.first;
      final managed=write('$folder/Managed/Private.pdf','%PDF-1.4 managed');
      final visible=write('$folder/Visible.pdf','%PDF-1.4 visible');
      // The non-granted fixture must actually be outside the granted root.
      // An arbitrary folder INSIDE that root must now be discovered.
      final external = await Directory.systemTemp.createTemp('docsgrid_ungranted_');
      addTearDown(() => external.delete(recursive: true));
      final outside = File('${external.path}/Outside.pdf')
        ..writeAsStringSync('%PDF-1.4 outside');
      final ordinary = write('Unrelated/Inside.pdf','%PDF-1.4 ordinary');
      Link('${visible.parent.path}/Alias.pdf').createSync(outside.path);
      Link('${visible.parent.path}/AliasDirectory').createSync(outside.parent.path);
      final result=await scan(boundary:GridStorageBoundary(activeRootUri:managed.parent.uri.toString()),
        roots:[{'uri':root.uri.toString(),'name':'Internal'}, {'uri':'content://fixture/whatsapp','name':'SAF'}]);
      expect(result.map((r) => r['uri']),
        unorderedEquals([visible.uri.toString(), ordinary.uri.toString()]));
      expect(managed.existsSync(),isTrue);
      expect(outside.existsSync(),isTrue);
    });

    test('New download appears without an index generation change; removed download disappears', () async {
      final folder=PhoneWhatsAppPdfDiscovery.documentFolders[2];
      expect(await scan(),isEmpty);
      final original=write('$folder/New.pdf','%PDF-1.4 new');
      final result=await scan();
      expect(result.single['uri'],original.uri.toString());
      original.deleteSync();
      expect(await scan(),isEmpty);
    });

    test('Independent removable volume retains its own label and does not collapse equal names', () async {
      final folder=PhoneWhatsAppPdfDiscovery.documentFolders.first;
      final internal=write('$folder/Policy.pdf','%PDF-1.4 internal');
      final sd=write('SD/$folder/Policy.pdf','%PDF-1.4 sd');
      final result=await scan(roots:[{'uri':root.uri.toString(),'name':'Internal'},
        {'uri':Directory('${root.path}/SD').uri.toString(),'name':'External storage 1'}],
        volumes:{'sd':{'label':'External storage 3'}});
      expect(result.map((r)=>r['uri']),unorderedEquals([internal.uri.toString(),sd.uri.toString()]));
      expect(result.singleWhere((r)=>r['uri']==sd.uri.toString())['folderPath'],'External storage 3/$folder');
    });
  });

}
