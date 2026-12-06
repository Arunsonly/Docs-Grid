import 'package:flutter/material.dart';
import '../../../core/storage/storage_location_service.dart';
import '../data/document_repository.dart';
import '../data/document_profile_repository.dart';
import 'pdf_details_dialog.dart';

class DocumentProfileScreen extends StatefulWidget {
  const DocumentProfileScreen({super.key, required this.document});
  final DocumentRecord document;

  static Future<void> show(BuildContext context, DocumentRecord document) =>
      Navigator.of(context).push(MaterialPageRoute<void>(
          builder: (_) => DocumentProfileScreen(document: document)));

  @override
  State<DocumentProfileScreen> createState() => _DocumentProfileScreenState();
}

class _DocumentProfileScreenState extends State<DocumentProfileScreen> {
  final _repository = DocumentProfileRepository();
  String _notes = '';
  DateTime? _expiry;
  bool _loading = true, _busy = false, _error = false;

  @override
  void initState() { super.initState(); _load(); }

  Future<void> _load() async {
    try {
      final profile = await _repository.read(widget.document.id);
      if (mounted) setState(() {
        _notes = profile.notes; _expiry = profile.expiry;
        _loading = false; _error = false;
      });
    } catch (_) {
      if (mounted) setState(() { _loading = false; _error = true; });
    }
  }

  Future<void> _save(Future<void> Function() operation) async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      await operation();
      if (mounted) await _load();
    } catch (_) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Could not save document information.')));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _editNotes() async {
    final result = await Navigator.of(context).push<String>(MaterialPageRoute(
        builder: (_) => _NotesEditor(name: widget.document.name, notes: _notes)));
    if (result != null && mounted) {
      await _save(() => _repository.saveNotes(widget.document.id, result));
    }
  }

  Future<void> _editExpiry() async {
    final now = DateTime.now();
    final initial = _expiry ?? now;
    final first = DateTime(1900);
    final last = DateTime(2200);
    final selected = await showDatePicker(context: context,
        initialDate: initial.isBefore(first) || initial.isAfter(last) ? now : initial,
        firstDate: first, lastDate: last);
    if (selected != null && mounted) {
      await _save(() => _repository.saveExpiry(widget.document.id, selected));
    }
  }

  Future<void> _clearExpiry() async {
    final confirmed = await showDialog<bool>(context: context, builder: (ctx) => AlertDialog(
      title: const Text('Remove expiry date?'),
      content: const Text('The PDF and existing reminders will not be deleted.'),
      actions: [
        TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
        FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Remove')),
      ],
    ));
    if (confirmed == true && mounted) {
      await _save(() => _repository.saveExpiry(widget.document.id, null));
    }
  }

  Future<void> _open() async {
    try {
      final document = await DocumentRepository().getById(widget.document.id);
      if (document == null || document.storagePath.isEmpty) throw StateError('PDF unavailable');
      await StorageLocationService.instance.openPdf(document.storagePath, gridPdf: true);
      await DocumentRepository().markOpened(document);
    } catch (_) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Could not open PDF.')));
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('Document Profile')),
    body: _loading ? const Center(child: CircularProgressIndicator())
      : _error ? Center(child: TextButton(onPressed: _load,
          child: const Text('Could not load profile. Retry')))
      : ListView(padding: const EdgeInsets.all(16), children: [
        Card(child: ListTile(
          leading: const Icon(Icons.picture_as_pdf_outlined, size: 36),
          title: Text(PdfDetailsDialog.fullName(widget.document.name)),
          subtitle: Text(widget.document.categoryName ?? 'Uncategorised'),
          trailing: IconButton(tooltip: 'Open PDF', onPressed: _open,
            icon: const Icon(Icons.open_in_new)),
        )),
        if (_busy) const LinearProgressIndicator(),
        Card(child: ListTile(
          leading: const Icon(Icons.calendar_today_outlined),
          title: const Text('Expiry Date'),
          subtitle: Text(_expiry == null ? 'Set document expiry'
              : MaterialLocalizations.of(context).formatMediumDate(_expiry!)),
          onTap: _busy ? null : _editExpiry,
          trailing: _expiry == null ? const Icon(Icons.chevron_right)
              : IconButton(tooltip: 'Remove expiry date', onPressed: _busy ? null : _clearExpiry,
                  icon: const Icon(Icons.clear)),
        )),
        Card(child: ListTile(
          leading: const Icon(Icons.edit_note),
          title: const Text('Personal Notes'),
          subtitle: Text(_notes.trim().isEmpty ? 'Add your own information' : _notes,
            maxLines: 3, overflow: TextOverflow.ellipsis),
          trailing: const Icon(Icons.chevron_right),
          onTap: _busy ? null : _editNotes,
        )),
      ]),
  );
}

class _NotesEditor extends StatefulWidget {
  const _NotesEditor({required this.name, required this.notes});
  final String name, notes;

  @override
  State<_NotesEditor> createState() => _NotesEditorState();
}

class _NotesEditorState extends State<_NotesEditor> {
  late final TextEditingController _controller = TextEditingController(text: widget.notes);

  @override
  void dispose() { _controller.dispose(); super.dispose(); }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('Personal Notes')),
    body: ListView(padding: const EdgeInsets.all(16), children: [
      Text(PdfDetailsDialog.fullName(widget.name), style: Theme.of(context).textTheme.titleMedium),
      const SizedBox(height: 16),
      TextField(controller: _controller, maxLength: 20000, minLines: 6, maxLines: 15,
        decoration: const InputDecoration(border: OutlineInputBorder(),
          hintText: 'Write your personal notes…')),
      const SizedBox(height: 12),
      FilledButton(onPressed: () => Navigator.pop(context, _controller.text),
          child: const Text('Save notes')),
      const SizedBox(height: 8),
      const Text('Notes are stored separately and are not included when sharing the PDF.'),
    ]),
  );
}
