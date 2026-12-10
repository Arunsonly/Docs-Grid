import 'package:flutter/material.dart';
import '../../../core/storage/storage_location_service.dart';
import '../data/document_repository.dart';
import '../data/document_profile_repository.dart';
import 'pdf_details_dialog.dart';
import 'profile_document_picker.dart';
import '../../reminders/data/reminder_repository.dart';
import '../../reminders/presentation/reminders_screen.dart';

class DocumentProfileScreen extends StatefulWidget {
  const DocumentProfileScreen({super.key, required this.document, this.repository,
    this.reminderRepository});
  final DocumentRecord document;
  final DocumentProfileRepository? repository;
  final ReminderRepository? reminderRepository;

  static Future<void> show(BuildContext context, DocumentRecord document) =>
      Navigator.of(context).push(MaterialPageRoute<void>(
          builder: (_) => DocumentProfileScreen(document: document)));

  @override
  State<DocumentProfileScreen> createState() => _DocumentProfileScreenState();
}

class _DocumentProfileScreenState extends State<DocumentProfileScreen> {
  late final _repository = widget.repository ?? DocumentProfileRepository();
  late final _reminders = widget.reminderRepository ?? ReminderRepository();
  ReminderRecord? _savedReminder;
  bool _reminderStatusKnown = false;
  int _loadGeneration = 0;
  String get _reminderTitle => 'Expiry: ${widget.document.name}';
  String _notes = '';
  DateTime? _expiry;
  List<String> _linkIds = [], _versionIds = [];
  List<({String id, String name})> _links = [], _versions = [];
  bool _loading = true, _busy = false, _error = false;

  @override
  void initState() { super.initState(); _load(); }

  Future<void> _load() async {
    final generation = ++_loadGeneration;
    try {
      final profile = await _repository.read(widget.document.id);
      final links = await _repository.references(profile.links);
      final versions = await _repository.references(profile.versions);
      if (!mounted || generation != _loadGeneration) return;
      setState(() {
        _linkIds = profile.links; _versionIds = profile.versions;
        _links = links; _versions = versions;
        _notes = profile.notes; _expiry = profile.expiry;
        _loading = false; _error = false;
        _savedReminder = null; _reminderStatusKnown = false;
      });
      // Reminder availability must not delay the primary document controls.
      // The generation guard prevents late queries updating a newer profile.
      _loadReminderStatus(generation);
    } catch (_) {
      if (mounted && generation == _loadGeneration) {
        setState(() { _loading = false; _error = true; });
      }
    }
  }

  Future<void> _loadReminderStatus(int generation) async {
    try {
      final reminder = await _reminders.findExpiryReminder(widget.document.id, _reminderTitle);
      if (mounted && generation == _loadGeneration) {
        setState(() { _savedReminder = reminder; _reminderStatusKnown = true; });
      }
    } catch (_) {
      // Keep the document usable and do not claim a reminder is absent.
    }
  }

