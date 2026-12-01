import 'dart:async';

import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../data/folder_repository.dart';

const _recentKey = 'docsgrid_recent_grid_folder_choices_v1';
const _recentLimit = 5;

/// Search full paths, including descendants of matching parents.
List<FolderOption> filterGridFolderOptions(List<FolderOption> options, String query) {
  final needle = query.trim().toLowerCase();
  if (needle.isEmpty) return options;
  return options.where((option) =>
      option.path.toLowerCase().contains(needle)).toList(growable: false);
}

String pdfMoveNameStem(String value) {
  var name = value.trim();
  if (name.toLowerCase().endsWith('.pdf')) {
    name = name.substring(0, name.length - 4).trim();
  }
  return name;
}

String? validatePdfMoveName(String? value) {
  final stem = pdfMoveNameStem(value ?? '');
  if (stem.isEmpty || stem == '.' || stem == '..') return 'Enter a PDF name.';
  if (RegExp(r'[<>:"/\\|?*\x00-\x1f]').hasMatch(stem)) {
    return 'Remove invalid filename characters.';
  }
  if (stem.runes.length > 120) return 'Use at most 120 characters.';
  return null;
}

Future<List<String>> _recentChoices() async {
  try {
    final prefs = await SharedPreferences.getInstance();
    return prefs.getStringList(_recentKey) ?? const [];
  } catch (_) {
    return const [];
  }
}

Future<void> _rememberChoice(String id) async {
  if (id.isEmpty) return;
  try {
    final prefs = await SharedPreferences.getInstance();
    final old = prefs.getStringList(_recentKey) ?? const <String>[];
    await prefs.setStringList(_recentKey,
        [id, ...old.where((item) => item != id)].take(_recentLimit).toList());
  } catch (_) {
    // Optional presentation preference must never block file operations.
  }
}

/// Returns '' for the library root, null for cancellation.
Future<String?> showGridFolderPicker(
  BuildContext context, {
  required List<FolderOption> options,
  String selectedId = '',
  String title = 'Choose Grid folder',
}) async {
  final recent = await _recentChoices();
  if (!context.mounted) return null;
  final result = await showModalBottomSheet<String>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    showDragHandle: true,
    builder: (_) => _GridFolderPicker(
      options: options, selectedId: selectedId, recent: recent, title: title,
    ),
  );
  if (result != null) unawaited(_rememberChoice(result));
  return result;
}

class _GridFolderPicker extends StatefulWidget {
  const _GridFolderPicker({
    required this.options, required this.selectedId,
    required this.recent, required this.title,
  });
  final List<FolderOption> options;
  final String selectedId;
  final List<String> recent;
  final String title;

  @override
  State<_GridFolderPicker> createState() => _GridFolderPickerState();
}

class _GridFolderPickerState extends State<_GridFolderPicker> {
  final _search = TextEditingController();
  final _scroll = ScrollController();

  @override
  void dispose() {
    _search.dispose();
    _scroll.dispose();
    super.dispose();
  }

  void _queryChanged() {
    if (_scroll.hasClients) _scroll.jumpTo(0);
    setState(() {});
  }

  Widget _folderTile(FolderOption option) => ListTile(
    key: ValueKey('grid-destination-${option.folder.id}'),
    leading: const Icon(Icons.folder_outlined),
    title: Text(option.folder.name, maxLines: 2, overflow: TextOverflow.ellipsis),
    subtitle: option.path == option.folder.name ? null :
        Text(option.path, maxLines: 3, overflow: TextOverflow.ellipsis),
    selected: widget.selectedId == option.folder.id,
    trailing: widget.selectedId == option.folder.id
        ? const Icon(Icons.check) : null,
    onTap: () => Navigator.pop(context, option.folder.id),
  );

