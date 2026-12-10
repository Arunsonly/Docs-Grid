import 'dart:async';
import 'package:flutter/material.dart';
import '../data/home_organization_repository.dart';
import '../data/quick_access_repository.dart';
import 'document_thumbnail.dart';
import 'pdf_details_dialog.dart';

typedef OrganizationAction = Future<void> Function(String id, String action);
typedef OrganizationBulkAction = Future<void> Function(List<String> ids, String action);

class OrganizationBrowserScreen extends StatefulWidget {
  const OrganizationBrowserScreen({super.key, required this.section,
    required this.onManage, required this.onOpen, required this.onAction,
    required this.onBulkAction, this.repository});
  final OrganizationSection section;
  final Future<void> Function(OrganizationSection) onManage;
  final Future<void> Function(String) onOpen;
  final OrganizationAction onAction;
  final OrganizationBulkAction onBulkAction;
  final HomeOrganizationRepository? repository;

  static Future<void> openGroup(BuildContext context, {
    required OrganizationSection section, required OrganizationGroup group,
    required HomeOrganizationRepository repository,
    required Future<void> Function(String) onOpen,
    required OrganizationAction onAction,
    required OrganizationBulkAction onBulkAction,
  }) => Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) =>
    _OrganizationResults(section: section, group: group, repository: repository,
        onOpen: onOpen, onAction: onAction, onBulkAction: onBulkAction)));

  @override
  State<OrganizationBrowserScreen> createState() => _OrganizationBrowserScreenState();
}

class _OrganizationBrowserScreenState extends State<OrganizationBrowserScreen> {
  late final _repository = widget.repository ?? HomeOrganizationRepository();
  List<OrganizationGroup> _groups = const [];
  bool _loading = true, _error = false, _grid = true;
  String _search = '';
  int _generation = 0;
  static const titles = ['Categories', 'Tags', 'Smart Collections'];

  @override
  void initState() { super.initState(); unawaited(_load()); }

  Future<void> _load() async {
    final generation = ++_generation;
    setState(() { _loading = true; _error = false; });
    try {
      final groups = await _repository.groups(widget.section);
      if (!mounted || generation != _generation) return;
      setState(() { _groups = groups; _loading = false; });
    } catch (_) {
      if (mounted && generation == _generation) {
        setState(() { _loading = false; _error = true; });
      }
    }
  }

  Future<void> _open(OrganizationGroup group) async {
    await Navigator.of(context).push(MaterialPageRoute<void>(
      builder: (_) => _OrganizationResults(
        section: widget.section, group: group, repository: _repository,
        onOpen: widget.onOpen, onAction: widget.onAction,
        onBulkAction: widget.onBulkAction,
      ),
    ));
    if (mounted) await _load();
  }

