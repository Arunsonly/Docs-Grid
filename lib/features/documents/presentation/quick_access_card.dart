import 'dart:async';
import 'package:flutter/material.dart';
import '../../../core/storage/portable_snapshot_events.dart';
import '../../../core/diagnostics/startup_timeline.dart';
import '../data/quick_access_repository.dart';

IconData pinIcon(PinKind kind) => switch (kind) {
  PinKind.folder => Icons.folder_outlined,
  PinKind.category => Icons.category_outlined,
  PinKind.tag => Icons.sell_outlined,
  PinKind.collection => Icons.auto_awesome_outlined,
};

class QuickAccessCard extends StatefulWidget {
  const QuickAccessCard({super.key, required this.onOpen, this.repository, this.active = true});
  final bool active;
  final Future<void> Function(QuickPin) onOpen;
  final QuickAccessRepository? repository;
  @override
  State<QuickAccessCard> createState() => _QuickAccessCardState();
}

class _QuickAccessCardState extends State<QuickAccessCard> {
  late final _repository = widget.repository ?? QuickAccessRepository();
  List<QuickPin> _pins = [];
  StreamSubscription<void>? _changes;
  Timer? _debounce;
  int _generation = 0;
  bool _failed = false, _dirty = true;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) { if (mounted && widget.active) _load(); });
    _changes = PortableSnapshotEvents.changes.listen((_) {
      _dirty = true;
      if (!widget.active) return;
      _debounce?.cancel();
      _debounce = Timer(const Duration(milliseconds: 400), _load);
    });
  }

  @override
  void didUpdateWidget(covariant QuickAccessCard oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!widget.active && oldWidget.active) {
      _debounce?.cancel(); _generation++; _dirty = true;
    } else if (widget.active && !oldWidget.active && _dirty) {
      unawaited(_load());
    }
  }

  @override
  void dispose() { _debounce?.cancel(); _changes?.cancel(); super.dispose(); }

  Future<void> _load() async {
    if (!mounted || !widget.active) { _dirty = true; return; }
    _dirty = false;
    final generation = ++_generation;
    try {
      final pins = await _repository.list();
      if (mounted && generation == _generation) {
        setState(() { _pins = pins; _failed = false; });
        StartupTimeline.mark('quick_access_ready');
      }
    } catch (_) {
      if (mounted && generation == _generation) setState(() => _failed = true);
    }
  }

  Future<void> _add() async {
    await Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => const _AddPinScreen()));
    if (mounted) await _load();
  }

  Future<void> _edit() async {
    await Navigator.of(context).push(MaterialPageRoute<void>(
        builder: (_) => _EditPinsScreen(initial: _pins)));
    if (mounted) await _load();
  }

  Future<void> _open(QuickPin pin) async {
    try { await widget.onOpen(pin); }
    catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Shortcut is unavailable.')));
      }
    }
    if (mounted) await _load();
  }

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
    child: Card(child: Padding(padding: const EdgeInsets.all(12), child: Column(
      crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [
          const Text('Quick Access', style: TextStyle(fontWeight: FontWeight.w700)),
          const Spacer(),
          PopupMenuButton<String>(
            key: const ValueKey('quick-access-options'),
            tooltip: 'Quick Access options',
            icon: const Icon(Icons.more_vert),
            onSelected: (action) {
              if (action == 'add') unawaited(_add());
              if (action == 'edit') unawaited(_edit());
            },
            itemBuilder: (_) => [
              const PopupMenuItem(value: 'add', child: Row(children: [
                Icon(Icons.add_circle_outline),
                SizedBox(width: 12),
                Text('Add'),
              ])),
              PopupMenuItem(value: 'edit', enabled: _pins.isNotEmpty,
                child: const Row(children: [
                  Icon(Icons.edit_outlined),
                  SizedBox(width: 12),
                  Text('Edit'),
                ])),
            ],
          ),
        ]),
        if (_failed) TextButton(onPressed: _load, child: const Text('Could not load shortcuts. Retry')),
        SizedBox(height: 82, child: ListView(scrollDirection: Axis.horizontal, children: [
          for (final pin in _pins)
            SizedBox(width: 84, child: InkWell(
              onTap: pin.available ? () => _open(pin) : null,
              child: Column(children: [
                Icon(pinIcon(pin.kind), size: 32, color: pin.available
                    ? Theme.of(context).colorScheme.primary : Theme.of(context).disabledColor),
                const SizedBox(height: 6),
                Text(pin.name ?? 'Unavailable', maxLines: 2, overflow: TextOverflow.ellipsis,
                    textAlign: TextAlign.center, style: Theme.of(context).textTheme.bodySmall),
              ]),
            )),
          SizedBox(width: 72, child: InkWell(onTap: _add, child: Column(children: [
            Icon(Icons.add_circle_outline, size: 32, color: Theme.of(context).colorScheme.primary),
            const SizedBox(height: 6),
            const Text('Add'),
          ]))),
        ])),
      ],
    ))),
  );
}

