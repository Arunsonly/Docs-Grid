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

/// Build a display tree from the already-authorized destination options.
/// Missing parents (e.g. a filtered caller list) never create selectable IDs.
class _FolderPickerTree {
  _FolderPickerTree(List<FolderOption> options) {
    for (final option in options) {
      byId[option.folder.id] = option;
    }
    for (final option in byId.values) {
      final parent = option.folder.parentId;
      if (parent == null || !byId.containsKey(parent) || parent == option.folder.id) {
        roots.add(option);
      } else {
        (children[parent] ??= []).add(option);
      }
    }
  }

  final byId = <String, FolderOption>{};
  final roots = <FolderOption>[];
  final children = <String, List<FolderOption>>{};

  Set<String> ancestorsOf(String? id) {
    final ancestors = <String>{};
    var parent = byId[id]?.folder.parentId;
    while (parent != null && byId.containsKey(parent) && ancestors.add(parent)) {
      parent = byId[parent]?.folder.parentId;
    }
    return ancestors;
  }

  List<({FolderOption option, int depth})> visible(Set<String> expanded) {
    final result = <({FolderOption option, int depth})>[];
    final stack = roots.reversed.map((option) => (option: option, depth: 0)).toList();
    final visited = <String>{};
    while (stack.isNotEmpty) {
      final row = stack.removeLast();
      final id = row.option.folder.id;
      if (!visited.add(id)) continue;
      result.add(row);
      if (expanded.contains(id)) {
        for (final child in (children[id] ?? const <FolderOption>[]).reversed) {
          stack.add((option: child, depth: row.depth + 1));
        }
      }
    }
    return result;
  }
}

class _GridFolderPickerState extends State<_GridFolderPicker> {
  final _search = TextEditingController();
  final _scroll = ScrollController();
  late final _FolderPickerTree _tree;
  late final Set<String> _expanded;
  String? _selectedId;

  @override
  void initState() {
    super.initState();
    _tree = _FolderPickerTree(widget.options);
    _selectedId = widget.selectedId.isEmpty || _tree.byId.containsKey(widget.selectedId)
        ? widget.selectedId : null;
    _expanded = _tree.ancestorsOf(_selectedId);
  }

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

  void _select(String id) {
    if (id.isNotEmpty && !_tree.byId.containsKey(id)) return;
    setState(() {
      _selectedId = id;
      _expanded.addAll(_tree.ancestorsOf(id));
    });
    FocusScope.of(context).unfocus();
  }

  void _toggle(String id) {
    setState(() {
      if (!_expanded.remove(id)) {
        _expanded.add(id);
      }
    });
  }

  void _confirm() {
    final id = _selectedId;
    if (id == null || (id.isNotEmpty && !_tree.byId.containsKey(id))) return;
    FocusScope.of(context).unfocus();
    Navigator.pop(context, id);
  }

  Widget _section(String title) => Padding(
    padding: const EdgeInsets.fromLTRB(16, 10, 16, 4),
    child: Text(title, style: Theme.of(context).textTheme.labelLarge),
  );

  Widget _folderTile(FolderOption option, {int depth = 0, bool search = false}) {
    final id = option.folder.id;
    final theme = Theme.of(context);
    final selected = _selectedId == id;
    final hasChildren = _tree.children[id]?.isNotEmpty == true;
    final expanded = _expanded.contains(id);
    // Bound visual indentation so very deep trees remain selectable on phones.
    final indent = depth.clamp(0, 4).toDouble() * 14;
    final orphan = option.folder.parentId != null &&
        !_tree.byId.containsKey(option.folder.parentId);
    return Padding(
      padding: EdgeInsets.only(left: 8 + (search ? 0 : indent), right: 8),
      child: Material(
        color: selected ? theme.colorScheme.secondaryContainer : Colors.transparent,
        borderRadius: BorderRadius.circular(12),
        child: Row(
          children: [
            if (!search)
              if (hasChildren)
                IconButton(
                  key: ValueKey('grid-expand-$id'),
                  tooltip: expanded ? 'Collapse ${option.path}' : 'Expand ${option.path}',
                  onPressed: () => _toggle(id),
                  icon: Icon(expanded ? Icons.expand_more : Icons.chevron_right),
                )
              else
                const SizedBox(width: 48),
            Expanded(child: ListTile(
              key: ValueKey('grid-destination-$id'),
              dense: true,
              contentPadding: const EdgeInsets.only(left: 4, right: 10),
              leading: Icon(
                !search && hasChildren && expanded
                    ? Icons.folder_open_outlined : Icons.folder_outlined,
                color: theme.colorScheme.primary,
              ),
              minLeadingWidth: 24,
              horizontalTitleGap: 10,
              title: Text(option.folder.name, maxLines: 2, overflow: TextOverflow.ellipsis),
              subtitle: (search || orphan) && option.path != option.folder.name
                  ? Text(option.path, maxLines: 2, overflow: TextOverflow.ellipsis)
                  : null,
              selected: selected,
              trailing: selected ? const Icon(Icons.check_circle_outline) : null,
              onTap: () => _select(id),
            )),
          ],
        ),
      ),
    );
  }

