import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:sqflite/sqflite.dart';

import '../../../core/database/app_database.dart';
import '../../../core/database/document_defaults.dart';
import '../../../core/storage/storage_location_service.dart';
import '../../../core/storage/portable_snapshot_events.dart';
import '../data/document_repository.dart';
import 'pdf_details_dialog.dart';
import '../data/smart_collection_selection.dart';
import '../../categories/data/category_repository.dart';

class SmartCollectionsScreen extends StatefulWidget {
  const SmartCollectionsScreen({super.key});

  @override
  State<SmartCollectionsScreen> createState() => _SmartCollectionsScreenState();
}

class _SmartCollectionsScreenState extends State<SmartCollectionsScreen> {
  Future<Database> get _db => AppDatabase.instance.database;
  List<Map<String, Object?>> _collections = [];
  bool _loading = true;
  bool _showHidden = false;
  Set<String> _hidden = {};
  List<Map<String,Object?>> _builtIns = [];
  final _categoryRepository = CategoryRepository();
  final _countFutures = <String, Future<int>>{};
  int _loadGeneration = 0;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _ensureTable(Database db) async {
    await db.execute('''
      CREATE TABLE IF NOT EXISTS smart_collections (
        id TEXT PRIMARY KEY,
        name TEXT NOT NULL COLLATE NOCASE UNIQUE,
        query_text TEXT NOT NULL DEFAULT '',
        favorites_only INTEGER NOT NULL DEFAULT 0,
        recent_only INTEGER NOT NULL DEFAULT 0,
        category_id TEXT,
        tag_ids_json TEXT NOT NULL DEFAULT '[]',
        created_at TEXT NOT NULL,
        updated_at TEXT NOT NULL
      )
    ''');
    final columns = await db.rawQuery('PRAGMA table_info(smart_collections)');
    final names = columns.map((row) => row['name']).toSet();
    if (!names.contains('category_id')) await db.execute('ALTER TABLE smart_collections ADD COLUMN category_id TEXT');
    if (!names.contains('tag_ids_json')) await db.execute("ALTER TABLE smart_collections ADD COLUMN tag_ids_json TEXT NOT NULL DEFAULT '[]'");
    await db.execute('CREATE INDEX IF NOT EXISTS idx_smart_collections_name ON smart_collections(name COLLATE NOCASE)');
    await db.execute('CREATE INDEX IF NOT EXISTS idx_smart_collections_category ON smart_collections(category_id)');
  }

  Future<void> _load() async {
    final generation = ++_loadGeneration;
    try {
      final db = await _db;
      await _ensureTable(db);
      final rows = await db.query('smart_collections', orderBy: 'name COLLATE NOCASE');
      final builtIns = DocumentDefaults.collections(await db.query('tags'));
      final prefs = await db.query('settings', columns: ['value_json'], where: 'key = ?',
        whereArgs: [DocumentDefaults.hiddenKey], limit: 1);
      final hidden = SmartCollectionSelection.ids(prefs.isEmpty ? null : prefs.single['value_json']);
      if (!mounted || generation != _loadGeneration) return;
      setState(() {
        _countFutures.clear();
        _collections = rows; _builtIns = builtIns; _hidden = hidden; _loading = false;
      });
    } catch (error) {
      if (!mounted || generation != _loadGeneration) return;
      setState(() => _loading = false);
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Could not load collections: $error')));
    }
  }

  List<String> _tagIds(Object? raw) {
    try {
      final decoded = jsonDecode(raw as String? ?? '[]');
      return decoded is List ? decoded.whereType<String>().toSet().toList() : const [];
    } catch (_) { return const []; }
  }

  Future<int> _count(Map<String, Object?> collection) async =>
      SmartCollectionSelection(collection).count(await _db);

  Future<List<Map<String,Object?>>> _candidates(Map<String,Object?> collection) async =>
      SmartCollectionSelection(collection).candidates(await _db);

