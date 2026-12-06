import 'dart:async';
import 'package:flutter/material.dart';
import '../data/document_repository.dart';
import 'pdf_details_dialog.dart';

/// Bounded library search; does not scan Phone storage or load PDF bytes.
class ProfileDocumentPicker extends StatefulWidget {
  const ProfileDocumentPicker({super.key, this.excluded = const {}});
  final Set<String> excluded;

  static Future<DocumentRecord?> show(BuildContext context,
      {Set<String> excluded = const {}}) =>
    Navigator.of(context).push(MaterialPageRoute<DocumentRecord>(
      builder: (_) => ProfileDocumentPicker(excluded: excluded)));

  @override
  State<ProfileDocumentPicker> createState() => _ProfileDocumentPickerState();
}

class _ProfileDocumentPickerState extends State<ProfileDocumentPicker> {
  final _repository = DocumentRepository();
  final _search = TextEditingController();
  final _items = <DocumentRecord>[];
  DocumentPageCursor? _cursor;
  Timer? _debounce;
  bool _more = true, _loading = false, _error = false;
  int _generation = 0;

  @override
  void initState() { super.initState(); _load(reset: true); }

  @override
  void dispose() { _debounce?.cancel(); _search.dispose(); super.dispose(); }

  Future<void> _load({bool reset = false}) async {
    if (!reset && (_loading || !_more)) return;
    if (reset) { _generation++; _cursor = null; _items.clear(); _more = true; }
    final generation = _generation;
    setState(() { _loading = true; _error = false; });
    try {
      final page = await _repository.listPage(query: _search.text,
          cursor: _cursor, pageSize: 60);
      if (!mounted || generation != _generation) return;
      setState(() {
        _items.addAll(page.items.where((doc) => !widget.excluded.contains(doc.id)));
        _cursor = page.nextCursor;
        _more = page.hasMore;
        _loading = false;
      });
    } catch (_) {
      if (mounted && generation == _generation) {
        setState(() { _loading = false; _error = true; });
      }
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('Select Grid PDF')),
    body: Column(children: [
      Padding(padding: const EdgeInsets.all(12), child: TextField(controller: _search,
        decoration: const InputDecoration(prefixIcon: Icon(Icons.search),
            hintText: 'Search PDF names', border: OutlineInputBorder()),
        onChanged: (_) {
          _debounce?.cancel();
          _generation++;
          setState(() { _items.clear(); _loading = true; });
          _debounce = Timer(const Duration(milliseconds: 250), () => _load(reset: true));
        })),
      if (_loading) const LinearProgressIndicator(),
      Expanded(child: ListView(children: [
        for (final doc in _items)
          ListTile(leading: const Icon(Icons.picture_as_pdf_outlined),
            title: Text(PdfDetailsDialog.fullName(doc.name)),
            subtitle: Text(doc.categoryName ?? 'Uncategorised'),
            onTap: () => Navigator.pop(context, doc)),
        if (_error) TextButton(onPressed: () => _load(), child: const Text('Retry')),
        if (!_error && _more && !_loading) TextButton(onPressed: () => _load(),
            child: const Text('Load more')),
        if (!_more && _items.isEmpty && !_loading)
          const Padding(padding: EdgeInsets.all(24), child: Text('No matching Grid PDFs')),
      ])),
    ]),
  );
}