  Future<void> _pin(OrganizationGroup group) async {
    if (group.id.isEmpty) return;
    final kind = switch (widget.section) {
      OrganizationSection.categories => PinKind.category,
      OrganizationSection.tags => PinKind.tag,
      OrganizationSection.collections => PinKind.collection,
    };
    final confirmed = await showDialog<bool>(context: context, builder: (ctx) => AlertDialog(
      title: const Text('Pin to Quick Access'),
      content: Text(group.name),
      actions: [
        TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
        FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Pin')),
      ],
    ));
    if (confirmed != true || !mounted) return;
    try {
      await QuickAccessRepository().pin(QuickPin(kind, group.id));
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Pinned to Quick Access')));
    } catch (error) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('$error')));
    }
  }

  Future<void> _manage() async {
    await widget.onManage(widget.section);
    if (mounted) await _load();
  }

  @override
  Widget build(BuildContext context) {
    final visible = _groups.where((group) =>
        group.name.toLowerCase().contains(_search.toLowerCase())).toList();
    return Scaffold(
      appBar: AppBar(title: Text(titles[widget.section.index]), actions: [
        IconButton(tooltip: _grid ? 'List view' : 'Grid view',
          icon: Icon(_grid ? Icons.view_list_outlined : Icons.grid_view_outlined),
          onPressed: () => setState(() => _grid = !_grid)),
        IconButton(tooltip: 'Manage collections', icon: const Icon(Icons.settings_outlined),
          onPressed: _manage),
      ]),
      body: Column(children: [
        Padding(padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
          child: TextField(onChanged: (value) => setState(() => _search = value),
            decoration: const InputDecoration(prefixIcon: Icon(Icons.search),
                hintText: 'Find a folder', border: OutlineInputBorder()))),
        Expanded(child: _loading ? const Center(child: CircularProgressIndicator())
          : _error ? Center(child: TextButton(onPressed: _load, child: const Text('Could not load folders. Retry')))
          : visible.isEmpty ? const Center(child: Text('No matching folders'))
          : RefreshIndicator(onRefresh: _load, child: _grid
            ? GridView.builder(
                padding: const EdgeInsets.all(12),
                physics: const AlwaysScrollableScrollPhysics(),
                gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
                  maxCrossAxisExtent: 160, mainAxisExtent: 142,
                  crossAxisSpacing: 8, mainAxisSpacing: 8),
                itemCount: visible.length,
                itemBuilder: (_, i) => _folder(visible[i], true))
            : ListView.builder(
                padding: const EdgeInsets.all(12),
                physics: const AlwaysScrollableScrollPhysics(),
                itemCount: visible.length,
                itemBuilder: (_, i) => _folder(visible[i], false)))),
      ]),
    );
  }

  Widget _folder(OrganizationGroup group, bool grid) {
    final icon = widget.section == OrganizationSection.collections
        ? Icons.auto_awesome_outlined : Icons.folder_outlined;
    final subtitle = group.count == null ? 'Browse all matching PDFs'
        : '${group.count} PDFs';
    if (!grid) {
      return Card(child: ListTile(
        key: ValueKey('organization-folder-${group.id}'),
        leading: Icon(icon, color: Theme.of(context).colorScheme.primary),
        title: Text(group.name), subtitle: Text(subtitle),
        trailing: group.id.isEmpty ? const Icon(Icons.chevron_right)
            : IconButton(tooltip: 'Pin to Quick Access', icon: const Icon(Icons.push_pin_outlined), onPressed: () => _pin(group)),
        onTap: () => _open(group), onLongPress: group.id.isEmpty ? null : () => _pin(group),
      ));
    }
    return Card(clipBehavior: Clip.antiAlias, child: InkWell(
      key: ValueKey('organization-folder-${group.id}'),
      onTap: () => _open(group),
      onLongPress: group.id.isEmpty ? null : () => _pin(group),
      child: Padding(padding: const EdgeInsets.all(8),
        child: Column(mainAxisAlignment: MainAxisAlignment.center, children: [
          Icon(icon, size: 36, color: Theme.of(context).colorScheme.primary),
          const SizedBox(height: 6),
          Flexible(child: Text(group.name, maxLines: 2, overflow: TextOverflow.ellipsis,
            textAlign: TextAlign.center)),
          const SizedBox(height: 4),
          Text(subtitle, maxLines: 2, overflow: TextOverflow.ellipsis,
            textAlign: TextAlign.center, style: Theme.of(context).textTheme.bodySmall),
        ])),
    ));
  }
}

class _OrganizationResults extends StatefulWidget {
  const _OrganizationResults({required this.section, required this.group,
    required this.repository, required this.onOpen, required this.onAction,
    required this.onBulkAction});
  final OrganizationSection section;
  final OrganizationGroup group;
  final HomeOrganizationRepository repository;
  final Future<void> Function(String) onOpen;
  final OrganizationAction onAction;
  final OrganizationBulkAction onBulkAction;

  @override
  State<_OrganizationResults> createState() => _OrganizationResultsState();
}

class _OrganizationResultsState extends State<_OrganizationResults> {
  static const _pageSize = 60;
  final _scroll = ScrollController();
  final _selected = <String>{};
  List<OrganizationPreview> _rows = [];
  bool _loading = true, _moreLoading = false, _hasMore = false,
      _error = false, _grid = false, _busy = false;
  String _search = '';
  int _generation = 0;
  Timer? _debounce;
  OrganizationGroup? _currentGroup;

  @override
  void initState() {
    super.initState();
    _scroll.addListener(_nearEnd);
    unawaited(_reload());
  }

  void _nearEnd() {
    if (_scroll.hasClients && _scroll.position.extentAfter < 350) {
      unawaited(_next());
    }
  }

