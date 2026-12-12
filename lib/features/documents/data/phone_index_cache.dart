import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:path_provider/path_provider.dart';

import 'package:shared_preferences/shared_preferences.dart';

import '../../../core/storage/storage_location_service.dart';

import 'phone_resource_policy.dart';

typedef PhoneCacheRows = List<Map<String, Object?>>;

/// Cache work is owned by the storage-scoped scan coordinator. The live
/// immutable inventory is borrowed, not copied. No timer or background worker.
class PhoneIndexCache {
  static const storageKey = 'docsgrid_phone_storage_index_v1';
  static const fileName = 'phone_storage_index.json';

  // Large JSON strings otherwise stay resident in both Dart and Android
  // preferences for the process lifetime. Keep only a marker in preferences.
  static const _disk = 'phone-index-file-v1';
  final Future<Directory> Function() _directory;
  final PhoneResourcePolicy? resources;
  PhoneIndexCache({Future<Directory> Function()? directory, this.resources})
    : _directory = directory ?? getTemporaryDirectory;

  Future<File> _file() async => File('${(await _directory()).path}/$fileName');

  Future<String?> readLocal() async {
    final raw = (await SharedPreferences.getInstance()).getString(storageKey);
    if (raw != _disk) return raw;
    try {
      return await (await _file()).readAsString();
    } catch (_) {
      // OS cache eviction is a miss. The portable copy remains eligible.
      return null;
    }
  }

  Future<File?> _writeLarge(
    _CacheSave request,
    Map<String, Object?> header,
  ) async {
    final file = await _file();
    final temp = File('${file.path}.tmp');
    try {
      final handle = await temp.open(mode: FileMode.write);
      try {
        final prefix = jsonEncode(header);
        await handle.writeString(
          '${prefix.substring(0, prefix.length - 1)},"entries":[',
        );
        final rows = request.rows;
        var i = 0;
        while (i < rows.length) {
          if (!request.isCurrent()) return null;
          final limit = resources?.jsonLimit ?? 256;
          final end = i + limit < rows.length ? i + limit : rows.length;
          final batch = jsonEncode(rows.sublist(i, end));
          if (i != 0) await handle.writeString(',');
          await handle.writeString(batch.substring(1, batch.length - 1));
          i = end;
        }
        await handle.writeString(']}');
        await handle.flush();
      } finally {
        await handle.close();
      }
      if (!request.isCurrent()) return null;
      return await temp.rename(file.path);
    } finally {
      if (await temp.exists()) await temp.delete();
    }
  }

  Future<PhoneCacheRows?>? _reading;
  String? _readScope;
  int? _readRevision;
  int _readEpoch = 0;
  WeakReference<PhoneCacheRows>? _readRows;
  Completer<void>? _writing;
  _CacheSave? _pending;
  _SavedCache? _saved;

  void invalidateRead() {
    _readEpoch++;
    _readRows = null;
  }

  void clear() {
    invalidateRead();
    _saved = null;
    _pending = null;
  }

  Future<PhoneCacheRows?> load({
    required String scope,
    required int revision,
    required Future<PhoneCacheRows?> Function() read,
  }) async {
    while (true) {
      final writing = _writing;
      if (writing != null) {
        await writing.future;
        continue;
      }
      final reading = _reading;
      if (reading != null) {
        if (_readScope == scope && _readRevision == revision) {
          return reading;
        }
        try {
          await reading;
        } catch (_) {}
        continue;
      }
      final cached = _readScope == scope && _readRevision == revision
          ? _readRows?.target
          : null;
      if (cached != null) return cached;
      _readScope = scope;
      _readRevision = revision;
      _readRows = null;
      final epoch = _readEpoch;
      final future = Future<PhoneCacheRows?>.sync(read);
      _reading = future;
      try {
        final rows = await future;
        if (rows != null && epoch == _readEpoch) {
          _readRows = WeakReference(rows);
        }
        return rows;
      } finally {
        if (identical(_reading, future)) _reading = null;
      }
    }
  }

  /// One active write plus at most one pending newest verified revision.
  /// Every caller waits for the same bounded drain; no per-event payloads.
  Future<void> save({
    required StorageLocationService storage,
    required String scope,
    required String rootSignature,
    required String boundarySignature,
    required PhoneCacheRows rows,
    required Map<String, Object?> volumes,
    required int sequence,
    required Future<bool> Function() validate,
    required bool Function() isCurrent,
  }) {
    if (!isCurrent()) return Future<void>.value();
    final request = _CacheSave(
      storage,
      scope,
      rootSignature,
      boundarySignature,
      rows,
      volumes,
      sequence,
      validate,
      isCurrent,
    );
    final pending = _pending;
    if (pending == null || sequence >= pending.sequence) {
      _pending = request;
    }
    final active = _writing;
    if (active != null) return active.future;
    final done = Completer<void>();
    _writing = done;
    invalidateRead();
    unawaited(_drain(done));
    return done.future;
  }

