import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:docs_grid/features/documents/data/phone_direct_row.dart';
import 'package:docs_grid/core/storage/storage_location_service.dart';
import 'package:docs_grid/features/documents/data/phone_index_cache.dart';
import 'package:docs_grid/features/documents/data/phone_media_row.dart';
import 'package:docs_grid/features/documents/data/phone_shared_inventory.dart';
import 'package:docs_grid/features/documents/data/phone_resource_policy.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _CacheStorage extends StorageLocationService {
  _CacheStorage() : super.forTesting(TargetPlatform.android);
  String? parent = 'file:///cache';
  String? contents;
  int writes = 0;
  bool fail = false;
  Completer<void>? writeStarted;
  Completer<void>? releaseWrite;

  @override
  Future<Map<String, String>> portableDataLocationsIfAvailable() async =>
      {'folderIndexUri': ?parent};

  @override
  Future<String> findChildUri({
    required String parentUri, required String name,
  }) async {
    if (contents == null) throw StateError('missing cache');
    return '$parentUri/$name';
  }

  @override
  Future<String> writeTextFile({
    required String parentUri, required String name, required String contents,
  }) async {
    writes++;
    final started = writeStarted;
    if (started != null && !started.isCompleted) started.complete();
    final release = releaseWrite;
    if (release != null) await release.future;
    if (fail) throw StateError('write failed');
    this.contents = contents;
    return '$parentUri/$name';
  }
}

PhoneCacheRows rows(String name) =>
    List<Map<String, Object?>>.unmodifiable([
      Map<String, Object?>.unmodifiable({'name': name, 'uri': 'file:///$name'}),
    ]);