  Future<void> _reload({bool refreshGroup = false}) async {
    _debounce?.cancel();
    final generation = ++_generation;
    setState(() {
      _rows = []; _selected.clear(); _loading = true; _error = false;
      _moreLoading = false; _hasMore = false;
    });
    try {
      if (refreshGroup) {
        final groups = await widget.repository.groups(widget.section);
        if (!mounted || generation != _generation) return;
        final matches = groups.where((g) => g.id == widget.group.id);
        if (matches.isEmpty) {
          setState(() => _loading = false);
          return;
        }
        _currentGroup = matches.first;
      }
      final page = await widget.repository.page(widget.section,
          _currentGroup ?? widget.group, search: _search, limit: _pageSize + 1);
      if (!mounted || generation != _generation) return;
      setState(() {
        _rows = page.take(_pageSize).toList();
        _hasMore = page.length > _pageSize; _loading = false;
      });
    } catch (_) {
      if (mounted && generation == _generation) {
        setState(() { _loading = false; _error = true; });
      }
    }
  }

  Future<void> _next() async {
    if (_busy || _loading || _moreLoading || !_hasMore || _rows.isEmpty) return;
    final generation = _generation;
    setState(() => _moreLoading = true);
    try {
      final page = await widget.repository.page(widget.section,
          _currentGroup ?? widget.group, search: _search,
          after: _rows.last, limit: _pageSize + 1);
      if (!mounted || generation != _generation) return;
      setState(() {
        final known = _rows.map((r) => r.id).toSet();
        _rows.addAll(page.take(_pageSize).where((r) => known.add(r.id)));
        _hasMore = page.length > _pageSize; _moreLoading = false;
      });
    } catch (_) {
      if (mounted && generation == _generation) {
        setState(() => _moreLoading = false);
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Could not load more PDFs. Scroll to retry.')));
      }
    }
  }

  void _searchChanged(String value) {
    _search = value;
    _debounce?.cancel();
    _generation++;
    setState(() {
      _rows = []; _selected.clear(); _loading = true;
      _moreLoading = false; _hasMore = false;
    });
    _debounce = Timer(const Duration(milliseconds: 250), () => unawaited(_reload()));
  }

