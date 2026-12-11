import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import '../diagnostics/diagnostic_log_store.dart';
import '../database/app_database.dart';
import 'storage_location_service.dart';

/// Only application-owned regeneratable files may be cleared. Never walk a
/// user-selected portable root for deletion, or remove a whole cache/temp tree.
class StorageInformationScreen extends StatefulWidget {
  const StorageInformationScreen({super.key, this.locationsForTesting});
  @visibleForTesting
  final Future<Map<String, String>> Function()? locationsForTesting;
  @override
  State<StorageInformationScreen> createState() => _StorageInformationScreenState();
}

class _StorageInformationScreenState extends State<StorageInformationScreen> {
  Map<String,Object?>? _data;
  bool _loading = true;
  bool _clearing = false;
  String? _error;

  @override
  void initState() { super.initState(); _load(); }

  Future<List<Directory>> _previewDirectories() async {
    final support = await getApplicationSupportDirectory();
    return [
      Directory(p.join(support.path,'docsgrid','Cache','Thumbnails')),
      Directory(p.join(support.path,'docsgrid','thumbnails')),
      Directory(p.join(support.path,'docsgrid_folder_previews_v1')),
    ];
  }

  Future<List<File>> _safePreviews() async {
    final support = await getApplicationSupportDirectory();
    final root = await support.resolveSymbolicLinks();
    final result = <File>[];
    for(final dir in await _previewDirectories()) {
      if (!await dir.exists()) continue;
      final actual = await dir.resolveSymbolicLinks();
      if (!p.isWithin(root,actual) || actual != p.join(root,p.relative(dir.path,from:support.path))) continue;
      await for(final entry in dir.list(followLinks:false)) {
        if(entry is! File) continue;
        final extension = p.extension(entry.path).toLowerCase();
        if (extension == '.png' || (extension == '.json' && p.basename(dir.path)=='docsgrid_folder_previews_v1')) {
          result.add(entry);
        }
      }
    }
    return result;
  }

  Future<int> _previewBytes() async {
    var total=0;
    for(final file in await _safePreviews()) {
      try { total += await file.length(); } on FileSystemException { /* regenerated concurrently */ }
    }
    return total;
  }

  Future<({int bytes,int zipFiles})?> _portableBytes(List<String?> roots) async {
    if (roots.whereType<String>().isEmpty) return null;
    final storage=StorageLocationService.instance;
    final visited=<String>{};
    final pending=roots.whereType<String>().toList();
    var bytes=0, zipFiles=0, entries=0;
    while(pending.isNotEmpty) {
      final uri=pending.removeLast();
      if(!visited.add(uri)) continue;
      final children=await storage.listDirectory(uri).timeout(const Duration(seconds:5));
      for(final entry in children) {
        if (++entries>100000) return null;
        final child=entry['uri'] as String;
        if(entry['isDirectory']==true) {
          pending.add(child);
        } else if(visited.add(child)) {
          final size=entry['size'];
          if(size is! num || size<0) return null;
          bytes+=size.toInt();
          if((entry['name'] as String).toLowerCase().endsWith('.zip')) zipFiles++;
        }
      }
    }
    return (bytes:bytes,zipFiles:zipFiles);
  }

