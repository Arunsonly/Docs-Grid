import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

/// Preserve Unicode, spaces and ordinary punctuation. Only characters that
/// cannot safely be used in a portable file leaf are substituted.
String sharedPdfName(String displayName) {
  var name = displayName.replaceAll(RegExp(r'[<>:"/\\|?*\x00-\x1f\x7f]'), '_');
  if (name.trim().isEmpty || name.trim() == '.' || name.trim() == '..') {
    name = 'Document.pdf';
  }
  if (!name.toLowerCase().endsWith('.pdf')) name = '$name.pdf';
  final extension = name.substring(name.length - 4);
  final stem = name.substring(0, name.length - 4);
  return _boundedName(stem.trim().isEmpty ? 'Document' : stem, '', extension);
}

String _boundedName(String stem, String suffix, String extension) {
  // Android filesystems commonly impose a 255-byte filename limit.
  final available = 255 - utf8.encode(suffix + extension).length;
  var bytes = 0;
  final result = StringBuffer();
  for (final rune in stem.runes) {
    final char = String.fromCharCode(rune);
    final size = utf8.encode(char).length;
    if (bytes + size > available) break;
    result.write(char);
    bytes += size;
  }
  return '$result$suffix$extension';
}

/// Android's sharing implementation may flatten files into its own cache.
/// Reserve all original names first; only actual collisions get a suffix.
List<String> sharedPdfNames(List<String> displayNames) {
  final names = displayNames.map(sharedPdfName).toList(growable: false);
  final reserved = names.map((name) => name.toLowerCase()).toSet();
  final used = <String>{};
  return names.map((name) {
    if (used.add(name.toLowerCase())) return name;
    final extension = name.substring(name.length - 4);
    final stem = name.substring(0, name.length - 4);
    var counter = 2;
    while (true) {
      final candidate = _boundedName(stem, ' ($counter)', extension);
      counter++;
      if (!reserved.contains(candidate.toLowerCase()) &&
          used.add(candidate.toLowerCase())) {
        return candidate;
      }
    }
  }).toList(growable: false);
}

/// Every share session has its own private directory. No UUID is exposed in
/// the file leaf, and the source document is never renamed or deleted.
class PdfShareStaging {
  PdfShareStaging._(this.directory);

  final Directory directory;
  static const retention = Duration(days: 1);

  static Future<PdfShareStaging> create(Directory cache) async {
    final root = Directory(p.join(cache.path, 'docsgrid_pdf_share_staging'));
    await root.create(recursive: true);
    // Clean only our own old session directories. Do not follow symlinks.
    // The recipient may still read a recently dispatched file asynchronously.
    try {
      final cutoff = DateTime.now().subtract(retention);
      await for (final entry in root.list(followLinks: false)) {
        if (entry is! Directory || !p.basename(entry.path).startsWith('session-')) {
          continue;
        }
        try {
          if ((await entry.stat()).modified.isBefore(cutoff)) {
            await entry.delete(recursive: true);
          }
        } catch (_) {
          // Optional cache housekeeping must not interrupt a new share.
        }
      }
    } catch (_) {}
    return PdfShareStaging._(await root.createTemp('session-'));
  }

  File target(String name) {
    if (name != sharedPdfName(name)) {
      throw ArgumentError('Invalid share filename.');
    }
    return File(p.join(directory.path, name));
  }

  Future<void> discard() async {
    try {
      if (await directory.exists()) await directory.delete(recursive: true);
    } catch (_) {}
  }
}
