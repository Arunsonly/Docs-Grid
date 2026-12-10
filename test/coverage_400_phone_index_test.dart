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

  test('Incremental index: case-insensitive local path deletion', () {
    final a = pdf('content://a','A.pdf');
    final b = pdf('content://b','B.pdf');
    final existing = <Map<String,Object?>>[a,b];
    final result = PhonePdfDelta.apply(existing: existing, updates: <Map<String,Object?>>[], touchedMediaUris: <String>[], touchedLocalPaths: <String>['INTERNAL/DOWNLOAD/A.PDF']);
    expect(result.entries.map((row) => row['uri']), ['content://b']);
    expect(result.changed, true);
    expect(result.removed, hasLength(1));
    expect(result.added, hasLength(0));
    
    
    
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
}