Future<void> _save(PhoneIndexCache cache, _CacheStorage storage,
    PhoneCacheRows entries, int sequence, {
    bool Function()? current, Future<bool> Function()? validate,
    Map<String, Object?> volumes = const {},
    String scope = 'scope',
}) => cache.save(
      storage: storage, scope: scope, rootSignature: 'root',
      boundarySignature: 'boundary', rows: entries, volumes: volumes,
      sequence: sequence, validate: validate ?? () async => true,
      isCurrent: current ?? () => true,
    );

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() => SharedPreferences.setMockInitialValues({}));

  test('pressure during a large cache write preserves every record', () async {
    final dir = await Directory.systemTemp.createTemp('pressure-cache-');
    addTearDown(() => dir.delete(recursive: true));
    final policy = PhoneResourcePolicy();
    addTearDown(policy.dispose);
    final cache = PhoneIndexCache(directory: () async => dir, resources: policy);
    final storage = _CacheStorage();
    final data = List.generate(1501, (i) => PhoneDirectRow(
        'file-$i.pdf', 'file:///a/$i.pdf', 'Internal/a', 'external_primary', i, 123));
    var checks = 0;
    await _save(cache, storage, data, 1, current: () {
      if (++checks == 7) {
        policy.didHaveMemoryPressure();
      }
      return true;
    });
    expect(policy.underPressure, isTrue);
    expect(checks, greaterThan(10));
    expect(await cache.readLocal(), storage.contents);
    final decoded = jsonDecode(storage.contents!) as Map;
    expect(decoded['entries'], data);
    expect(dir.listSync(), hasLength(1));
  });

  test('mixed compact rows survive a pressure-limited disk write and cold reload', () async {
    final dir = await Directory.systemTemp.createTemp('mixed-phone-cache-');
    addTearDown(() => dir.delete(recursive: true));
    final policy = PhoneResourcePolicy()..didHaveMemoryPressure();
    addTearDown(policy.dispose);
    final cache = PhoneIndexCache(directory: () async => dir, resources: policy);
    final storage = _CacheStorage();
    final original = List<Map<String, Object?>>.generate(2000, (i) {
      if (i.isEven) {
        return PhoneDirectRow('File-$i.pdf', 'file:///a/$i.pdf', 'Internal/a',
            'external_primary', i, 123);
      }
      return {
        'name': 'File-$i.pdf',
        'uri': 'content://media/external_primary/file/$i',
        'isDirectory': false,
        'sizeBytes': i,
        'sizeKnown': true,
        'lastModified': 123,
        'folderPath': 'Internal/a',
        'volumeName': 'external_primary',
        if (i % 4 == 1) 'generationModified': i,
      };
    });
    final data = PhoneSharedInventory.forStorage(storage).publish('scope', original);
    await _save(cache, storage, data, 1);
    final disk = await cache.readLocal();
    expect(disk, storage.contents);
    expect(dir.listSync(), hasLength(1));
    final entries = (jsonDecode(disk!) as Map)['entries'] as List;
    final restored = PhoneSharedInventory.forStorage(Object()).publish(
        'scope', entries.cast<Map<String, Object?>>());
    expect(restored.whereType<PhoneMediaRow>().length, 1000);
    expect(restored.whereType<PhoneDirectRow>().length, 1000);
    expect(jsonEncode(restored) == jsonEncode(original), isTrue);
  });

  test('large verified cache round-trips, survives eviction and shrinks', () async {
    final dir = await Directory.systemTemp.createTemp('phone-index-');
    addTearDown(() => dir.delete(recursive: true));
    final cache = PhoneIndexCache(directory: () async => dir);
    final storage = _CacheStorage();
    final data = List.generate(10000, (i) => PhoneDirectRow(
        'फ़ाइल-$i.pdf', 'file:///a/$i.pdf', 'Internal/a', 'external_primary', i, 123));
    await _save(cache, storage, data, 1);
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getString(PhoneIndexCache.storageKey)!.length, lessThan(100));
    expect(await cache.readLocal(), storage.contents);
    final decoded = jsonDecode(storage.contents!) as Map;
    expect(decoded['entries'], hasLength(10000));
    expect(jsonEncode(decoded['entries']), jsonEncode(data));
    expect(identical(PhoneDirectRow.freeze(data.first), data.first), isTrue);
    expect(() => data.first.clear(), throwsUnsupportedError);
    expect(() => data.first.remove('uri'), throwsUnsupportedError);
    expect(() => data.first['name'] = 'x', throwsUnsupportedError);
    expect(PhoneDirectRow.freeze({...data.first, 'isUnverified': true})
        ['isUnverified'], isTrue);
    await dir.listSync().single.delete();
    expect(await cache.readLocal(), isNull);
    await _save(cache, storage, data, 2);
    expect(await cache.readLocal(), storage.contents);
    await _save(cache, storage, rows('small.pdf'), 3);
    expect(await cache.readLocal(), prefs.getString(PhoneIndexCache.storageKey));
    expect(await cache.readLocal(), storage.contents);
  });

  test('superseded disk write preserves the verified snapshot', () async {
    final dir = await Directory.systemTemp.createTemp('phone-cancel-');
    addTearDown(() => dir.delete(recursive: true));
    final cache = PhoneIndexCache(directory: () async => dir);
    final storage = _CacheStorage()..parent = null;
    final data = List.filled(1025, rows('old.pdf').first);
    await _save(cache, storage, data, 1);
    final old = await cache.readLocal();
    expect(old, contains('old.pdf'));
    var checks = 0;
    await _save(cache, storage, List.filled(1025, rows('new.pdf').first),
        2, current: () => ++checks < 7);
    expect(await cache.readLocal(), old);
    expect(dir.listSync(), hasLength(1));
  });

  test('matching readers share one decoded result and invalidation reloads', () async {
    final cache = PhoneIndexCache();
    final gate = Completer<PhoneCacheRows?>();
    final data = rows('a.pdf');
    var reads = 0;
    Future<PhoneCacheRows?> read() {
      reads++;
      return gate.future;
    }
    final a = cache.load(scope: 'a', revision: 1, read: read);
    final b = cache.load(scope: 'a', revision: 1, read: read);
    gate.complete(data);
    expect(identical(await a, await b), isTrue);
    expect(identical(await cache.load(scope: 'a', revision: 1, read: read), data), isTrue);
    expect(reads, 1);
    cache.invalidateRead();
    await cache.load(scope: 'a', revision: 2, read: read);
    expect(reads, 2);
    await cache.load(scope: 'other', revision: 2, read: read);
    expect(reads, 3);
  });

  test('verified unchanged rows skip rewrite; changed volume and missing file retry', () async {
    final cache = PhoneIndexCache();
    final storage = _CacheStorage();
    final data = rows('a.pdf');
    await _save(cache, storage, data, 1, volumes: {'primary': {'version': 1}});
    await _save(cache, storage, data, 2, volumes: {'primary': {'version': 1}});
    expect(storage.writes, 1);
    await _save(cache, storage, data, 3, volumes: {'primary': {'version': 2}});
    expect(storage.writes, 2);
    storage.contents = null;
    await _save(cache, storage, data, 4, volumes: {'primary': {'version': 2}});
    expect(storage.writes, 3);
    final prefs = await SharedPreferences.getInstance();
    final decoded = jsonDecode(prefs.getString(PhoneIndexCache.storageKey)!) as Map;
    expect(decoded['entries'], data);
    expect(decoded['rootSignature'], 'root');
    expect(decoded['gridRootSignature'], 'boundary');
    expect(decoded['mediaStoreVolumes'], {'primary': {'version': 2}});
    expect(storage.contents, prefs.getString(PhoneIndexCache.storageKey));
  });

  test('one active and newest pending request, no obsolete snapshot overwrites', () async {
    final cache = PhoneIndexCache();
    final storage = _CacheStorage()
      ..writeStarted = Completer<void>()
      ..releaseWrite = Completer<void>();
    var current = 1;
    final first = _save(cache, storage, rows('a.pdf'), 1,
        current: () => current == 1);
    await storage.writeStarted!.future;
    current = 2;
    final second = _save(cache, storage, rows('b.pdf'), 2,
        current: () => current == 2);
    current = 3;
    final third = _save(cache, storage, rows('c.pdf'), 3,
        current: () => current == 3);
    storage.releaseWrite!.complete();
    await Future.wait([first, second, third]);
    expect(storage.writes, 2);
    expect((jsonDecode(storage.contents!) as Map)['entries'],
        rows('c.pdf'));
  });

  test('invalid scope and obsolete requests never write; failed portable save retries', () async {
    final cache = PhoneIndexCache();
    final storage = _CacheStorage();
    final data = rows('a.pdf');
    await _save(cache, storage, data, 1, validate: () async => false);
    await _save(cache, storage, data, 2, current: () => false);
    expect(storage.writes, 0);
    storage.fail = true;
    await _save(cache, storage, data, 3);
    expect(storage.writes, 1);
    storage.fail = false;
    await _save(cache, storage, data, 4);
    expect(storage.writes, 2);
    expect(storage.contents, isNotNull);
  });

  test('read failure releases shared lease and allows later recovery', () async {
    final cache = PhoneIndexCache();
    await expectLater(cache.load(scope: 'a', revision: 1,
        read: () async => throw StateError('bad JSON')), throwsStateError);
    final data = rows('valid.pdf');
    expect(identical(await cache.load(scope: 'a', revision: 1,
        read: () async => data), data), isTrue);
  });
}
