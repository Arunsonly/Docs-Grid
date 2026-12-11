import 'dart:io';
import 'dart:convert';
import 'package:crypto/crypto.dart';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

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
      final uri = 'content://com.example.documents/tree/${List<String>.filled(180, 'nested-folder-with-a-long-name').join('/')}';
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


  testWidgets('A verified cached preview is reused without opening a PDF renderer', (tester) async {
    final root = Directory.systemTemp.createTempSync('docsgrid_preview_fixture_');
    addTearDown(() => root.deleteSync(recursive: true));
    const paths = MethodChannel('plugins.flutter.io/path_provider');
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(paths, (call) async {
      if (call.method == 'getApplicationSupportDirectory' || call.method == 'getTemporaryDirectory') {
        return root.path;
      }
      throw MissingPluginException(call.method);
    });
    addTearDown(() => messenger.setMockMethodCallHandler(paths, null));
    final source = File('${root.path}/source.pdf')..writeAsStringSync('%PDF-1.4 fixture');
    final bytes = source.lengthSync();
    final fingerprint = 'file:$bytes:${source.lastModifiedSync().microsecondsSinceEpoch}';
    final directory = Directory('${root.path}/docsgrid/Cache/Thumbnails')..createSync(recursive: true);
    final cached = File('${directory.path}/${thumbnailCacheFileName(
        documentId: 'cached-fixture', storagePath: source.path,
        sizeBytes: bytes, fingerprint: fingerprint)}');
    cached.writeAsBytesSync(base64Decode('iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+aQioAAAAASUVORK5CYII='));
    final originalBytes = source.readAsBytesSync();
    final originalModified = cached.lastModifiedSync();
    await tester.pumpWidget(MaterialApp(home: Scaffold(body: DocumentThumbnail(
      documentId: 'cached-fixture', storagePath: source.path, sizeBytes: bytes,
    ))));
    for (var attempt = 0; attempt < 100 && find.byType(Image).evaluate().isEmpty; attempt++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
      await tester.pump(const Duration(milliseconds: 20));
    }
    expect(find.byType(Image), findsOneWidget);
    final image = tester.widget<Image>(find.byType(Image));
    expect((image.image as FileImage).file.path, cached.path);
    expect(cached.lastModifiedSync(), originalModified);
    expect(source.readAsBytesSync(), originalBytes);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pumpAndSettle();
  });

  testWidgets('Missing PDF preview stays a placeholder and does not create a library file', (tester) async {
    final root = Directory.systemTemp.createTempSync('docsgrid_missing_preview_');
    addTearDown(() => root.deleteSync(recursive: true));
    const paths = MethodChannel('plugins.flutter.io/path_provider');
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(paths, (call) async {
      if (call.method == 'getApplicationSupportDirectory') return root.path;
      throw MissingPluginException(call.method);
    });
    addTearDown(() => messenger.setMockMethodCallHandler(paths, null));
    final source = File('${root.path}/missing.pdf');
    await tester.pumpWidget(MaterialApp(home: Scaffold(body: DocumentThumbnail(
      documentId: 'missing-fixture', storagePath: source.path, sizeBytes: 100,
    ))));
    for (var attempt = 0; attempt < 100 && find.byTooltip('PDF preview unavailable').evaluate().isEmpty; attempt++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
      await tester.pump(const Duration(milliseconds: 20));
    }
    expect(find.byTooltip('PDF preview unavailable'), findsOneWidget);
    expect(find.byType(Image), findsNothing);
    expect(source.existsSync(), isFalse);
    expect(root.listSync(), isEmpty);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });


  testWidgets('An uncached local PDF survives unavailable native rendering', (tester) async {
    final root = Directory.systemTemp.createTempSync('docsgrid_uncached_preview_');
    addTearDown(() => root.deleteSync(recursive: true));
    const paths = MethodChannel('plugins.flutter.io/path_provider');
    const renderer = MethodChannel('io.scer.pdf_renderer');
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    var nativeCalls = 0;
    messenger.setMockMethodCallHandler(paths, (call) async {
      if (call.method == 'getApplicationSupportDirectory' ||
          call.method == 'getTemporaryDirectory') {
        return root.path;
      }
      throw MissingPluginException(call.method);
    });
    messenger.setMockMethodCallHandler(renderer, (call) async {
      nativeCalls++;
      throw MissingPluginException(call.method);
    });
    addTearDown(() {
      messenger.setMockMethodCallHandler(paths, null);
      messenger.setMockMethodCallHandler(renderer, null);
    });
    final source = File('${root.path}/uncached.pdf')
      ..writeAsStringSync('%PDF-1.4 uncached fixture');
    final bytes = source.readAsBytesSync();
    await tester.pumpWidget(MaterialApp(home: Scaffold(body: DocumentThumbnail(
      documentId: 'uncached-renderer-fixture', storagePath: source.path,
      sizeBytes: bytes.length,
    ))));
    for (var attempt = 0; attempt < 100 &&
        find.byTooltip('PDF preview unavailable').evaluate().isEmpty; attempt++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
      await tester.pump(const Duration(milliseconds: 20));
    }
    expect(find.byTooltip('PDF preview unavailable'), findsOneWidget);
    expect(find.byType(Image), findsNothing);
    if (Platform.isLinux) {
      expect(nativeCalls, 0, reason: 'Do not call an unsupported PDF renderer');
    }
    expect(source.readAsBytesSync(), bytes);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });

  group('Verified cache adoption and bounded storage', () {
    final png = base64Decode('iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+aQioAAAAASUVORK5CYII=');
    const paths = MethodChannel('plugins.flutter.io/path_provider');
    const storage = MethodChannel('docsgrid/storage');
    late Directory root;
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    setUp(() {
      root = Directory.systemTemp.createTempSync('docsgrid_verified_cache_');
      messenger.setMockMethodCallHandler(paths, (call) async {
        if (call.method == 'getApplicationSupportDirectory' || call.method == 'getTemporaryDirectory') {
          return root.path;
        }
        throw MissingPluginException(call.method);
      });
    });
    tearDown(() {
      messenger.setMockMethodCallHandler(paths, null);
      messenger.setMockMethodCallHandler(storage, null);
      if (root.existsSync()) root.deleteSync(recursive: true);
    });
    Future<void> until(WidgetTester tester, bool Function() condition) async {
      for (var i = 0; i < 150 && !condition(); i++) {
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
        await tester.pump(const Duration(milliseconds: 20));
      }
      expect(condition(), isTrue);
    }

    testWidgets('Legacy digest preview is adopted after byte verification and old cache entries are evicted without deleting PDFs', (tester) async {
      final source = File('${root.path}/policy.pdf')..writeAsStringSync('%PDF-1.4 verified original');
      final size = source.lengthSync();
      final digest = sha256.convert(source.readAsBytesSync()).toString();
      final fingerprint = 'file:$size:${source.lastModifiedSync().microsecondsSinceEpoch}';
      final cache = Directory('${root.path}/docsgrid/Cache/Thumbnails')..createSync(recursive: true);
      final legacy = Directory('${root.path}/docsgrid/thumbnails')..createSync(recursive: true);
      final old = File('${legacy.path}/cache_adoption_${size}_$digest.png')..writeAsBytesSync(png);
      final target = File('${cache.path}/${thumbnailCacheFileName(documentId:'cache-adoption', storagePath:source.path,sizeBytes:size,fingerprint:fingerprint)}');
      // Previous filename normalization preserves hyphens.
      final legacyFile = old.renameSync('${legacy.path}/cache-adoption_${size}_$digest.png');
      final corrupt = target..writeAsBytesSync(List.filled(80, 0));
      final expired = File('${cache.path}/older.png');
      final large = File('${cache.path}/newer.png');
      for (final file in [expired, large]) {
        final handle = file.openSync(mode: FileMode.write);
        handle.truncateSync(300 * 1024 * 1024);
        handle.closeSync();
      }
      expired.setLastModifiedSync(DateTime(2020));
      large.setLastModifiedSync(DateTime(2021));
      final unrelated = File('${cache.path}/original.pdf')..writeAsStringSync('leave intact');
      await tester.pumpWidget(MaterialApp(home: Scaffold(body: DocumentThumbnail(
        documentId:'cache-adoption', storagePath:source.path,sizeBytes:size,
      ))));
      await until(tester, () => find.byType(Image).evaluate().length == 1);
      await until(tester, () => !expired.existsSync());
      expect((tester.widget<Image>(find.byType(Image)).image as FileImage).file.path, corrupt.path);
      expect(target.readAsBytesSync(), png);
      expect(legacyFile.readAsBytesSync(), png);
      expect(large.existsSync(), isTrue);
      expect(unrelated.readAsStringSync(), 'leave intact');
      expect(source.readAsStringSync(), '%PDF-1.4 verified original');
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pumpAndSettle();
    });

    testWidgets('Provider cache miss coalesces identical requests and deletes only its private staging file', (tester) async {
      final source = File('${root.path}/provider.pdf')..writeAsStringSync('%PDF-1.4 provider');
      final size = source.lengthSync();
      final digest = sha256.convert(source.readAsBytesSync()).toString();
      const uri = 'content://fixture/provider';
      const id = 'provider-coalesced';
      final legacy = Directory('${root.path}/docsgrid/thumbnails')..createSync(recursive:true);
      final old = File('${legacy.path}/${id}_${size}_$digest.png')..writeAsBytesSync(png);
      final staged = <String>[];
      messenger.setMockMethodCallHandler(storage, (call) async {
        if (call.method != 'copyPdfToPath') throw MissingPluginException(call.method);
        final a = call.arguments as Map;
        expect(a['sourceUri'], uri);
        final target = a['destinationPath'] as String;
        staged.add(target);
        source.copySync(target);
        return true;
      });
      Widget item() => DocumentThumbnail(documentId:id,storagePath:uri,sizeBytes:size,sourceLastModifiedMillis:12345);
      await tester.pumpWidget(MaterialApp(home:Scaffold(body:Row(children:[item(),item()]))));
      await until(tester, () => find.byType(Image).evaluate().length == 2);
      expect(staged, hasLength(1));
      expect(File(staged.single).existsSync(), isFalse);
      final key = thumbnailCacheFileName(documentId:id,storagePath:uri,sizeBytes:size,fingerprint:'provider:$size:12345');
      for (final image in tester.widgetList<Image>(find.byType(Image))) {
        expect((image.image as FileImage).file.path, '${root.path}/docsgrid/Cache/Thumbnails/$key');
      }
      expect(old.readAsBytesSync(), png);
      expect(source.readAsStringSync(), '%PDF-1.4 provider');
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pumpAndSettle();
    });

    testWidgets('Provider denial after partial staging removes only that partial file', (tester) async {
      final original = File('${root.path}/original.pdf')..writeAsStringSync('%PDF-1.4 original');
      String? pending;
      messenger.setMockMethodCallHandler(storage, (call) async {
        if (call.method != 'copyPdfToPath') throw MissingPluginException(call.method);
        pending = (call.arguments as Map)['destinationPath'] as String;
        File(pending!).writeAsStringSync('partial copy');
        return false;
      });
      await tester.pumpWidget(const MaterialApp(home:Scaffold(body:DocumentThumbnail(
        documentId:'partial-denied',storagePath:'content://fixture/denied',sizeBytes:100,
      ))));
      await until(tester, () => find.byTooltip('PDF preview unavailable').evaluate().isNotEmpty);
      expect(pending,isNotNull);
      expect(File(pending!).existsSync(),isFalse);
      expect(original.readAsStringSync(),'%PDF-1.4 original');
      expect(find.byType(Image),findsNothing);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pumpAndSettle();
    });
  });

}
