import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';

import '../../../core/storage/grid_storage_boundary.dart';
import '../../../core/storage/storage_location_service.dart';
import 'phone_direct_row.dart';
import 'phone_scan_batch_budget.dart';
import 'phone_resource_policy.dart';

/// A read-only discovery pass. An inaccessible branch is not proof of deletion.
class PhonePdfDiscoverySnapshot {
  PhonePdfDiscoverySnapshot({
    required Iterable<Map<String, Object?>> rows,
    required Iterable<String> watchDirectories,
    required this.complete,
    required this.watchCoverageComplete,
    this.noMediaRoots = const [],
    this.noMediaWatches = const [],
  }) : rows = List.unmodifiable(rows.map(PhoneDirectRow.freeze)),
       watchDirectories = List.unmodifiable(watchDirectories);

  // A selective pass only changes watcher metadata, not its verified rows.
  PhonePdfDiscoverySnapshot._sharedRows({
    required this.rows, required this.watchDirectories,
    required this.complete, required this.watchCoverageComplete,
    required this.noMediaRoots, required this.noMediaWatches,
  });

  final List<Map<String, Object?>> rows;
  final List<String> watchDirectories;
  final bool complete;
  final bool watchCoverageComplete;
  final List<String> noMediaRoots;
  final List<String> noMediaWatches;

  List<Map<String, Object?>> copyRows() =>
      rows.map((row) => Map<String, Object?>.of(row)).toList();
}

class _PendingPhoneDiscovery {
  _PendingPhoneDiscovery(this.scope, this.indexed, this.future);
  final String scope;
  final Set<String> indexed;
  final Future<PhonePdfDiscoverySnapshot> future;
}

/// Supplements MediaStore with PDFs from OS-authorized local roots only.
/// Healthy MediaStore discovery is restricted to actual .nomedia regions.
class PhoneWhatsAppPdfDiscovery {
  PhoneWhatsAppPdfDiscovery._();

  static const documentFolders = [
    'WhatsApp/Media/WhatsApp Documents',
    'WhatsApp Business/Media/WhatsApp Business Documents',
    'Android/media/com.whatsapp/WhatsApp/Media/WhatsApp Documents',
    'Android/media/com.whatsapp.w4b/WhatsApp Business/Media/WhatsApp Business Documents',
  ];
  static const maxWatchDirectories = 128;
  static final _pending = <_PendingPhoneDiscovery>[];
  static Future<void>? _walkTail;

  static String _key(Map<String, Object?> item) {
    final folder = (item['folderPath'] as String? ?? '').replaceAll('\\', '/');
    final path = folder.isEmpty ? 'Internal' : folder;
    return '$path/${item['name']}';
  }

  /// Retain the last known direct-file rows only in the same authorized
  /// scope when discovery cannot finish. The caller must not persist this
  /// merged presentation as a newly verified inventory.
  static List<Map<String, Object?>> retainUnverifiedDirectRows({
    required List<Map<String, Object?>> fresh,
    required Iterable<Map<String, Object?>> previous,
    required GridStorageBoundary boundary,
  }) {
    final result = List<Map<String, Object?>>.of(fresh);
    final seen = {for (final row in fresh)
      if (row['isDirectory'] != true) _key(row)};
    for (final row in previous) {
      if (row['whatsappDirect'] != true || row['isDirectory'] == true ||
          boundary.isManagedEntry(row) || !seen.add(_key(row))) {
        continue;
      }
      result.add({...row, 'isUnverified': true});
    }
    return result;
  }

  static const _registryKey = 'docsgrid_nomedia_registry_v1';
  static String? _scope;
  static bool _registryReady = false;
  static bool _registryComplete = false;
  static List<String> _noMediaRoots = const [];
  static List<String> _watchHints = const [];
  static final _newDirectories = <String>{};
  static final _recentFolders = <String>{};
  static final _observedPdfPaths = <String>{};
  static bool _rediscover = false;
  static Future<void>? _selectiveTail;
  static _PendingPhoneDiscovery? _selectivePending;

  static bool _within(String parent, String child) =>
      parent == child || p.isWithin(parent, child);

