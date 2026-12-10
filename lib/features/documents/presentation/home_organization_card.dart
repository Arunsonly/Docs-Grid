import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show ScrollCacheExtent;
import '../../../core/storage/portable_snapshot_events.dart';
import '../data/home_organization_repository.dart';
import 'document_thumbnail.dart';

/// This card deliberately performs no repository or PDF reads in initState.
/// Only a user's explicit section selection can start preview work.
class HomeOrganizationCard extends StatefulWidget {
  const HomeOrganizationCard({
    super.key, required this.active, required this.onManage,
    required this.onOpen, this.repository, this.onViewAll,
  });
  final bool active;
  final Future<void> Function(OrganizationSection section) onManage;
  final Future<void> Function(OrganizationSection section)? onViewAll;
  final Future<void> Function(String documentId) onOpen;
  final HomeOrganizationRepository? repository;

  @override
  State<HomeOrganizationCard> createState() => _HomeOrganizationCardState();
}

class _HomeOrganizationCardState extends State<HomeOrganizationCard> {
  late final _repository = widget.repository ?? HomeOrganizationRepository();
  OrganizationSection? _section;
  List<OrganizationGroup> _groups = const [];
  OrganizationGroup? _group;
  List<OrganizationPreview> _rows = const [];
  bool _loading = false, _error = false, _dirty = false;
  int _generation = 0;
  Timer? _refresh;
  StreamSubscription<void>? _changes;

  static const _labels = ['Categories', 'Tags', 'Smart Collections'];
  static const _icons = [Icons.category_outlined, Icons.sell_outlined,
    Icons.auto_awesome_outlined];
  static const _colors = [Color(0xFFB8C7FA), Color(0xFFF0D39D), Color(0xFFB4DFCB)];

  @override
  void initState() {
    super.initState();
    _changes = PortableSnapshotEvents.libraryChanges.listen((_) {
      _dirty = true;
      if (widget.active && _section != null) {
        _refresh?.cancel();
        _refresh = Timer(const Duration(milliseconds: 350), () {
          if (mounted && widget.active && _section != null) {
            unawaited(_loadSection(_section!, preferredId: _group?.id));
          }
        });
      }
    });
  }

