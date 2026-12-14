import 'pdf_details_dialog.dart';
import 'dart:async';

import 'package:flutter/material.dart';

import '../../../core/widgets/storage_sort_controls.dart';
import '../../../core/storage/folder_preview_cache.dart';

import '../data/phone_resource_policy.dart';
import 'document_thumbnail.dart';
import 'selection_pdf_preview.dart';

class PhoneStorageBrowserScreen extends StatefulWidget {
  const PhoneStorageBrowserScreen({
    super.key,
    required this.rootName,
    required this.entries,
    required this.onOpenPdf,
    this.onMovePdf,
    this.onMoveWithinPhone,
    this.onRenamePdf,
    this.onSharePdf,
    this.onShareSelectedPdfs,
    this.onMoveSelectedWithinPhone,
    this.onTrashSelectedPdfs,
    this.onToggleStarPdf,
    this.starredUris = const <String>{},
    this.onTrashPdf,
    this.initialPath = '',
    this.embedded = false,
    this.active = true,
    this.onBackAtRoot,
    this.isLoading = false,
    this.inventoryComplete = true,
    this.onRefresh,
    this.cacheScope = '',
    this.resources,
  });

  final String rootName;
  final List<Map<String, Object?>> entries;
  final Future<void> Function(String uri, String name) onOpenPdf;
  final Future<bool> Function(String uri, String name)? onMovePdf;
  final Future<bool> Function(String uri, String name)? onMoveWithinPhone;
  final Future<bool> Function(String uri, String name)? onRenamePdf;
  final Future<void> Function(String uri, String name)? onSharePdf;
  /// One native share sheet for all selected source PDFs.
  final Future<void> Function(List<Map<String, Object?>> selected)?
      onShareSelectedPdfs;
  /// Batch handlers choose a destination/confirm once and preserve per-file
  /// verification. Returning true means at least one source changed.
  final Future<bool> Function(List<Map<String, Object?>> selected)?
      onMoveSelectedWithinPhone;
  final Future<bool> Function(List<Map<String, Object?>> selected)?
      onTrashSelectedPdfs;
  final Future<void> Function(String uri, String name)? onToggleStarPdf;
  final Set<String> starredUris;
  final Future<bool> Function(String uri, String name)? onTrashPdf;
  final String initialPath;
  final bool embedded;
  final bool active;
  final VoidCallback? onBackAtRoot;
  final bool isLoading;
  // Partial results can be browsed but cannot prove a selected PDF is gone.
  final bool inventoryComplete;
  final Future<void> Function()? onRefresh;
  /// Identifies the granted storage roots, preventing stale cross-root reuse.
  final String cacheScope;
  final PhoneResourcePolicy? resources;

  @override
  State<PhoneStorageBrowserScreen> createState() =>
      _PhoneStorageBrowserScreenState();
}

class _PhoneStorageBrowserScreenState extends State<PhoneStorageBrowserScreen> {
  String? _selectedFolderPath;
  final Set<String> _selectedPdfUris = <String>{};
  bool _isSelectingPdfs = false;
  bool _selectionBusy = false;
  late final TextEditingController _searchController;
  StorageSortField _sortField = StorageSortField.name;
  bool _sortAscending = true;
  int _sortRevision = 0;
  List<Map<String, Object?>>? _groupedEntries;
  String? _groupedRoot;
  StorageSortField? _groupedSortField;
  bool? _groupedSortAscending;
  Map<String, List<Map<String, Object?>>>? _groupedCache;
  List<Map<String, Object?>>? _cachedPdfRows;
  List<Map<String, Object?>>? _cachedPdfSource;
  FolderPreview? _savedSelectedPreview;
  int _previewRevision = 0;
  int _scopeRevision = 0;
  bool _writingPreview = false;
  bool _previewPending = false;
  // Phone's complete indexed metadata is already available. Build only the
  // first visible rows; reveal later rows progressively on demand.
  static const int _renderPageSize = 60;
  int _visibleFolderLimit = _renderPageSize;
  int? _folderLimitBeforeSearch;
  int _visiblePdfLimit = _renderPageSize;
  bool _hasMoreFolderRows = false;
  bool _hasMorePdfRows = false;
  bool _nextRenderPageScheduled = false;

  void _resetVisiblePages() {
    _visibleFolderLimit = _renderPageSize;
    _visiblePdfLimit = _renderPageSize;
    _hasMoreFolderRows = false;
    _hasMorePdfRows = false;
  }

  void _showMoreVisibleRows() {
    if (!mounted) return;
    setState(() {
      if (_hasMoreFolderRows) {
        _visibleFolderLimit += _renderPageSize;
      } else if (_hasMorePdfRows) {
        _visiblePdfLimit += _renderPageSize;
      }
    });
  }