  static void noteDiscoveryHints({
    Iterable<String> directories = const [],
    Iterable<String> pdfPaths = const [],
    bool rediscover = false,
  }) {
    _rediscover = _rediscover || rediscover;
    _newDirectories.addAll(directories.where(p.isAbsolute));
    if (_newDirectories.length > maxWatchDirectories) {
      _newDirectories.clear();
      _rediscover = true;
    }
    for (final path in pdfPaths.where(p.isAbsolute)) {
      if (p.extension(path).toLowerCase() != '.pdf') continue;
      _observedPdfPaths.remove(path);
      _observedPdfPaths.add(path);
      if (_observedPdfPaths.length > maxWatchDirectories) {
        _observedPdfPaths.remove(_observedPdfPaths.first);
      }
      final folder = p.dirname(path);
      _recentFolders.remove(folder);
      _recentFolders.add(folder);
      if (_recentFolders.length > maxWatchDirectories) {
        _recentFolders.remove(_recentFolders.first);
      }
    }
  }

  static bool get hasDiscoveryHints => _rediscover || _newDirectories.isNotEmpty;

  static Future<void> _loadRegistry(String scope) async {
    _scope = scope;
    _registryReady = false;
    _registryComplete = false;
    _noMediaRoots = const [];
    _watchHints = const [];
    try {
      final prefs = await SharedPreferences.getInstance();
      final value = jsonDecode(prefs.getString(_registryKey) ?? 'null');
      if (value is Map && value['scope'] == scope &&
          value['roots'] is List && value['watches'] is List) {
        _noMediaRoots = (value['roots'] as List).whereType<String>()
            .where(p.isAbsolute).toList();
        _watchHints = (value['watches'] as List).whereType<String>()
            .where(p.isAbsolute).take(maxWatchDirectories).toList();
        _registryReady = true;
        _registryComplete = value['complete'] == true;
      }
    } catch (_) {
      // No valid stored registry: do initial discovery.
    }
  }

