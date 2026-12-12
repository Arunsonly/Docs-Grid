/// A read-only summary of the existing, Grid-filtered Phone PDF index.
/// No file reads, platform calls or database queries.
class PhonePdfStorageSummary {
  const PhonePdfStorageSummary({
    required this.knownBytes,
    required this.complete,
  });

  final int knownBytes;
  final bool complete;

  /// O(changed rows) for complete totals; fail safely for unknown sizes.
  PhonePdfStorageSummary applyChanges({
    required Iterable<Map<String, Object?>> removed,
    required Iterable<Map<String, Object?>> added,
    required Iterable<Map<String, Object?>> allEntries,
  }) {
    final before = PhonePdfStorageSummary.fromEntries(removed);
    final after = PhonePdfStorageSummary.fromEntries(added);
    final bytes = knownBytes - before.knownBytes + after.knownBytes;
    if (!complete || !before.complete || !after.complete || bytes < 0) {
      return PhonePdfStorageSummary.fromEntries(allEntries);
    }
    return PhonePdfStorageSummary(knownBytes: bytes, complete: true);
  }

  factory PhonePdfStorageSummary.fromEntries(
      Iterable<Map<String, Object?>> entries, {
      bool inventoryComplete = true,
  }) {
    var bytes = 0;
    var complete = inventoryComplete;
    for (final entry in entries) {
      if (entry['isInaccessible'] == true ||
          entry['isInaccessibleSummary'] == true ||
          entry['isIncomplete'] == true ||
          entry['isSizeIncomplete'] == true ||
          entry['isUnverified'] == true) {
        complete = false;
      }
      // Folder rows include aggregate sizes; counting them duplicates PDFs.
      if (entry['isDirectory'] == true) continue;
      final name = entry['name'];
      if (name is! String || !name.toLowerCase().endsWith('.pdf')) continue;
      final size = entry['sizeBytes'];
      if (entry['sizeKnown'] == false || size is! num ||
          !size.isFinite || size < 0) {
        complete = false;
        continue;
      }
      bytes += size.toInt();
    }
    return PhonePdfStorageSummary(knownBytes: bytes, complete: complete);
  }
}
