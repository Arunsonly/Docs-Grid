import 'dart:async';
import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';
import 'phone_portable_state.dart';
import 'phone_shortcut_metadata.dart';
import 'phone_star_repository.dart';

/// The Phone Recent panel tracks external URI *references*, not file copies.
/// A successful Phone -> Grid move invalidates the source URI; never keep a
/// shortcut to an item which is now owned by the Grid library.
class PhoneRecentHistory {
  const PhoneRecentHistory._();

  static const storageKey = 'docsgrid_phone_recent_v1';
  static const observedFilesKey = 'docsgrid_phone_scanned_pdf_uris_v1';
  static Future<void>? _operationsTail;
  static final _openedChanges = StreamController<void>.broadcast();

  /// Published after an open or a durable locator correction. Home and
  /// Phone Storage may be distinct mounted tabs.
  static Stream<void> get openedChanges => _openedChanges.stream;

  // MediaStore notifications, Open, Move and Clear can arrive simultaneously.
  // Serialize preference read/modify/write to avoid undoing a recent action.
  static Future<T> _exclusive<T>(Future<T> Function() action) async {
    final previous = _operationsTail;
    final done = Completer<void>();
    final current = done.future;
    _operationsTail = current;
    try {
      if (previous != null) {
        await previous;
      }
      return await action();
    } finally {
      // Release only our own tail. A later queued operation must still wait
      // for its predecessor; an idle queue must not retain a completed Future
      // from a previous async context (including widget-test FakeAsync zones).
      if (identical(_operationsTail, current)) {
        _operationsTail = null;
      }
      done.complete();
    }
  }


  // Only the two local locators produced by Phone discovery are aliases.
  // Never infer a provider's identity from a display name, size or thumbnail.
  static final _primaryMedia = RegExp(r'^content://media/external_primary/file/[0-9]+$');

  static String? _primaryPath(Object? uri, Object? folder, Object? name) {
    if (uri is! String || name is! String || name.isEmpty ||
        name.contains('/') || name.contains(String.fromCharCode(92))) {
      return null;
    }
    if (uri.startsWith('file:///storage/emulated/0/')) {
      try {
        final path = Uri.parse(uri).toFilePath();
        const root = '/storage/emulated/0/';
        if (!path.startsWith(root) || !path.endsWith('/$name')) return null;
        return path.substring(root.length);
      } on FormatException {
        return null;
      } on UnsupportedError {
        return null;
      }
    }
    if (!_primaryMedia.hasMatch(uri) || folder is! String) return null;
    if (folder.isEmpty || folder == 'Internal') return name;
    if (!folder.startsWith('Internal/')) return null;
    final relative = folder.substring('Internal/'.length);
    if (relative.split('/').any((part) => part.isEmpty || part == '.' || part == '..')) {
      return null;
    }
    return '$relative/$name';
  }