  static Future<void> _saveRegistry() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final value = jsonEncode({'scope': _scope, 'roots': _noMediaRoots,
        'watches': _watchHints, 'complete': _registryComplete});
      if (prefs.getString(_registryKey) != value) {
        await prefs.setString(_registryKey, value);
      }
    } catch (_) {
      // The in-memory registry remains available.
    }
  }

  /// Initial discovery reads directory entries, not ordinary PDF metadata.
  /// Subsequent passes walk only known .nomedia roots and explicit new paths.
  static Future<PhonePdfDiscoverySnapshot> scanSelective({
    required List<Map<String, String>> roots,
    required Map<String, Object?> volumes,
    required List<Map<String, Object?>> indexed,
    required GridStorageBoundary boundary,
    PhoneResourcePolicy? resources,
  }) {
    final seen = {for (final row in indexed)
      if (row['isDirectory'] != true) _key(row)};
    final scope = jsonEncode([boundary.signature,
      for (final root in roots) [root['uri'], root['name']]]);
    final running = _selectivePending;
    if (running != null && !hasDiscoveryHints && running.scope == scope &&
        running.indexed.length == seen.length &&
        running.indexed.containsAll(seen)) {
      return running.future;
    }
    final previous = _selectiveTail;
    final done = Completer<void>();
    _selectiveTail = done.future;
    late final _PendingPhoneDiscovery pending;
    Future<PhonePdfDiscoverySnapshot> run() async {
      try {
        if (previous != null) await previous;
        final scopeChanged = _scope != scope;
        if (scopeChanged) await _loadRegistry(scope);
        // A persisted registry is a hint, not proof that storage stayed
        // unchanged while the previous app process was stopped. Revalidate
        // once on first use of the scope, then retain selective live scans.
        final full = scopeChanged || !_registryReady || _rediscover;
        final targets = <String>{..._noMediaRoots, ..._newDirectories};
        _newDirectories.clear();
        _rediscover = false;
        final snapshot = await _walk(roots: roots, volumes: volumes,
            seen: seen, boundary: boundary, onlyNoMedia: true,
            targets: full ? null : targets,
            resources: resources,
            observedPdfPaths: Set<String>.of(_observedPdfPaths));
        _noMediaRoots = <String>{
          if (!snapshot.complete) ..._noMediaRoots, ...snapshot.noMediaRoots,
        }.toList();
        _registryReady = true;
        _registryComplete = full ? snapshot.complete :
            _registryComplete && snapshot.complete;
        final knownPdfDirs = <String>{};
        for (var i = 0; i < roots.length; i++) {
          final uri = Uri.tryParse(roots[i]['uri'] ?? '');
          if (uri?.scheme != 'file') continue;
          final rootPath = p.normalize(uri!.toFilePath());
          final volume = i == 0 ? 'external_primary' :
              p.basename(rootPath).toLowerCase();
          final state = volumes[volume];
          final label = i == 0 ? 'Internal' :
              (state is Map ? state['label'] as String? : null) ??
                  roots[i]['name'] ?? '';
          for (final row in indexed) {
            if (knownPdfDirs.length >= maxWatchDirectories) break;
            if (row['volumeName'] != volume || row['isDirectory'] == true) continue;
            final folder = row['folderPath'];
            if (folder is! String) continue;
            final relative = folder == label ? '' :
                folder.startsWith('$label/') ? folder.substring(label.length + 1) : null;
            if (relative == null || p.isAbsolute(relative) ||
                relative.split('/').any((part) => part == '..' || part == '.')) {
              continue;
            }
            knownPdfDirs.add(p.normalize(p.join(rootPath, relative)));
          }
        }
        final chosen = <String>{
          ...snapshot.noMediaWatches, ..._noMediaRoots,
          ..._recentFolders.toList().reversed, ...knownPdfDirs,
          ...snapshot.watchDirectories, if (!full) ..._watchHints,
        };
        _watchHints = chosen.take(maxWatchDirectories).toList();
        await _saveRegistry();
        return PhonePdfDiscoverySnapshot._sharedRows(rows: snapshot.rows,
            watchDirectories: List.unmodifiable(_watchHints), complete: _registryComplete,
            watchCoverageComplete: snapshot.watchCoverageComplete &&
                chosen.length <= maxWatchDirectories,
            noMediaRoots: List.unmodifiable(_noMediaRoots),
            noMediaWatches: snapshot.noMediaWatches);
      } finally {
        if (identical(_selectiveTail, done.future)) _selectiveTail = null;
        done.complete();
      }
    }
    final future = run().whenComplete(() {
      if (identical(_selectivePending, pending)) _selectivePending = null;
    });
    pending = _PendingPhoneDiscovery(scope, seen, future);
    _selectivePending = pending;
    return future;
  }

  static Future<List<Map<String, Object?>>> supplement({
    required List<Map<String, String>> roots,
    required Map<String, Object?> volumes,
    required List<Map<String, Object?>> indexed,
    required GridStorageBoundary boundary,
  }) async => (await scan(roots: roots, volumes: volumes,
      indexed: indexed, boundary: boundary)).copyRows();

  /// Home and Phone can join an identical in-flight discovery pass. Never
  /// reuse completed results: a non-MediaStore PDF can change at any time.
  static Future<PhonePdfDiscoverySnapshot> scan({
    required List<Map<String, String>> roots,
    required Map<String, Object?> volumes,
    required List<Map<String, Object?>> indexed,
    required GridStorageBoundary boundary,
    PhoneResourcePolicy? resources,
  }) {
    final seen = {for (final row in indexed)
      if (row['isDirectory'] != true) _key(row)};
    final scope = jsonEncode([
      boundary.signature,
      for (final root in roots) [root['uri'], root['name']],
      for (final key in (volumes.keys.toList()..sort()))
        [key, volumes[key] is Map ? (volumes[key] as Map)['label'] : null],
    ]);
    for (final pending in _pending) {
      if (pending.scope == scope && pending.indexed.length == seen.length &&
          pending.indexed.containsAll(seen)) {
        return pending.future;
      }
    }
    late final _PendingPhoneDiscovery pending;
    final rootSnapshot = roots.map((root) => Map<String, String>.of(root)).toList();
    final volumeSnapshot = Map<String, Object?>.of(volumes);
    final previous = _walkTail;
    final done = Completer<void>();
    _walkTail = done.future;
    Future<PhonePdfDiscoverySnapshot> run() async {
      try {
        if (previous != null) await previous;
        return await _walk(roots: rootSnapshot, volumes: volumeSnapshot,
            seen: seen, boundary: boundary, resources: resources);
      } finally {
        if (identical(_walkTail, done.future)) _walkTail = null;
        done.complete();
      }
    }
    final future = run().whenComplete(() => _pending.remove(pending));
    pending = _PendingPhoneDiscovery(scope, seen, future);
    _pending.add(pending);
    return future;
  }

  static Future<PhonePdfDiscoverySnapshot> _walk({
    required List<Map<String, String>> roots,
    required Map<String, Object?> volumes,
    required Set<String> seen,
    required GridStorageBoundary boundary,
    bool onlyNoMedia = false,
    PhoneResourcePolicy? resources,
    Set<String>? targets,
    Set<String> observedPdfPaths = const {},
  }) async {
    final results = <Map<String, Object?>>[];
    final noMediaRoots = <String>{};
    final noMediaPdfDirs = <String>{};
    final noMediaOtherDirs = <String>{};
    final watchRoots = <String>{};
    final pdfDirectories = <String>{};
    final otherDirectories = <String>{};
    var complete = true;
    final batch = PhoneScanBatchBudget(
      ceiling: resources == null ? null : () => resources.scanLimit,
    );
    final workClock = Stopwatch()..start();
    var directoryCount = 0;
    final discoveredKeys = <String>{};
    final canonicalRoots = <int, String>{};
    for (var index = 0; index < roots.length; index++) {
      final uri = Uri.tryParse(roots[index]['uri'] ?? '');
      if (uri?.scheme != 'file') continue;
      try {
        final root = Directory(uri!.toFilePath());
        if (!await root.exists()) {
          complete = false;
          continue;
        }
        canonicalRoots[index] = await root.resolveSymbolicLinks();
      } on FileSystemException {
        complete = false;
      }
    }
    final grantedPaths = canonicalRoots.values.toSet();
    final visitedRoots = <String>{};

    for (var index = 0; index < roots.length; index++) {
      final raw = roots[index]['uri'] ?? '';
      final canonicalRoot = canonicalRoots[index];
      if (canonicalRoot == null || !visitedRoots.add(canonicalRoot)) continue;
      final volume = index == 0 ? 'external_primary' :
          p.basename(canonicalRoot).toLowerCase();
      final volumeState = volumes[volume];
      final label = index == 0 ? 'Internal' :
          (volumeState is Map ? volumeState['label'] as String? : null) ??
              roots[index]['name'] ?? 'External storage $index';
      if (boundary.isManagedPath(canonicalRoot, scanRootUri: raw)) continue;
      watchRoots.add(canonicalRoot);
      String? lastParent;
      var folder = label;
      Future<void> readPdf(File entity, {bool fromEvent = false}) async {
        final parent = entity.parent.path;
        if (lastParent != parent) {
          final relative = p.relative(parent, from: canonicalRoot);
          folder = relative == '.' ? label : '$label/$relative';
          lastParent = parent;
        }
        final row = <String, Object?>{
          'name': p.basename(entity.path),
          'uri': entity.uri.toString(),
          'folderPath': folder,
          'volumeName': volume,
          'isDirectory': false,
          'whatsappDirect': true,
        };
        final key = _key(row);
        // Exact known indexed rows are not read again.
        if (seen.contains(key) || discoveredKeys.contains(key) ||
            boundary.isManagedPath(entity.path, scanRootUri: raw) ||
            boundary.isManagedEntry(row, scanRootUri: raw, rootLabel: label)) {
          return;
        }
        try {
          // A deletion event may legitimately refer to an absent file.
          if (fromEvent && await FileSystemEntity.type(entity.path,
              followLinks: false) != FileSystemEntityType.file) {
            return;
          }
          final actual = await entity.resolveSymbolicLinks();
          if (actual != entity.path || !p.isWithin(canonicalRoot, actual)) return;
          final stat = await entity.stat();
          if (stat.type != FileSystemEntityType.file) {
            if (!fromEvent) complete = false;
            return;
          }
          if (discoveredKeys.add(key)) {
            results.add(PhoneDirectRow(row['name'] as String,
                row['uri'] as String, row['folderPath'] as String, volume,
                stat.size, stat.modified.millisecondsSinceEpoch));
          }
        } on FileSystemException {
          complete = false;
        }
      }
      // Iterative traversal avoids deep recursive async frames. Stream files
      // one by one; retain only pending directories, not all filesystem entries.
      final candidates = targets == null ? [canonicalRoot] :
          (targets.where((path) => _within(canonicalRoot, path) &&
              !grantedPaths.any((other) => other != canonicalRoot &&
                  _within(canonicalRoot, other) && _within(other, path))).toList()
            ..sort((a, b) => a.length.compareTo(b.length)));
      final starts = <String>[];
      for (final path in candidates) {
        if (starts.any((parent) => _within(parent, path))) continue;
        if (StorageLocationService.isExcludedStorageDirectoryPath(path) ||
            boundary.isManagedPath(path, scanRootUri: raw)) {
          continue;
        }
        final relative = p.relative(path, from: canonicalRoot).toLowerCase();
        if (Platform.isAndroid && (relative == 'android/data' ||
            relative.startsWith('android/data/') || relative == 'android/obb' ||
            relative.startsWith('android/obb/'))) {
          continue;
        }
        if (targets != null &&
            await FileSystemEntity.type(path, followLinks: false) ==
                FileSystemEntityType.notFound) {
          continue;
        }
        starts.add(path);
      }
      final pending = <Directory>[for (final path in starts) Directory(path)];
      final inherited = <String>{};
      while (pending.isNotEmpty) {
        final directory = pending.removeLast();
        final children = <Directory>[];
        final pdfs = <File>[];
        final parentExcluded = inherited.remove(directory.path);
        var excluded = parentExcluded;
        var containsPdf = false;
        try {
          final canonical = await directory.resolveSymbolicLinks();
          if (canonical != directory.path ||
              (canonical != canonicalRoot && !p.isWithin(canonicalRoot, canonical)) ||
              boundary.isManagedPath(canonical, scanRootUri: raw)) {
            continue;
          }
          await for (final entity in directory.list(followLinks: false)) {
            if (batch.record(workClock.elapsedMicroseconds)) {
              await Future<void>.delayed(Duration.zero);
              workClock.reset();
            }
            if (boundary.isManagedPath(entity.path, scanRootUri: raw) ||
                StorageLocationService.isExcludedStorageDirectoryPath(entity.path)) {
              continue;
            }
            if (entity is Directory) {
              if (grantedPaths.contains(entity.path)) continue;
              // Android's other-app sandbox/OBB locations are not ordinary
              // shared-storage directories. Never try to bypass OS protection.
              final relative = p.relative(entity.path, from: canonicalRoot)
                  .replaceAll('\\', '/').toLowerCase();
              if (Platform.isAndroid &&
                  (relative == 'android/data' || relative == 'android/obb')) {
                continue;
              }
              children.add(entity);
            } else if (entity is File) {
              if (p.basename(entity.path) == '.nomedia') {
                excluded = true;
              } else if (p.extension(entity.path).toLowerCase() == '.pdf') {
                containsPdf = true;
                pdfs.add(entity);
              }
            }
          }
          if (excluded && !parentExcluded) noMediaRoots.add(canonical);
          if (excluded) inherited.addAll(children.map((child) => child.path));
          if (!onlyNoMedia || excluded) {
            for (final entity in pdfs) {
              await readPdf(entity);
              if (batch.record(workClock.elapsedMicroseconds)) {
                await Future<void>.delayed(Duration.zero);
                workClock.reset();
              }
            }
          }
          directoryCount++;
          final candidates = excluded
              ? (containsPdf ? noMediaPdfDirs : noMediaOtherDirs)
              : (containsPdf ? pdfDirectories : otherDirectories);
          if (candidates.length < maxWatchDirectories) candidates.add(canonical);
        } on FileSystemException {
          complete = false;
        }
        // No folder name determines priority.
        pending.addAll(children.reversed);
      }
      // A precise FileObserver hint is useful even if an unscoped MediaStore
      // event arrived in the same burst. Do not search its containing folder.
      for (final path in observedPdfPaths) {
        if (!p.isWithin(canonicalRoot, path) ||
            grantedPaths.any((other) => other != canonicalRoot &&
                p.isWithin(canonicalRoot, other) && _within(other, path)) ||
            StorageLocationService.isExcludedStorageDirectoryPath(path)) {
          continue;
        }
        final relative = p.relative(path, from: canonicalRoot).toLowerCase();
        if (Platform.isAndroid && (relative.startsWith('android/data/') ||
            relative.startsWith('android/obb/'))) {
          continue;
        }
        await readPdf(File(path), fromEvent: true);
      }
    }
    final noMediaWatches = <String>{...noMediaPdfDirs, ...noMediaOtherDirs};
    final watch = <String>{...noMediaWatches, ...pdfDirectories, ...watchRoots, ...otherDirectories};
    return PhonePdfDiscoverySnapshot(rows: results,
        watchDirectories: watch.take(maxWatchDirectories), complete: complete,
        watchCoverageComplete: complete && directoryCount <= maxWatchDirectories &&
            watch.length <= maxWatchDirectories,
        noMediaRoots: List.unmodifiable(noMediaRoots),
        noMediaWatches: List.unmodifiable(noMediaWatches.take(maxWatchDirectories)));
  }
}