  @override
  Widget build(BuildContext context) {
    final query = _search.text.trim();
    final matches = filterGridFolderOptions(widget.options, query);
    final byId = {for (final item in matches) item.folder.id: item};
    final recent = query.isEmpty
        ? widget.recent.toSet().where(byId.containsKey).map((id) => byId[id]!).toList()
        : <FolderOption>[];
    final recentIds = recent.map((item) => item.folder.id).toSet();
    final remaining = recent.isEmpty ? matches
        : matches.where((item) => !recentIds.contains(item.folder.id)).toList();
    final showRoot = query.isEmpty || 'my documents root'.contains(query.toLowerCase());

    return Padding(
      padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(context).bottom),
      child: FractionallySizedBox(
        heightFactor: MediaQuery.viewInsetsOf(context).bottom > 0 ? 1 : .85,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 0, 20, 12),
              child: Text(widget.title, style: Theme.of(context).textTheme.titleLarge),
            ),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16),
              child: TextField(
                controller: _search,
                onChanged: (_) => _queryChanged(),
                decoration: InputDecoration(
                  labelText: 'Search folders',
                  prefixIcon: const Icon(Icons.search),
                  border: const OutlineInputBorder(),
                  suffixIcon: _search.text.isEmpty ? null : IconButton(
                    tooltip: 'Clear folder search',
                    onPressed: () { _search.clear(); _queryChanged(); },
                    icon: const Icon(Icons.close),
                  ),
                ),
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 8, 20, 4),
              child: Text(query.isEmpty ? '${matches.length} folders'
                  : '${matches.length} matching folders'),
            ),
            Expanded(
              child: CustomScrollView(
                controller: _scroll,
                keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
                slivers: [
                  if (showRoot) SliverToBoxAdapter(child: ListTile(
                    key: const ValueKey('grid-destination-root'),
                    leading: const Icon(Icons.home_outlined),
                    title: const Text('My Documents (root)'),
                    selected: widget.selectedId.isEmpty,
                    trailing: widget.selectedId.isEmpty ? const Icon(Icons.check) : null,
                    onTap: () => Navigator.pop(context, ''),
                  )),
                  if (recent.isNotEmpty) ...[
                    const SliverToBoxAdapter(child: Padding(
                      padding: EdgeInsets.fromLTRB(20, 12, 20, 4),
                      child: Text('Recently selected'),
                    )),
                    SliverList.builder(
                      itemCount: recent.length,
                      itemBuilder: (_, i) => _folderTile(recent[i]),
                    ),
                    const SliverToBoxAdapter(child: Padding(
                      padding: EdgeInsets.fromLTRB(20, 12, 20, 4),
                      child: Text('All other folders'),
                    )),
                  ],
                  SliverList.builder(
                    itemCount: remaining.length,
                    itemBuilder: (_, i) => _folderTile(remaining[i]),
                  ),
                  if (matches.isEmpty && !showRoot)
                    const SliverToBoxAdapter(child: Padding(
                      padding: EdgeInsets.all(24),
                      child: Center(child: Text('No matching folders found.')),
                    )),
                  const SliverToBoxAdapter(child: SizedBox(height: 16)),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Reusable destination control for existing import and move dialogs.
class GridFolderPickerField extends StatelessWidget {
  const GridFolderPickerField({
    super.key, required this.options, required this.selectedId,
    required this.onChanged, this.label = 'Destination folder',
  });

  final List<FolderOption> options;
  final String selectedId;
  final ValueChanged<String> onChanged;
  final String label;

  @override
  Widget build(BuildContext context) {
    final path = selectedId.isEmpty ? 'My Documents (root)' :
        options.where((item) => item.folder.id == selectedId).firstOrNull?.path
            ?? 'Selected folder';
    return OutlinedButton(
      style: OutlinedButton.styleFrom(
        alignment: Alignment.centerLeft,
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 12),
      ),
      onPressed: () async {
        final result = await showGridFolderPicker(context,
            options: options, selectedId: selectedId);
        if (result != null && context.mounted) onChanged(result);
      },
      child: Row(
        children: [
          const Icon(Icons.folder_outlined),
          const SizedBox(width: 10),
          Expanded(child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(label, style: Theme.of(context).textTheme.labelSmall),
              Text(path, maxLines: 3, overflow: TextOverflow.ellipsis),
            ],
          )),
          const Icon(Icons.expand_more),
        ],
      ),
    );
  }
}

class GridDestinationChoice {
  const GridDestinationChoice({required this.folderId, this.pdfName});
  final String folderId;
  /// Null for a batch; individual source names are kept in that case.
  final String? pdfName;
}

/// Rename is a destination name, never a separate source mutation.
Future<GridDestinationChoice?> showGridDestinationDialog(
  BuildContext context, {
  required FolderRepository repository,
  required List<FolderOption> options,
  required String title,
  required String actionLabel,
  String? originalName,
  String initialFolderId = '',
}) => showDialog<GridDestinationChoice>(
  context: context,
  builder: (_) => _GridDestinationDialog(
    repository: repository, options: options, title: title,
    actionLabel: actionLabel, originalName: originalName,
    initialFolderId: initialFolderId,
  ),
);