  // Reconcile only paths already in the small Recent list, including legacy
  // duplicates on an unchanged scan. Keep the old activity and list position.
  static Future<List<String>> _reconcilePrimary(
    List<String> saved,
    List<Map<String, Object?>> files,
    Set<String> available,
  ) async {
    final names = <String>{};
    final paths = <int, String>{};
    final records = <int, Map<String, dynamic>>{};
    for (var i = 0; i < saved.length; i++) {
      try {
        final row = jsonDecode(saved[i]);
        if (row is! Map<String, dynamic>) continue;
        final path = _primaryPath(row['uri'], row['folderPath'], row['name']);
        if (path == null) continue;
        names.add(row['name'] as String);
        paths[i] = path;
        records[i] = row;
      } on FormatException {
        // Unknown historic entries remain byte-for-byte unchanged.
      }
    }
    if (paths.isEmpty) return saved;
    final current = <String, Map<String, Object?>>{};
    final ambiguous = <String>{};
    final wanted = paths.values.toSet();
    for (final file in files) {
      if (!names.contains(file['name'])) continue;
      final uri = file['uri'] as String;
      final path = _primaryPath(uri, file['folderPath'], file['name']);
      if (path == null || !wanted.contains(path)) continue;
      final existing = current[path]?['uri'];
      if (existing is String && existing != uri &&
          _primaryMedia.hasMatch(existing) && _primaryMedia.hasMatch(uri)) {
        ambiguous.add(path);
      }
      if (!current.containsKey(path) || _primaryMedia.hasMatch(uri)) {
        current[path] = file;
      }
    }
    final updates = <int, String>{};
    final removed = <int>{};
    final kept = <String, int>{};
    for (final entry in paths.entries) {
      final file = current[entry.value];
      if (file == null || ambiguous.contains(entry.value)) continue;
      final i = entry.key;
      final row = records[i]!;
      final old = row['uri'] as String;
      final uri = file['uri'] as String;
      if (old != uri) {
        if (_primaryMedia.hasMatch(old) == _primaryMedia.hasMatch(uri) ||
            (_primaryMedia.hasMatch(old) && available.contains(old))) {
          continue;
        }
        updates[i] = uri;
      }
      final first = kept.putIfAbsent(uri, () => i);
      if (first != i) {
        // An earlier open is more informative than a spurious later Added.
        final prior = records[first]!;
        if (row['openedAt'] != null && prior['openedAt'] == null) {
          prior['openedAt'] = row['openedAt'];
        }
        if (row['addedAt'] != null) prior['addedAt'] = row['addedAt'];
        if (row['starredAt'] != null) prior['starredAt'] ??= row['starredAt'];
        updates[first] = uri;
        removed.add(i);
        updates.remove(i);
      }
    }
    if (updates.isEmpty) return saved;
    final ids = await PhoneReferenceIdentity.idsForUris(updates.values,
        previousUris: {
          for (final entry in updates.entries)
            entry.value: records[entry.key]!['uri'] as String,
        });
    final result = List<String>.of(saved);
    for (final entry in updates.entries) {
      final file = current[paths[entry.key]]!;
      result[entry.key] = jsonEncode({
        ...records[entry.key]!,
        'uri': entry.value,
        'referenceId': ids[entry.value],
        'folderPath': file['folderPath'],
        if (file['sizeBytes'] is num) 'sizeBytes': file['sizeBytes'],
      });
    }
    return [for (var i = 0; i < result.length; i++) if (!removed.contains(i)) result[i]];
  }

  /// Remember the result of a *completed* Phone storage scan. The first scan
  /// of each root/MediaStore volume establishes its baseline without treating
  /// thousands of existing PDFs as newly Added.
  ///
  /// On later completed scans, newly observed external PDF URIs are added to
  /// Phone Recent. Each independently verified scope is updated separately:
  /// a disconnected SD card, revoked SAF grant, or partial scan cannot erase
  /// its prior baseline or manufacture "new" entries after reconnection.
  ///
  /// The method never changes or deletes the physical PDF.
  static Future<int> observeCompletedScans(
    Map<String, List<Map<String, Object?>>> scannedScopes, {
    DateTime? observedAt,
  }) => _exclusive(() async {
    final prefs = await SharedPreferences.getInstance();
    return observeCompletedScansFromPreferences(
      prefs, scannedScopes, observedAt: observedAt,
    );
  });

