import 'dart:collection';

/// Fixed schema for verified local PDFs. No per-file hash table. Rows with
/// extra fields (for example unverified placeholders) keep their full map.
final class PhoneDirectRow extends MapBase<String, Object?> {
  PhoneDirectRow(
    this.name,
    this.uri,
    this.folder,
    this.volume,
    this.size,
    this.modified,
  );

  final String name;
  final String uri;
  final String folder;
  final String volume;
  final int size;
  final int modified;

  static const _fields = [
    'name',
    'uri',
    'folderPath',
    'volumeName',
    'isDirectory',
    'whatsappDirect',
    'sizeBytes',
    'sizeKnown',
    'lastModified',
  ];

  static Map<String, Object?> freeze(Map<String, Object?> row) {
    if (row is PhoneDirectRow) return row;
    if (row.length == _fields.length &&
        row['whatsappDirect'] == true &&
        row['isDirectory'] == false &&
        row['sizeKnown'] == true &&
        row['name'] is String &&
        row['uri'] is String &&
        row['folderPath'] is String &&
        row['volumeName'] is String &&
        row['sizeBytes'] is int &&
        row['lastModified'] is int) {
      return PhoneDirectRow(
        row['name'] as String,
        row['uri'] as String,
        row['folderPath'] as String,
        row['volumeName'] as String,
        row['sizeBytes'] as int,
        row['lastModified'] as int,
      );
    }
    return Map<String, Object?>.unmodifiable(row);
  }

  @override
  Iterable<String> get keys => _fields;

  @override
  Object? operator [](Object? key) => switch (key) {
    'name' => name,
    'uri' => uri,
    'folderPath' => folder,
    'volumeName' => volume,
    'isDirectory' => false,
    'whatsappDirect' || 'sizeKnown' => true,
    'sizeBytes' => size,
    'lastModified' => modified,
    _ => null,
  };

  @override
  void operator []=(String key, Object? value) =>
      throw UnsupportedError('Read-only PDF');
  @override
  void clear() => throw UnsupportedError('Read-only PDF');
  @override
  Object? remove(Object? key) => throw UnsupportedError('Read-only PDF');
}