  Future<void> _load() async {
    if(!mounted) return;
    setState(() { _loading=true; _error=null; });
    try {
      final db=await AppDatabase.instance.database;
      final docs=(await db.rawQuery('SELECT COUNT(*) AS n, COALESCE(SUM(size_bytes),0) AS bytes FROM documents WHERE deleted_at IS NULL')).single;
      final folders=(await db.rawQuery('SELECT COUNT(*) AS n FROM folders WHERE deleted_at IS NULL')).single;
      final cache=await _previewBytes();
      var database=0;
      for(final suffix in ['', '-wal','-shm']) {
        final f=File(db.path+suffix);
        if(await f.exists()) database+=await f.length();
      }
      int? free;
      try {
        free=await const MethodChannel('docsgrid/storage').invokeMethod<int>('getFreeStorageBytes');
      } catch (_) {}
      final locations=await (widget.locationsForTesting?.call() ?? (Platform.isIOS
          ? StorageLocationService.iosPrivateArchiveLocations()
          : StorageLocationService.instance.portableDataLocationsIfAvailable()));
      ({int bytes,int zipFiles})? backups;
      try {
        if (Platform.isIOS) {
          var bytes=0, zipFiles=0;
          for (final key in ['backupsUri','recoveryUri']) {
            final uri=locations[key];
            if (uri==null) continue;
            final dir=Directory(Uri.parse(uri).toFilePath());
            if (!await dir.exists()) continue;
            await for (final entry in dir.list(recursive:true,followLinks:false)) {
              if(entry is File) {
                bytes+=await entry.length();
                if(entry.path.toLowerCase().endsWith('.zip')) zipFiles++;
              }
            }
          }
          backups=(bytes:bytes,zipFiles:zipFiles);
        } else {
          backups=await _portableBytes([locations['backupsUri'],locations['databaseUri'],locations['recoveryUri']]).timeout(const Duration(seconds:15));
        }
      } catch (_) {}
      if(!mounted) return;
      setState(() {
        _data={'docs':docs['n'],'pdfBytes':docs['bytes'],'folders':folders['n'],
          'cache':cache,'db':database,'backupBytes':backups?.bytes,'backupCount':backups?.zipFiles,
          'free':free,'root':locations['rootUri']};
        _loading=false;
      });
    } catch(error) {
      if(mounted) setState(() { _error=error.toString(); _loading=false; });
    }
  }

  Future<void> _clearCache() async {
    if(_clearing||_loading) return;
    final ok=await showDialog<bool>(context:context,builder:(ctx)=>AlertDialog(
      title:const Text('Clear preview cache?'),
      content:const Text('Only temporary document and folder previews will be removed. They will be recreated when needed. Your PDFs, backups, reminders and other saved data will stay unchanged.'),
      actions:[
        TextButton(onPressed:()=>Navigator.pop(ctx,false),child:const Text('Cancel')),
        FilledButton(onPressed:()=>Navigator.pop(ctx,true),child:const Text('Clear Cache')),
      ]));
    if(ok!=true||!mounted) return;
    setState(()=>_clearing=true);
    try {
      for(final file in await _safePreviews()) {
        try {
          if(await FileSystemEntity.type(file.path,followLinks:false)==FileSystemEntityType.file) await file.delete();
        } on FileSystemException { /* active previews can be regenerated */ }
      }
      if(mounted) ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content:Text('Preview cache cleared.')));
    } catch(error) {
      await DiagnosticLogStore.instance.recordError('Clear previews', error);
      if(mounted) ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content:Text('Some previews could not be cleared. Please try again.')));
    } finally {
      if(mounted) {setState(()=>_clearing=false);await _load();}
    }
  }

  String _size(Object? value) {
    if(value is! num) return 'Unavailable';
    if(value>=1073741824) return '${(value/1073741824).toStringAsFixed(2)} GB';
    if(value>=1048576) return '${(value/1048576).toStringAsFixed(1)} MB';
    if(value>=1024) return '${(value/1024).toStringAsFixed(1)} KB';
    return '$value B';
  }

  @override
  Widget build(BuildContext context) {
    final d = _data;
    return Scaffold(
      appBar: AppBar(title: const Text('Storage'), actions: [
        IconButton(
          onPressed: _loading || _clearing ? null : _load,
          icon: const Icon(Icons.refresh),
          tooltip: 'Refresh',
        ),
      ]),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : _error != null || d == null
              ? Center(child: TextButton(
                  onPressed: _load,
                  child: const Text('Could not read storage. Retry'),
                ))
              : StorageInformationContent(
                  data: d,
                  formatSize: _size,
                  onClearCache: _clearing || d['cache'] == 0
                      ? null : _clearCache,
                ),
    );
  }
}

/// Presentation only. The existing measurement and cache-deletion methods
/// remain in StorageInformationScreen; this widget performs no storage reads.
class StorageInformationContent extends StatelessWidget {
  const StorageInformationContent({
    super.key,
    required this.data,
    required this.formatSize,
    required this.onClearCache,
  });

  final Map<String, Object?> data;
  final String Function(Object?) formatSize;
  final VoidCallback? onClearCache;

