import 'dart:io';

import 'package:docs_grid/features/documents/presentation/document_thumbnail.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('cached thumbnail hits do not write timestamps or trigger repeated sweeps', () {
    final source = File('lib/features/documents/presentation/document_thumbnail.dart').readAsStringSync();
    expect(source, isNot(contains('setLastModified(')));
    expect(source, contains('if (written) _cacheWrites++'));
    expect(source, contains('_initialMaintenanceDone && _cacheWrites < 32'));
    expect(source, contains('_recentAccess.length > 4096'));
    expect(source, contains('if (!written) return;'));
    final hit = source.indexOf('DOCSGRID_THUMBNAIL revision_hit');
    final copy = source.indexOf('await StorageLocationService.instance.copyPdfToPath(', hit);
    expect(hit, greaterThan(-1));
    expect(copy, greaterThan(hit));
    expect(source.substring(hit, copy), contains('return cached;'));
    expect(source, contains('nativeRevision == await _stableNativeRevision(source)'));
    expect(source, contains(r"cacheFor('sha:$actualDigest:$localFingerprint')"));
  });
  group('Android stable source revision', () {
    test('missing metadata never trusts a stored SHA', () {
      expect(thumbnailRevisionFingerprint(null, 'old-digest'), isNull);
      expect(thumbnailRevisionFingerprint('', 'old-digest'), isNull);
    });
    test('revision and stored digest independently invalidate a preview', () {
      final a = thumbnailRevisionFingerprint('v1:1:2:100:10:10:10000', 'old');
      expect(thumbnailRevisionFingerprint('v1:1:2:100:10:10:10000', 'old'), a);
      expect(thumbnailRevisionFingerprint('v1:1:2:100:10:11:10000', 'old'), isNot(a));
      expect(thumbnailRevisionFingerprint('v1:1:3:100:10:10:10000', 'old'), isNot(a));
      expect(thumbnailRevisionFingerprint('v1:1:2:100:10:10:10000', 'new'), isNot(a));
    });
  });
  group('PDF thumbnail cache keys', () {
    test('long Phone content URIs produce short, safe cache filenames', () {
      final uri = 'content://com.example.documents/tree/' +
          List<String>.filled(180, 'nested-folder-with-a-long-name').join('/');
      final name = thumbnailCacheFileName(
        documentId: 'phone_$uri',
        storagePath: uri,
        sizeBytes: 2000000,
        fingerprint: 'provider:2000000:1794811200000',
      );
      expect(name.length, lessThan(100));
      expect(name.endsWith('.png'), isTrue);
      expect(name.contains('/'), isFalse);
      expect(name.contains('\\'), isFalse);
    });

    test('keys are stable and separate sources, sizes and revisions', () {
      String key(String path, int size, String revision) =>
          thumbnailCacheFileName(
            documentId: 'phone_$path',
            storagePath: path,
            sizeBytes: size,
            fingerprint: revision,
          );
      const source = 'content://example/document/42';
      final original = key(source, 1024, 'provider:1024:1700000000000');
      expect(key(source, 1024, 'provider:1024:1700000000000'), original);
      expect(key(source, 1024, 'provider:1024:1700000001000'), isNot(original));
      expect(key(source, 2048, 'provider:2048:1700000000000'), isNot(original));
      expect(key('content://example/document/43', 1024,
          'provider:1024:1700000000000'), isNot(original));
    });
  });

  group('Phone PDF modification times', () {
    test('supports indexed milliseconds and persisted ISO-8601 dates', () {
      expect(thumbnailModifiedMillis(1700000000000), 1700000000000);
      expect(thumbnailModifiedMillis('1700000000000'), 1700000000000);
      expect(
        thumbnailModifiedMillis('2023-11-14T22:13:20.000Z'),
        1700000000000,
      );
    });
    test('ignores missing or unusable modification times', () {
      expect(thumbnailModifiedMillis(null), isNull);
      expect(thumbnailModifiedMillis(0), isNull);
      expect(thumbnailModifiedMillis('invalid'), isNull);
      expect(thumbnailModifiedMillis(-1), isNull);
    });
  });
  group('Android PDF source staging', () {
    test('stages Android SAF, MediaStore and shared-storage file URIs', () {
      expect(thumbnailUsesNativeStaging(
        'content://com.android.providers.media.documents/document/412'), isTrue);
      expect(thumbnailUsesNativeStaging(
        'file:///storage/emulated/0/Documents/DocsGrid/policy.pdf'), isTrue);
      expect(thumbnailUsesNativeStaging(
        '/data/user/0/com.docsgrid/files/local.pdf'), isFalse);
    });
  });

}