class _GridDestinationDialog extends StatefulWidget {
  const _GridDestinationDialog({
    required this.repository, required this.options, required this.title,
    required this.actionLabel, required this.originalName,
    required this.initialFolderId,
  });
  final FolderRepository repository;
  final List<FolderOption> options;
  final String title;
  final String actionLabel;
  final String? originalName;
  final String initialFolderId;

  @override
  State<_GridDestinationDialog> createState() => _GridDestinationDialogState();
}

class _GridDestinationDialogState extends State<_GridDestinationDialog> {
  final _form = GlobalKey<FormState>();
  late final TextEditingController _name;
  late List<FolderOption> _options;
  late String _selectedId;
  bool _creating = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _name = TextEditingController(text: pdfMoveNameStem(widget.originalName ?? ''));
    _options = List.of(widget.options);
    _selectedId = widget.initialFolderId;
  }

  @override
  void dispose() {
    _name.dispose();
    super.dispose();
  }

  Future<void> _createFolder() async {
    if (_creating) return;
    var name = '';
    final chosen = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Create folder'),
        content: TextField(
          autofocus: true,
          onChanged: (value) => name = value,
          decoration: const InputDecoration(labelText: 'Folder name'),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(ctx, name.trim()),
              child: const Text('Create')),
        ],
      ),
    );
    if (!mounted || chosen == null || chosen.isEmpty) return;
    setState(() { _creating = true; _error = null; });
    try {
      final created = await widget.repository.create(
        name: chosen, parentId: _selectedId.isEmpty ? null : _selectedId,
      );
      final options = await widget.repository.allFoldersWithPaths();
      if (!mounted) return;
      if (!options.any((item) => item.folder.id == created.id)) {
        throw StateError('Created folder is not available as a destination.');
      }
      setState(() { _options = options; _selectedId = created.id; });
    } catch (error) {
      if (mounted) setState(() => _error = 'Could not create or load folder: $error');
    } finally {
      if (mounted) setState(() => _creating = false);
    }
  }

  void _confirm() {
    if (_creating || !(_form.currentState?.validate() ?? false)) return;
    if (_selectedId.isNotEmpty &&
        !_options.any((option) => option.folder.id == _selectedId)) {
      setState(() => _error = 'Choose an available destination folder.');
      return;
    }
    unawaited(_rememberChoice(_selectedId));
    Navigator.pop(context, GridDestinationChoice(
      folderId: _selectedId,
      pdfName: widget.originalName == null ? null : pdfMoveNameStem(_name.text),
    ));
  }

  @override
  Widget build(BuildContext context) => PopScope(
    canPop: !_creating,
    child: AlertDialog(
      scrollable: true,
      title: Text(widget.title),
      content: Form(
        key: _form,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (widget.originalName != null) ...[
              TextFormField(
                controller: _name,
                enabled: !_creating,
                validator: validatePdfMoveName,
                decoration: const InputDecoration(
                  labelText: 'PDF name', suffixText: '.pdf',
                  border: OutlineInputBorder(),
                ),
              ),
              const SizedBox(height: 12),
            ],
            if (widget.originalName == null)
              const Padding(padding: EdgeInsets.only(bottom: 12),
                child: Text('Original PDF names will be kept.')),
            IgnorePointer(
              ignoring: _creating,
              child: GridFolderPickerField(
                options: _options, selectedId: _selectedId,
                onChanged: (id) => setState(() { _selectedId = id; _error = null; }),
              ),
            ),
            Align(
              alignment: Alignment.centerLeft,
              child: TextButton.icon(
                onPressed: _creating ? null : _createFolder,
                icon: const Icon(Icons.create_new_folder_outlined),
                label: const Text('Create folder'),
              ),
            ),
            if (_creating) const LinearProgressIndicator(),
            if (_error != null) Text(_error!,
              style: TextStyle(color: Theme.of(context).colorScheme.error)),
          ],
        ),
      ),
      actions: [
        TextButton(onPressed: _creating ? null : () => Navigator.pop(context),
            child: const Text('Cancel')),
        FilledButton(onPressed: _creating ? null : _confirm,
            child: Text(widget.actionLabel)),
      ],
    ),
  );
}
