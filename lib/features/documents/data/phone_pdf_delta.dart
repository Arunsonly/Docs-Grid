/// Applies validated, narrowly scoped MediaStore changes to the last complete
/// Phone index. Unrelated SAF/cloud entries and metadata are never discarded.
class PhonePdfDelta {
  PhonePdfDelta._();

  /// MediaStore rows carry a volumeName. Other provider rows must not be
  /// removed merely because a local filename happens to match.
  static String? _localPathKey(Map<String, Object?> item) {
    if (item['volumeName'] != 'external_primary' ||
        item['isDirectory'] == true) {
      return null;
    }
    final name = item['name'];
    if (name is! String || name.isEmpty) return null;
    final folder = item['folderPath'] as String? ?? '';
    return '${folder.isEmpty ? 'Internal' : folder}/$name'.toLowerCase();
  }

  static bool _sameRow(Map<String, Object?> a, Map<String, Object?> b) {
    if (a.length != b.length) return false;
    for (final entry in a.entries) {
      if (!b.containsKey(entry.key) || b[entry.key] != entry.value) {
        return false;
      }
    }
    return true;
  }

  /// Volume mount/unmount, MediaStore database version reset and generation
  /// rollback invalidate old item IDs. Rebuild rather than patch stale rows.
  static bool volumesAreCompatible({
    required Map<String, Object?> previous,
    required Map<String, Object?> observed,
    required Iterable<String> mounted,
  }) {
    final mountedSet = mounted.toSet();
    if (previous.isEmpty || observed.isEmpty ||
        mountedSet.length != previous.length ||
        !mountedSet.containsAll(previous.keys)) {
      return false;
    }
    for (final entry in observed.entries) {
      final old = previous[entry.key];
      final current = entry.value;
      if (old is! Map || current is! Map ||
          old['version'] is! String ||
          old['version'] != current['version'] ||
          old['label'] != current['label']) {
        return false;
      }
      final oldGeneration = old['generation'];
      final newGeneration = current['generation'];
      if (oldGeneration is! num || newGeneration is! num ||
          newGeneration < oldGeneration) {
        return false;
      }
    }
    return true;
  }

  /// Reuse a verified full baseline only while all volume tokens match.
  /// Time alone says nothing about changes. A clock rollback is ambiguous.
  static bool canReuseBaseline({
    required Map<String, Object?> baseline,
    required Map<String, Object?> current,
    required DateTime? verifiedAt,
    required DateTime now,
  }) {
    if (verifiedAt == null || now.isBefore(verifiedAt) ||
        baseline.isEmpty || baseline.length != current.length) {
      return false;
    }
    for (final entry in baseline.entries) {
      final old = entry.value;
      final fresh = current[entry.key];
      if (entry.key.isEmpty || old is! Map || fresh is! Map ||
          fresh['generation'] is! int ||
          old['version'] is! String || (old['version'] as String).isEmpty ||
          old['version'] == 'legacy' || old['version'] != fresh['version'] ||
          old['generation'] is! int || (old['generation'] as int) < 0 ||
          old['generation'] != fresh['generation'] ||
          old['label'] != fresh['label']) {
        return false;
      }
    }
    return true;
  }

  static PhonePdfDeltaResult apply({
    required List<Map<String, Object?>> existing,
    required List<Map<String, Object?>> updates,
    required Iterable<String> touchedMediaUris,
    required Iterable<String> touchedLocalPaths,
  }) {
    final uris = touchedMediaUris.toSet();
    final paths = touchedLocalPaths.map((s) => s.toLowerCase()).toSet();
    final updatedByUri = <String, Map<String, Object?>>{};
    for (final item in updates) {
      final uri = item['uri'];
      if (uri is! String || uri.isEmpty || item['isDirectory'] == true) {
        continue;
      }
      updatedByUri[uri] = item;
    }
    final merged = <Map<String, Object?>>[];
    final seen = <String>{};
    var changed = false;
    final removed = <Map<String, Object?>>[];
    final added = <Map<String, Object?>>[];
    for (final old in existing) {
      final uri = old['uri'] as String?;
      final oldPath = _localPathKey(old);
      final matches = (uri != null && uris.contains(uri)) ||
          (oldPath != null && paths.contains(oldPath)) ||
          (uri != null && updatedByUri.containsKey(uri));
      if (!matches) {
        merged.add(old);
        if (uri != null) seen.add(uri);
        continue;
      }
      final next = uri == null ? null : updatedByUri[uri];
      if (next == null) {
        removed.add(old);
        changed = true;
        continue;
      }
      if (!seen.add(uri!)) {
        removed.add(old);
        changed = true;
        continue;
      }
      if (_sameRow(old, next)) {
        merged.add(old); // Preserve unchanged object/widget identity.
      } else {
        merged.add(next);
        removed.add(old);
        added.add(next);
        changed = true;
      }
    }
    for (final next in updatedByUri.values) {
      final uri = next['uri'] as String;
      if (seen.add(uri)) {
        merged.add(next);
        added.add(next);
        changed = true;
      }
    }
    return PhonePdfDeltaResult(
      entries: changed ? List<Map<String, Object?>>.unmodifiable(merged) : existing,
      changed: changed,
      removed: removed,
      added: added,
    );
  }
}

class PhonePdfDeltaResult {
  const PhonePdfDeltaResult({required this.entries, required this.changed,
    this.removed = const [], this.added = const []});
  final List<Map<String, Object?>> entries;
  final bool changed;
  final List<Map<String, Object?>> removed;
  final List<Map<String, Object?>> added;
}