  static Future<int> observeCompletedScansFromPreferences(
    SharedPreferences prefs,
    Map<String, List<Map<String, Object?>>> scannedScopes, {
    DateTime? observedAt,
  }) async {
    if (scannedScopes.isEmpty) return 0;
    final now = (observedAt ?? DateTime.now()).toUtc();
    final previous = <String, Set<String>>{};
    try {
      final raw = prefs.getString(observedFilesKey);
      final parsed = raw == null ? null : jsonDecode(raw);
      if (parsed is Map) {
        for (final entry in parsed.entries) {
          if (entry.key is String && entry.value is List) {
            previous[entry.key as String] =
                (entry.value as List).whereType<String>().toSet();
          }
        }
      }
    } catch (_) {
      // Damaged inventory is not proof that every file is new. Start a safe
      // baseline from the next completed scan instead of flooding Recent.
    }

    final next = <String, Set<String>>{
      for (final entry in previous.entries) entry.key: entry.value,
    };
    final discovered = <Map<String, Object?>>[];
    final discoveredUris = <String>{};
    final saved = prefs.getStringList(storageKey) ?? const <String>[];
    final stars = prefs.getStringList(PhoneStarRepository.storageKey) ?? const <String>[];
    final metadata = PhoneShortcutMetadata(saved.followedBy(stars));
    Future<List<String>> Function(List<String>)? reconcileStars;
    var previousRecent = saved;

    for (final entry in scannedScopes.entries) {
      final scope = entry.key;
      if (!(scope.startsWith('media:') || scope.startsWith('root:'))) continue;
      final available = <String>{};
      final old = previous[scope];
      final validFiles = <Map<String, Object?>>[];
      for (final file in entry.value) {
        if (file['isDirectory'] == true ||
            file['isInaccessible'] == true ||
            file['isInaccessibleSummary'] == true) {
          continue;
        }
        final uri = file['uri'];
        final name = file['name'];
        if (uri is! String || uri.isEmpty ||
            name is! String || !name.toLowerCase().endsWith('.pdf')) {
          continue;
        }
        // Grid, backups and DocsGrid recycle folders are not Phone PDFs.
        final location = (file['folderPath'] ?? file['path'] ?? '')
            .toString().replaceAll('\\', '/').toLowerCase();
        if (location.contains('android/media/com.docsgrid.mobile/') ||
            location.endsWith('android/media/com.docsgrid.mobile') ||
            location.contains('android/media/com.docsgrid/') ||
            location.endsWith('android/media/com.docsgrid') ||
            location.contains('android/media/docsgrid/')) {
          continue;
        }
        available.add(uri);
        metadata.observe(uri, file);
        if (scope == 'media:external_primary' && (saved.isNotEmpty || stars.isNotEmpty)) {
          validFiles.add(file);
        }
        if (old != null && !old.contains(uri) && discoveredUris.add(uri)) {
          discovered.add(file);
        }
      }

      if (scope == 'media:external_primary') {
        previousRecent = await _reconcilePrimary(saved, validFiles, available);
        reconcileStars = (rows) => _reconcilePrimary(rows, validFiles, available);
      }
      // A new scope is baseline-only; a previously seen scope accepts
      // removals so a later re-added PDF can be recognized as Added.
      next[scope] = available;
    }

    // Save the inventory even if no new file exists, so subsequent scans can
    // detect new PDFs. Limit the displayed Recent list, NOT the inventory.
    previousRecent = metadata.refresh(previousRecent);
    var nextRecent = previousRecent;
    if (discovered.isNotEmpty) {
      discovered.sort((a, b) {
        final dateA = (a['lastModified'] as num?)?.toInt() ?? 0;
        final dateB = (b['lastModified'] as num?)?.toInt() ?? 0;
        return dateB.compareTo(dateA);
      });

      final existingRecentUris = <String>{};
      final recentPaths = <String, String>{};
      for (final raw in previousRecent) {
        try {
          final value = jsonDecode(raw);
          if (value is Map && value['uri'] is String) {
            final uri = value['uri'] as String;
            existingRecentUris.add(uri);
            final path = _primaryPath(uri, value['folderPath'], value['name']);
            if (path != null) recentPaths[path] = uri;
          }
        } catch (_) {
          // Preserve unknown historic entries, never classify them as PDFs.
        }
      }
      // Both sources may report the same new PDF in one batch. Bound
      // comparisons to the displayed history and the next 20 additions.
      final newFiles = <Map<String, Object?>>[];
      for (final file in discovered) {
        final uri = file['uri'] as String;
        if (existingRecentUris.contains(uri)) continue;
        final path = _primaryPath(uri, file['folderPath'], file['name']);
        if (path != null) {
          final prior = recentPaths[path];
          if (prior != null && _primaryMedia.hasMatch(prior) != _primaryMedia.hasMatch(uri)) {
            continue;
          }
          recentPaths[path] = uri;
        }
        newFiles.add(file);
        if (newFiles.length == 20) break;
      }
      final identities = await PhoneReferenceIdentity.idsForUris(
          newFiles.map((file) => file['uri'] as String));
      final added = <String>[];
      for (final file in newFiles) {
        final uri = file['uri'] as String;
        added.add(jsonEncode({
            'referenceId': identities[uri],
            'uri': uri,
            'name': file['name'],
            'sizeBytes': (file['sizeBytes'] as num?)?.toInt() ?? 0,
            if (file['folderPath'] is String)
              'folderPath': file['folderPath'],
            'addedAt': now.toIso8601String(),
          }));
      }
      if (added.isNotEmpty) {
        nextRecent = [...added, ...previousRecent].take(20).toList();
      }
    }
    if (!identical(nextRecent, saved)) {
      if (!await prefs.setStringList(storageKey, nextRecent)) {
        throw StateError('Could not save Phone Recent PDF entries.');
      }
      if (!identical(previousRecent, saved)) _openedChanges.add(null);
    }
    final encoded = <String, List<String>>{
      for (final entry in next.entries)
        entry.key: entry.value.toList(growable: false)..sort(),
    };
    if (!await prefs.setString(observedFilesKey, jsonEncode(encoded))) {
      throw StateError('Could not save Phone storage scan baseline.');
    }
    if (stars.isNotEmpty) {
      await PhoneStarRepository.refreshMetadata(prefs, metadata, reconcile: reconcileStars);
    }
    return discovered.length;
  }

