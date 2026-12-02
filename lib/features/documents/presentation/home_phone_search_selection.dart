/// Resolve selection against the current search, not a stale saved row.
/// URI is the opaque provider identity: matching names and folder labels
/// are never treated as identity, and duplicate index rows are acted on once.
List<Map<String, Object?>> selectedHomePhoneSearchRows(
  Iterable<Map<String, Object?>> matches,
  Set<String> selectedUris,
) {
  final seen = <String>{};
  return matches.where((row) {
    final uri = row['uri'];
    return uri is String && uri.isNotEmpty &&
        selectedUris.contains(uri) && seen.add(uri);
  }).toList(growable: false);
}

Set<String> homePhoneSearchUris(Iterable<Map<String, Object?>> matches) =>
    matches.map((row) => row['uri']).whereType<String>()
        .where((uri) => uri.isNotEmpty).toSet();