  void _loadMoreOnScroll(ScrollNotification notification) {
    if (notification.depth != 0 ||
        notification.metrics.extentAfter > 1000 ||
        (notification is ScrollUpdateNotification &&
            (notification.scrollDelta ?? 0) <= 0) ||
        (notification is OverscrollNotification &&
            notification.overscroll <= 0) ||
        (!_hasMoreFolderRows && !_hasMorePdfRows) ||
        _nextRenderPageScheduled ||
        (notification is! ScrollUpdateNotification &&
            notification is! OverscrollNotification)) {
      return;
    }
    _nextRenderPageScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _nextRenderPageScheduled = false;
      if (mounted && (_hasMoreFolderRows || _hasMorePdfRows)) {
        _showMoreVisibleRows();
      }
    });
  }

  @override
  void initState() {
    super.initState();
    _searchController = TextEditingController();
    widget.resources?.addListener(_releaseObsoleteViews);
    unawaited(_restoreSortPreference());
    // Initial paths from MediaStore/Recent may include the synthetic
    // "Internal/" volume label; browser folder keys are root-relative.
    _selectedFolderPath =
        widget.initialPath.isEmpty ? null : _rootRelativePath(widget.initialPath);
    if (_selectedFolderPath != null) {
      unawaited(_restoreSelectedPreview(_selectedFolderPath!));
    }
  }

  @override
  void didUpdateWidget(covariant PhoneStorageBrowserScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.resources != widget.resources) {
      oldWidget.resources?.removeListener(_releaseObsoleteViews);
      widget.resources?.addListener(_releaseObsoleteViews);
    }
    final sourceChanged = !identical(oldWidget.entries, widget.entries);
    final scopeChanged = oldWidget.cacheScope != widget.cacheScope;
    final verified = widget.inventoryComplete && !widget.isLoading;
    final verificationChanged = oldWidget.inventoryComplete != widget.inventoryComplete;
    final viewChanged = sourceChanged || scopeChanged ||
        oldWidget.rootName != widget.rootName || verificationChanged;
    final selected = _selectedFolderPath;
    if (viewChanged || oldWidget.isLoading != widget.isLoading) {
      // Invalidate pending reads by number only. A read must not retain the
      // inventory or win a race against a newer list at the same path.
      _previewRevision++;
      _previewPending = false;
      _savedSelectedPreview = null;
      _releaseObsoleteViews();
    }
    if (scopeChanged) {
      _scopeRevision++;
      _folderLimitBeforeSearch = null;
      _resetVisiblePages();
      _selectedPdfUris.clear();
      _isSelectingPdfs = false;
    } else if (verified && (sourceChanged || verificationChanged || oldWidget.isLoading) &&
        _selectedPdfUris.isNotEmpty) {
      // O(selected) temporary space, no extra inventory-wide URI set.
      final missing = Set<String>.of(_selectedPdfUris);
      for (final row in _pdfs) {
        missing.remove(row['uri']);
        if (missing.isEmpty) break;
      }
      _selectedPdfUris.removeAll(missing);
    }
    if (selected == null) return;
    if (widget.isLoading && (viewChanged || !oldWidget.isLoading)) {
      unawaited(_restoreSelectedPreview(selected));
    }
    if (viewChanged || (oldWidget.isLoading && !widget.isLoading)) {
      _scheduleSelectedPreviewWrite(selected);
    }
  }

  void _selectFolder(String path) {
    setState(() {
      _previewRevision++;
      _previewPending = false;
      _selectedFolderPath = path;
      _selectedPdfUris.clear();
      _isSelectingPdfs = false;
      _savedSelectedPreview = null;
      // The parent folder list must retain its revealed rows and offset.
      _visiblePdfLimit = _renderPageSize;
      _hasMorePdfRows = false;
    });
    if (widget.isLoading) {
      unawaited(_restoreSelectedPreview(path));
    } else {
      _scheduleSelectedPreviewWrite(path);
    }
  }

  void _scheduleSelectedPreviewWrite(String path) {
    if (!widget.inventoryComplete || widget.cacheScope.isEmpty || widget.isLoading) return;
    final revision = _previewRevision;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || _previewRevision != revision || _selectedFolderPath != path) return;
      // Keep only a dirty bit behind an active write, never a queue of
      // historical previews. Resolve the current path and rows at drain time.
      _previewPending = true;
      if (!_writingPreview) unawaited(_drainSelectedPreview());
    });
  }

  Future<void> _drainSelectedPreview() async {
    _writingPreview = true;
    try {
      while (mounted && _previewPending) {
        _previewPending = false;
        final path = _selectedFolderPath;
        if (path == null || !widget.inventoryComplete || widget.isLoading || widget.cacheScope.isEmpty ||
            !(widget.resources?.allowOptionalMaintenance ?? true)) {
          return;
        }
        await _saveSelectedFolderPreview(path);
      }
    } finally {
      _writingPreview = false;
    }
  }

  Future<void> _restoreSelectedPreview(String path) async {
    if (!widget.isLoading || widget.cacheScope.isEmpty ||
        (_directPdfFolders[path]?.isNotEmpty ?? false)) {
      return;
    }
    final revision = _previewRevision;
    final scope = widget.cacheScope;
    final saved = await FolderPreviewCache.read(
      FolderPreviewCache.phoneKey(scope, path),
    );
    if (saved == null || !mounted || revision != _previewRevision ||
        !widget.isLoading ||
        _selectedFolderPath != path || widget.cacheScope != scope) {
      return;
    }
    setState(() => _savedSelectedPreview = saved);
  }

  // Do not keep the grouped file list across asynchronous disk I/O.
  Future<void> _saveSelectedFolderPreview(String path) {
    final files = _directPdfFolders[path];
    if (files == null || files.isEmpty ||
        files.length > FolderPreviewCache.maxItemsPerFolder) {
      return Future<void>.value();
    }
    final preview = FolderPreview(
      key: FolderPreviewCache.phoneKey(widget.cacheScope, path),
      savedAt: DateTime.now().toUtc(),
      items: [
        for (final file in files)
          if (_isPdfFile(file))
            FolderPreviewItem(
              name: file['name'] as String,
              isFolder: false,
              sizeBytes: (file['sizeBytes'] as num?)?.toInt() ?? 0,
            ),
      ],
    );
    return FolderPreviewCache.write(preview);
  }

  // Do not discard current search, grouping, selected folder or scroll.
  // Only drop derived views that no longer match their source inventory.
  void _releaseObsoleteViews({bool disposing = false}) {
    if (disposing || !identical(_cachedPdfSource, widget.entries)) {
      _cachedPdfRows = null;
      _cachedPdfSource = null;
    }
    if (disposing || !identical(_groupedEntries, widget.entries) ||
        _groupedRoot != widget.rootName) {
      _groupedRoot = null;
      _groupedCache = null;
      _groupedEntries = null;
      _groupedSortField = null;
      _groupedSortAscending = null;
    }
  }

  @override
  void dispose() {
    widget.resources?.removeListener(_releaseObsoleteViews);
    _previewPending = false;
    _savedSelectedPreview = null;
    _releaseObsoleteViews(disposing: true);
    _searchController.dispose();
    super.dispose();
  }

  Future<void> _restoreSortPreference() async {
    final revision = _sortRevision;
    final saved = await StorageSortPreference.load(StorageSortPreference.phoneKey);
    if (!mounted || _sortRevision != revision || saved == null) return;
    setState(() {
      _sortField = saved.field;
      _sortAscending = saved.ascending;
    });
  }

  void _changeSort({StorageSortField? field, bool? ascending}) {
    _sortRevision++;
    setState(() {
      if (field != null) _sortField = field;
      if (ascending != null) _sortAscending = ascending;
      _resetVisiblePages();
    });
    unawaited(StorageSortPreference.save(
      StorageSortPreference.phoneKey,
      field: _sortField,
      ascending: _sortAscending,
      explicit: true,
    ).catchError((Object _) {
      // User's immediate in-memory selection still works if OS storage fails.
    }));
  }

  String _normalizePath(String value) {
    final separator = String.fromCharCode(92);
    return value
        .trim()
        .replaceAll(separator, '/')
        .replaceAll(RegExp(r'/+'), '/')
        .replaceAll(RegExp(r'^/+|/+$'), '');
  }

  String _rootRelativePath(String value) {
    final raw = _normalizePath(value);
    final root = _normalizePath(widget.rootName);
    if (raw.toLowerCase() == root.toLowerCase()) return '';
    if (raw.length > root.length &&
        raw.substring(0, root.length).toLowerCase() == root.toLowerCase() &&
        raw[root.length] == '/') {
      return raw.substring(root.length + 1);
    }

    // Scanner root label and visible screen title are intentionally different.
    const internalRoot = 'Internal';
    if (raw.toLowerCase() == internalRoot.toLowerCase()) return '';
    if (raw.length > internalRoot.length &&
        raw.substring(0, internalRoot.length).toLowerCase() ==
            internalRoot.toLowerCase() &&
        raw[internalRoot.length] == '/') {
      return raw.substring(internalRoot.length + 1);
    }
    return raw;
  }

  String _normalizedFolderPath(Map<String, Object?> entry) {
    final folderPath = entry['folderPath'];
    final path = entry['path'];
    final rawValue = folderPath is String && folderPath.trim().isNotEmpty
        ? folderPath
        : path ?? folderPath ?? '';
    if (rawValue is! String) return '';
    return _rootRelativePath(rawValue);
  }

  String _normalizedDirectoryPath(Map<String, Object?> entry) {
    final rawValue = entry['path'];
    if (rawValue is! String) return '';
    // "Internal" is the virtual folder for PDFs at the volume root.
    // A pending Recycle Bin placeholder still needs to appear when the
    // root's last PDF has been deleted; otherwise path normalization hides it.
    if (entry['isPending'] == true &&
        _normalizePath(rawValue).toLowerCase() == 'internal') {
      return 'Internal';
    }
    return _rootRelativePath(rawValue);
  }

  bool _isPdfFile(Map<String, Object?> entry) {
    if (entry['isDirectory'] == true ||
        entry['isInaccessible'] == true ||
        entry['isInaccessibleSummary'] == true) {
      return false;
    }
    final name = entry['name'];
    final uri = entry['uri'];
    return name is String &&
        name.trim().toLowerCase().endsWith('.pdf') &&
        uri is String &&
        uri.trim().isNotEmpty;
  }

  List<Map<String, Object?>> get _pdfs {
    if (identical(widget.entries, _cachedPdfSource) &&
        _cachedPdfRows != null) {
      return _cachedPdfRows!;
    }
    final result = widget.entries.where(_isPdfFile).toList(growable: false);
    _cachedPdfSource = widget.entries;
    _cachedPdfRows = result;
    return result;
  }

  DateTime? _modifiedAt(Map<String, Object?> entry) {
    final value = entry['lastModified'];
    if (value is num && value > 0) {
      return DateTime.fromMillisecondsSinceEpoch(value.toInt());
    }
    if (value is String) return DateTime.tryParse(value);
    if (value is DateTime) return value;
    return null;
  }

  int _comparePdfs(Map<String, Object?> a, Map<String, Object?> b) {
    final result = compareStorageItems(
      nameA: a['name'] as String,
      nameB: b['name'] as String,
      dateA: _modifiedAt(a),
      dateB: _modifiedAt(b),
      field: _sortField,
      ascending: _sortAscending,
    );
    if (result != 0) return result;
    return (a['uri'] as String).compareTo(b['uri'] as String);
  }

  Map<String, List<Map<String, Object?>>> get _directPdfFolders {
    // Search, Favorites and partial UI updates should not sort all PDFs
    // again unless the source snapshot or sorting preference changed.
    final cached = _groupedCache;
    if (cached != null &&
        identical(_groupedEntries, widget.entries) &&
        _groupedRoot == widget.rootName &&
        _groupedSortField == _sortField &&
        _groupedSortAscending == _sortAscending) {
      return cached;
    }
    final grouped = <String, List<Map<String, Object?>>>{};
    // Cache directory dates once. Calculating them during every sort
    // comparison would turn large libraries into quadratic work.
    final lastModifiedByFolder = <String, DateTime>{};
    for (final pdf in _pdfs) {
      final rawPath = _normalizedFolderPath(pdf);
      // Root-level MediaStore PDFs retain the volume's identity: an SD root
      // is never silently relabelled as Internal.
      final volume = pdf['volumeName'] as String?;
      final rootLabel = _normalizePath(widget.rootName);
      final group = volume == 'external_primary'
          ? 'Internal'
          : volume != null && volume.isNotEmpty
              ? 'External storage $volume'
              : (rootLabel.toLowerCase().contains('internal')
                  ? 'Internal' : (rootLabel.isEmpty ? 'Storage root' : rootLabel));
      final path = rawPath.isEmpty ? group : rawPath;
      (grouped[path] ??= <Map<String, Object?>>[]).add(pdf);
      final date = _modifiedAt(pdf);
      final previous = lastModifiedByFolder[path];
      if (date != null && (previous == null || date.isAfter(previous))) {
        lastModifiedByFolder[path] = date;
      }
    }
    for (final entry in widget.entries) {
      if (entry['isDirectory'] != true ||
          entry['isInaccessible'] == true ||
          entry['isInaccessibleSummary'] == true) {
        continue;
      }
      final path = _normalizedDirectoryPath(entry);
      if (path.isEmpty) continue;
      final count = (entry['pdfCount'] as num?)?.toInt() ?? 0;
      if (count > 0) {
        grouped.putIfAbsent(path, () => <Map<String, Object?>>[]);
        final directoryDate = _modifiedAt(entry);
        final previous = lastModifiedByFolder[path];
        if (directoryDate != null &&
            (previous == null || directoryDate.isAfter(previous))) {
          lastModifiedByFolder[path] = directoryDate;
        }
      }
    }
    final sorted = grouped.keys.toList()
      ..sort((a, b) => compareStorageItems(
            nameA: a,
            nameB: b,
            dateA: lastModifiedByFolder[a],
            dateB: lastModifiedByFolder[b],
            field: _sortField,
            ascending: _sortAscending,
          ));
    final result = <String, List<Map<String, Object?>>>{
      for (final path in sorted)
        path: grouped[path]!..sort(_comparePdfs),
    };
    _groupedRoot = widget.rootName;
    _groupedEntries = widget.entries;
    _groupedSortField = _sortField;
    _groupedSortAscending = _sortAscending;
    _groupedCache = result;
    return result;
  }

  Map<String, Object?>? _directoryFor(String path) {
    for (final entry in widget.entries) {
      if (entry['isDirectory'] == true &&
          _normalizedDirectoryPath(entry) == path) {
        return entry;
      }
    }
    return null;
  }

  String _folderName(String path) => path.split('/').last;

  String _displayPath(String path) =>
      path.startsWith('/') ? path : '${widget.rootName}/$path';

  String _formatSize(int bytes) {
    if (bytes < 1024) return '$bytes B';
    if (bytes < 1024 * 1024) return '${(bytes / 1024).toStringAsFixed(1)} KB';
    if (bytes < 1024 * 1024 * 1024) {
      return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB';
    }
    return '${(bytes / (1024 * 1024 * 1024)).toStringAsFixed(2)} GB';
  }

  String _formatModifiedAt(Object? rawValue) {
    DateTime? value;
    if (rawValue is num && rawValue > 0) {
      value = DateTime.fromMillisecondsSinceEpoch(rawValue.toInt()).toLocal();
    } else if (rawValue is String && rawValue.trim().isNotEmpty) {
      value = DateTime.tryParse(rawValue)?.toLocal();
    } else if (rawValue is DateTime) {
      value = rawValue.toLocal();
    }
    if (value == null) return 'Date unavailable';
    const months = <String>[
      'Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun',
      'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec',
    ];
    final day = value.day.toString().padLeft(2, '0');
    final hour = value.hour.toString().padLeft(2, '0');
    final minute = value.minute.toString().padLeft(2, '0');
    return '$day-${months[value.month - 1]}-${value.year} $hour:$minute';
  }


  void _startPdfSelection(Map<String, Object?> entry) {
    final uri = entry['uri'] as String;
    setState(() {
      _isSelectingPdfs = true;
      _selectedPdfUris.add(uri);
    });
  }

  void _togglePdfSelection(Map<String, Object?> entry) {
    final uri = entry['uri'] as String;
    setState(() {
      _isSelectingPdfs = true;
      if (!_selectedPdfUris.add(uri)) _selectedPdfUris.remove(uri);
    });
  }

  void _clearPdfSelection() {
    if (!_isSelectingPdfs) return;
    setState(() {
      _isSelectingPdfs = false;
      _selectedPdfUris.clear();
    });
  }

  List<Map<String, Object?>> _selectionScopePdfs() {
    final query = _searchController.text.trim().toLowerCase();
    final folder = _selectedFolderPath;
    if (folder == null && query.isEmpty) return const <Map<String, Object?>>[];
    final source = folder == null
        ? _pdfs
        : (_directPdfFolders[folder] ?? const <Map<String, Object?>>[]);
    if (query.isEmpty) return source;
    return source.where((entry) {
      final name = (entry['name'] as String).toLowerCase();
      // Folder-name matches are rendered as folder tiles, not PDF rows.
      // Bulk selection must never include PDFs hidden from the search results.
      return name.contains(query);
    }).toList(growable: false);
  }

  List<Map<String, Object?>> _selectedPdfRows() {
    final rows = _pdfs.where((entry) => _selectedPdfUris.contains(entry['uri']))
        .toList(growable: false);
    // Never silently execute a bulk action on a subset of the selection.
    if ((!widget.inventoryComplete || widget.isLoading) &&
        rows.length != _selectedPdfUris.length) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
        content: Text('Some selected PDFs are unavailable. Refresh or update your selection.'),
      ));
      return const [];
    }
    return rows;
  }

  void _selectAllVisiblePdfs() {
    final ids = _selectionScopePdfs().map((row) => row['uri'] as String).toSet();
    if (ids.isEmpty) return;
    setState(() {
      if (_selectedPdfUris.containsAll(ids)) {
        _selectedPdfUris.removeAll(ids);
      } else {
        _selectedPdfUris.addAll(ids);
      }
    });
  }

  Future<void> _showSelectedPdfDetails() async {
    final chosen = _selectedPdfRows();
    if (chosen.isEmpty) return;
    var total = 0;
    for (final entry in chosen) {
      final bytes = (entry['sizeBytes'] as num?)?.toInt() ??
          (entry['size'] as num?)?.toInt() ?? 0;
      if (bytes > 0) total += bytes;
    }
    await showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Selection Details'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('Selected PDFs: ${chosen.length}'),
            const SizedBox(height: 8),
            Text('Total PDF size: ${_formatSize(total)}'),
          ],
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx),
              child: const Text('Close')),
        ],
      ),
    );
  }

  Future<void> _runSelectedPdfAction(String action) async {
    if (_selectionBusy) return;
    final chosen = _selectedPdfRows();
    if (chosen.isEmpty) return;
    final scope = _scopeRevision;
    setState(() => _selectionBusy = true);
    var changed = false;
    try {
      if (action == 'share') {
        if (widget.onShareSelectedPdfs != null) {
          await widget.onShareSelectedPdfs!(chosen);
        } else if (chosen.length == 1) {
          await widget.onSharePdf?.call(
              chosen.single['uri'] as String, chosen.single['name'] as String);
        }
      } else if (action == 'move') {
        changed = await widget.onMoveSelectedWithinPhone?.call(chosen) ??
            (chosen.length == 1
                ? await widget.onMoveWithinPhone?.call(
                      chosen.single['uri'] as String,
                      chosen.single['name'] as String) ?? false
                : false);
      } else if (action == 'trash') {
        changed = await widget.onTrashSelectedPdfs?.call(chosen) ??
            (chosen.length == 1
                ? await widget.onTrashPdf?.call(
                      chosen.single['uri'] as String,
                      chosen.single['name'] as String) ?? false
                : false);
      }
      if (!mounted || scope != _scopeRevision) return;
      if (changed) {
        _clearPdfSelection();
        await widget.onRefresh?.call();
      }
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Selected PDF action failed: $error')),
        );
      }
    } finally {
      if (mounted) setState(() => _selectionBusy = false);
    }
  }

  Widget _buildPdfSelectionToolbar() {
    final colors = Theme.of(context).colorScheme;
    return Material(
      key: const ValueKey('phone-pdf-floating-selection-bar'),
      elevation: 7,
      shadowColor: colors.shadow.withValues(alpha: 0.25),
      color: colors.secondaryContainer,
      borderRadius: BorderRadius.circular(24),
      clipBehavior: Clip.antiAlias,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 3, vertical: 4),
        child: Row(children: [
          IconButton(
            key: const ValueKey('phone-pdf-select-all'),
            tooltip: 'Select all PDFs',
            onPressed: _selectionBusy ? null : _selectAllVisiblePdfs,
            icon: const Icon(Icons.select_all),
            visualDensity: VisualDensity.compact,
          ),
          Expanded(
            child: Text(
              '${_selectedPdfUris.length} selected',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(fontWeight: FontWeight.w700),
            ),
          ),
          IconButton(
            key: const ValueKey('phone-pdf-share-selected'),
            tooltip: 'Share selected PDFs',
            onPressed: _selectionBusy || _selectedPdfUris.isEmpty ||
                    (widget.onShareSelectedPdfs == null &&
                        widget.onSharePdf == null)
                ? null : () => unawaited(_runSelectedPdfAction('share')),
            icon: const Icon(Icons.share_outlined),
            visualDensity: VisualDensity.compact,
          ),
          IconButton(
            key: const ValueKey('phone-pdf-move-selected'),
            tooltip: 'Move selected PDFs',
            onPressed: _selectionBusy || _selectedPdfUris.isEmpty ||
                    (widget.onMoveSelectedWithinPhone == null &&
                        widget.onMoveWithinPhone == null)
                ? null : () => unawaited(_runSelectedPdfAction('move')),
            icon: const Icon(Icons.drive_file_move_outlined),
            visualDensity: VisualDensity.compact,
          ),
          IconButton(
            key: const ValueKey('phone-pdf-delete-selected'),
            tooltip: 'Move selected PDFs to Recycle Bin',
            onPressed: _selectionBusy || _selectedPdfUris.isEmpty ||
                    (widget.onTrashSelectedPdfs == null &&
                        widget.onTrashPdf == null)
                ? null : () => unawaited(_runSelectedPdfAction('trash')),
            icon: const Icon(Icons.delete_outline),
            visualDensity: VisualDensity.compact,
          ),
          PopupMenuButton<String>(
            key: const ValueKey('phone-pdf-selected-more'),
            tooltip: 'PDF selection actions',
            enabled: !_selectionBusy,
            icon: const Icon(Icons.more_vert),
            onSelected: (action) {
              if (action == 'details') {
                unawaited(_showSelectedPdfDetails());
              }
            },
            itemBuilder: (_) => [
              PopupMenuItem<String>(
                value: 'details',
                enabled: _selectedPdfUris.isNotEmpty,
                child: const ListTile(
                  contentPadding: EdgeInsets.zero,
                  leading: Icon(Icons.info_outline),
                  title: Text('Details'),
                ),
              ),
            ],
          ),
        ]),
      ),
    );
  }

  Future<void> _runPdfAction(
    String action,
    Map<String, Object?> entry,
  ) async {
    final uri = entry['uri'] as String;
    final name = entry['name'] as String;
    final scope = _scopeRevision;
    var sourceChanged = false;
    if (action == 'move') {
      sourceChanged = await widget.onMovePdf?.call(uri, name) ?? false;
    } else if (action == 'move_phone') {
      sourceChanged = await widget.onMoveWithinPhone?.call(uri, name) ?? false;
    } else if (action == 'rename') {
      sourceChanged = await widget.onRenamePdf?.call(uri, name) ?? false;
    } else if (action == 'share') {
      await widget.onSharePdf?.call(uri, name);
    } else if (action == 'favorite') {
      await widget.onToggleStarPdf?.call(uri, name);
    } else if (action == 'details') {
      await PdfDetailsDialog.showPhone(context, entry);
    } else if (action == 'location') {
      await _showFileLocation(entry);
    } else if (action == 'trash') {
      sourceChanged = await widget.onTrashPdf?.call(uri, name) ?? false;
    }
    if (!sourceChanged || !mounted || scope != _scopeRevision) return;
    if (widget.embedded) {
      // A mutation changes the listing, not the user's navigation path.
      // The folder may legitimately become empty after the last PDF is removed.
      setState(() => _savedSelectedPreview = null);
      await widget.onRefresh?.call();
    } else {
      Navigator.of(context).pop();
    }
  }

  Future<void> _showFileLocation(Map<String, Object?> entry) async {
    final folderPath = _normalizedFolderPath(entry);
    final original = (entry['folderPath'] ?? entry['path'] ?? '').toString();
    final external = _normalizePath(original).startsWith('External storage');
    final display = external
        ? _normalizePath(original)
        : folderPath.isEmpty ? widget.rootName : _displayPath(folderPath);
    final scope = _scopeRevision;
    final openFolder = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('File Location'),
        content: SelectableText(display),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: const Text('Close'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialogContext, true),
            child: const Text('Open folder'),
          ),
        ],
      ),
    );
    if (openFolder == true && mounted && scope == _scopeRevision) {
      _selectFolder(folderPath.isEmpty ? 'Internal' : folderPath);
    }
  }


  void _clearPhoneSearch() {
    FocusManager.instance.primaryFocus?.unfocus();
    setState(() {
      _searchController.clear();
      final previousFolderLimit = _folderLimitBeforeSearch;
      _folderLimitBeforeSearch = null;
      _resetVisiblePages();
      if (previousFolderLimit != null) _visibleFolderLimit = previousFolderLimit;
    });
  }

  void _returnToPhoneFolders() {
    setState(() {
      _previewRevision++;
      _previewPending = false;
      _selectedFolderPath = null;
      _isSelectingPdfs = false;
      _selectedPdfUris.clear();
      _savedSelectedPreview = null;
      _visiblePdfLimit = _renderPageSize;
    });
  }

  void _handleBrowserBack() {
    if (MediaQuery.viewInsetsOf(context).bottom > 0) {
      FocusManager.instance.primaryFocus?.unfocus();
    } else if (_isSelectingPdfs) {
      _clearPdfSelection();
    } else if (_searchController.text.isNotEmpty) {
      _clearPhoneSearch();
    } else if (_selectedFolderPath != null) {
      _returnToPhoneFolders();
    } else {
      widget.onBackAtRoot?.call();
    }
  }

  Widget _buildSearchField() {
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 8, 12, 8),
      child: Row(
        children: [
          Expanded(
            child: TextField(
              key: const ValueKey('tour-phone-search'),
              controller: _searchController,
              onChanged: (value) {
                if (value.isEmpty) {
                  final previous = _folderLimitBeforeSearch;
                  _folderLimitBeforeSearch = null;
                  setState(() {
                    _resetVisiblePages();
                    if (previous != null) _visibleFolderLimit = previous;
                  });
                } else {
                  _folderLimitBeforeSearch ??= _visibleFolderLimit;
                  setState(_resetVisiblePages);
                }
              },
              decoration: InputDecoration(
                hintText: 'Search phone folders or PDF names',
                prefixIcon: const Icon(Icons.search),
                suffixIconConstraints: const BoxConstraints(
                    minHeight: 48, minWidth: 0),
                suffixIcon: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (_searchController.text.isNotEmpty)
                      IconButton(
                        tooltip: 'Clear search',
                        onPressed: _clearPhoneSearch,
                        icon: const Icon(Icons.close),
                      ),
                  ],
                ),
                filled: true,
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(18),
                  borderSide: BorderSide.none,
                ),
              ),
            ),
          ),
          StorageSortControls(
            field: _sortField,
            ascending: _sortAscending,
            onFieldChanged: (field) => _changeSort(field: field),
            onAscendingChanged: (value) => _changeSort(ascending: value),
          ),
        ],
      ),
    );
  }

  Widget _buildFolderTile(String path, List<Map<String, Object?>> files) {
    final directory = _directoryFor(path);
    final liveBytes = files.fold<int>(
          0,
          (sum, file) => sum + ((file['sizeBytes'] as num?)?.toInt() ?? 0),
        );
    final summaryBytes = (directory?['sizeBytes'] as num?)?.toInt() ?? 0;
    final bytes = summaryBytes > liveBytes ? summaryBytes : liveBytes;
    final summaryCount = (directory?['pdfCount'] as num?)?.toInt() ?? 0;
    final count = summaryCount > files.length ? summaryCount : files.length;
    return ListTile(
      key: ValueKey('phone-folder-$path'),
      leading: const Icon(Icons.folder_outlined),
      title: Text(
        _folderName(path),
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
      ),
      subtitle: Text('$count PDFs · ${_formatSize(bytes)}'),
      onTap: () => _selectFolder(path),
      trailing: PopupMenuButton<String>(
        tooltip: 'Folder details and actions',
        onSelected: (value) {
          if (value == 'open') _selectFolder(path);
        },
        itemBuilder: (_) => [
          PopupMenuItem<String>(
            enabled: false,
            child: SizedBox(
              width: 240,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(_folderName(path),
                      style: const TextStyle(fontWeight: FontWeight.w700)),
                  const SizedBox(height: 4),
                  Text(
                    _displayPath(path),
                    style: Theme.of(context).textTheme.bodySmall,
                    softWrap: true,
                  ),
                ],
              ),
            ),
          ),
          const PopupMenuDivider(),
          const PopupMenuItem(value: 'open', child: Text('Open folder')),
        ],
      ),
    );
  }

  Widget _buildPdfTile(
    Map<String, Object?> entry, {
    String? locationLabel,
  }) {
    final uri = entry['uri'] as String;
    final size = (entry['sizeBytes'] ?? entry['size']) as num?;
    final sizeBytes = size?.toInt() ?? 0;
    final details = <String>[
      _formatModifiedAt(entry['lastModified']),
      if (entry['sizeKnown'] == false || size == null || sizeBytes < 0)
        'Size unavailable'
      else
        _formatSize(sizeBytes),
      if (locationLabel != null && locationLabel.isNotEmpty) locationLabel,
    ].join(' · ');
    return ListTile(
      key: ValueKey('phone-pdf-$uri'),
      leading: SelectionPdfPreview(
        selecting: _isSelectingPdfs,
        openEnabled: !_selectionBusy,
        onOpen: () => unawaited(widget.onOpenPdf(uri, entry['name'] as String)),
        checkbox: Checkbox(
          key: ValueKey('phone-pdf-checkbox-$uri'),
          value: _selectedPdfUris.contains(uri),
          onChanged: (_) => _togglePdfSelection(entry),
        ),
        thumbnail: DocumentThumbnail(
          key: ValueKey('phone-thumbnail-$uri'),
          documentId: 'phone_$uri',
          storagePath: uri,
          sizeBytes: sizeBytes,
          sourceLastModifiedMillis: thumbnailModifiedMillis(entry['lastModified']),
        ),
      ),
      title: Text(
        entry['name'] as String,
        maxLines: 2,
        overflow: TextOverflow.ellipsis,
      ),
      subtitle: Text(details, maxLines: 2, overflow: TextOverflow.ellipsis),
      trailing: _isSelectingPdfs ? null : PopupMenuButton<String>(
        onSelected: (action) => _runPdfAction(action, entry),
        itemBuilder: (_) => [
          if (widget.onSharePdf != null)
            const PopupMenuItem(value: 'share', child: Text('Share PDF')),
          if (widget.onToggleStarPdf != null)
            PopupMenuItem(
              value: 'favorite',
              child: Text(widget.starredUris.contains(uri)
                  ? 'Remove from Star' : 'Add to Star'),
            ),
          if (widget.onRenamePdf != null)
            const PopupMenuItem(value: 'rename', child: Text('Rename')),
          if (widget.onMoveWithinPhone != null)
            const PopupMenuItem(value: 'move_phone', child: Text('Move')),
          if (widget.onMovePdf != null)
            const PopupMenuItem(value: 'move', child: Text('Move to Grid')),
          if (widget.onTrashPdf != null)
            const PopupMenuItem(value: 'trash', child: Text('Delete')),
          const PopupMenuItem(value: 'location', child: Text('File Location')),
          const PopupMenuItem(value: 'details', child: Text('Details')),
        ],
      ),
      onLongPress: () => _startPdfSelection(entry),
      onTap: () => _isSelectingPdfs
          ? _togglePdfSelection(entry)
          : widget.onOpenPdf(
              entry['uri'] as String,
              entry['name'] as String,
            ),
    );
  }

  Widget _buildBrowserContent() {
    final folders = _directPdfFolders;
    final selectedPath = _selectedFolderPath;
    final selectedFiles = selectedPath == null
        ? const <Map<String, Object?>>[]
        : folders[selectedPath] ?? const <Map<String, Object?>>[];
    final query = _searchController.text.trim().toLowerCase();
    final folderPaths = folders.keys
        .where((path) => query.isEmpty ||
            (selectedPath != null || _folderName(path).toLowerCase().contains(query)))
        .toList(growable: false);
    // A selected folder renders its already sorted direct children.
    // At the root without a search, count PDFs without sorting all of them.
    // Only real search results need a cross-folder sort.
    final List<Map<String, Object?>> matchingPdfs;
    if (selectedPath != null) {
      matchingPdfs = const <Map<String, Object?>>[];
    } else if (query.isEmpty) {
      matchingPdfs = _pdfs;
    } else {
      matchingPdfs = _pdfs.where((entry) {
        final name = (entry['name'] as String).toLowerCase();
        return name.contains(query);
      }).toList(growable: false)..sort(_comparePdfs);
    }

    final isSearching = query.isNotEmpty;
    var visiblePdfCount = matchingPdfs.length;
    final children = <WidgetBuilder>[];
    if (selectedPath == null) {
      if (folderPaths.isNotEmpty) {
        children.add((context) => 
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
            child: Text('FOLDERS',
                style: Theme.of(context).textTheme.labelLarge),
          ),
        );
        for (final path in folderPaths.take(_visibleFolderLimit)) {
          children.add((context) => _buildFolderTile(path, folders[path]!));
        }
      }
      if (isSearching && matchingPdfs.isNotEmpty) {
        children.add((context) => 
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 16, 16, 4),
            child: Text('PDF FILES',
                style: Theme.of(context).textTheme.labelLarge),
          ),
        );
        for (final entry in matchingPdfs.take(_visiblePdfLimit)) {
          final path = _normalizedFolderPath(entry);
          children.add((context) => _buildPdfTile(
            entry,
            locationLabel: path.isEmpty ? 'Internal' : _displayPath(path),
          ));
        }
      }
      if (children.isEmpty) {
        children.add((context) => 
          Padding(
            padding: const EdgeInsets.all(28),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  isSearching
                      ? 'No matching folders or PDFs.'
                      : widget.isLoading
                          ? 'Reading Phone storage…'
                          : 'No PDF folders found. Pull down to refresh.',
                  textAlign: TextAlign.center,
                ),
                if (!widget.isLoading && widget.entries.isEmpty &&
                    widget.onRefresh != null) ...[
                  const SizedBox(height: 12),
                  FilledButton.icon(
                    onPressed: widget.onRefresh,
                    icon: const Icon(Icons.folder_open_outlined),
                    label: const Text('Open Phone storage'),
                  ),
                ],
              ],
            ),
          ),
        );
      }
    } else {
      final visibleFiles = isSearching
          ? selectedFiles.where((entry) {
                  final name = (entry['name'] as String).toLowerCase();
                  return name.contains(query);
                }).toList(growable: false)
          : selectedFiles;
      visiblePdfCount = visibleFiles.length;
      if (visibleFiles.isEmpty && widget.isLoading &&
          _savedSelectedPreview != null && !isSearching) {
        // Read-only cold preview: no edit/share/delete actions from stale data.
        final saved = _savedSelectedPreview!;
        visiblePdfCount = saved.pdfCount;
        children.add((context) => const ListTile(
          leading: Icon(Icons.history),
          title: Text('Saved folder preview · verifying PDFs'),
        ));
        for (final item in saved.items.take(_visiblePdfLimit)) {
          children.add((context) => ListTile(
            leading: const Icon(Icons.picture_as_pdf_outlined),
            title: Text(item.name, maxLines: 1, overflow: TextOverflow.ellipsis),
            subtitle: Text(_formatSize(item.sizeBytes)),
          ));
        }
      } else if (visibleFiles.isEmpty) {
        children.add((context) => Padding(
          padding: const EdgeInsets.all(28),
          child: Center(
            child: Text(
              widget.isLoading
                  ? 'Scanning this folder…'
                  : isSearching
                      ? 'No matching PDFs in this folder.'
                      : 'No PDF files in this folder.',
            ),
          ),
        ));
      } else {
        for (final entry in visibleFiles.take(_visiblePdfLimit)) {
          children.add((context) => _buildPdfTile(entry));
        }
      }
    }

    _hasMoreFolderRows = selectedPath == null &&
        folderPaths.length > _visibleFolderLimit;
    _hasMorePdfRows = selectedPath == null
        ? isSearching && matchingPdfs.length > _visiblePdfLimit
        : visiblePdfCount > _visiblePdfLimit;
    if (_hasMoreFolderRows || _hasMorePdfRows) {
      children.add((context) => ListTile(
        key: const ValueKey('phone-next-page'),
        leading: const Icon(Icons.expand_more),
        title: const Text('Load more'),
        onTap: _showMoreVisibleRows,
      ));
    }

    final keyboardVisible = MediaQuery.viewInsetsOf(context).bottom > 0;
    return Stack(
      fit: StackFit.expand,
      children: [
        Column(
      children: [
        if (widget.embedded && selectedPath != null)
          Padding(
            padding: const EdgeInsets.fromLTRB(8, 0, 16, 0),
            child: Row(
              children: [
                IconButton(
                  tooltip: 'Back to folders',
                  onPressed: _handleBrowserBack,
                  icon: const Icon(Icons.arrow_back),
                ),
                Expanded(
                  child: Text(
                    _folderName(selectedPath),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: Theme.of(context).textTheme.titleMedium,
                  ),
                ),
              ],
            ),
          ),
        _buildSearchField(),
        if (widget.isLoading) const LinearProgressIndicator(minHeight: 2),
        Expanded(
          child: NotificationListener<ScrollNotification>(
            onNotification: (notification) {
              _loadMoreOnScroll(notification);
              return false;
            },
            child: RefreshIndicator(
              onRefresh: widget.onRefresh ?? () async {},
              child: ListView.builder(
                key: query.isEmpty
                    ? PageStorageKey<String>('phone-browser-${selectedPath ?? '__root__'}-${_sortField.name}-$_sortAscending')
                    : ValueKey<String>('phone-search-${selectedPath ?? '__root__'}-$query'),
                physics: const AlwaysScrollableScrollPhysics(),
                itemCount: children.length,
                itemBuilder: (context, index) => children[index](context),
              ),
            ),
          ),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
          child: Align(
            alignment: Alignment.centerLeft,
            child: Text(
              selectedPath == null
                  ? '${folderPaths.length} folders · ${matchingPdfs.length} PDFs'
                  : '$visiblePdfCount PDFs',
              style: Theme.of(context).textTheme.bodySmall,
            ),
          ),
        ),
        // The reserved area protects the last PDF and the count footer.
        if (_isSelectingPdfs && !keyboardVisible)
          const SizedBox(height: 72),
      ],
        ),
        if (_isSelectingPdfs && !keyboardVisible)
          Positioned(
            left: 12,
            right: 12,
            bottom: 12,
            child: SafeArea(
              top: false,
              child: _buildPdfSelectionToolbar(),
            ),
          ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final selectedPath = _selectedFolderPath;
    if (widget.embedded) {
      return PopScope<void>(
        canPop: !widget.active ||
            (!_isSelectingPdfs && _searchController.text.isEmpty &&
                selectedPath == null && widget.onBackAtRoot == null),
        onPopInvokedWithResult: (didPop, result) {
          if (didPop || !mounted || !widget.active) return;
          _handleBrowserBack();
        },
        child: _buildBrowserContent(),
      );
    }

    return PopScope<void>(
      canPop: !widget.active ||
          (!_isSelectingPdfs && _searchController.text.isEmpty &&
              selectedPath == null && widget.onBackAtRoot == null),
      onPopInvokedWithResult: (didPop, result) {
        if (didPop || !mounted || !widget.active) return;
        _handleBrowserBack();
      },
      child: Scaffold(
      appBar: AppBar(
        leading: selectedPath == null
            ? null
            : IconButton(
                tooltip: 'Back to folders',
                onPressed: _handleBrowserBack,
                icon: const Icon(Icons.arrow_back),
              ),
        title: Text(
          selectedPath == null ? widget.rootName : _folderName(selectedPath),
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
        ),
        actions: [
          IconButton(
            tooltip: 'Refresh Phone storage',
            onPressed: widget.onRefresh,
            icon: const Icon(Icons.refresh),
          ),
        ],
      ),
      body: _buildBrowserContent(),
      ),
    );
  }
}