  Future<void> _toggleHidden(Map<String,Object?> item) async {
    final id = item['id'] as String;
    final hidden = {..._hidden};
    if (!hidden.add(id)) hidden.remove(id);
    try {
      final db = await _db;
      await db.insert('settings', {'key':DocumentDefaults.hiddenKey,
        'value_json':jsonEncode(hidden.toList()..sort()),
        'updated_at':DateTime.now().toUtc().toIso8601String()}, conflictAlgorithm:ConflictAlgorithm.replace);
      if (mounted) setState(() => _hidden = hidden);
      PortableSnapshotEvents.notifyDataChanged();
    } catch (error) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content:Text('Could not change visibility: $error')));
    }
  }

  Future<void> _create() => _editCollection();

  Future<void> _edit(Map<String, Object?> item) => _editCollection(item);

  Future<void> _editCollection([Map<String, Object?>? item]) async {
    try {
      final categories = await _categoryRepository.listCategories();
      final tags = await _categoryRepository.listTags();
      if (!mounted) return;
      final draft = await showDialog<Map<String, Object?>>(
        context: context,
        builder: (_) => _SmartCollectionEditor(
          initial: item, categories: categories, tags: tags,
          repository: _categoryRepository, count: _count, candidates: _candidates,
        ),
      );
      if (draft == null || !mounted) return;
      final db = await _db;
      final duplicates = await db.query('smart_collections', columns: ['id'],
        where: item == null ? 'name = ? COLLATE NOCASE' :
            'name = ? COLLATE NOCASE AND id != ?',
        whereArgs: [draft['name'], if (item != null) item['id']], limit: 1);
      if (duplicates.isNotEmpty) {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('A Smart Collection with this name already exists.')));
        }
        return;
      }
      final now = DateTime.now().toUtc().toIso8601String();
      if (item == null) {
        await db.insert('smart_collections', {
          ...draft, 'id': DateTime.now().microsecondsSinceEpoch.toString(),
          'created_at': now, 'updated_at': now,
        });
      } else {
        await db.update('smart_collections', {...draft, 'updated_at': now},
            where: 'id = ?', whereArgs: [item['id']]);
      }
      PortableSnapshotEvents.notifyDataChanged();
      await _load();
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Could not save collection: $error')));
      }
    }
  }

  Future<void> _delete(Map<String, Object?> item) async {
    final ok = await showDialog<bool>(context: context, builder: (ctx) => AlertDialog(
      title: const Text('Delete collection?'),
      content: Text('“${item['name']}” will be removed. The PDFs themselves will not be changed.'),
      actions: [
        TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
        FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Delete')),
      ],
    ));
    if (ok != true) return;
    final db = await _db;
    await db.delete('smart_collections', where: 'id = ?', whereArgs: [item['id']]);
    PortableSnapshotEvents.notifyDataChanged();
    await _load();
  }

  Future<void> _open(Map<String, Object?> item) async {
    await Navigator.of(context).push(MaterialPageRoute(builder: (_) => _SmartCollectionResults(collection: item)));
    if (mounted) await _load();
  }

  Widget _collectionTile(Map<String,Object?> item) {
    final builtIn = item['built_in'] == true;
    final hidden = builtIn && _hidden.contains(item['id']);
    return FutureBuilder<int>(
      future: _countFutures.putIfAbsent(item['id'] as String, () => _count(item)),
      builder: (context,snapshot) => Card(child: ListTile(
        leading: const CircleAvatar(child: Icon(Icons.auto_awesome_outlined)),
        title: Text(item['name'] as String),
        subtitle: Text(builtIn ? (item['rule_label'] as String) + (hidden ? ' · Hidden' : '') :
          [if ((item['category_id'] as String? ?? '').isNotEmpty) 'Category',
           if (_tagIds(item['tag_ids_json']).isNotEmpty) '${_tagIds(item['tag_ids_json']).length} tags',
           if (SmartCollectionSelection(item).nameRule.isNotEmpty) 'Name: ${SmartCollectionSelection(item).nameRule}',
           SmartCollectionSelection(item).mode == 'manual_v2' ? 'Chosen PDFs only' : SmartCollectionSelection(item).mode == 'hybrid_v2' ? 'Automatic + chosen PDFs' : 'Automatic',
           'No file copies'].join(' · ')),
        trailing: Row(mainAxisSize:MainAxisSize.min,children:[
          Text(snapshot.hasError ? '—' : snapshot.hasData ? snapshot.data.toString() : '…'),
          if (builtIn)
            IconButton(tooltip:hidden?'Show collection':'Hide collection',
              icon:Icon(hidden?Icons.visibility_off_outlined:Icons.visibility_outlined),onPressed:()=>_toggleHidden(item))
          else
            PopupMenuButton<String>(onSelected:(value) {
              if(value=='edit') _edit(item);
              if(value=='delete') _delete(item);
            },itemBuilder:(_)=>const [
              PopupMenuItem(value:'edit',child:Text('Edit')),
              PopupMenuItem(value:'delete',child:Text('Delete')),
            ]),
        ]),
        onTap:()=>_open(item),
      )),
    );
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title:const Text('Smart Collections'),actions:[
      if (_hidden.isNotEmpty) IconButton(
        tooltip:_showHidden?'Hide hidden collections':'Show hidden collections',
        icon:Icon(_showHidden?Icons.visibility_off:Icons.visibility),
        onPressed:()=>setState(()=>_showHidden=!_showHidden)),
    ]),
    floatingActionButton: FloatingActionButton.extended(onPressed:_create,
      icon:const Icon(Icons.add),label:const Text('New collection')),
    body:_loading?const Center(child:CircularProgressIndicator()):RefreshIndicator(
      onRefresh:_load,child:ListView(padding:const EdgeInsets.fromLTRB(12,12,12,96),children:[
        Text('Built-in collections',style:Theme.of(context).textTheme.titleMedium),
        for(final item in _builtIns)
          if(_showHidden||!_hidden.contains(item['id'])) _collectionTile(item),
        const SizedBox(height:16),
        Text('Custom collections',style:Theme.of(context).textTheme.titleMedium),
        if(_collections.isEmpty) const Padding(padding:EdgeInsets.all(16),
          child:Text('Create your own automatic collection by category and tags. Only Grid PDFs are included.')),
        for(final item in _collections) _collectionTile(item),
      ])),
  );
}

