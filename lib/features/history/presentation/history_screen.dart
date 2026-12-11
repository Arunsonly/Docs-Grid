import 'package:flutter/material.dart';
import 'dart:async';
import '../../../core/diagnostics/diagnostic_log_store.dart';
import '../../../core/diagnostics/user_guidance.dart';

import '../data/history_repository.dart';

class HistoryScreen extends StatefulWidget {
  const HistoryScreen({super.key});

  @override
  State<HistoryScreen> createState() => _HistoryScreenState();
}

class _HistoryScreenState extends State<HistoryScreen> {
  final _repository = HistoryRepository();
  late Future<List<ActivityRecord>> _future;

  @override
  void initState() {
    super.initState();
    _future = _repository.list();
  }

  Future<void> _refresh() async {
    final future = _repository.list();
    if (!mounted) return;
    setState(() { _future = future; });
    await future;
  }

  Future<void> _clear() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Clear activity history?'),
        content: const Text('This removes activity records only. Your PDFs will not be deleted.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(dialogContext, false), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(dialogContext, true), child: const Text('Clear history')),
        ],
      ),
    );
    if (confirmed != true) return;
    try {
      await _repository.clear();
      if (!mounted) return;
      await _refresh();
    } catch (error) {
      unawaited(DiagnosticLogStore.instance.recordError('Clear activity', error));
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(UserGuidance.failure('Could not clear activity.', error))),
        );
      }
    }
  }

  String _label(ActivityRecord record) {
    switch (record.action) {
      case 'imported': return 'PDF imported';
      case 'opened': return 'PDF opened';
      case 'favorited': return 'Added to Saved';
      case 'unfavorited': return 'Removed from Saved';
      case 'restored': return 'Restored from Recycle Bin';
      case 'moved_to_recycle_bin': return 'Moved to Recycle Bin';
      case 'renamed': return 'PDF renamed';
      case 'permanently_deleted': return 'PDF permanently deleted';
      case 'category_created': return 'Category created';
      case 'category_renamed': return 'Category renamed';
      case 'category_deleted': return 'Category deleted';
      case 'category_changed': return 'PDF category changed';
      case 'tag_created': return 'Tag created';
      case 'tag_renamed': return 'Tag renamed';
      case 'tag_deleted': return 'Tag deleted';
      case 'tags_changed': return 'PDF tags changed';
      case 'storage_migrated': return 'PDF storage location changed';
      case 'restored_to_phone': return 'Restored to Phone';
      case 'folder_tree_restored': return 'Folder restored';
      case 'folder_trash_pdf_permanently_deleted': return 'PDF permanently deleted';
      case 'folder_tree_permanently_deleted': return 'Folder permanently deleted';
      case 'relinked': return 'PDF reconnected';
      case 'relinked_after_reinstall': return 'PDF reconnected after reinstall';
      case 'recovered_after_reinstall': return 'PDF recovered after reinstall';
      case 'reminder_created': return 'Reminder created';
      case 'reminder_updated': return 'Reminder updated';
      case 'reminder_snoozed': return 'Reminder snoozed';
      case 'reminder_enabled': return 'Reminder enabled';
      case 'reminder_disabled': return 'Reminder disabled';
      case 'reminder_deleted': return 'Reminder deleted';
      case 'reminder_completed': return 'Reminder completed';
      case 'full_backup_created': return 'Full backup created';
      case 'database_backup_created': return 'Database backup created';
      case 'backup_restored': return 'Backup restored';
      case 'metadata_snapshot_restored': return 'Saved library information restored';
      case 'backup_deleted': return 'Backup deleted';
      default: return record.action.replaceAll('_', ' ');
    }
  }

  IconData _icon(String action) {
    if (VisibleActivity.reminders.contains(action)) return Icons.notifications_outlined;
    if (VisibleActivity.deleted.contains(action)) return Icons.delete_outline;
    if (VisibleActivity.recovery.contains(action)) return Icons.restore;
    switch (action) {
      case 'imported': return Icons.file_download_outlined;
      case 'opened': return Icons.picture_as_pdf_outlined;
      case 'favorited': return Icons.star_outline;
      case 'unfavorited': return Icons.star_border;
      case 'restored': return Icons.restore;
      case 'moved_to_recycle_bin':
      case 'permanently_deleted': return Icons.delete_outline;
      case 'renamed': return Icons.drive_file_rename_outline;
      case 'category_created':
      case 'category_renamed':
      case 'category_deleted':
      case 'category_changed':
      case 'tag_created':
      case 'tag_renamed':
      case 'tag_deleted':
      case 'tags_changed': return Icons.label_outline;
      case 'storage_migrated': return Icons.drive_file_move_outline;
      default: return Icons.history;
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('Activity history'),
        actions: [
          IconButton(
            tooltip: 'Clear history',
            onPressed: _clear,
            icon: const Icon(Icons.delete_sweep_outlined),
          ),
        ],
      ),
      body: FutureBuilder<List<ActivityRecord>>(
        future: _future,
        builder: (context, snapshot) {
          if (snapshot.connectionState == ConnectionState.waiting) {
            return const Center(child: CircularProgressIndicator());
          }
          if (snapshot.hasError) {
            return Center(child: TextButton(onPressed: _refresh, child: const Text('Could not load activity. Try again.')));
          }
          final records = snapshot.data ?? [];
          if (records.isEmpty) {
            return const Center(
              child: Padding(
                padding: EdgeInsets.all(28),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(Icons.history, size: 54),
                    SizedBox(height: 12),
                    Text('No activity yet', style: TextStyle(fontSize: 18, fontWeight: FontWeight.w600)),
                    SizedBox(height: 6),
                    Text('Deleted items, reminder changes, and storage or recovery activity will appear here.', textAlign: TextAlign.center),
                  ],
                ),
              ),
            );
          }
          return RefreshIndicator(
            onRefresh: _refresh,
            child: ListView.separated(
              padding: const EdgeInsets.fromLTRB(12, 8, 12, 24),
              itemCount: records.length,
              separatorBuilder: (_, _) => const Divider(height: 1, indent: 64),
              itemBuilder: (context, index) {
                final record = records[index];
                final time = record.createdAt;
                final dateLabel = '${time.day.toString().padLeft(2, '0')}/${time.month.toString().padLeft(2, '0')}/${time.year} · ${time.hour.toString().padLeft(2, '0')}:${time.minute.toString().padLeft(2, '0')}';
                return ListTile(
                  leading: CircleAvatar(child: Icon(_icon(record.action))),
                  title: Text(_label(record)),
                  subtitle: Text([
                    record.documentName ??
                        (record.details['name'] is String ? record.details['name'] as String : 'Document'),
                    dateLabel,
                  ].join('\n')),
                  isThreeLine: true,
                );
              },
            ),
          );
        },
      ),
    );
  }
}