class _AddPinScreen extends StatefulWidget {
  const _AddPinScreen();
  @override
  State<_AddPinScreen> createState() => _AddPinScreenState();
}

class _AddPinScreenState extends State<_AddPinScreen> {
  final _repository = QuickAccessRepository();
  PinKind _kind = PinKind.folder;
  List<QuickPin> _choices = [];
  Set<String> _pinned = {};
  String _search = '';
  bool _loading = true, _busy = false, _error = false;
  int _generation = 0;

  @override
  void initState() { super.initState(); _load(); }

  Future<void> _load() async {
    final generation = ++_generation;
    setState(() { _loading = true; _error = false; });
    try {
      final choices = await _repository.choices(_kind);
      final pins = await _repository.list();
      if (mounted && generation == _generation) {
        setState(() {
        _choices = choices; _pinned = pins.map((p) => p.key).toSet(); _loading = false;
      });
      }
    } catch (_) {
      if (mounted && generation == _generation) setState(() { _loading = false; _error = true; });
    }
  }

  Future<void> _pin(QuickPin pin) async {
    if (_busy) return;
    setState(() => _busy = true);
    try { await _repository.pin(pin); if (mounted) await _load(); }
    catch (error) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('$error')));
    } finally { if (mounted) setState(() => _busy = false); }
  }

  @override
  Widget build(BuildContext context) {
    final visible = _choices.where((p) => (p.name ?? '').toLowerCase().contains(_search.toLowerCase())).toList();
    return Scaffold(appBar: AppBar(title: const Text('Add Quick Access')), body: Column(children: [
      Padding(padding: const EdgeInsets.all(12), child: DropdownButtonFormField<PinKind>(
        initialValue: _kind, decoration: const InputDecoration(labelText: 'Type'),
        items: [for (final kind in PinKind.values) DropdownMenuItem(value: kind, child: Text(kind.name))],
        onChanged: _busy ? null : (value) { if (value != null) { _kind = value; _load(); } },
      )),
      Padding(padding: const EdgeInsets.symmetric(horizontal: 12),
        child: TextField(decoration: const InputDecoration(prefixIcon: Icon(Icons.search), hintText: 'Find a folder'),
          onChanged: (value) => setState(() => _search = value))),
      Expanded(child: _loading ? const Center(child: CircularProgressIndicator())
        : _error ? Center(child: TextButton(onPressed: _load, child: const Text('Retry')))
        : ListView.builder(itemCount: visible.length, itemBuilder: (_, index) {
          final pin = visible[index];
          return ListTile(leading: Icon(pinIcon(pin.kind)), title: Text(pin.name ?? ''),
              trailing: Icon(_pinned.contains(pin.key) ? Icons.check_circle_outline : Icons.add_circle_outline),
              onTap: _busy || _pinned.contains(pin.key) ? null : () => _pin(pin));
        })),
    ]));
  }
}

class _EditPinsScreen extends StatefulWidget {
  const _EditPinsScreen({required this.initial});
  final List<QuickPin> initial;
  @override
  State<_EditPinsScreen> createState() => _EditPinsScreenState();
}

class _EditPinsScreenState extends State<_EditPinsScreen> {
  final _repository = QuickAccessRepository();
  late final List<QuickPin> _pins = [...widget.initial];
  bool _busy = false;

  Future<void> _remove(QuickPin pin) async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      await _repository.unpin(pin);
      if (mounted) setState(() => _pins.removeWhere((p) => p.key == pin.key));
    } catch (error) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('$error')));
    } finally { if (mounted) setState(() => _busy = false); }
  }

  Future<void> _save() async {
    if (_busy) return;
    setState(() => _busy = true);
    try { await _repository.reorder(_pins); if (mounted) Navigator.pop(context); }
    catch (error) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('$error')));
    } finally { if (mounted) setState(() => _busy = false); }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('Edit Quick Access')),
    body: Column(children: [
      Expanded(child: ReorderableListView.builder(
        itemCount: _pins.length,
        onReorderItem: (oldIndex, newIndex) {
          if (_busy) return;
          setState(() {
            // Flutter already adjusts newIndex after removing the old item.
            _pins.insert(newIndex, _pins.removeAt(oldIndex));
          });
        },
        itemBuilder: (_, index) {
          final pin = _pins[index];
          return ListTile(key: ValueKey(pin.key), leading: Icon(pinIcon(pin.kind)),
              title: Text(pin.name ?? 'Unavailable shortcut'),
              trailing: IconButton(tooltip: 'Remove shortcut', onPressed: _busy ? null : () => _remove(pin),
                  icon: const Icon(Icons.close)));
        },
      )),
      SafeArea(child: Padding(padding: const EdgeInsets.all(16), child: FilledButton(
          onPressed: _busy ? null : _save, child: const Text('Save order')))),
    ]),
  );
}
