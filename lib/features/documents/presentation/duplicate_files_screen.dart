import 'dart:async';
import 'package:flutter/material.dart';
import '../data/duplicate_index.dart';

class DuplicateFilesScreen extends StatefulWidget {
  const DuplicateFilesScreen({super.key, required this.phoneEntries,
    required this.indexReady, required this.indexEpoch, required this.onOpen,
    required this.onLocation, required this.onDetails, required this.onTrash,
    this.index});
  final List<Map<String, Object?>> Function() phoneEntries;
  final bool Function() indexReady;
  final String Function() indexEpoch;
  final Future<void> Function(DuplicateFile) onOpen, onLocation, onDetails;
  final Future<bool> Function(DuplicateFile, DuplicateFile, String) onTrash;
  final DuplicateIndex? index;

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
      _scheduleInitialScan();
    } catch (_) {
      if (mounted) setState(() {
        _loading = false; _error = 'Could not load saved results. Check changes to retry.';
      });
    }
  }

  void _scheduleInitialScan() {
    _timer?.cancel();
    _timer = Timer(const Duration(milliseconds: 500), () {
      if (!mounted || !_foreground || _paused) return;
      if (widget.indexReady()) {
        unawaited(_scan());
      } else {
        // Wait for the already-running Phone index; never trigger a second
        // storage scan or block the existing Home/Phone query.
        setState(() {});
        _scheduleInitialScan();
      }
    });
  }

  void _pause() {
    _timer?.cancel();
    _generation++;
    if (mounted && !_paused) setState(() => _paused = true);
  }

  Future<void> _scan({bool force = false}) async {
    if (_scanning || _busy || !_foreground || !widget.indexReady()) return;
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
      if (mounted) setState(() => _scanning = false);
    }
  }

  Future<void> _action(DuplicateGroup group, DuplicateFile file, String action) async {
    if (_busy) return;
    _pause();
    if (action == 'open') { await widget.onOpen(file); return; }
    if (action == 'location') { await widget.onLocation(file); return; }
    if (action == 'details') { await widget.onDetails(file); return; }
    if (_scanning) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Scan is pausing. Try again after the current file.')));
      return;
    }
    setState(() => _busy = true);
    try {
      final confirmed = await showDialog<bool>(
        context: context, builder: (dialog) => AlertDialog(
          title: const Text('Move extra copy to Recycle Bin?'),
          content: Text('${file.name}\n${file.path}\n\n'
            'Both independent copies will be checked again. No PDF is permanently deleted here.'),
          actions: [
            TextButton(onPressed: () => Navigator.pop(dialog, false), child: const Text('Cancel')),
            FilledButton(onPressed: () => Navigator.pop(dialog, true), child: const Text('Verify and move')),
          ],
        ));
      if (!mounted || confirmed != true) return;
      DuplicateFile? keeper;
      // Prefer preserving an active Grid copy when the target is on Phone.
      final others = group.files.where((f) => f.id != file.id).toList()
        ..sort((a,b) => (b.grid ? 1 : 0).compareTo(a.grid ? 1 : 0));
      for (final other in others) {
        if (await _index.verifyPair(file, other, group.digest)) {
          keeper = other; break;
        }
      }
      if (!mounted) return;
      if (keeper == null) {
        await _index.invalidateGroup(group.digest);
        if (!mounted) return;
        setState(() {
          _result = DuplicateScanResult(
            _result!.groups.where((g) => g.digest != group.digest).toList(),
            skipped: _result!.skipped, completed: _result!.completed,
            checkedAt: _result!.checkedAt);
          _error = 'Copies changed or could not be verified. No PDF was moved. Check changes.';
        });
        return;
      }
      final moved = await widget.onTrash(file, keeper, group.digest);
      if (moved) {
        await _index.removeSavedCopy(group, file);
        final saved = await _index.saved();
        if (mounted) setState(() => _result = saved);
      }
    } catch (error) {
      if (mounted) setState(() => _error = 'Could not safely move PDF: $error');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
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
    return Scaffold(
      appBar: AppBar(title: const Text('Duplicate Files'), actions: [
        IconButton(tooltip: 'Check changes',
          onPressed: _scanning || _busy || !ready ? null : () => _scan(),
          icon: const Icon(Icons.refresh)),
        PopupMenuButton<String>(enabled: !_scanning && !_busy && ready,
          onSelected: (_) => _scan(force: true),
          itemBuilder: (_) => const [
            PopupMenuItem(value: 'full', child: Text('Reverify all candidates')),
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
                Expanded(child: Text(_scanning ? 'Checking indexed PDFs…' :
                  _result?.checkedAt == null ? 'No saved scan yet' :
                  'Saved results · ${_result!.checkedAt!.toLocal().toString().split('.').first}',
                  style: Theme.of(context).textTheme.bodySmall)),
                if (_scanning) TextButton(onPressed: _pause, child: const Text('Pause'))
                else if (ready) TextButton(onPressed: _busy ? null : () => _scan(),
                  child: Text(_paused ? 'Resume' : 'Check changes')),
              ]),
              if (_scanning) LinearProgressIndicator(
                value: _total == 0 ? null : _checked / _total),
              if (_scanning) Text('$_checked / $_total candidates checked',
                style: Theme.of(context).textTheme.bodySmall),
              if (!ready) const Text('Waiting for the existing Phone index. Saved results may be outdated.'),
              if ((_result?.skipped ?? 0) > 0)
                Text('${_result!.skipped} PDFs could not be verified; results may be incomplete.'),
              if (_error != null) Text(_error!, style: TextStyle(color: Theme.of(context).colorScheme.error)),
              const SizedBox(height: 8),
              SingleChildScrollView(scrollDirection: Axis.horizontal, child: Row(children: [
                for (var i = 0; i < 3; i++)
                  Padding(padding: const EdgeInsets.only(right: 8),
                    child: ChoiceChip(label: Text(['All','Phone','Phone vs Grid'][i]),
                      selected: _filter == i, onSelected: (_) => setState(() => _filter = i))),
              ])),
            ])),
          Expanded(child: visible.isEmpty
            ? Center(child: Padding(padding: const EdgeInsets.all(24), child: Text(
              _scanning ? 'Checking for exact duplicate PDFs…' :
              _result?.completed == true ? 'No verified duplicate groups in this view.' :
              'Check indexed PDFs for exact duplicates.', textAlign: TextAlign.center)))
            : ListView.builder(itemCount: visible.length,
              padding: const EdgeInsets.fromLTRB(12, 4, 12, 24),
              itemBuilder: (context, index) {
                final group = visible[index];
                return Card(child: Padding(padding: const EdgeInsets.all(12),
                  child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Text(group.files.first.name, style: Theme.of(context).textTheme.titleMedium),
                    Text('${group.files.length} copies · ${group.files.length - 1} extra · '
                      '${group.crossStorage ? "Phone + Grid" : "Phone"}',
                      style: Theme.of(context).textTheme.bodySmall),
                    for (final file in group.files) ...[
                      const Divider(height: 16),
                      Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                        Icon(file.grid ? Icons.grid_view : Icons.picture_as_pdf_outlined,
                          color: Theme.of(context).colorScheme.primary),
                        const SizedBox(width: 10),
                        Expanded(child: InkWell(onTap: _busy ? null : () => _action(group,file,'open'),
                          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                            Text(file.name, maxLines: 2, overflow: TextOverflow.ellipsis),
                            const SizedBox(height: 4),
                            Text(file.grid ? 'Grid Storage' : file.path.isEmpty ? 'Root' : file.path,
                              style: Theme.of(context).textTheme.bodySmall),
                          ]))),
                        PopupMenuButton<String>(enabled: !_busy,
                          onSelected: (action) => _action(group,file,action),
                          itemBuilder: (_) => const [
                            PopupMenuItem(value: 'open', child: Text('Open PDF')),
                            PopupMenuItem(value: 'location', child: Text('File location')),
                            PopupMenuItem(value: 'details', child: Text('Details')),
                            PopupMenuItem(value: 'trash', child: Text('Move to Recycle Bin')),
                          ]),
                      ]),
                    ],
                  ])));
              })),
        ]),
    );
  }
}