  @override
  void didUpdateWidget(covariant HomeOrganizationCard oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!widget.active) {
      _refresh?.cancel();
      _generation++;
      if (_loading) _dirty = true;
    } else if (!oldWidget.active && _dirty && _section != null) {
      unawaited(_loadSection(_section!, preferredId: _group?.id));
    }
  }

  Future<void> _loadSection(OrganizationSection section, {String? preferredId}) async {
    final generation = ++_generation;
    _dirty = false;
    setState(() {
      _section = section;
      _loading = true;
      _error = false;
      _groups = const [];
      _group = null;
      _rows = const [];
    });
    try {
      final groups = await _repository.groups(section);
      if (!mounted || generation != _generation || !widget.active) return;
      OrganizationGroup? group;
      for (final candidate in groups) {
        if (candidate.id == preferredId) { group = candidate; break; }
      }
      group ??= groups.isEmpty ? null : groups.first;
      setState(() { _groups = groups; _group = group; });
      final rows = group == null
          ? <OrganizationPreview>[] : await _repository.preview(section, group);
      if (!mounted || generation != _generation || !widget.active) return;
      setState(() { _rows = rows; _loading = false; });
    } catch (_) {
      if (mounted && generation == _generation) {
        setState(() { _error = true; _loading = false; });
      }
    }
  }

  void _collapseSection() {
    _refresh?.cancel();
    _refresh = null;
    // Ignore any pending preview result after the user closes the section.
    _generation++;
    setState(() {
      _section = null;
      _groups = const [];
      _group = null;
      _rows = const [];
      _loading = false;
      _error = false;
    });
  }

  Future<void> _choose(OrganizationGroup group) async {
    final section = _section;
    if (section == null || !widget.active) return;
    final generation = ++_generation;
    setState(() {
      _group = group; _rows = const []; _loading = true; _error = false;
    });
    try {
      final rows = await _repository.preview(section, group);
      if (!mounted || generation != _generation || !widget.active) return;
      setState(() { _rows = rows; _loading = false; });
    } catch (_) {
      if (mounted && generation == _generation) {
        setState(() { _error = true; _loading = false; });
      }
    }
  }

  Future<void> _manage(OrganizationSection section, {bool browse = false}) async {
    await (browse ? widget.onViewAll ?? widget.onManage : widget.onManage)(section);
    if (mounted && widget.active && _section == section) {
      await _loadSection(section, preferredId: _group?.id);
    }
  }

  @override
  void dispose() {
    _generation++;
    _refresh?.cancel();
    _changes?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final section = _section;
    return Card(
      margin: const EdgeInsets.fromLTRB(16, 0, 16, 8),
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Row(children: [
            Expanded(child: Text('My Collections',
                style: theme.textTheme.titleMedium?.copyWith(
                    fontWeight: FontWeight.w700))),
            if (section != null)
              IconButton(
                key: const ValueKey('home-organize-collapse'),
                tooltip: 'Collapse collections',
                onPressed: _collapseSection,
                icon: const Icon(Icons.keyboard_arrow_up),
              ),
          ]),
          const SizedBox(height: 10),
          Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
            for (final item in OrganizationSection.values)
              Expanded(child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 3),
                child: Material(
                  color: section == item ? theme.colorScheme.secondaryContainer
                      : theme.colorScheme.surfaceContainerHighest,
                  borderRadius: BorderRadius.circular(14),
                  child: InkWell(
                    key: ValueKey('home-organize-${item.name}'),
                    borderRadius: BorderRadius.circular(14),
                    onTap: () => _loadSection(item),
                    onLongPress: () => _manage(item),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(vertical: 10, horizontal: 3),
                      child: Column(children: [
                        Container(
                          width: 40, height: 40,
                          decoration: BoxDecoration(color: _colors[item.index],
                            borderRadius: BorderRadius.circular(12)),
                          child: Icon(_icons[item.index], color: const Color(0xFF27374C)),
                        ),
                        const SizedBox(height: 6),
                        Text(_labels[item.index], textAlign: TextAlign.center,
                            maxLines: 2, overflow: TextOverflow.ellipsis,
                            style: theme.textTheme.labelSmall),
                      ]),
                    ),
                  ),
                ),
              )),
          ]),
          if (section != null) ...[
            const SizedBox(height: 8),
            Row(children: [
              Expanded(child: Text(_labels[section.index],
                  style: theme.textTheme.titleSmall)),
              TextButton(onPressed: () => _manage(section, browse: true),
                  child: const Text('View all')),
            ]),
            if (_groups.isNotEmpty)
              SizedBox(height: 42, child: ListView.separated(
                scrollDirection: Axis.horizontal, primary: false,
                itemCount: _groups.length,
                separatorBuilder: (_, _) => const SizedBox(width: 6),
                itemBuilder: (_, index) {
                  final group = _groups[index];
                  return ChoiceChip(label: Text(group.count == null ? group.name : '${group.name} (${group.count})'),
                      selected: _group?.id == group.id,
                      onSelected: (_) => _choose(group));
                },
              )),
            if (_loading) const LinearProgressIndicator()
            else if (_error) TextButton(
                onPressed: () => _loadSection(section, preferredId: _group?.id),
                child: const Text('Could not load preview. Retry'))
            else if (_rows.isEmpty) const Padding(
                padding: EdgeInsets.all(12), child: Text('No matching Grid PDFs'))
            else SizedBox(height: 162, child: ListView.separated(
              key: ValueKey('home-organize-previews-${section.name}-${_group?.id}'),
              scrollDirection: Axis.horizontal, primary: false,
              itemCount: _rows.length, scrollCacheExtent: const ScrollCacheExtent.pixels(0),
              separatorBuilder: (_, _) => const SizedBox(width: 8),
              itemBuilder: (_, index) {
                final row = _rows[index];
                return SizedBox(width: 106, child: InkWell(
                  key: ValueKey('home-organize-pdf-${row.id}'),
                  onTap: () => widget.onOpen(row.id),
                  child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    SizedBox(height: 114, width: 106, child: DocumentThumbnail(
                        documentId: row.id, storagePath: row.uri,
                        sizeBytes: row.sizeBytes)),
                    const SizedBox(height: 4),
                    Text(row.name.toLowerCase().endsWith('.pdf') ? row.name : '${row.name}.pdf', maxLines: 2, overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.labelSmall),
                  ]),
                ));
              },
            )),
          ],
        ]),
      ),
    );
  }
}
