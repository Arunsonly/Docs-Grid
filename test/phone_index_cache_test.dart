import 'dart:async';
import 'dart:convert';

import 'package:docs_grid/core/storage/storage_location_service.dart';
import 'package:docs_grid/features/documents/data/phone_index_cache.dart';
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
      {if (parent != null) 'folderIndexUri': parent!};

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

Future<void> save(PhoneIndexCache cache, _CacheStorage storage,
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
    await save(cache, storage, data, 1, volumes: {'primary': {'version': 1}});
    await save(cache, storage, data, 2, volumes: {'primary': {'version': 1}});
    expect(storage.writes, 1);
    await save(cache, storage, data, 3, volumes: {'primary': {'version': 2}});
    expect(storage.writes, 2);
    storage.contents = null;
    await save(cache, storage, data, 4, volumes: {'primary': {'version': 2}});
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
    final first = save(cache, storage, rows('a.pdf'), 1,
        current: () => current == 1);
    await storage.writeStarted!.future;
    current = 2;
    final second = save(cache, storage, rows('b.pdf'), 2,
        current: () => current == 2);
    current = 3;
    final third = save(cache, storage, rows('c.pdf'), 3,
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
    await save(cache, storage, data, 1, validate: () async => false);
    await save(cache, storage, data, 2, current: () => false);
    expect(storage.writes, 0);
    storage.fail = true;
    await save(cache, storage, data, 3);
    expect(storage.writes, 1);
    storage.fail = false;
    await save(cache, storage, data, 4);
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
