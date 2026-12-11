import 'dart:io';

import 'package:path/path.dart' as p;

import '../../../core/storage/grid_storage_boundary.dart';
import '../../../core/storage/storage_location_service.dart';

/// Supplements MediaStore with read-only discovery of WhatsApp documents
/// that were downloaded but not registered by the media scanner.
/// Call only for OS-authorized local volume roots, never for a SAF URI.
class PhoneWhatsAppPdfDiscovery {
  PhoneWhatsAppPdfDiscovery._();

  static const documentFolders = [
    'WhatsApp/Media/WhatsApp Documents',
    'WhatsApp Business/Media/WhatsApp Business Documents',
    'Android/media/com.whatsapp/WhatsApp/Media/WhatsApp Documents',
    'Android/media/com.whatsapp.w4b/WhatsApp Business/Media/WhatsApp Business Documents',
  ];

  static String _key(Map<String, Object?> item) {
    final folder = (item['folderPath'] as String? ?? '').replaceAll('\\', '/');
    final path = folder.isEmpty ? 'Internal' : folder;
    return '$path/${item['name']}';
  }

  static Future<List<Map<String, Object?>>> supplement({
    required List<Map<String, String>> roots,
    required Map<String, Object?> volumes,
    required List<Map<String, Object?>> indexed,
    required GridStorageBoundary boundary,
  }) async {
    final results = <Map<String, Object?>>[];
    final seen = {for (final row in indexed)
      if (row['isDirectory'] != true) _key(row)};
    for (var index = 0; index < roots.length; index++) {
      final raw = roots[index]['uri'] ?? '';
      final uri = Uri.tryParse(raw);
      if (uri?.scheme != 'file') continue;
      final root = Directory(uri!.toFilePath());
      if (!await root.exists()) continue;
      final canonicalRoot = await root.resolveSymbolicLinks();
      final volume = index == 0 ? 'external_primary' :
          p.basename(canonicalRoot).toLowerCase();
      final volumeState = volumes[volume];
      final label = index == 0 ? 'Internal' :
          (volumeState is Map ? volumeState['label'] as String? : null) ??
              roots[index]['name'] ?? 'External storage $index';
      for (final relative in documentFolders) {
        final candidate = Directory(p.join(canonicalRoot, relative));
        if (boundary.isManagedPath(candidate.path, scanRootUri: raw) ||
            !await candidate.exists()) {
          continue;
        }
        // Do not follow an alias outside the granted volume or into Grid.
        final canonical = await candidate.resolveSymbolicLinks();
        if (canonical != candidate.path || !p.isWithin(canonicalRoot, canonical)) continue;
        final pending = <Directory>[Directory(canonical)];
        final visited = <String>{};
        var scanned = 0;
        while (pending.isNotEmpty) {
          final directory = pending.removeLast();
          if (!visited.add(directory.path)) continue;
          await for (final entity in directory.list(followLinks: false)) {
            if (++scanned > 50000) {
              throw StateError('WhatsApp document scan exceeded the safe entry limit.');
            }
            if (boundary.isManagedPath(entity.path, scanRootUri: raw) ||
                StorageLocationService.isExcludedStorageDirectoryPath(entity.path)) {
              continue;
            }
            if (entity is Directory) {
              pending.add(entity);
            } else if (entity is File && p.extension(entity.path).toLowerCase() == '.pdf') {
              final actual = await entity.resolveSymbolicLinks();
              if (actual != entity.path || !p.isWithin(canonicalRoot, actual)) continue;
              final stat = await entity.stat();
              if (stat.type != FileSystemEntityType.file) continue;
              final row = <String,Object?>{
                'name': p.basename(entity.path),
                'uri': entity.uri.toString(),
                'folderPath': '$label/${p.relative(directory.path, from: canonicalRoot)}',
                'volumeName': volume,
                'isDirectory': false,
                'sizeBytes': stat.size,
                'sizeKnown': true,
                'lastModified': stat.modified.millisecondsSinceEpoch,
                'whatsappDirect': true,
              };
              if (!boundary.isManagedEntry(row, scanRootUri: raw, rootLabel: label) &&
                  seen.add(_key(row))) {
                results.add(row);
              }
            }
          }
        }
      }
    }
    return results;
  }
}
