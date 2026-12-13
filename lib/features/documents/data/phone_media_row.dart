import 'dart:collection';

/// Immutable representation of the two MediaStore Files row shapes returned
/// by Android. Keep the channel's key order and distinguish absent generation
/// from generation zero. No original map is retained.
final class PhoneMediaRow extends UnmodifiableMapBase<String, Object?> {
  PhoneMediaRow._(
    this.name,
    this.uri,
    this.size,
    this.modified,
    this.folder,
    this.volume,
    this.generation,
  );

  final String name;
  final String uri;
  final int size;
  final int modified;
  final String folder;
  final String volume;
  final int? generation;

  static const _prefix = 'content://media/';
  static const _collection = '/file/';

  static bool _matchesVolume(String uri, String volume) {
    final start = _prefix.length + volume.length;
    final idStart = start + _collection.length;
    if (uri.length <= idStart ||
        !uri.startsWith(volume, _prefix.length) ||
        !uri.startsWith(_collection, start)) {
      return false;
    }
    for (var i = idStart; i < uri.length; i++) {
      final digit = uri.codeUnitAt(i);
      if (digit < 48 || digit > 57) return false;
    }
    return true;
  }

  static const _fields = [
    'name',
    'uri',
    'isDirectory',
    'sizeBytes',
    'sizeKnown',
    'lastModified',
    'folderPath',
    'volumeName',
  ];
  static const _withGeneration = [..._fields, 'generationModified'];

  /// Representation only. Permission, scope and scan completeness are checked
  /// by the caller. Any extra, missing or unfamiliar field needs the full map.
  static PhoneMediaRow? tryCompact(Map<String, Object?> row) {
    if (row is PhoneMediaRow) return row;
    final uri = row['uri'];
    if (uri is! String || !uri.startsWith(_prefix)) return null;

    final generation = row['generationModified'];
    if (generation != null && generation is! int) return null;
    // Every mandatory key is checked below. The exact length also rejects
    // explicit null generations and future fields, including status flags.
    if (row.length !=
            (generation == null ? _fields.length : _withGeneration.length) ||
        row['isDirectory'] != false ||
        row['sizeKnown'] != true) {
      return null;
    }
    final name = row['name'];
    final size = row['sizeBytes'];
    final modified = row['lastModified'];
    final folder = row['folderPath'];
    final volume = row['volumeName'];
    if (name is! String ||
        name.isEmpty ||
        size is! int ||
        size < 0 ||
        modified is! int ||
        folder is! String ||
        volume is! String ||
        volume.isEmpty ||
        !_matchesVolume(uri, volume)) {
      return null;
    }
    return PhoneMediaRow._(
      name,
      uri,
      size,
      modified,
      folder,
      volume,
      generation as int?,
    );
  }

  @override
  Iterable<String> get keys => generation == null ? _fields : _withGeneration;

  // The JSON encoder visits every field. Avoid looking up each known key
  // again or materializing a temporary map for every cached PDF.
  @override
  void forEach(void Function(String, Object?) action) {
    action('name', name);
    action('uri', uri);
    action('isDirectory', false);
    action('sizeBytes', size);
    action('sizeKnown', true);
    action('lastModified', modified);
    action('folderPath', folder);
    action('volumeName', volume);
    if (generation != null) action('generationModified', generation);
  }

  // All exposed values are non-null. Avoid iterating keys in map comparisons.
  @override
  bool containsKey(Object? key) => this[key] != null;

  @override
  Object? operator [](Object? key) => switch (key) {
    'name' => name,
    'uri' => uri,
    'isDirectory' => false,
    'sizeBytes' => size,
    'sizeKnown' => true,
    'lastModified' => modified,
    'folderPath' => folder,
    'volumeName' => volume,
    'generationModified' => generation,
    _ => null,
  };
}
