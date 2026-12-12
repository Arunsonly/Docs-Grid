import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

import '../../../core/storage/grid_storage_boundary.dart';
import '../../../core/storage/storage_location_service.dart';

/// A read-only discovery pass. An inaccessible branch is not proof of deletion.
class PhonePdfDiscoverySnapshot {
  PhonePdfDiscoverySnapshot({
    required Iterable<Map<String, Object?>> rows,
    required Iterable<String> watchDirectories,
    required this.complete,
    required this.watchCoverageComplete,
  }) : rows = List.unmodifiable(rows.map((row) =>
            Map<String, Object?>.unmodifiable(row))),
       watchDirectories = List.unmodifiable(watchDirectories);

  final List<Map<String, Object?>> rows;
  final List<String> watchDirectories;
  final bool complete;
  final bool watchCoverageComplete;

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
/// The names below influence scan order, never eligibility for discovery.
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
          boundary.isManagedEntry(row) || !seen.add(_key(row))) continue;
      result.add({...row, 'isUnverified': true});
    }
    return result;
  }

  static int _priority(String path) {
    final name = p.basename(path).toLowerCase();
    if (name == 'sent' || name == 'private' || name.contains('document')) return 0;
    if (name.contains('whatsapp') || name.contains('telegram') ||
        name.contains('download') || name == 'media' || name == 'android') return 1;
    return 2;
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
          pending.indexed.containsAll(seen)) return pending.future;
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
            seen: seen, boundary: boundary);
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
  }) async {
    final results = <Map<String, Object?>>[];
    final watchRoots = <String>{};
    final pdfDirectories = <String>{};
    final otherDirectories = <String>{};
    var complete = true;
    var scanned = 0;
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
      // Iterative traversal avoids deep recursive async frames. Stream files
      // one by one; retain only pending directories, not all filesystem entries.
      final pending = <Directory>[Directory(canonicalRoot)];
      while (pending.isNotEmpty) {
        final directory = pending.removeLast();
        final children = <Directory>[];
        var containsPdf = false;
        try {
          final canonical = await directory.resolveSymbolicLinks();
          if (canonical != directory.path ||
              (canonical != canonicalRoot && !p.isWithin(canonicalRoot, canonical)) ||
              boundary.isManagedPath(canonical, scanRootUri: raw)) continue;
          await for (final entity in directory.list(followLinks: false)) {
            if (++scanned % 128 == 0) {
              await Future<void>.delayed(Duration.zero);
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
                  (relative == 'android/data' || relative == 'android/obb')) continue;
              children.add(entity);
            } else if (entity is File && p.extension(entity.path).toLowerCase() == '.pdf') {
              containsPdf = true;
              try {
                final actual = await entity.resolveSymbolicLinks();
                if (actual != entity.path || !p.isWithin(canonicalRoot, actual)) continue;
                final relative = p.relative(directory.path, from: canonicalRoot);
                final row = <String, Object?>{
                  'name': p.basename(entity.path),
                  'uri': entity.uri.toString(),
                  'folderPath': relative == '.' ? label : '$label/$relative',
                  'volumeName': volume,
                  'isDirectory': false,
                  'whatsappDirect': true,
                };
                // MediaStore already has this physical path; avoid extra stat IO.
                if (seen.contains(_key(row)) ||
                    boundary.isManagedEntry(row, scanRootUri: raw, rootLabel: label)) continue;
                final stat = await entity.stat();
                if (stat.type != FileSystemEntityType.file) {
                  complete = false;
                  continue;
                }
                row.addAll({
                  'sizeBytes': stat.size,
                  'sizeKnown': true,
                  'lastModified': stat.modified.millisecondsSinceEpoch,
                });
                if (discoveredKeys.add(_key(row))) results.add(row);
              } on FileSystemException {
                complete = false;
              }
            }
          }
          directoryCount++;
          final candidates = containsPdf ? pdfDirectories : otherDirectories;
          if (candidates.length < maxWatchDirectories) candidates.add(canonical);
        } on FileSystemException {
          complete = false;
        }
        // High-value directory names are visited first, but all other
        // permitted directories remain queued and are eventually visited.
        children.sort((a, b) => _priority(a.path).compareTo(_priority(b.path)));
        pending.addAll(children.reversed);
      }
    }
    final watch = <String>{...watchRoots, ...pdfDirectories, ...otherDirectories};
    return PhonePdfDiscoverySnapshot(rows: results,
        watchDirectories: watch.take(maxWatchDirectories), complete: complete,
        watchCoverageComplete: complete && directoryCount <= maxWatchDirectories &&
            watch.length <= maxWatchDirectories);
  }
}