  Future<void> _drain(Completer<void> done) async {
    try {
      // Finish an already-started read before serializing a new snapshot.
      final reading = _reading;
      if (reading != null) {
        try {
          await reading;
        } catch (_) {}
      }
      while (_pending != null) {
        final request = _pending!;
        _pending = null;
        try {
          await _saveOne(request);
        } catch (_) {
          // A cache failure must never poison future writes or live browsing.
          _saved = null;
        }
      }
    } finally {
      _writing = null;
      done.complete();
    }
  }

  Future<void> _saveOne(_CacheSave request) async {
    if (!request.isCurrent() || !await request.validate()) return;
    final prefs = await SharedPreferences.getInstance();
    String? parent;
    try {
      final locations = await request.storage
          .portableDataLocationsIfAvailable();
      parent = locations['folderIndexUri'];
    } catch (_) {
      // Preserve the independent app-local fast cache.
    }
    if (!request.isCurrent()) return;
    final previous = _saved;
    final unchanged =
        previous != null &&
        previous.scope == request.scope &&
        identical(previous.rows.target, request.rows) &&
        _jsonEqual(previous.volumes, request.volumes) &&
        previous.parent == parent;
    final localValue = prefs.getString(storageKey);
    if (unchanged && localValue != null) {
      if (localValue != _disk || await (await _file()).exists()) {
        if (parent == null) return;
        try {
          // Do not assume a deleted portable cache still exists.
          await request.storage.findChildUri(parentUri: parent, name: fileName);
          if (request.isCurrent()) return;
        } catch (_) {
          // A missing/unavailable destination needs a real save attempt.
        }
      }
    }
    if (!request.isCurrent()) return;
    _saved = null;
    final header = <String, Object?>{
      'rootSignature': request.rootSignature,
      'gridRootSignature': request.boundarySignature,
      'mediaStoreVolumes': request.volumes,
      'cachedAtUtc': DateTime.now().toUtc().toIso8601String(),
    };
    File? disk;
    if (request.rows.length >= 1024) {
      try {
        disk = await _writeLarge(request, header);
      } catch (_) {
        // Preserve the legacy save path if the cache directory is unavailable.
      }
    }
    if (!request.isCurrent()) return;
    final payload = disk == null
        ? jsonEncode({...header, 'entries': request.rows})
        : _disk;
    final local =
        localValue == _disk && disk != null ||
        await prefs.setString(storageKey, payload);
    if (!request.isCurrent()) return;
    if (parent != null) {
      final contents = disk == null ? payload : await disk.readAsString();
      if (!request.isCurrent()) return;
      await request.storage.writeTextFile(
        parentUri: parent,
        name: fileName,
        contents: contents,
      );
    }
    if (local && request.isCurrent()) {
      _saved = _SavedCache(
        request.scope,
        WeakReference(request.rows),
        request.volumes,
        parent,
      );
    }
  }

  // Volume metadata is small and nested. Compare it without serializing
  // another JSON string or hashing all the PDF rows.
  static bool _jsonEqual(Object? a, Object? b) {
    if (identical(a, b)) return true;
    if (a is Map && b is Map) {
      if (a.length != b.length) return false;
      for (final key in a.keys) {
        if (!b.containsKey(key) || !_jsonEqual(a[key], b[key])) return false;
      }
      return true;
    }
    if (a is List && b is List) {
      if (a.length != b.length) return false;
      for (var i = 0; i < a.length; i++) {
        if (!_jsonEqual(a[i], b[i])) return false;
      }
      return true;
    }
    return a == b;
  }
}

class _CacheSave {
  const _CacheSave(
    this.storage,
    this.scope,
    this.rootSignature,
    this.boundarySignature,
    this.rows,
    this.volumes,
    this.sequence,
    this.validate,
    this.isCurrent,
  );
  final StorageLocationService storage;
  final String scope;
  final String rootSignature;
  final String boundarySignature;
  final PhoneCacheRows rows;
  final Map<String, Object?> volumes;
  final int sequence;
  final Future<bool> Function() validate;
  final bool Function() isCurrent;
}

class _SavedCache {
  const _SavedCache(this.scope, this.rows, this.volumes, this.parent);
  final String scope;
  final WeakReference<PhoneCacheRows> rows;
  final Map<String, Object?> volumes;
  final String? parent;
}