  Future<void> _save(Future<void> Function() operation) async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      await operation();
      if (mounted) await _load();
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Could not save document information.')));
      }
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
      final title = _reminderTitle;
      final existing = await _reminders.findExpiryReminder(widget.document.id, title);
      if (existing != null) {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('An expiry reminder already exists. Open Reminders to edit it.')));
        }
        return;
      }
      await _reminders.create(title: title, remindAt: when,
          documentId: widget.document.id, requestPermission: true);
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Expiry reminder saved for 9:00 AM.')));
      }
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
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Could not open PDF.')));
      }
    }
  }

  Future<void> _manageReminders() async {
    await Navigator.of(context).push(MaterialPageRoute<void>(
      builder: (_) => const RemindersScreen(),
    ));
    if (mounted) await _load();
  }

  // Tinted panels are theme-aware; no thumbnails, extra filesystem reads or
  // animations are introduced by this presentation.
  Color _ink(Color light, Color dark) =>
      Theme.of(context).brightness == Brightness.dark ? dark : light;

  Widget _surface({required Widget child, Color? color, EdgeInsets? padding}) {
    final scheme = Theme.of(context).colorScheme;
    return Material(
      color: color ?? scheme.surface,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(18),
        side: BorderSide(color: scheme.outlineVariant.withOpacity(0.65)),
      ),
      clipBehavior: Clip.antiAlias,
      child: Padding(padding: padding ?? const EdgeInsets.all(14), child: child),
    );
  }

  Widget _hero() {
    final dark = Theme.of(context).brightness == Brightness.dark;
    final background = dark ? const Color(0xFF203B60) : const Color(0xFF243D64);
    return Material(
      key: const ValueKey('profile-document-hero'),
      color: background,
      borderRadius: BorderRadius.circular(20),
      clipBehavior: Clip.antiAlias,
      child: Padding(
        padding: const EdgeInsets.all(18),
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Container(
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(color: Colors.white.withOpacity(0.13),
              borderRadius: BorderRadius.circular(14)),
            child: const Icon(Icons.picture_as_pdf_outlined, color: Color(0xFFD9E8FF), size: 32),
          ),
          const SizedBox(width: 12),
          Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(PdfDetailsDialog.fullName(widget.document.name),
              style: const TextStyle(color: Colors.white, fontSize: 18,
                fontWeight: FontWeight.w700, height: 1.25)),
            const SizedBox(height: 6),
            Text(widget.document.categoryName ?? 'Uncategorised',
              style: const TextStyle(color: Color(0xFFD3E0F2), fontSize: 13)),
          ])),
        ]),
        const SizedBox(height: 14),
        FilledButton.tonalIcon(
          style: FilledButton.styleFrom(
            backgroundColor: Colors.white.withOpacity(0.14),
            foregroundColor: Colors.white,
            disabledForegroundColor: Colors.white54,
          ),
          onPressed: _busy ? null : _open,
          icon: const Icon(Icons.open_in_new, size: 19),
          label: const Text('Open document'),
        ),
      ])),
    );
  }

  Widget _expiryCard() {
    final expiry = _expiry;
    final days = expiry == null ? null : DocumentProfileRepository.daysUntil(
        DocumentProfileRepository.dateKey(expiry), DateTime.now());
    final expired = days != null && days < 0;
    final future = days != null && days > 30;
    final color = expired
      ? _ink(const Color(0xFFA42C32), const Color(0xFFFFB4AB))
      : future
        ? _ink(const Color(0xFF236C4A), const Color(0xFF9BE1B6))
        : _ink(const Color(0xFF80520F), const Color(0xFFFFD28A));
    final background = expired
      ? _ink(const Color(0xFFFDEBEC), const Color(0xFF43262C))
      : future
        ? _ink(const Color(0xFFEAF5EE), const Color(0xFF203A30))
        : _ink(const Color(0xFFFFF0DB), const Color(0xFF3B3020));
    final status = days == null ? 'No date set'
      : days < 0 ? 'Expired ${-days} ${days == -1 ? 'day' : 'days'} ago'
      : days == 0 ? 'Expires today'
      : '$days ${days == 1 ? 'day' : 'days'} left';
    return _surface(color: background, child: Column(
      crossAxisAlignment: CrossAxisAlignment.start, children: [
        Icon(Icons.calendar_today_outlined, color: color, size: 23),
        const SizedBox(height: 8),
        Text('Expiry date', style: TextStyle(color: color, fontWeight: FontWeight.w600)),
        const SizedBox(height: 4),
        Text(expiry == null ? 'Not set' : MaterialLocalizations.of(context).formatShortDate(expiry),
          style: TextStyle(color: color, fontWeight: FontWeight.w800, fontSize: 18)),
        const SizedBox(height: 4),
        Text(status, style: TextStyle(color: color, fontSize: 12)),
        const SizedBox(height: 6),
        Wrap(spacing: 2, runSpacing: 0, crossAxisAlignment: WrapCrossAlignment.center, children: [
          IconButton(tooltip: expiry == null ? 'Set expiry date' : 'Edit expiry date',
            onPressed: _busy ? null : _editExpiry,
            icon: Icon(expiry == null ? Icons.add_circle_outline : Icons.edit_outlined, color: color)),
          if (expiry != null) IconButton(tooltip: 'Remove expiry date',
            onPressed: _busy ? null : _clearExpiry, icon: Icon(Icons.clear, color: color)),
        ]),
      ],
    ));
  }

  Widget _reminderCard() {
    final reminder = _savedReminder;
    final color = _ink(const Color(0xFF2D5598), const Color(0xFFBDD4FF));
    final background = _ink(const Color(0xFFE8F0FF), const Color(0xFF233550));
    final scheduledDate = reminder?.snoozedUntil ?? reminder?.remindAt;
    final status = !_reminderStatusKnown ? 'Status unavailable'
      : reminder == null ? 'Not set'
      : reminder.status == 'completed' ? 'Completed'
      : reminder.status == 'cancelled' ? 'Cancelled'
      : !reminder.enabled ? 'Turned off'
      : scheduledDate != null && !scheduledDate.isAfter(DateTime.now())
        ? 'Date passed' : 'Saved';
    return _surface(color: background, child: Column(
      crossAxisAlignment: CrossAxisAlignment.start, children: [
        Icon(Icons.notifications_outlined, color: color, size: 24),
        const SizedBox(height: 8),
        Text('Reminder', style: TextStyle(color: color, fontWeight: FontWeight.w600)),
        const SizedBox(height: 4),
        Text(status, style: TextStyle(color: color, fontSize: 18, fontWeight: FontWeight.w800)),
        const SizedBox(height: 4),
        Text(scheduledDate == null
          ? (_expiry == null ? 'Set an expiry date first' : 'Get an expiry alert')
          : MaterialLocalizations.of(context).formatShortDate(scheduledDate),
          style: TextStyle(color: color, fontSize: 12)),
        const SizedBox(height: 6),
        TextButton(
          style: TextButton.styleFrom(foregroundColor: color, padding: EdgeInsets.zero,
            alignment: Alignment.centerLeft),
          onPressed: _busy ? null : reminder != null ? _manageReminders
            : _expiry != null ? _expiryReminder : null,
          child: Text(reminder != null ? 'View reminders' : '+ Set reminder'),
        ),
      ],
    ));
  }

  Widget _timingCards() => LayoutBuilder(builder: (context, constraints) {
    // Large accessibility text and narrow devices use a vertical layout.
    if (constraints.maxWidth < 310 || MediaQuery.textScalerOf(context).scale(1) > 1.25) {
      return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        _expiryCard(), const SizedBox(height: 10), _reminderCard(),
      ]);
    }
    return IntrinsicHeight(child: Row(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      Expanded(child: _expiryCard()), const SizedBox(width: 10),
      Expanded(child: _reminderCard()),
    ]));
  });

  Widget _heading(String title, IconData icon, Color color, String action,
      String tooltip, VoidCallback onPressed) => Row(children: [
    Icon(icon, color: color, size: 22),
    const SizedBox(width: 8),
    Expanded(child: Text(title, style: Theme.of(context).textTheme.titleMedium?.copyWith(
      fontWeight: FontWeight.w700))),
    Tooltip(message: tooltip, child: TextButton(
      onPressed: _busy ? null : onPressed,
      child: Text(action, style: TextStyle(color: _busy
        ? Theme.of(context).disabledColor : color)),
    )),
  ]);

  Widget _linkedDocuments() {
    final scheme = Theme.of(context).colorScheme;
    final color = _ink(const Color(0xFF345EA6), const Color(0xFFB4CEFF));
    final count = _links.length;
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      _heading('Linked Documents', Icons.link, color, '+ Add', 'Link document', _addLink),
      Padding(padding: const EdgeInsets.only(left: 30, bottom: 8),
        child: Text('$count linked ${count == 1 ? 'PDF' : 'PDFs'} available',
          style: Theme.of(context).textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant))),
      _surface(padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
        child: Column(children: [
          if (_linkIds.isEmpty)
            const Padding(padding: EdgeInsets.all(12), child: Text('No linked PDFs yet')),
          for (final item in _links)
            ListTile(contentPadding: const EdgeInsets.symmetric(horizontal: 4),
              leading: Icon(Icons.picture_as_pdf_outlined,
                color: _ink(const Color(0xFFC64B4B), const Color(0xFFFFB4AB))),
              title: Text(PdfDetailsDialog.fullName(item.name)),
              onTap: () => _visit(item.id),
              trailing: IconButton(tooltip: 'Remove link', onPressed: _busy ? null
                : () => _unlink(item.id, version: false), icon: const Icon(Icons.link_off))),
          for (final id in _linkIds.where((id) => !_links.any((item) => item.id == id)))
            ListTile(contentPadding: const EdgeInsets.symmetric(horizontal: 4),
              leading: Icon(Icons.warning_amber_outlined, color: scheme.onSurfaceVariant),
              title: const Text('Unavailable linked PDF'),
              trailing: IconButton(tooltip: 'Remove unavailable link',
                onPressed: _busy ? null : () => _unlink(id, version: false),
                icon: const Icon(Icons.link_off))),
        ])),
    ]);
  }

  Widget _versionHistory() {
    final scheme = Theme.of(context).colorScheme;
    final color = _ink(const Color(0xFF7850AC), const Color(0xFFD8B9FF));
    final currentColor = _ink(const Color(0xFF21754D), const Color(0xFF9CE0B9));
    final names = {for (final item in _versions) item.id: item.name};
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      _heading('Version History', Icons.history, color, '+ Add', 'Link another version', _addVersion),
      _surface(padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
        child: Column(children: [
          if (_versionIds.isEmpty)
            const Padding(padding: EdgeInsets.all(12), child: Text('No version history yet')),
          for (var i = 0; i < _versionIds.length; i++) ...[
            if (i != 0) const Divider(height: 1, indent: 38),
            ListTile(contentPadding: const EdgeInsets.symmetric(horizontal: 4, vertical: 3),
              leading: Icon(i == 0 ? Icons.check_circle_outline : Icons.history,
                color: i == 0 ? currentColor : scheme.onSurfaceVariant),
              title: Text(names.containsKey(_versionIds[i])
                ? PdfDetailsDialog.fullName(names[_versionIds[i]]!) : 'Unavailable version'),
              subtitle: Text(i == 0 ? 'Current version' : 'Previous version',
                style: TextStyle(color: i == 0 ? currentColor : scheme.onSurfaceVariant,
                  fontWeight: FontWeight.w600)),
              onTap: _versionIds[i] == widget.document.id || !names.containsKey(_versionIds[i])
                ? null : () => _visit(_versionIds[i]),
              trailing: IconButton(tooltip: 'Remove version link', onPressed: _busy ? null
                : () => _unlink(_versionIds[i], version: true), icon: const Icon(Icons.link_off))),
          ],
        ])),
    ]);
  }

  Widget _notesCard() {
    final color = _ink(const Color(0xFF755B14), const Color(0xFFFFD989));
    return _surface(color: _ink(const Color(0xFFFFF9E9), const Color(0xFF393225)),
      padding: EdgeInsets.zero,
      child: ListTile(
        contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 4),
        leading: Icon(Icons.edit_note, color: color),
        title: Text('Personal Notes', style: TextStyle(color: color, fontWeight: FontWeight.w700)),
        subtitle: Padding(padding: const EdgeInsets.only(top: 4),
          child: Text(_notes.trim().isEmpty ? 'Add your own information' : _notes,
            maxLines: 3, overflow: TextOverflow.ellipsis)),
        trailing: Icon(Icons.edit_outlined, color: color),
        onTap: _busy ? null : _editNotes,
      ));
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    backgroundColor: _ink(const Color(0xFFF5F6F9), Theme.of(context).colorScheme.surface),
    appBar: AppBar(title: const Text('Document Profile')),
    body: _loading ? const Center(child: CircularProgressIndicator())
      : _error ? Center(child: TextButton(onPressed: _load,
          child: const Text('Could not load profile. Retry')))
      : ListView(padding: const EdgeInsets.all(16), children: [
        _hero(),
        if (_busy) const LinearProgressIndicator(),
        const SizedBox(height: 12),
        KeyedSubtree(key: const ValueKey('tour-profile-timing'), child: _timingCards()),
        const SizedBox(height: 14),
        KeyedSubtree(key: const ValueKey('tour-profile-links'), child: _linkedDocuments()),
        const SizedBox(height: 14),
        KeyedSubtree(key: const ValueKey('tour-profile-versions'), child: _versionHistory()),
        const SizedBox(height: 16),
        KeyedSubtree(key: const ValueKey('tour-profile-notes'), child: _notesCard()),
        const SizedBox(height: 12),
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