class _SmartCollectionResults extends StatefulWidget {
  const _SmartCollectionResults({required this.collection});
  final Map<String, Object?> collection;

  @override
  State<_SmartCollectionResults> createState() => _SmartCollectionResultsState();
}

class _SmartCollectionResultsState extends State<_SmartCollectionResults> {
  List<Map<String, Object?>> _rows = [];
  bool _loading = true;

  String? _error;
  @override
  void initState() { super.initState(); _load(); }
  Future<void> _load() async {
    try {
      final rows = await SmartCollectionSelection(widget.collection)
          .results(await AppDatabase.instance.database);
      if (mounted) setState(() { _rows = rows; _loading = false; _error = null; });
    } catch (error) {
      if (mounted) setState(() { _loading = false; _error = error.toString(); });
    }
  }

  Future<void> _openPdf(Map<String, Object?> row) async {
    try {
      final document = await DocumentRepository().getById(row['id'] as String);
      if (!mounted || document == null || document.storagePath.isEmpty) return;
      await DocumentRepository().markOpened(document);
      await StorageLocationService.instance.openPdf(
        document.storagePath, gridPdf: true,
      );
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Could not open PDF: $error')),
      );
      }
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: Text(widget.collection['name'] as String)),
    body: _loading ? const Center(child: CircularProgressIndicator()) : _error != null
      ? Center(child: TextButton(onPressed: _load, child: const Text('Could not load PDFs. Retry')))
      : _rows.isEmpty
      ? const Center(child: Text('No PDFs match this collection right now.'))
      : ListView.separated(
          itemCount: _rows.length,
          separatorBuilder: (_, _) => const Divider(height: 1),
          itemBuilder: (context, index) {
            final row = _rows[index];
            final bytes = row['size_bytes'] as int? ?? 0;
            final size = bytes < 1024 * 1024 ? '${(bytes / 1024).toStringAsFixed(1)} KB' : '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB';
            return ListTile(
              leading: Icon(row['is_favorite'] == 1 ? Icons.star : Icons.picture_as_pdf_outlined),
              title: Text('${row['name']}.pdf', maxLines: 1, overflow: TextOverflow.ellipsis),
              subtitle: Text(size),
              trailing: PopupMenuButton<String>(
                itemBuilder: (_) => const [PopupMenuItem(value:'details',child:Text('Details'))],
                onSelected: (_) async {
                  final doc=await DocumentRepository().getById(row['id'] as String);
                  if (doc != null && context.mounted) {
                    await PdfDetailsDialog.showGrid(context, doc);
                  }
                }),
              onTap: () => _openPdf(row),
            );
          },
        ),
  );
}

