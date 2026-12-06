import 'package:flutter/material.dart';
import '../data/document_profile_repository.dart';
import '../data/document_repository.dart';
import 'document_profile_screen.dart';
import 'profile_document_picker.dart';
import 'pdf_details_dialog.dart';

class DocumentExpiryScreen extends StatefulWidget {
  const DocumentExpiryScreen({super.key});
  @override
  State<DocumentExpiryScreen> createState() => _DocumentExpiryScreenState();
}

class _DocumentExpiryScreenState extends State<DocumentExpiryScreen> {
  final _repository = DocumentProfileRepository();
  List<Map<String, Object?>> _rows = [];
  String _filter = 'all';
  bool _loading = true, _error = false;

  @override
  void initState() { super.initState(); _load(); }

  Future<void> _load() async {
    try {
      final rows = await _repository.expiries();
      if (mounted) setState(() { _rows = rows; _loading = false; _error = false; });
    } catch (_) {
      if (mounted) setState(() { _loading = false; _error = true; });
    }
  }

  Future<void> _add() async {
    final doc = await ProfileDocumentPicker.show(context);
    if (doc != null && mounted) {
      await DocumentProfileScreen.show(context, doc);
      if (mounted) await _load();
    }
  }

  Future<void> _open(String id) async {
    final doc = await DocumentRepository().getById(id);
    if (doc != null && mounted) {
      await DocumentProfileScreen.show(context, doc);
      if (mounted) await _load();
    }
  }

  int? _days(Map<String, Object?> row) {
    final date = DateTime.tryParse(row['expiry_date'] as String? ?? '');
    if (date == null) return null;
    final now = DateTime.now();
    return DateTime.utc(date.year, date.month, date.day)
        .difference(DateTime.utc(now.year, now.month, now.day)).inDays;
  }

  String _status(Map<String, Object?> row) {
    final days = _days(row);
    if (days == null) return 'unknown';
    return days < 0 ? 'expired' : days <= 30 ? 'soon' : 'active';
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('Document Expiry')),
    floatingActionButton: FloatingActionButton.extended(onPressed: _add,
        icon: const Icon(Icons.add), label: const Text('Add document')),
    body: _loading ? const Center(child: CircularProgressIndicator())
      : _error ? Center(child: TextButton(onPressed: _load, child: const Text('Retry')))
      : RefreshIndicator(onRefresh: _load, child: ListView(
        physics: const AlwaysScrollableScrollPhysics(),
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 96),
        children: [
          Wrap(spacing: 8, children: [
            for (final (key, label) in [('all','All'),('expired','Expired'),('soon','Next 30 days'),('active','Active')])
              ChoiceChip(label: Text('$label (${_rows.where((r) => key == 'all' || _status(r) == key).length})'),
                selected: _filter == key, onSelected: (_) => setState(() => _filter = key)),
          ]),
          const SizedBox(height: 12),
          for (final row in _rows.where((r) => _filter == 'all' || _status(r) == _filter))
            Card(child: ListTile(leading: const Icon(Icons.picture_as_pdf_outlined),
                title: Text(PdfDetailsDialog.fullName(row['name'] as String)),
                subtitle: Text('${row['expiry_date']} · ${_days(row) == null ? 'Unknown date' : _days(row)! < 0 ? 'Expired' : _days(row) == 0 ? 'Expires today' : '${_days(row)} days left'}'),
                trailing: const Icon(Icons.chevron_right), onTap: () => _open(row['id'] as String))),
          if (!_rows.any((r) => _filter == 'all' || _status(r) == _filter))
            const Padding(padding: EdgeInsets.all(24), child: Text('No documents in this group')),
        ],
      )),
  );
}