  String? get _storagePath {
    final raw = data['root'];
    if (raw is! String || raw.isEmpty) return null;
    final uri = Uri.tryParse(raw);
    if (uri?.scheme == 'file') {
      try {
        return uri!.toFilePath();
      } catch (_) {
        // Keep opaque provider or malformed paths intact for copying.
      }
    }
    return raw;
  }

  Widget _heading(BuildContext context, String label) => Padding(
    padding: const EdgeInsets.only(top: 20, bottom: 8),
    child: Text(label, style: Theme.of(context).textTheme.titleMedium),
  );

  Widget _storageRow(BuildContext context, IconData icon, Color color,
      String label, String description, Object? bytes) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 14),
      child: Row(crossAxisAlignment: CrossAxisAlignment.center, children: [
        Container(
          width: 38, height: 38,
          decoration: BoxDecoration(
            color: color.withValues(alpha: .13),
            borderRadius: BorderRadius.circular(12),
          ),
          child: Icon(icon, color: color, size: 21),
        ),
        const SizedBox(width: 10),
        Expanded(flex: 3, child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(label, style: theme.textTheme.titleSmall),
            const SizedBox(height: 3),
            Text(description, style: theme.textTheme.bodySmall),
          ],
        )),
        const SizedBox(width: 8),
        Flexible(flex: 2, child: Align(
          alignment: Alignment.centerRight,
          child: Text(formatSize(bytes), textAlign: TextAlign.end,
              style: theme.textTheme.titleSmall),
        )),
      ]),
    );
  }

  Widget _stat(BuildContext context, IconData icon, String label, Object? value) {
    final theme = Theme.of(context);
    return Card(
      margin: EdgeInsets.zero,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 14),
        child: Column(children: [
          Icon(icon, color: theme.colorScheme.primary),
          const SizedBox(height: 8),
          Text(value?.toString() ?? 'Unavailable',
              textAlign: TextAlign.center, style: theme.textTheme.titleLarge),
          const SizedBox(height: 4),
          Text(label, textAlign: TextAlign.center, style: theme.textTheme.bodySmall),
        ]),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final dark = theme.brightness == Brightness.dark;
    final colors = [
      scheme.primary,
      dark ? const Color(0xFFFFC875) : const Color(0xFF936316),
      dark ? const Color(0xFF80D4B9) : const Color(0xFF267D67),
      dark ? const Color(0xFFC8B6F5) : const Color(0xFF7962B2),
    ];
    final values = [data['pdfBytes'], data['backupBytes'], data['cache'], data['db']];
    // Preserve the original total: no total is claimed if backup size is unknown.
    final total = data['backupBytes'] is num
        ? (data['pdfBytes'] as num) + (data['backupBytes'] as num) +
          (data['cache'] as num) + (data['db'] as num)
        : null;
    final path = _storagePath;
    const internalPrefix = '/storage/emulated/0';
    final internal = path == internalPrefix ||
        (path?.startsWith('$internalPrefix/') ?? false);
    final locationLabel = internal ? 'Internal storage' :
        path == null ? 'App-managed storage' : 'Selected storage location';
    final locationDescription = internal
        ? (path == internalPrefix ? 'Internal storage' : path!.substring(internalPrefix.length + 1))
        : 'DocsGrid';
    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        Card(
          margin: EdgeInsets.zero,
          color: scheme.surfaceContainerHighest,
          child: Padding(
            padding: const EdgeInsets.all(18),
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text('DocsGrid storage usage', style: theme.textTheme.titleSmall),
              const SizedBox(height: 6),
              if (total != null) ...[
                Text(formatSize(total), style: theme.textTheme.headlineMedium,
                    key: const ValueKey('storage-usage-total')),
                const SizedBox(height: 5),
                Text('Space used by your saved documents and app data', style: theme.textTheme.bodySmall),
                if (total > 0) ...[
                  const SizedBox(height: 14),
                  Semantics(
                    label: 'Storage breakdown by category',
                    child: ClipRRect(
                      borderRadius: BorderRadius.circular(8),
                      child: SizedBox(
                        height: 10,
                        child: Row(children: [
                          for (var i = 0; i < values.length; i++)
                            if (values[i] is num && (values[i] as num) > 0)
                              Expanded(
                                flex: ((values[i] as num) / total * 10000)
                                    .round().clamp(1, 10000).toInt(),
                                child: ColoredBox(color: colors[i]),
                              ),
                        ]),
                      ),
                    ),
                  ),
                ],
              ] else
                const Text('Total unavailable. Some storage details could not be read.'),
              const SizedBox(height: 14),
              const Divider(height: 1),
              const SizedBox(height: 12),
              Wrap(
                spacing: 12, runSpacing: 4,
                alignment: WrapAlignment.spaceBetween,
                children: [
                  const Text('Available device storage'),
                  Text(formatSize(data['free']), style: theme.textTheme.titleSmall),
                ],
              ),
            ]),
          ),
        ),
        _heading(context, 'Storage breakdown'),
        Card(margin: EdgeInsets.zero, child: Column(children: [
          _storageRow(context, Icons.picture_as_pdf_outlined, colors[0],
              'PDF documents', 'Your active Grid documents', data['pdfBytes']),
          const Divider(height: 1),
          _storageRow(context, Icons.archive_outlined, colors[1],
              'Backups & recovery', 'Saved backups and recovery data', data['backupBytes']),
          const Divider(height: 1),
          _storageRow(context, Icons.image_outlined, colors[2],
              'Preview cache', 'Document and folder previews', data['cache']),
          const Divider(height: 1),
          _storageRow(context, Icons.storage_outlined, colors[3],
              'Database', 'Saved document information and settings', data['db']),
        ])),
        _heading(context, 'Your library'),
        Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Expanded(child: _stat(context, Icons.picture_as_pdf_outlined, 'PDFs', data['docs'])),
          const SizedBox(width: 8),
          Expanded(child: _stat(context, Icons.folder_outlined, 'Folders', data['folders'])),
          const SizedBox(width: 8),
          Expanded(child: _stat(context, Icons.archive_outlined, 'ZIP backups', data['backupCount'])),
        ]),
        _heading(context, 'Storage location'),
        Card(margin: EdgeInsets.zero, child: ListTile(
          leading: const Icon(Icons.sd_storage_outlined),
          title: Text(locationLabel),
          subtitle: Text(locationDescription),
          trailing: path == null ? null : IconButton(
            tooltip: 'Copy storage location',
            icon: const Icon(Icons.copy_outlined),
            onPressed: () async {
              try {
                await Clipboard.setData(ClipboardData(text: path));
                if (context.mounted) {
                  ScaffoldMessenger.of(context).showSnackBar(
                    const SnackBar(content: Text('Storage location copied.')));
                }
              } catch (_) {
                if (context.mounted) {
                  ScaffoldMessenger.of(context).showSnackBar(
                    const SnackBar(content: Text('Could not copy storage location.')));
                }
              }
            },
          ),
        )),
        _heading(context, 'Manage storage'),
        Card(margin: EdgeInsets.zero, child: Padding(
          padding: const EdgeInsets.all(14),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text('Clear preview cache', style: theme.textTheme.titleMedium),
            const SizedBox(height: 4),
            Text(data['cache'] is num && (data['cache'] as num) > 0
                ? 'Free up to ${formatSize(data['cache'])}'
                : 'No preview files to clear'),
            const SizedBox(height: 12),
            SizedBox(width: double.infinity, child: OutlinedButton.icon(
              onPressed: onClearCache,
              icon: const Icon(Icons.delete_outline),
              label: const Text('Clear cache'),
            )),
            const SizedBox(height: 8),
            Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Icon(Icons.verified_user_outlined, size: 19, color: scheme.primary),
              const SizedBox(width: 8),
              Expanded(child: Text(
                'Only temporary previews are removed. Your documents, backups, imports, exports and saved information are kept.',
                style: theme.textTheme.bodySmall,
              )),
            ]),
          ]),
        )),
        const SizedBox(height: 16),
        Text('Includes Grid PDFs, backups, recovery files, previews and saved app information. The app itself, Recycle Bin and other files are not included.',
            style: theme.textTheme.bodySmall),
      ],
    );
  }
}