class _SmartCollectionEditor extends StatefulWidget {
  const _SmartCollectionEditor({
    required this.initial, required this.categories, required this.tags,
    required this.repository, required this.count, required this.candidates,
  });
  final Map<String, Object?>? initial;
  final List<CategoryRecord> categories;
  final List<TagRecord> tags;
  final CategoryRepository repository;
  final Future<int> Function(Map<String, Object?>) count;
  final Future<List<Map<String,Object?>>> Function(Map<String,Object?>) candidates;

  @override
  State<_SmartCollectionEditor> createState() => _SmartCollectionEditorState();
}

class _SmartCollectionEditorState extends State<_SmartCollectionEditor> {
  late final TextEditingController _name;
  late final TextEditingController _query;
  String _mode = 'auto_v2';
  Set<String> _included = {}, _excluded = {};
  bool _choosing = false;
  late List<TagRecord> _tags;
  late String _category;
  late Set<String> _selected;
  Timer? _debounce;
  int _generation = 0;
  int? _matching;
  bool _previewError = false;
  bool _creatingTag = false;
  bool _saving = false;

  bool get _hasRule => _category.isNotEmpty || _selected.isNotEmpty || _query.text.trim().isNotEmpty;

  @override
  void initState() {
    super.initState();
    final item = widget.initial;
    _name = TextEditingController(text: item?['name'] as String? ?? '');
    final old = SmartCollectionSelection(item ?? {});
    _query = TextEditingController(text:old.nameRule);
    if(old.mode == 'manual_v2' || old.mode == 'hybrid_v2') {
      _mode = old.mode;
      _included = SmartCollectionSelection.ids(item?['included_ids_json']);
      _excluded = SmartCollectionSelection.ids(item?['excluded_ids_json']);
    }
    _tags = [...widget.tags];
    final savedCategory = item?['category_id'] as String? ?? '';
    _category = widget.categories.any((c) => c.id == savedCategory) ? savedCategory : '';
    _selected = <String>{};
    try {
      final decoded = jsonDecode(item?['tag_ids_json'] as String? ?? '[]');
      if (decoded is List) {
        _selected.addAll(decoded.whereType<String>().where((id) => _tags.any((t) => t.id == id)));
      }
    } catch (_) {}
    _schedulePreview();
  }

  Map<String, Object?> _draft() => {
    'name': _name.text.trim(),
    'query_text': _query.text.trim(),
    'selection_mode': _mode,
    'included_ids_json': jsonEncode(_included.toList()..sort()),
    'excluded_ids_json': jsonEncode(_excluded.toList()..sort()),
    'category_id': _category.isEmpty ? null : _category,
    'tag_ids_json': jsonEncode(_selected.toList()..sort()),
    'favorites_only': 0,
    'recent_only': 0,
  };

  void _schedulePreview() {
    _debounce?.cancel();
    final generation = ++_generation;
    final draft = _draft();
    setState(() { _matching = null; _previewError = false; });
    _debounce = Timer(const Duration(milliseconds: 200), () async {
      try {
        final count = await widget.count(draft);
        if (!mounted || generation != _generation) return;
        setState(() => _matching = count);
      } catch (_) {
        if (!mounted || generation != _generation) return;
        setState(() => _previewError = true);
      }
    });
  }

