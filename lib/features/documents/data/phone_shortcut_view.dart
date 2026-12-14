typedef PhoneShortcutRow = Map<String, Object?>;

/// A read-only view over shortcut snapshots. The screen replaces its index
/// list on a full scan, delta or permission change. Cache only shortcut hits.
class PhoneShortcutView {
  List<PhoneShortcutRow> _recent = const [];
  List<PhoneShortcutRow> _starred = const [];
  List<PhoneShortcutRow> _entries = const [];
  List<PhoneShortcutRow>? _visibleRecent;
  List<PhoneShortcutRow>? _visibleStarred;

  set entries(List<PhoneShortcutRow> rows) {
    _entries = rows;
    _invalidate();
  }

  set recent(List<PhoneShortcutRow> rows) {
    _recent = rows;
    _invalidate();
  }

  set starred(List<PhoneShortcutRow> rows) {
    _starred = rows;
    _invalidate();
  }

  void _invalidate() {
    _visibleRecent = null;
    _visibleStarred = null;
  }

  List<PhoneShortcutRow> get recent {
    _resolve();
    return _visibleRecent!;
  }

  List<PhoneShortcutRow> get starred {
    _resolve();
    return _visibleStarred!;
  }

  void _resolve() {
    if (_visibleRecent != null) return;
    final wanted = <String>{};
    for (final item in _recent.followedBy(_starred)) {
      final uri = item['uri'];
      if (uri is String && uri.isNotEmpty && item['needsRelinking'] != true) {
        wanted.add(uri);
      }
    }
    final matches = <String, PhoneShortcutRow>{};
    for (final row in _entries) {
      if (wanted.isEmpty) break;
      final uri = row['uri'];
      if (uri is String && row['isDirectory'] != true &&
          row['isInaccessible'] != true && row['isInaccessibleSummary'] != true &&
          wanted.remove(uri)) {
        matches[uri] = row;
      }
    }

    PhoneShortcutRow resolve(PhoneShortcutRow saved) {
      final live = matches[saved['uri']];
      if (live == null || saved['needsRelinking'] == true) return saved;
      final name = live['name'];
      final size = live['sizeBytes'] ?? live['size'];
      final folder = live['folderPath'] ?? live['path'];
      return {
        ...saved,
        if (name is String && name.isNotEmpty) 'name': name,
        if (size is num && size >= 0) 'sizeBytes': size.toInt(),
        if (folder is String) 'folderPath': folder,
        if (live['lastModified'] != null) 'lastModified': live['lastModified'],
      };
    }

    _visibleRecent = _recent.map(resolve).toList(growable: false);
    _visibleStarred = _starred.map(resolve).toList(growable: false);
  }
}