  Widget _rootTile() => ListTile(
    key: const ValueKey('grid-destination-root'),
    dense: true,
    leading: const Icon(Icons.home_outlined),
    title: const Text('My Documents (root)'),
    selected: _selectedId == '',
    trailing: _selectedId == '' ? const Icon(Icons.check_circle_outline) : null,
    onTap: () => _select(''),
  );

  Widget _recentFolders(List<FolderOption> recent) {
    final nameCounts = <String, int>{};
    for (final option in recent) {
      final name = option.folder.name;
      nameCounts[name] = (nameCounts[name] ?? 0) + 1;
    }
    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      padding: const EdgeInsets.symmetric(horizontal: 16),
      child: Row(
        children: [
          for (final option in recent)
            Padding(
              padding: const EdgeInsets.only(right: 8),
              child: Tooltip(
                message: option.path,
                child: ChoiceChip(
                  key: ValueKey('grid-recent-${option.folder.id}'),
                  avatar: const Icon(Icons.history, size: 18),
                  label: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 200),
                    child: Text(nameCounts[option.folder.name] == 1
                        ? option.folder.name : option.path,
                        maxLines: 1, overflow: TextOverflow.ellipsis),
                  ),
                  selected: _selectedId == option.folder.id,
                  onSelected: (_) => _select(option.folder.id),
                ),
              ),
            ),
        ],
      ),
    );
  }

  Widget _destinationFooter() {
    final theme = Theme.of(context);
    final id = _selectedId;
    final path = id == '' ? 'My Documents (root)' :
        _tree.byId[id]?.path ?? 'Choose a destination';
    return SafeArea(
      top: false,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
              decoration: BoxDecoration(
                color: theme.colorScheme.surfaceContainerHighest,
                borderRadius: BorderRadius.circular(12),
              ),
              child: Row(children: [
                Icon(Icons.folder_outlined, color: theme.colorScheme.primary),
                const SizedBox(width: 10),
                Expanded(child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text('Selected destination', style: theme.textTheme.labelSmall),
                    Tooltip(message: path, child: Text(path,
                      key: const ValueKey('grid-selected-destination'),
                      maxLines: 3, overflow: TextOverflow.ellipsis)),
                  ],
                )),
              ]),
            ),
            const SizedBox(height: 8),
            FilledButton(
              key: const ValueKey('grid-confirm-destination'),
              onPressed: id == null ? null : _confirm,
              child: const Text('Select folder'),
            ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final query = _search.text.trim();
    final searching = query.isNotEmpty;
    final matches = searching
        ? filterGridFolderOptions(widget.options, query) : const <FolderOption>[];
    final recent = searching ? const <FolderOption>[] :
        widget.recent.toSet().where(_tree.byId.containsKey)
            .map((id) => _tree.byId[id]!).take(_recentLimit).toList();
    final visible = searching
        ? matches.map((option) => (option: option, depth: 0)).toList()
        : _tree.visible(_expanded);
    final showRoot = !searching || 'my documents root'.contains(query.toLowerCase());
    final keyboard = MediaQuery.viewInsetsOf(context).bottom;

    return Padding(
      padding: EdgeInsets.only(bottom: keyboard),
      child: FractionallySizedBox(
        heightFactor: keyboard > 0 ? 1 : .85,
        child: LayoutBuilder(builder: (context, constraints) {
          // On a short keyboard-constrained sheet, keep the full selection
          // panel in the scrollable region instead of overflowing the screen.
          final compact = constraints.maxHeight < 360;
          final footer = _destinationFooter();
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
                child: Text(widget.title, style: Theme.of(context).textTheme.titleLarge),
              ),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 16),
                child: TextField(
                  controller: _search,
                  onChanged: (_) => _queryChanged(),
                  decoration: InputDecoration(
                    labelText: 'Search folders',
                    isDense: true,
                    prefixIcon: const Icon(Icons.search),
                    border: OutlineInputBorder(borderRadius: BorderRadius.circular(12)),
                    suffixIcon: _search.text.isEmpty ? null : IconButton(
                      tooltip: 'Clear folder search',
                      onPressed: () { _search.clear(); _queryChanged(); },
                      icon: const Icon(Icons.close),
                    ),
                  ),
                ),
              ),
              Expanded(
                child: CustomScrollView(
                  controller: _scroll,
                  keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
                  slivers: [
                    if (!searching && recent.isNotEmpty) ...[
                      SliverToBoxAdapter(child: _section('Recent folders')),
                      SliverToBoxAdapter(child: _recentFolders(recent)),
                    ],
                    SliverToBoxAdapter(child: _section(searching
                        ? '${matches.length} matching folders'
                        : 'Browse folders · ${widget.options.length}')),
                    if (showRoot) SliverToBoxAdapter(child: _rootTile()),
                    SliverList.builder(
                      itemCount: visible.length,
                      itemBuilder: (_, i) => _folderTile(visible[i].option,
                        depth: visible[i].depth, search: searching),
                    ),
                    if (searching && matches.isEmpty && !showRoot)
                      const SliverToBoxAdapter(child: Padding(
                        padding: EdgeInsets.all(24),
                        child: Center(child: Text('No matching folders found.')),
                      )),
                    if (compact) SliverToBoxAdapter(child: footer),
                  ],
                ),
              ),
              if (!compact) ...[
                const Divider(height: 1),
                footer,
              ],
            ],
          );
        }),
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