  Future<void> _addTag() async {
    if (_creatingTag) return;
    setState(() => _creatingTag = true);
    var value = '';
    try {
      final name = await showDialog<String>(context: context, builder: (ctx) =>
        AlertDialog(title: const Text('New tag'),
          content: TextField(autofocus: true, onChanged: (v) => value = v,
              decoration: const InputDecoration(labelText: 'Tag name')),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
            FilledButton(onPressed: () => Navigator.pop(ctx, value.trim()), child: const Text('Create tag')),
          ],
        ));
      if (name == null || name.isEmpty || !mounted) return;
      final tag = await widget.repository.createTag(name);
      if (!mounted) return;
      setState(() {
        _tags.add(tag);
        _tags.sort((a,b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));
        _selected.add(tag.id);
      });
      _schedulePreview();
    } catch (error) {
      if (mounted) {
        await showDialog<void>(context: context, builder: (ctx) => AlertDialog(
          title: const Text('Could not create tag'), content: Text(error.toString()),
          actions: [TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('OK'))],
        ));
      }
    } finally {
      if (mounted) setState(() => _creatingTag = false);
    }
  }

  Future<void> _choosePdfs() async {
    if (_choosing) return;
    setState(()=>_choosing=true);
    try {
      final draft = _draft();
      final rows = await widget.candidates(draft);
      if(!mounted) return;
      final chosen = await showDialog<({Set<String> ids,bool automatic})>(
        context:context,builder:(_)=>_CollectionChooser(
          rows:rows, initial:SmartCollectionSelection(draft).chosenIds(rows),
          automatic:_mode!='manual_v2'));
      if(chosen==null||!mounted) return;
      if(!chosen.automatic) {
        _mode='manual_v2';
        // Preserve temporarily unavailable IDs when editing a fixed collection.
        final visible=rows.map((r)=>r['id'] as String).toSet();
        _included={..._included.difference(visible),...chosen.ids};
        _excluded.clear();
      } else {
        final oldMode=_mode;
        _mode='hybrid_v2';
        if(oldMode!='hybrid_v2') {_included.clear(); _excluded.clear();}
        for(final row in rows) {
          final id=row['id'] as String;
          final matches=row['rule_match']==1;
          if(chosen.ids.contains(id)) {
            _excluded.remove(id);
            if(!matches) _included.add(id);
          } else {
            _included.remove(id);
            if(matches) _excluded.add(id);
          }
        }
      }
      _schedulePreview();
    } catch(error) {
      if(mounted) {
        await showDialog<void>(context:context,builder:(ctx)=>AlertDialog(
        title:const Text('Could not load Grid PDFs'),content:Text(error.toString()),
        actions:[TextButton(onPressed:()=>Navigator.pop(ctx),child:const Text('Close'))]));
      }
    } finally {
      if(mounted) setState(()=>_choosing=false);
    }
  }

  void _resetSelection() {
    _mode='auto_v2';
    _included.clear();
    _excluded.clear();
    _schedulePreview();
  }

  Future<void> _save() async {
    if (_saving || _creatingTag || _choosing || _name.text.trim().isEmpty) return;
    setState(() => _saving = true);
    try {
      if (_mode != 'manual_v2' && !_hasRule) {
        final confirmed = await showDialog<bool>(context: context, builder: (ctx) =>
          AlertDialog(title: const Text('No filter selected'),
            content: const Text('Without name, category or tag rules, all Grid PDFs match (except your manual exclusions). Save anyway?'),
            actions: [
              TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Keep editing')),
              FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Save all PDFs')),
            ],
          ));
        if (confirmed != true || !mounted) return;
      }
      if (mounted) Navigator.pop(context, _draft());
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  void dispose() {
    _debounce?.cancel();
    _name.dispose();
    _query.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: Text(widget.initial == null ? 'New Smart Collection' : 'Edit Smart Collection'),
    content: SingleChildScrollView(child: Column(
      mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const Text('Grid PDFs only · files stay in their original folders'),
        const SizedBox(height: 12),
        TextField(controller: _name, autofocus: true,
          onChanged: (_) => setState(() {}),
          decoration: const InputDecoration(labelText: 'Collection name')),
        const SizedBox(height: 12),
        TextField(controller:_query,onChanged:(_)=>_schedulePreview(),
          decoration:const InputDecoration(labelText:'PDF name contains (optional)')),
        const SizedBox(height: 12),
        DropdownButtonFormField<String>(
          initialValue: _category, isExpanded: true,
          decoration: const InputDecoration(labelText: 'Category'),
          items: [
            const DropdownMenuItem(value: '', child: Text('Any category')),
            for (final category in widget.categories)
              DropdownMenuItem(value: category.id, child: Text(category.name)),
          ],
          onChanged: (value) {
            _category = value ?? '';
            _schedulePreview();
          },
        ),
        const SizedBox(height: 12),
        Row(children: [
          const Expanded(child: Text('Tags', style: TextStyle(fontWeight: FontWeight.w600))),
          TextButton.icon(onPressed: _creatingTag || _saving ? null : _addTag,
            icon: const Icon(Icons.add), label: const Text('New tag')),
        ]),
        if (_tags.isEmpty) const Text('No tags yet. Create a tag to use as a filter.'),
        Wrap(spacing: 6, runSpacing: 4, children: [
          for (final tag in _tags) FilterChip(
            label: Text(tag.name), selected: _selected.contains(tag.id),
            onSelected: (selected) {
              if (selected) { _selected.add(tag.id); } else { _selected.remove(tag.id); }
              _schedulePreview();
            },
          ),
        ]),
        const SizedBox(height: 6),
        const Text('All selected tags must match. Assign tags to PDFs in Grid.'),
        const Divider(height: 24),
        Text(_mode=='manual_v2'?'Only the PDFs you chose are included.':_mode=='hybrid_v2'?'Future matches join automatically; your selections and exclusions are retained.':'Current and future matching Grid PDFs are included automatically.'),
        if (_mode!='manual_v2' && !_hasRule) const Padding(padding: EdgeInsets.only(bottom: 8),
          child: Text('No filter selected: all Grid PDFs will match.')),
        if (_previewError)
          TextButton(onPressed: _schedulePreview, child: const Text('Preview unavailable · Retry'))
        else if (_matching == null)
          const Text('Checking matching PDFs…')
        else
          Text('$_matching PDFs in collection', style: Theme.of(context).textTheme.titleMedium),
        OutlinedButton.icon(onPressed:_choosing||_saving||_creatingTag?null:_choosePdfs,
          icon:const Icon(Icons.checklist),label:const Text('Choose PDFs')),
        if(_mode!='auto_v2') TextButton(onPressed:_choosing||_saving?null:_resetSelection,child:const Text('Reset to automatic matching')),
      ],
    )),
    actions: [
      TextButton(onPressed: _saving ? null : () => Navigator.pop(context), child: const Text('Cancel')),
      FilledButton(onPressed: _saving || _creatingTag || _choosing || _name.text.trim().isEmpty ? null : _save,
        child: Text(widget.initial == null ? 'Save collection' : 'Save changes')),
    ],
  );
}