  /// An opened Phone PDF takes precedence over its earlier Added entry.
  /// Both actions identify the same URI, so Recent never duplicates a file.
  static Future<void> recordOpened(
    String uri,
    String name, {
    int sizeBytes = 0,
    String? folderPath,
    DateTime? openedAt,
  }) => _exclusive(() async {
    final prefs = await SharedPreferences.getInstance();
    final saved = prefs.getStringList(storageKey) ?? const <String>[];
    final kept = <String>[];
    Map<String, Object?>? prior;
    final path = _primaryPath(uri, folderPath, name);
    for (final raw in saved) {
      try {
        final decoded = jsonDecode(raw);
        if (decoded is Map && (decoded['uri'] == uri ||
            (path != null && decoded['uri'] is String &&
                _primaryMedia.hasMatch(uri) != _primaryMedia.hasMatch(decoded['uri'] as String) &&
                _primaryPath(decoded['uri'], decoded['folderPath'], decoded['name']) == path))) {
          prior ??= Map<String, Object?>.from(decoded);
          continue;
        }
      } catch (_) {
        // Preserve older unknown entries.
      }
      kept.add(raw);
    }
    final active = <String, Object?>{
      ...?prior,
      'referenceId': await PhoneReferenceIdentity.idForUri(uri),
      'uri': uri,
      'name': name,
      'sizeBytes': sizeBytes > 0
          ? sizeBytes : (prior?['sizeBytes'] as num?)?.toInt() ?? 0,
      if (folderPath != null && folderPath.isNotEmpty)
        'folderPath': folderPath,
      'openedAt': (openedAt ?? DateTime.now()).toUtc().toIso8601String(),
    };
    if (!await prefs.setStringList(
        storageKey, [jsonEncode(active), ...kept].take(20).toList())) {
      throw StateError('Could not save the opened Phone PDF.');
    }
    _openedChanges.add(null);
  });

  /// A rename changes the locator, not the logical user's Added/Opened time.
  /// Also change the scan baseline so a renamed item is not newly "Added".
  static Future<void> updateRenamedReference(
      String previousUri, String updatedUri, String updatedName) =>
      _exclusive(() async {
        final prefs = await SharedPreferences.getInstance();
        final old = prefs.getStringList(storageKey) ?? const <String>[];
        var changed = false;
        final next = <String>[];
        for (final raw in old) {
          try {
            final record = jsonDecode(raw);
            if (record is Map && record['uri'] == previousUri) {
              next.add(jsonEncode({
                ...Map<String, Object?>.from(record),
                'uri': updatedUri, 'name': updatedName,
              }));
              changed = true;
              continue;
            }
          } catch (_) { /* Preserve unknown records unchanged. */ }
          next.add(raw);
        }
        if (changed && !await prefs.setStringList(storageKey, next)) {
          throw StateError('Recent reference update was not persisted.');
        }
        final rawInventory = prefs.getString(observedFilesKey);
        if (rawInventory == null) return;
        final decoded = jsonDecode(rawInventory);
        if (decoded is! Map) return;
        var inventoryChanged = false;
        final updatedInventory = <String, List<String>>{};
        for (final entry in decoded.entries) {
          if (entry.key is! String || entry.value is! List) continue;
          final uriSet = (entry.value as List).whereType<String>().toSet();
          if (uriSet.remove(previousUri)) {
            uriSet.add(updatedUri);
            inventoryChanged = true;
          }
          updatedInventory[entry.key as String] = uriSet.toList()..sort();
        }
        if (inventoryChanged && !await prefs.setString(
            observedFilesKey, jsonEncode(updatedInventory))) {
          throw StateError('Scan baseline could not be updated after rename.');
        }
      });

