import 'dart:async';
import 'package:flutter/material.dart';
import '../data/duplicate_index.dart';
import 'document_thumbnail.dart';
import 'selection_pdf_preview.dart';
import 'duplicate_selection.dart';

class DuplicateFilesScreen extends StatefulWidget {
  const DuplicateFilesScreen({super.key, required this.phoneEntries,
    required this.indexReady, required this.indexEpoch, required this.onOpen,
    required this.onLocation, required this.onDetails, required this.onTrash,
    this.index, this.onTrashBatchFinished, this.onTrashAllCopy});
  final List<Map<String, Object?>> Function() phoneEntries;
  final bool Function() indexReady;
  final String Function() indexEpoch;
  final Future<void> Function(DuplicateFile) onOpen, onLocation, onDetails;
  final Future<bool> Function(DuplicateFile, DuplicateFile, String) onTrash;
  final DuplicateIndex? index;
  final Future<void> Function()? onTrashBatchFinished;
  /// Only invoked after explicit confirmation of a fully selected group.
  final Future<bool> Function(DuplicateFile, String)? onTrashAllCopy;

  @override
  State<DuplicateFilesScreen> createState() => _DuplicateFilesScreenState();
}

class _DuplicateFilesScreenState extends State<DuplicateFilesScreen>
    with WidgetsBindingObserver {
  late final DuplicateIndex _index = widget.index ?? DuplicateIndex();
  DuplicateScanResult? _result;
  bool _loading = true, _scanning = false, _paused = false, _busy = false;
  bool _foreground = true;
  int _checked = 0, _total = 0, _filter = 0;
  String? _error;
  Timer? _timer;
  int _generation = 0;
  final _selection = DuplicateSelection();
  final _warnedAllGroups = <String>{};
  bool _selecting = false;
  int _moving = 0, _moveTotal = 0;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    unawaited(_loadSaved());
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _foreground = state == AppLifecycleState.resumed;
    if (!_foreground) _pause();
  }

  Future<void> _loadSaved() async {
    try {
      final saved = await _index.saved();
      if (!mounted) return;
      setState(() { _result = saved; _loading = false; });
      _scheduleScan();
    } catch (_) {
      if (mounted) {
        setState(() {
        _loading = false; _error = 'Could not load saved results. Refresh to retry.';
      });
      }
    }
  }

  void _scheduleScan() {
    _timer?.cancel();
    _timer = Timer(const Duration(milliseconds: 500), () {
      if (!mounted || !_foreground || _paused) return;
      if (widget.indexReady()) {
        unawaited(_scan());
      } else {
        // Wait for the already-running Phone index; never trigger a second
        // storage scan or block the existing Home/Phone query.
        setState(() {});
        _scheduleScan();
      }
    });
  }

  void _pause() {
    _timer?.cancel();
    _generation++;
    if (mounted && !_paused) setState(() => _paused = true);
  }

  Future<void> _scan({bool force = false}) async {
    if (_scanning || _busy || _selecting || !_foreground || !widget.indexReady()) return;
    // A manual refresh supersedes any pending initial or post-move scan.
    _timer?.cancel();
    final generation = ++_generation;
    setState(() {
      _scanning = true; _paused = false; _error = null;
      _checked = 0; _total = 0;
    });
    try {
      final result = await _index.scan(widget.phoneEntries(),
        indexEpoch: widget.indexEpoch(), force: force,
        cancelled: () => !mounted || generation != _generation || !_foreground,
        progress: (checked, total) {
          if (mounted && generation == _generation &&
              (checked % 5 == 0 || checked == total)) {
            setState(() { _checked = checked; _total = total; });
          }
        });
      if (mounted && generation == _generation) {
        setState(() => _result = result);
      }
    } catch (error) {
      if (mounted && generation == _generation) {
        setState(() => _error = 'Could not check duplicates: $error');
      }
    } finally {
      if (mounted) {
        setState(() => _scanning = false);
        // A queued Phone update can start while hashes are being checked.
        if (!_paused && !widget.indexReady()) _scheduleScan();
      }
    }
  }

  void _notify(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(message)));
  }

  void _toggle(DuplicateGroup group, DuplicateFile file) {
    if (_busy) return;
    _pause();
    setState(() {
      _selecting = true;
      _selection.toggle(group, file);
    });
    if (_selection.allSelected(group) && _warnedAllGroups.add(group.digest)) {
      _notify('All copies selected. No copy from this group will remain outside Recycle Bin if you move them.');
    }
  }

  void _clearSelection() {
    if (_busy) return;
    setState(() { _selection.clear(); _warnedAllGroups.clear(); _selecting = false; });
  }

  void _selectExtras(List<DuplicateGroup> groups) {
    if (_busy) return;
    _pause();
    setState(() {
      _selecting = true;
      if (_selection.extrasSelected(groups)) {
        _selection.clear();
        _warnedAllGroups.clear();
      } else {
        _selection.selectExtras(groups);
      }
    });
  }

  void _publishGroups(List<DuplicateGroup> groups) {
    final previous = _result;
    if (!mounted || previous == null) return;
    setState(() {
      _result = DuplicateScanResult(groups, skipped: previous.skipped,
        completed: previous.completed, checkedAt: previous.checkedAt);
      _selection.reconcile(groups);
      if (_selection.isEmpty) _selecting = false;
    });
  }

  Future<void> _action(DuplicateGroup group, DuplicateFile file, String action) async {
    if (_busy) return;
    _pause();
    if (action == 'open') { await widget.onOpen(file); return; }
    if (action == 'location') { await widget.onLocation(file); return; }
    if (action == 'details') { await widget.onDetails(file); return; }
    // A single-file menu action has the same keeper protection as bulk.
    final others = group.files.where((f) => f.uri != file.uri).toList()
      ..sort((a,b) => (b.grid ? 1 : 0).compareTo(a.grid ? 1 : 0));
    await _moveCopies([(group: group, targets: [file], keepers: others)]);
  }

  Future<void> _deleteSelected(List<DuplicateGroup> groups) async {
    final plan = [
      for (final group in groups)
        if (_selection.targets(group).isNotEmpty)
          (group: group, targets: _selection.targets(group),
            keepers: _selection.keepers(group)),
    ];
    await _moveCopies(plan);
  }

  /// Freeze selection and the survivor set for the entire operation. Never
  /// use another selected target as proof that an independent copy survives.
  /// The existing archive path performs a second verification before deletion.
  Future<void> _moveCopies(List<({DuplicateGroup group, List<DuplicateFile> targets,
      List<DuplicateFile> keepers})> plan) async {
    if (_busy || plan.isEmpty) return;
    _pause();
    if (_scanning) {
      _notify('Scan is pausing. Try again after the current file.');
      return;
    }
    final total = plan.fold<int>(0, (n, item) => n + item.targets.length);
    if (total == 0) return;
    final allGroups = plan.where((item) => item.keepers.isEmpty).length;
    if (allGroups > 0 && widget.onTrashAllCopy == null) {
      _notify('Moving every copy is unavailable. Leave one copy unselected.');
      return;
    }
    setState(() { _busy = true; _moving = 0; _moveTotal = total; _error = null; });
    var movedCount = 0;
    var failed = 0;
    var needsRefresh = false;
    try {
      final confirmed = await showDialog<bool>(
        context: context, builder: (dialog) => AlertDialog(
          title: Text('Move $total ${total == 1 ? "copy" : "copies"} to Recycle Bin?'),
          content: Text(allGroups > 0
              ? 'Warning: all copies in $allGroups duplicate group(s) are selected. No active copy from those groups will remain. Every file will be checked and moved to Recycle Bin, not permanently erased. Continue?'
              : '${total == 1 ? "${plan.first.targets.first.name}\n\n" : ""}Only the requested copies will be moved. Each target and an unselected independent copy will be verified again. At least one copy in each group must remain. No permanent deletion.'),
          actions: [
            TextButton(onPressed: () => Navigator.pop(dialog, false), child: const Text('Cancel')),
            FilledButton(onPressed: () => Navigator.pop(dialog, true),
              child: Text(allGroups > 0 ? 'Move all selected copies' : 'Verify and move')),
          ],
        ));
      if (!mounted || confirmed != true) return;
      final groups = List<DuplicateGroup>.of(_result?.groups ?? []);
      for (final item in plan) {
        // Maintain the actual remaining copies, not the original frozen group.
        var current = item.group;
        final removeAll = item.keepers.isEmpty;
        if (removeAll && !await _index.verifyAllCopies(current)) {
          failed += item.targets.length;
          if (mounted) setState(() => _moving += item.targets.length);
          continue;
        }
        // Archive selected Grid records before Phone copies. The Phone archive
        // still verifies physical independence, including trashed Grid records.
        final targets = removeAll
            ? (item.targets.toList()..sort((a,b) => (b.grid ? 1 : 0).compareTo(a.grid ? 1 : 0)))
            : item.targets;
        for (final file in targets) {
          if (!mounted) return;
          if (!current.files.any((f) => f.uri == file.uri)) {
            failed++;
            if (mounted) setState(() => _moving++);
            continue;
          }
          try {
            DuplicateFile? keeper;
            for (final candidate in item.keepers) {
              if (await _index.verifyPair(file, candidate, current.digest)) {
                keeper = candidate; break;
              }
            }
            if (!mounted) return;
            if (!removeAll && keeper == null) {
              failed++;
            } else {
              needsRefresh = true;
              final moved = removeAll
                  ? await widget.onTrashAllCopy!(file, current.digest)
                  : await widget.onTrash(file, keeper!, current.digest);
              if (moved) {
                movedCount++;
                final old = current;
                final remaining = old.files.where((f) => f.uri != file.uri).toList();
                current = DuplicateGroup(old.digest, remaining);
                groups.removeWhere((g) => g.digest == old.digest);
                if (remaining.length >= 2 && remaining.any((f) => !f.grid)) {
                  groups.add(current);
                }
                _selection.remove(old, file);
                // Publish immediately, so a cache write failure cannot
                // resurrect a successfully removed row in this session.
                _publishGroups(List<DuplicateGroup>.of(groups));
                try {
                  await _index.removeSavedCopy(old, file);
                } catch (_) {
                  if (mounted) setState(() => _error = 'Moved safely, but saved results need a refresh.');
                }
              } else {
                failed++;
              }
            }
          } catch (_) {
            failed++;
          }
          if (mounted) setState(() => _moving++);
        }
      }
      if (mounted) {
        if (failed > 0) {
          setState(() => _error = '$failed could not be safely verified or moved. Review the remaining copies; clear selection and refresh before retrying.');
        }
        _notify('$movedCount moved to Recycle Bin${failed > 0 ? " · $failed not moved" : ""}');
      }
    } finally {
      if (needsRefresh) {
        try { await widget.onTrashBatchFinished?.call(); }
        catch (_) {
          if (mounted) setState(() => _error = 'Refresh the storage index to update the list.');
        }
      }
      if (mounted) {
        setState(() { _busy = false; _moving = 0; _moveTotal = 0; });
        // Moving pauses the scan. The parent may still be applying queued
        // Phone changes and cannot rebuild this pushed route when it finishes.
        // Keep partial failures and outstanding selections available for retry.
        if (movedCount > 0 && failed == 0 && !_selecting && _error == null && _foreground) {
          _paused = false;
          _scheduleScan();
        }
      }
    }
  }

  String _lastCheckedLabel(DateTime value) {
    final local = value.toLocal();
    const months = ['Jan','Feb','Mar','Apr','May','Jun','Jul','Aug','Sep','Oct','Nov','Dec'];
    final hour = local.hour % 12 == 0 ? 12 : local.hour % 12;
    return '${local.day.toString().padLeft(2,'0')}-${months[local.month-1]}-${local.year} · $hour:${local.minute.toString().padLeft(2,'0')} ${local.hour < 12 ? "AM" : "PM"}';
  }

  @override
  void dispose() {
    _timer?.cancel();
    _generation++;
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final all = _result?.groups ?? const <DuplicateGroup>[];
    final visible = all.where((group) => _filter == 0 ||
      (_filter == 1 && !group.crossStorage) || (_filter == 2 && group.crossStorage)).toList();
    final ready = widget.indexReady();
    // Flatten only cheap row metadata. Each visible PDF thumbnail is built
    // lazily rather than rendering a whole large duplicate group at once.
    final rows = <({DuplicateGroup group, DuplicateFile? file, bool last})>[
      for (final group in visible) ...[
        (group: group, file: null, last: false),
        for (var i = 0; i < group.files.length; i++)
          (group: group, file: group.files[i], last: i == group.files.length - 1),
      ],
    ];
    return PopScope<void>(
      canPop: !_busy && !_selecting,
      onPopInvokedWithResult: (didPop, result) {
        if (!didPop && !_busy && _selecting) _clearSelection();
      },
      child: Scaffold(
        appBar: AppBar(title: const Text('Duplicate Files'), actions: [
          IconButton(tooltip: 'Refresh',
            onPressed: _scanning || _busy || _selecting || !ready ? null : () => _scan(),
            icon: const Icon(Icons.refresh)),
          PopupMenuButton<String>(enabled: !_scanning && !_busy && !_selecting && ready,
            onSelected: (_) => _scan(force: true),
            itemBuilder: (_) => const [
              PopupMenuItem(value: 'full', child: Text('Full Duplicate Recheck')),
            ]),
        ]),
        body: _loading ? const Center(child: CircularProgressIndicator()) :
          Column(children: [
            Padding(padding: const EdgeInsets.fromLTRB(16, 8, 16, 4),
              child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                Row(children: [
                  Icon(_result?.completed == true ? Icons.history : Icons.info_outline,
                      color: Theme.of(context).colorScheme.primary),
                  const SizedBox(width: 8),
                  Expanded(child: Text(_scanning ? 'Checking PDFs…' :
                    _result?.checkedAt == null ? 'No saved scan yet' :
                    'Last checked${(_result?.skipped ?? 0) > 0 ? " (partial)" : ""}\n${_lastCheckedLabel(_result!.checkedAt!)}',
                    style: Theme.of(context).textTheme.bodySmall)),
                  if (_scanning) TextButton(onPressed: _pause, child: const Text('Pause')),
                ]),
                if (_scanning) LinearProgressIndicator(
                  value: _total == 0 ? null : _checked / _total),
                if (_scanning) Text('$_checked / $_total candidates checked',
                  style: Theme.of(context).textTheme.bodySmall),
                if (_busy && _moveTotal > 0) ...[
                  LinearProgressIndicator(value: _moving / _moveTotal),
                  Text('Verifying and moving · $_moving / $_moveTotal',
                    style: Theme.of(context).textTheme.bodySmall),
                ],
                if (!ready) const Text('Finding your Phone PDFs. Previous results may be out of date.'),
                if ((_result?.skipped ?? 0) > 0)
                  Text('${_result!.skipped} PDFs could not be verified; results may be incomplete.'),
                if (_error != null) Text(_error!, style: TextStyle(color: Theme.of(context).colorScheme.error)),
                const SizedBox(height: 8),
                SingleChildScrollView(scrollDirection: Axis.horizontal, child: Row(children: [
                  for (var i = 0; i < 3; i++)
                    Padding(padding: const EdgeInsets.only(right: 8),
                      child: ChoiceChip(label: Text(['All','Phone','Phone vs Grid'][i]),
                        selected: _filter == i, onSelected: _busy ? null : (_) {
                          if (_filter == i) return;
                          setState(() { _filter = i; _selection.clear(); _warnedAllGroups.clear(); _selecting = false; });
                        })),
                ])),
              ])),
            Expanded(child: visible.isEmpty
              ? Center(child: Padding(padding: const EdgeInsets.all(24), child: Text(
                _scanning ? 'Checking for exact duplicate PDFs…' :
                _result?.completed == true ? 'No verified duplicate groups in this view.' :
                'Check indexed PDFs for exact duplicates.', textAlign: TextAlign.center)))
              : ListView.builder(itemCount: rows.length,
                padding: const EdgeInsets.fromLTRB(12, 4, 12, 24),
                itemBuilder: (context, index) {
                  final row = rows[index];
                  final group = row.group;
                  final file = row.file;
                  return Padding(
                    key: ValueKey((group.digest, file?.uri)),
                    padding: EdgeInsets.only(bottom: row.last ? 10 : 0),
                    child: Material(
                      color: Theme.of(context).colorScheme.surfaceContainerLow,
                      borderRadius: file == null ? const BorderRadius.vertical(top: Radius.circular(12)) :
                        row.last ? const BorderRadius.vertical(bottom: Radius.circular(12)) : BorderRadius.zero,
                      child: file == null
                        ? Padding(padding: const EdgeInsets.fromLTRB(12,12,12,6),
                          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                            Text(group.files.first.name, style: Theme.of(context).textTheme.titleMedium),
                            Text('${group.files.length} copies · ${group.files.length - 1} extra · '
                              '${group.crossStorage ? "Phone + Grid" : "Phone"}',
                              style: Theme.of(context).textTheme.bodySmall),
                          ]))
                        : Column(children: [
                            const Divider(height: 1, indent: 12, endIndent: 12),
                            ListTile(
                              key: ValueKey('duplicate-copy-${file.uri}'),
                              contentPadding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                              leading: SelectionPdfPreview(
                                selecting: _selecting, openEnabled: !_busy,
                                onOpen: () => unawaited(_action(group,file,'open')),
                                checkbox: Checkbox(
                                  value: _selection.contains(group,file),
                                  onChanged: _busy ? null : (_) => _toggle(group,file)),
                                thumbnail: DocumentThumbnail(
                                  documentId: file.grid ? file.id : 'phone_${file.uri}',
                                  storagePath: file.uri, sizeBytes: file.size,
                                  sourceLastModifiedMillis: file.grid ? null :
                                    thumbnailModifiedMillis(file.generation.split(':').last),
                                ),
                              ),
                              title: Text(file.name, maxLines: 2, overflow: TextOverflow.ellipsis),
                              subtitle: Text(file.grid ? 'Grid Storage' : file.path.isEmpty ? 'Root' : file.path,
                                style: Theme.of(context).textTheme.bodySmall),
                              onLongPress: _busy ? null : () => _toggle(group,file),
                              onTap: _busy ? null : () => _selecting ? _toggle(group,file) :
                                unawaited(_action(group,file,'open')),
                              trailing: _selecting ? null : PopupMenuButton<String>(enabled: !_busy,
                                onSelected: (action) => _action(group,file,action),
                                itemBuilder: (_) => const [
                                  PopupMenuItem(value: 'open', child: Text('Open PDF')),
                                  PopupMenuItem(value: 'location', child: Text('File location')),
                                  PopupMenuItem(value: 'details', child: Text('Details')),
                                  PopupMenuItem(value: 'trash', child: Text('Move to Recycle Bin')),
                                ]),
                            ),
                          ]),
                    ),
                  );
                })),
          ]),
        bottomNavigationBar: !_selecting ? null : SafeArea(
          child: Padding(padding: const EdgeInsets.fromLTRB(12,4,12,8),
            child: Material(
              color: Theme.of(context).colorScheme.secondaryContainer,
              borderRadius: BorderRadius.circular(24),
              child: Padding(padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                child: Row(children: [
                  IconButton(tooltip: 'Select extra copies',
                    onPressed: _busy ? null : () => _selectExtras(visible),
                    icon: const Icon(Icons.select_all)),
                  Expanded(child: Text('${_selection.count} selected',
                    style: const TextStyle(fontWeight: FontWeight.w600))),
                  IconButton(tooltip: 'Move selected to Recycle Bin',
                    onPressed: _busy || _scanning || _selection.isEmpty ? null :
                      () => _deleteSelected(visible),
                    icon: const Icon(Icons.delete_outline)),
                  IconButton(tooltip: 'Clear selection',
                    onPressed: _busy ? null : _clearSelection,
                    icon: const Icon(Icons.close)),
                ]),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
