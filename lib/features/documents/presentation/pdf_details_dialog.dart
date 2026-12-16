import 'dart:io';
import 'package:flutter/material.dart';
import '../data/document_repository.dart';
import '../data/quick_access_repository.dart';

class PdfDetailsDialog {
  static String fullName(String name) => name.toLowerCase().endsWith('.pdf') ? name : '$name.pdf';

  static DateTime? modified(Object? value) {
    if (value is DateTime) return value;
    if (value is num && value > 0) return DateTime.fromMillisecondsSinceEpoch(value.toInt());
    if (value is String) return DateTime.tryParse(value);
    return null;
  }

  static String sizeLabel(int? bytes) {
    if (bytes == null || bytes < 0) return 'Unavailable';
    if (bytes >= 1073741824) return '${(bytes / 1073741824).toStringAsFixed(2)} GB ($bytes bytes)';
    if (bytes >= 1048576) return '${(bytes / 1048576).toStringAsFixed(2)} MB ($bytes bytes)';
    if (bytes >= 1024) return '${(bytes / 1024).toStringAsFixed(1)} KB ($bytes bytes)';
    return '$bytes bytes';
  }

  /// Read-only summary of the selected PDFs. Unknown sizes are never counted as zero.
  static Future<void> showSelection(BuildContext context, Iterable<int?> sizes) {
    final selected = sizes.toList(growable: false);
    final known = selected.whereType<int>().where((size) => size >= 0).toList();
    final total = known.fold<int>(0, (sum, size) => sum + size);
    final unknown = selected.length - known.length;
    return showDialog<void>(context: context, builder: (ctx) => AlertDialog(
      title: const Text('Details'),
      content: Column(mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start, children: [
          ListTile(contentPadding: EdgeInsets.zero,
            leading: const Icon(Icons.picture_as_pdf_outlined),
            title: Text('${selected.length} items')),
          const SizedBox(height: 12),
          Text('Total size', style: Theme.of(ctx).textTheme.labelLarge),
          SelectableText(unknown == 0 ? sizeLabel(total)
              : known.isEmpty ? 'Unavailable' : '${sizeLabel(total)} (known sizes only)'),
          if (unknown > 0) Text('$unknown file(s) with unavailable size'),
          const SizedBox(height: 12),
          Text('Contains', style: Theme.of(ctx).textTheme.labelLarge),
          Text('${selected.length} files'),
        ]),
      actions: [TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Close'))],
    ));
  }

  static String dateLabel(DateTime? value) {
    if (value == null) return 'Unavailable';
    final date = value.toLocal();
    String two(int n) => n.toString().padLeft(2,'0');
    return '${two(date.day)}/${two(date.month)}/${date.year} · ${two(date.hour)}:${two(date.minute)}';
  }

  static String location(String uri, String? folder, String name) {
    if (uri.startsWith('file://')) {
      try { return Uri.parse(uri).toFilePath(); } catch (_) {}
    }
    if (uri.startsWith('/')) return uri;
    final path = folder?.trim() ?? '';
    if (path.isNotEmpty) return path.endsWith('/') ? path + fullName(name) : '$path/${fullName(name)}';
    // Opaque provider identifiers are not human-readable file paths.
    return uri.isEmpty || uri.contains('://') ? 'Unavailable' : uri;
  }

  // Grid paths describe the logical library hierarchy, never the physical
  // storage provider. Resolve only this document's active ancestors by ID.
  static Future<void> showGrid(BuildContext context, DocumentRecord doc,
      {QuickAccessRepository? folderPaths,
      Future<FileStat> Function(String path)? statFile}) async {
    var gridPath = 'Grid';
    final folderId = doc.folderId;
    if (folderId != null) {
      try {
        final folders = await (folderPaths ?? QuickAccessRepository()).folderPath(folderId);
        gridPath = ['Grid', ...folders.map((folder) => folder.name)].join(' / ');
      } catch (_) {
        // A missing or invalid hierarchy must not expose the physical path
        // or prevent the other PDF details from being displayed.
        gridPath = 'Unavailable';
      }
    }
    if (!context.mounted) return;
    await show(context, name: doc.name, uri: doc.storagePath, bytes: doc.sizeBytes,
      updated: doc.updatedAt, grid: true, gridPath: gridPath, statFile: statFile);
  }

  static Future<void> showPhone(BuildContext context, Map<String,Object?> row,
      {Future<FileStat> Function(String path)? statFile}) =>
    show(context, name: row['name'] as String? ?? 'PDF', uri: row['uri'] as String? ?? '',
      bytes: ((row['sizeBytes'] ?? row['size']) as num?)?.toInt(),
      updated: modified(row['lastModified']),
      folder: (row['folderPath'] ?? row['path'])?.toString(), grid: false, statFile: statFile);

  static Future<void> show(BuildContext context, {required String name, required String uri,
    required int? bytes, required DateTime? updated, String? folder, required bool grid,
    String? gridPath, Future<FileStat> Function(String path)? statFile}) async {
    // Read metadata only. Do not open, copy or scan the PDF.
    if (uri.startsWith('file://') || uri.startsWith('/')) {
      try {
        final path = uri.startsWith('file://') ? Uri.parse(uri).toFilePath() : uri;
        // Widget tests can provide deterministic metadata; real callers retain
        // the original asynchronous physical file stat.
        final stat = statFile == null ? await File(path).stat() : await statFile(path);
        if (stat.type == FileSystemEntityType.file) { bytes = stat.size; updated = stat.modified; }
      } catch (_) { /* retain stored metadata if physical access fails */ }
    }
    if (!context.mounted) return;
    await showDialog<void>(context: context, builder: (ctx) => AlertDialog(
      title: const Text('Details'),
      content: SingleChildScrollView(child: Column(mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text(grid ? 'Grid Storage' : 'Phone Storage', style: Theme.of(ctx).textTheme.labelLarge),
        for (final field in [
          ('Full PDF name', fullName(name)),
          ('File size', sizeLabel(bytes)),
          ('Last updated', dateLabel(updated)),
          ('Path', grid ? (gridPath ?? 'Unavailable') : location(uri, folder, name)),
        ]) ...[
          const SizedBox(height:12),
          Text(field.$1, style: Theme.of(ctx).textTheme.labelLarge),
          SelectableText(field.$2),
        ],
      ])),
      actions: [TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Close'))],
    ));
  }
}