class _CollectionChooser extends StatefulWidget {
  const _CollectionChooser({required this.rows,required this.initial,required this.automatic});
  final List<Map<String,Object?>> rows;
  final Set<String> initial;
  final bool automatic;
  @override
  State<_CollectionChooser> createState()=>_CollectionChooserState();
}
class _CollectionChooserState extends State<_CollectionChooser> {
  late final Set<String> _chosen={...widget.initial};
  late bool _automatic=widget.automatic;
  bool _matchesOnly=true;
  String _query='';
  @override
  Widget build(BuildContext context) {
    final visible=widget.rows.where((row)=>
      (!_matchesOnly||row['rule_match']==1||_chosen.contains(row['id'])) &&
      (row['name'] as String).toLowerCase().contains(_query)).toList();
    return AlertDialog(title:const Text('Choose Grid PDFs'),
      content:SizedBox(width:480,height:MediaQuery.sizeOf(context).height*0.50,
        child:Column(children:[
          Text('${_chosen.length} selected'),
          SwitchListTile(contentPadding:EdgeInsets.zero,title:const Text('Include future matching PDFs'),
            value:_automatic,onChanged:(v)=>setState(()=>_automatic=v)),
          TextField(onChanged:(v)=>setState(()=>_query=v.trim().toLowerCase()),
            decoration:const InputDecoration(prefixIcon:Icon(Icons.search),hintText:'Find PDF by name')),
          CheckboxListTile(dense:true,contentPadding:EdgeInsets.zero,title:const Text('Show matching PDFs only'),
            value:_matchesOnly,onChanged:(v)=>setState(()=>_matchesOnly=v??true)),
          Row(children:[
            TextButton(onPressed:()=>setState(()=>_chosen.addAll(visible.map((r)=>r['id'] as String))),child:const Text('Select shown')),
            TextButton(onPressed:()=>setState(()=>_chosen.removeAll(visible.map((r)=>r['id'] as String))),child:const Text('Clear shown')),
          ]),
          Expanded(child:visible.isEmpty?const Center(child:Text('No PDFs match.')):ListView.builder(
            itemCount:visible.length,itemBuilder:(_,i){
              final row=visible[i], id=row['id'] as String;
              return CheckboxListTile(value:_chosen.contains(id),
                title:Text(PdfDetailsDialog.fullName(row['name'] as String)),
                subtitle:Text(row['rule_match']==1?'Matches rule':'Outside rule'),
                onChanged:(v)=>setState((){if(v==true){_chosen.add(id);}else{_chosen.remove(id);}}));
            })),
        ])),
      actions:[
        TextButton(onPressed:()=>Navigator.pop(context),child:const Text('Cancel')),
        FilledButton(onPressed:()=>Navigator.pop(context,(ids:_chosen,automatic:_automatic)),child:const Text('Done')),
      ]);
  }
}