  /// Clearing Recent is not clearing the scan inventory. Existing Phone PDFs
  /// must not all reappear as new on the next foreground scan.
  static Future<void> clearRecent() => _exclusive(() async {
    final prefs = await SharedPreferences.getInstance();
    if (!await prefs.remove(storageKey)) {
      throw StateError('Could not clear Phone Recent.');
    }
  });

  /// A move is considered complete only after the source was deleted by the
  /// storage provider. Remove that *exact* URI without disturbing any other
  /// recent items, including entries in older or unknown formats.
  static Future<bool> removeMovedSource(String uri) => removeMovedSources({uri});

  static Future<bool> removeMovedSources(Set<String> uris) async {
    final removed = uris.where((uri) => uri.isNotEmpty).toSet();
    if (removed.isEmpty) return false;
    return _exclusive(() async {
      final prefs = await SharedPreferences.getInstance();
      final changed = await _removeSources(prefs, removed);
      if (changed) _openedChanges.add(null);
      return changed;
    });
  }

  static Future<bool> removeMovedSourceFromPreferences(
      SharedPreferences prefs, String uri) async =>
      uri.isNotEmpty && await _removeSources(prefs, {uri});

  static Future<bool> _removeSources(
      SharedPreferences prefs, Set<String> removed) async {
    final saved = prefs.getStringList(storageKey) ?? const <String>[];
    final kept = <String>[];
    for (final raw in saved) {
      try {
        final decoded = jsonDecode(raw);
        if (decoded is Map && removed.contains(decoded['uri'])) continue;
      } catch (_) {
        // Unknown older preference entries should be left untouched.
      }
      kept.add(raw);
    }
    if (kept.length == saved.length) return false;
    if (!await prefs.setStringList(storageKey, kept)) {
      throw StateError('Could not persist the moved PDF recent-history change.');
    }
    return true;
  }

  /// Only a *complete* MediaStore index is authoritative about which media
  /// item URIs still exist. Do not remove SAF, file:// or other provider
  /// references, and do not run this on partial scans or permission failures.
  static Future<int> pruneAbsentMediaStoreUris(
      Set<String> availableMediaUris, {
      required Set<String> scannedVolumes,
  }) async {
    return _exclusive(() async {
      final prefs = await SharedPreferences.getInstance();
      return pruneAbsentMediaStoreUrisFromPreferences(
          prefs, availableMediaUris, scannedVolumes: scannedVolumes);
    });
  }

  static Future<int> pruneAbsentMediaStoreUrisFromPreferences(
      SharedPreferences prefs, Set<String> availableMediaUris, {
      required Set<String> scannedVolumes,
  }) async {
    final saved = prefs.getStringList(storageKey) ?? const <String>[];
    final kept = <String>[];
    var removed = 0;
    for (final raw in saved) {
      try {
        final decoded = jsonDecode(raw);
        final uri = decoded is Map ? decoded['uri'] : null;
        if (uri is String && uri.startsWith('content://media/')) {
          // A complete scan of mounted storage cannot establish anything
          // about disconnected SD cards or unindexed/legacy URI volumes.
          final parsed = Uri.tryParse(uri);
          final volume = parsed == null || parsed.pathSegments.isEmpty
              ? null : parsed.pathSegments.first;
          if (volume != null &&
              scannedVolumes.contains(volume) &&
              !availableMediaUris.contains(uri)) {
            removed++;
            continue;
          }
        }
      } catch (_) {
        // Preserve unknown entries rather than guessing their identity.
      }
      kept.add(raw);
    }
    if (removed != 0 && !await prefs.setStringList(storageKey, kept)) {
      throw StateError('Could not persist cleanup of stale Phone Recent URIs.');
    }
    return removed;
  }
}