  Future<void> _action(String id, String action) async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      await widget.onAction(id, action);
      if (mounted && !const {'share', 'details', 'reminder'}.contains(action)) {
        await _reload(refreshGroup: true);
      }
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Could not complete PDF action.')));
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _bulk(String action) async {
    if (_busy || _selected.isEmpty) return;
    final ids = _selected.toList(growable: false);
    setState(() => _busy = true);
    try {
      await widget.onBulkAction(ids, action);
      if (mounted) await _reload(refreshGroup: true);
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Could not complete selected PDF action.')));
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  void _toggle(String id) => setState(() {
    if (!_selected.add(id)) _selected.remove(id);
  });

  @override
  void dispose() {
    _generation++; _debounce?.cancel(); _scroll.dispose(); super.dispose();
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(
      leading: _selected.isEmpty ? null : IconButton(
        tooltip: 'Clear selection', icon: const Icon(Icons.close),
        onPressed: _busy ? null : () => setState(() => _selected.clear())),
      title: Text(_selected.isEmpty ? widget.group.name : '${_selected.length} selected'),
      actions: _selected.isEmpty ? [
        IconButton(tooltip: _grid ? 'List view' : 'Grid view',
          icon: Icon(_grid ? Icons.view_list_outlined : Icons.grid_view_outlined),
          onPressed: () => setState(() => _grid = !_grid)),
      ] : [
        IconButton(tooltip: 'Select loaded PDFs', icon: const Icon(Icons.select_all),
          onPressed: _busy ? null : () => setState(() => _selected.addAll(_rows.map((r) => r.id)))),
        PopupMenuButton<String>(enabled: !_busy, onSelected: _bulk,
          itemBuilder: (_) => const [
            PopupMenuItem(value: 'share', child: Text('Share selected')),
            PopupMenuItem(value: 'move', child: Text('Move selected')),
            PopupMenuItem(value: 'copy', child: Text('Copy selected')),
            PopupMenuItem(value: 'trash', child: Text('Move to Recycle Bin')),
          ]),
      ],
    ),
    body: Column(children: [
      Padding(padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
        child: TextField(enabled: !_busy, onChanged: _searchChanged,
          decoration: const InputDecoration(prefixIcon: Icon(Icons.search),
            hintText: 'Search PDF names', border: OutlineInputBorder()))),
      if (_busy || _moreLoading) const LinearProgressIndicator(),
      Expanded(child: _loading ? const Center(child: CircularProgressIndicator())
        : _error ? Center(child: TextButton(onPressed: _reload, child: const Text('Could not load PDFs. Retry')))
        : _rows.isEmpty ? const Center(child: Text('No matching Grid PDFs'))
        : RefreshIndicator(onRefresh: () => _reload(refreshGroup: true),
          child: _grid ? GridView.builder(
            controller: _scroll, physics: const AlwaysScrollableScrollPhysics(),
            padding: const EdgeInsets.all(12),
            gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
              maxCrossAxisExtent: 180, mainAxisExtent: 182,
              crossAxisSpacing: 8, mainAxisSpacing: 8),
            itemCount: _rows.length + (_hasMore ? 1 : 0),
            itemBuilder: (_, i) => i == _rows.length ? _more() : _pdf(_rows[i], true))
          : ListView.builder(
            controller: _scroll, physics: const AlwaysScrollableScrollPhysics(),
            padding: const EdgeInsets.all(12),
            itemCount: _rows.length + (_hasMore ? 1 : 0),
            itemBuilder: (_, i) => i == _rows.length ? _more() : _pdf(_rows[i], false)))),
    ]),
  );

  Widget _more() => Center(child: TextButton(onPressed: _moreLoading ? null : _next,
    child: Text(_moreLoading ? 'Loading…' : 'Load more PDFs')));

  Widget _pdf(OrganizationPreview row, bool grid) {
    final selected = _selected.contains(row.id);
    final name = PdfDetailsDialog.fullName(row.name);
    void tap() {
      if (_busy) return;
      if (_selected.isNotEmpty) { _toggle(row.id); } else { unawaited(widget.onOpen(row.id)); }
    }
    final thumbnail = DocumentThumbnail(documentId: row.id, storagePath: row.uri, sizeBytes: row.sizeBytes);
    final menu = PopupMenuButton<String>(enabled: !_busy, tooltip: 'Actions for $name',
      onSelected: (action) => _action(row.id, action),
      itemBuilder: (_) => const [
        PopupMenuItem(value: 'share', child: Text('Share PDF')),
        PopupMenuItem(value: 'favorite', child: Text('Toggle Star')),
        PopupMenuItem(value: 'rename', child: Text('Rename')),
        PopupMenuItem(value: 'profile', child: Text('Document Profile')),
        PopupMenuItem(value: 'category', child: Text('Set category')),
        PopupMenuItem(value: 'tags', child: Text('Edit tags')),
        PopupMenuItem(value: 'reminder', child: Text('Add reminder')),
        PopupMenuItem(value: 'move', child: Text('Move to folder')),
        PopupMenuItem(value: 'trash', child: Text('Move to Recycle Bin')),
        PopupMenuItem(value: 'details', child: Text('Details')),
      ]);
    if (!grid) {
      return Card(child: ListTile(
        selected: selected, onTap: tap, onLongPress: _busy ? null : () => _toggle(row.id),
        leading: selected ? const Icon(Icons.check_circle) : SizedBox(width: 44, height: 52, child: thumbnail),
        title: Text(name, maxLines: 2, overflow: TextOverflow.ellipsis),
        subtitle: Text(PdfDetailsDialog.sizeLabel(row.sizeBytes)),
        trailing: _selected.isEmpty ? menu : null,
      ));
    }
    return Card(color: selected ? Theme.of(context).colorScheme.secondaryContainer : null,
      clipBehavior: Clip.antiAlias, child: InkWell(
        onTap: tap, onLongPress: _busy ? null : () => _toggle(row.id),
        child: Padding(padding: const EdgeInsets.all(8), child: Column(children: [
          Expanded(child: Stack(fit: StackFit.expand, children: [
            thumbnail,
            if (selected) const Positioned(top: 0, right: 0, child: Icon(Icons.check_circle)),
          ])),
          Row(children: [
            Expanded(child: Text(name, maxLines: 2, overflow: TextOverflow.ellipsis)),
            if (_selected.isEmpty) menu,
          ]),
        ])),
      ));
  }
}
