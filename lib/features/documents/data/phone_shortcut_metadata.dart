import 'dart:convert';

/// Keep only exact URI hits from the already validated scan. Never infer
/// identity from a name, folder or size shared by two different copies.
class PhoneShortcutMetadata {
  final _wanted = <String>{};
  final _hits = <String, Map<String, Object?>>{};

  PhoneShortcutMetadata(Iterable<String> snapshots) {
    for (final raw in snapshots) {
      final uri = _decode(raw)?['uri'];
      if (uri is String && uri.isNotEmpty) _wanted.add(uri);
    }
  }

  static Map<String, dynamic>? _decode(String raw) {
    try {
      final row = jsonDecode(raw);
      if (row is Map<String, dynamic> && row['needsRelinking'] != true) {
        return row;
      }
    } on FormatException {
      // Leave malformed legacy data untouched.
    }
    return null;
  }

  void observe(String uri, Map<String, Object?> file) {
    if (_wanted.remove(uri)) _hits[uri] = file;
  }

  // Return the original list if no field changed, avoiding preference writes.
  List<String> refresh(List<String> saved) {
    if (_hits.isEmpty) return saved;
    List<String>? next;
    for (var i = 0; i < saved.length; i++) {
      final row = _decode(saved[i]);
      if (row == null) continue;
      final file = _hits[row['uri']];
      if (file == null) continue;
      final folder = file['folderPath'] ?? file['path'];
      final size = file['sizeBytes'] ?? file['size'];
      final changes = <String, Object?>{
        if (file['name'] != row['name']) 'name': file['name'],
        if (folder is String && folder.isNotEmpty && folder != row['folderPath'])
          'folderPath': folder,
        if (file['sizeKnown'] != false && size is num && size >= 0 &&
            size.isFinite && size.toInt() != row['sizeBytes'])
          'sizeBytes': size.toInt(),
      };
      if (changes.isEmpty) continue;
      next ??= List<String>.of(saved);
      next[i] = jsonEncode({...row, ...changes});
    }
    return next ?? saved;
  }
}
