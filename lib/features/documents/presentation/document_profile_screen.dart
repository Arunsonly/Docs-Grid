import 'package:flutter/material.dart';
import '../../../core/storage/storage_location_service.dart';
import '../data/document_repository.dart';
import '../data/document_profile_repository.dart';
import 'pdf_details_dialog.dart';
import 'profile_document_picker.dart';
import '../../reminders/data/reminder_repository.dart';

class DocumentProfileScreen extends StatefulWidget {
  const DocumentProfileScreen({super.key, required this.document, this.repository});
  final DocumentRecord document;
  final DocumentProfileRepository? repository;

  static Future<void> show(BuildContext context, DocumentRecord document) =>
      Navigator.of(context).push(MaterialPageRoute<void>(
          builder: (_) => DocumentProfileScreen(document: document)));

  @override
  State<DocumentProfileScreen> createState() => _DocumentProfileScreenState();
}

class _DocumentProfileScreenState extends State<DocumentProfileScreen> {
  late final _repository = widget.repository ?? DocumentProfileRepository();
  String _notes = '';
  DateTime? _expiry;
  List<String> _linkIds = [], _versionIds = [];
  List<({String id, String name})> _links = [], _versions = [];
  bool _loading = true, _busy = false, _error = false;

  @override
  void initState() { super.initState(); _load(); }

  Future<void> _load() async {
    try {
      final profile = await _repository.read(widget.document.id);
      final links = await _repository.references(profile.links);
      final versions = await _repository.references(profile.versions);
      if (mounted) setState(() {
        _linkIds = profile.links; _versionIds = profile.versions;
        _links = links; _versions = versions;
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

  Future<void> _expiryReminder() async {
    final expiry = _expiry;
    if (expiry == null || _busy) return;
    final lead = await showDialog<int>(context: context, builder: (ctx) => SimpleDialog(
      title: const Text('Remind before expiry'),
      children: [
        for (final days in [0, 7, 15, 30])
          SimpleDialogOption(onPressed: () => Navigator.pop(ctx, days),
            child: Text(days == 0 ? 'On expiry date' : '$days days before')),
      ],
    ));
    if (lead == null || !mounted) return;
    final when = DocumentProfileRepository.reminderDate(expiry, lead, DateTime.now());
    if (when == null) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
          content: Text('That reminder date is already past. Choose a later date.')));
      return;
    }
    await _save(() async {
      final title = 'Expiry: ${widget.document.name}';
      final reminders = ReminderRepository();
      final existing = await reminders.list();
      if (existing.any((r) => r.documentId == widget.document.id && r.title == title)) {
        throw StateError('An expiry reminder already exists; edit it under Reminder.');
      }
      await reminders.create(title: title, remindAt: when,
          documentId: widget.document.id, requestPermission: true);
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Expiry reminder saved for 9:00 AM.')));
    });
  }

  Future<void> _addLink() async {
    final selected = await ProfileDocumentPicker.show(context,
        excluded: {widget.document.id, ..._linkIds});
    if (selected != null && mounted) {
      await _save(() => _repository.setLink(widget.document.id, selected.id, linked: true));
    }
  }

  Future<void> _addVersion() async {
    final selected = await ProfileDocumentPicker.show(context,
        excluded: {widget.document.id, ..._versionIds});
    if (selected == null || !mounted) return;
    final newer = await showDialog<bool>(context: context, builder: (ctx) => SimpleDialog(
      title: const Text('Where does this version belong?'),
      children: [
        SimpleDialogOption(onPressed: () => Navigator.pop(ctx, true),
          child: const Text('New current version')),
        SimpleDialogOption(onPressed: () => Navigator.pop(ctx, false),
          child: const Text('Oldest previous version')),
      ],
    ));
    if (newer != null && mounted) {
      await _save(() => _repository.addVersion(widget.document.id, selected.id, newer: newer));
    }
  }

  Future<void> _visit(String id) async {
    final document = await DocumentRepository().getById(id);
    if (!mounted) return;
    if (document == null) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('PDF unavailable')));
      return;
    }
    await DocumentProfileScreen.show(context, document);
    if (mounted) await _load();
  }

  Future<void> _unlink(String id, {required bool version}) async {
    final confirmed = await showDialog<bool>(context: context, builder: (ctx) => AlertDialog(
      title: const Text('Remove relationship?'),
      content: const Text('This does not delete any PDF.'),
      actions: [
        TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
        FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Remove')),
      ],
    ));
    if (confirmed == true && mounted) {
      await _save(() => version ? _repository.removeVersion(widget.document.id, id)
          : _repository.setLink(widget.document.id, id, linked: false));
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
        if (_expiry != null)
          TextButton.icon(onPressed: _busy ? null : _expiryReminder,
              icon: const Icon(Icons.notifications_outlined),
              label: const Text('Set expiry reminder')),
        Card(child: Column(children: [
          ListTile(leading: const Icon(Icons.link),
              title: const Text('Linked Documents'),
              subtitle: Text('${_links.length} available PDFs'),
              trailing: IconButton(tooltip: 'Link document',
                  onPressed: _busy ? null : _addLink, icon: const Icon(Icons.add_circle_outline))),
          for (final item in _links)
            ListTile(title: Text(PdfDetailsDialog.fullName(item.name)),
                onTap: () => _visit(item.id),
                trailing: IconButton(tooltip: 'Remove link', onPressed: _busy ? null : () => _unlink(item.id, version: false),
                    icon: const Icon(Icons.link_off))),
          for (final id in _linkIds.where((id) => !_links.any((item) => item.id == id)))
            ListTile(title: const Text('Unavailable linked PDF'),
                trailing: IconButton(tooltip: 'Remove unavailable link',
                    onPressed: _busy ? null : () => _unlink(id, version: false), icon: const Icon(Icons.link_off))),
        ])),
        Card(child: Column(children: [
          ListTile(leading: const Icon(Icons.history),
              title: const Text('Version History'),
              subtitle: const Text('Newest to oldest'),
              trailing: IconButton(tooltip: 'Link another version',
                  onPressed: _busy ? null : _addVersion, icon: const Icon(Icons.add_circle_outline))),
          for (final id in _versionIds)
            ListTile(
                leading: Icon(id == _versionIds.first ? Icons.check_circle_outline : Icons.picture_as_pdf_outlined),
                title: Text(_versions.any((item) => item.id == id)
                  ? PdfDetailsDialog.fullName(_versions.firstWhere((item) => item.id == id).name)
                  : 'Unavailable version'),
                subtitle: Text(id == _versionIds.first ? 'Current version' : 'Previous version'),
                onTap: id == widget.document.id || !_versions.any((item) => item.id == id) ? null : () => _visit(id),
                trailing: IconButton(tooltip: 'Remove version link',
                    onPressed: _busy ? null : () => _unlink(id, version: true),
                    icon: const Icon(Icons.link_off))),
        ])),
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
