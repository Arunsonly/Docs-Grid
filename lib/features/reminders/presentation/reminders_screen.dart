import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import '../data/reminder_repository.dart';
import '../data/reminder_notifications.dart';

class RemindersScreen extends StatefulWidget {
  const RemindersScreen({super.key, @visibleForTesting this.platformForTesting});
  final TargetPlatform? platformForTesting;
  @override
  State<RemindersScreen> createState() => _RemindersScreenState();
}

class _RemindersScreenState extends State<RemindersScreen> with WidgetsBindingObserver {
  final _repository = ReminderRepository();
  late Future<List<ReminderRecord>> _future;
  bool? _notificationsEnabled;
  bool? _soundEnabled;
  bool _preciseEnabled = false;
  bool get _android => widget.platformForTesting == null
      ? Platform.isAndroid : widget.platformForTesting == TargetPlatform.android;
  bool _changingPrecision = false;
  Set<int>? _pendingAlertIds;
  int _notificationCheckGeneration = 0;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _future = _repository.list();
    unawaited(_refreshNotificationPermission());
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      unawaited(_refreshNotificationPermission());
    }
  }

  Future<void> _refreshNotificationPermission() async {
    final generation = ++_notificationCheckGeneration;
    try {
      final enabled = await ReminderNotifications.instance.areNotificationsEnabled();
      final sound = await ReminderNotifications.instance.isReminderSoundEnabled();
      var precise = false;
      if (_android) {
        try { precise = await ReminderNotifications.instance.preciseRemindersEnabled(); } catch (_) {}
      }
      if (mounted && generation == _notificationCheckGeneration) {
        setState(() { _notificationsEnabled = enabled; _soundEnabled = sound; _preciseEnabled = precise; });
      }
    } catch (_) {
      if (mounted && generation == _notificationCheckGeneration) {
        setState(() => _notificationsEnabled = false);
      }
    }
    Set<int>? pending;
    try {
      pending = await ReminderNotifications.instance.pendingAlertIds();
    } catch (_) {
      // An inaccessible OS queue is unknown, not proof of a missing alert.
    }
    if (mounted && generation == _notificationCheckGeneration) {
      setState(() => _pendingAlertIds = pending);
    }
  }

  bool _missingAlert(ReminderRecord item) {
    final pending = _pendingAlertIds;
    if (pending == null || _notificationsEnabled != true) return false;
    return ReminderNotifications.missingFutureAlert(
      id: item.id, enabled: item.enabled, status: item.status,
      at: item.remindAt, now: DateTime.now(), pendingIds: pending,
      recurrence: item.recurrenceRule, snoozedUntil: item.snoozedUntil,
    );
  }

  Future<void> _changePrecision() async {
    if (_changingPrecision) return;
    setState(() => _changingPrecision = true);
    try {
      if (_preciseEnabled) {
        await ReminderNotifications.instance.disablePreciseReminders();
      } else if (!await ReminderNotifications.instance.enablePreciseReminders()) {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
          content: Text('Precise alarms were not enabled. Standard reminders remain available.')));
        }
        return;
      }
      await _repository.rescheduleEnabled();
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
        content: Text('Could not change reminder timing. Your reminders remain saved.')));
      }
    } finally {
      if (mounted) {
        await _refreshNotificationPermission();
        if (mounted) setState(() => _changingPrecision = false);
      }
    }
  }

  Future<void> _retryAlerts() async {
    try {
      await _repository.rescheduleEnabled();
      await _refresh();
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Could not retry alerts. Your reminders remain saved.')),
      );
      }
    }
  }

  Future<void> _refresh() async {
    final next = _repository.list();
    if (mounted) setState(() { _future = next; });
    await next;
    await _refreshNotificationPermission();
  }

  Future<void> _requestNotificationPermission() async {
    try {
      final granted = await ReminderNotifications.instance.requestPermission();
      await _refreshNotificationPermission();
      // Permission acceptance needs no toast; only alert the user if reminders
      // are still blocked so they can enable notifications in Settings.
      if (mounted && !granted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text(
              'Notifications are off. Your reminders remain saved; enable alerts in app settings.')),
        );
      }
    } catch (error) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Could not request notification permission: $error')));
    }
  }

  Future<void> _add({ReminderRecord? existing}) async {
    var title = existing?.title ?? '';
    var note = existing?.note ?? '';
    DateTime selected = existing?.remindAt ?? DateTime.now().add(const Duration(hours: 1));
    String recurrence = existing?.recurrenceRule ?? 'none';
    String? validationError;
    final result = await showDialog<bool>(context: context, builder: (dialogContext) => StatefulBuilder(
      builder: (context, setDialogState) => AlertDialog(
        scrollable: true,
        insetPadding: const EdgeInsets.symmetric(horizontal: 20, vertical: 20),
        title: Text(existing == null ? 'New reminder' : 'Edit reminder'),
        content: ConstrainedBox(
          constraints: BoxConstraints(maxHeight: MediaQuery.sizeOf(context).height * 0.52, maxWidth: 440),
          child: SingleChildScrollView(
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              TextFormField(initialValue: title, onChanged: (value) => title = value, autofocus: true, decoration: const InputDecoration(labelText: 'Reminder title')),
              TextFormField(initialValue: note, onChanged: (value) => note = value, maxLines: 2, decoration: const InputDecoration(labelText: 'Note (optional)')),
              DropdownButtonFormField<String>(
                initialValue: recurrence,
                isExpanded: true,
                decoration: const InputDecoration(labelText: 'Repeat'),
                items: const [
                  DropdownMenuItem(value: 'none', child: Text('Does not repeat')),
                  DropdownMenuItem(value: 'daily', child: Text('Daily')),
                  DropdownMenuItem(value: 'weekly', child: Text('Weekly')),
                  DropdownMenuItem(value: 'monthly', child: Text('Monthly (same date)')),
                ],
                onChanged: (value) => setDialogState(() => recurrence = value ?? 'none'),
              ),
              const SizedBox(height: 8),
              ListTile(dense: true, contentPadding: EdgeInsets.zero, leading: const Icon(Icons.calendar_month_outlined),
                title: const Text('Date & time'),
                subtitle: Text('${selected.day.toString().padLeft(2, '0')}/${selected.month.toString().padLeft(2, '0')}/${selected.year} · ${selected.hour.toString().padLeft(2, '0')}:${selected.minute.toString().padLeft(2, '0')}'),
                onTap: () async {
                  final today = DateUtils.dateOnly(DateTime.now());
                  final limit = today.add(const Duration(days: 3650));
                  final date = await showDatePicker(context: context, initialDate:
                      selected.isBefore(today) ? today : selected,
                      firstDate: today, lastDate: selected.isAfter(limit) ? selected : limit);
                  if (date == null || !context.mounted) return;
                  final time = await showTimePicker(context: context, initialTime: TimeOfDay.fromDateTime(selected));
                  if (time != null && context.mounted) setDialogState(() => selected = DateTime(date.year, date.month, date.day, time.hour, time.minute));
                }),
            ]),
          ),
        ),
        actions: [
          if (validationError != null)
            Semantics(liveRegion: true, child: Text(validationError!,
                style: TextStyle(color: Theme.of(dialogContext).colorScheme.error))),
          TextButton(onPressed: () => Navigator.pop(dialogContext, false), child: const Text('Cancel')),
          FilledButton(onPressed: () {
              if (title.trim().isEmpty || !selected.isAfter(DateTime.now())) {
                setDialogState(() => validationError = title.trim().isEmpty
                    ? 'Enter a reminder title.' : 'Choose a future date and time.');
                return;
              }
              Navigator.pop(dialogContext, true);
            }, child: Text(existing == null ? 'Save' : 'Update'))],
      ),
    ));
    if (result != true || !mounted) return;
    try {
      if (existing == null) {
        await _repository.create(title: title, note: note, remindAt: selected, recurrenceRule: recurrence == 'none' ? null : recurrence, requestPermission: true);
      } else {
        await _repository.update(id: existing.id, title: title, note: note, remindAt: selected, recurrenceRule: recurrence == 'none' ? null : recurrence);
      }
      await _refresh();
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Could not save reminder: $error')));
      }
    }
  }

  Future<void> _delete(ReminderRecord item) async {
    final ok = await showDialog<bool>(context: context, builder: (dialogContext) => AlertDialog(
      title: const Text('Delete reminder?'), content: Text('Delete “${item.title}”?'),
      actions: [TextButton(onPressed: () => Navigator.pop(dialogContext, false), child: const Text('Cancel')),
        FilledButton.tonal(onPressed: () => Navigator.pop(dialogContext, true), child: const Text('Delete'))],
    ));
    if (ok == true) await _repository.delete(item.id);
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('Reminders')),
    floatingActionButton: FloatingActionButton.extended(onPressed: _add, icon: const Icon(Icons.add_alarm), label: const Text('Add reminder')),
    body: RefreshIndicator(onRefresh: _refresh, child: CustomScrollView(
      physics: const AlwaysScrollableScrollPhysics(),
      slivers: [
      SliverToBoxAdapter(child: Column(children: [
      Card(
        margin: const EdgeInsets.fromLTRB(12, 8, 12, 4),
        child: Padding(
          padding: const EdgeInsets.all(12),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            const Text('How to set a notification', style: TextStyle(fontWeight: FontWeight.w700)),
            const SizedBox(height: 4),
            const Text('1. Tap Add reminder.  2. Enter a title.  3. Choose date and time.  4. Select repeat (optional).  5. Tap Save. Keep the reminder Enabled.'),
            Align(alignment: Alignment.centerRight, child: TextButton.icon(
              onPressed: _requestNotificationPermission,
              icon: const Icon(Icons.notifications_active_outlined),
              label: const Text('Allow notifications'),
            )),
            if (_android) ...[
              Text(_preciseEnabled
                  ? 'Precise reminder timing enabled. Device restrictions can still affect delivery.'
                  : 'Standard reminders may arrive late. Precise timing requires optional Android alarm access.'),
              Align(alignment: Alignment.centerRight, child: TextButton(
                onPressed: _changingPrecision ? null : _changePrecision,
                child: Text(_preciseEnabled ? 'Use standard timing' : 'Enable precise reminders'),
              )),
            ],
          ]),
        ),
      ),
      if (_notificationsEnabled == false || _soundEnabled == false)
        Card(
          margin: const EdgeInsets.fromLTRB(12, 4, 12, 8),
          child: Padding(
            padding: const EdgeInsets.all(12),
            child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
              const Icon(Icons.notifications_off_outlined),
              const SizedBox(width: 10),
              Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text(_notificationsEnabled == false ? 'Notifications are disabled' : 'Reminder sound is muted', style: const TextStyle(fontWeight: FontWeight.w700)),
                const SizedBox(height: 4),
                const Text('Check notification permission, the Document reminders sound, notification volume and Do Not Disturb. Saved reminders remain safe.'),
                Align(alignment: Alignment.centerRight, child: TextButton.icon(
                  onPressed: () async {
                    try {
                      await ReminderNotifications.instance.openNotificationSettings();
                    } catch (error) {
                      if (!context.mounted) return;
                      ScaffoldMessenger.of(context).showSnackBar(
                        SnackBar(content: Text('Could not open notification settings: $error')),
                      );
                    }
                  },
                  icon: const Icon(Icons.settings_outlined),
                  label: const Text('Open settings'),
                )),
              ])),
            ]),
          ),
        ),
      ])),
      FutureBuilder<List<ReminderRecord>>(future: _future, builder: (context, snapshot) {
      if (snapshot.connectionState == ConnectionState.waiting) return const SliverToBoxAdapter(child: Center(child: CircularProgressIndicator()));
      if (snapshot.hasError) return SliverToBoxAdapter(child: Center(child: Text('Could not load reminders: ${snapshot.error}')));
      final items = snapshot.data ?? [];
      if (items.isEmpty) return const SliverToBoxAdapter(child: Padding(padding: EdgeInsets.fromLTRB(16, 24, 16, 100), child: Center(child: Text('No reminders yet. Add a reminder for a date and time.'))));
      return SliverPadding(padding: const EdgeInsets.fromLTRB(12, 8, 12, 100), sliver: SliverList.separated(itemCount: items.length,
        separatorBuilder: (_, _) => const SizedBox(height: 6), itemBuilder: (context, index) {
          final item = items[index]; final date = item.remindAt;
          final label = '${date.day.toString().padLeft(2, '0')}/${date.month.toString().padLeft(2, '0')}/${date.year} · ${date.hour.toString().padLeft(2, '0')}:${date.minute.toString().padLeft(2, '0')}';
          return Card(elevation: 0, child: ListTile(leading: CircleAvatar(child: Icon(item.status == 'completed' ? Icons.check : Icons.alarm)),
            title: Text(item.title), subtitle: Text([if (item.note?.isNotEmpty == true) item.note!, if (item.recurrenceRule != null) 'Repeats ${item.recurrenceRule}', label, if (item.status == 'completed') 'Completed', if (_missingAlert(item)) 'Alert not scheduled — use Retry alerts', if (item.enabled && date.isBefore(DateTime.now()) && item.status != 'completed') 'Past due'].join('\n')),
            trailing: PopupMenuButton<String>(onSelected: (value) async {
              if (value == 'retry') { await _retryAlerts(); return; }
              if (value == 'toggle') await _repository.setEnabled(item, !item.enabled);
              if (value == 'complete') await _repository.complete(item.id);
              if (value == 'snooze') await _repository.snooze(item);
              if (value == 'duplicate') await _repository.duplicate(item);
              if (value == 'edit') { await _add(existing: item); return; }
              if (value == 'delete') await _delete(item);
              await _refresh();
            }, itemBuilder: (_) => [
              const PopupMenuItem(value: 'edit', child: Text('Edit')),
              if (_missingAlert(item)) const PopupMenuItem(value: 'retry', child: Text('Retry alerts')),
              PopupMenuItem(value: 'toggle', child: Text(item.enabled ? 'Disable' : 'Enable')),
              if (item.status != 'completed') const PopupMenuItem(value: 'complete', child: Text('Mark completed')),
              if (item.status != 'completed') const PopupMenuItem(value: 'snooze', child: Text('Snooze 1 day')),
              const PopupMenuItem(value: 'duplicate', child: Text('Duplicate')),
              const PopupMenuItem(value: 'delete', child: Text('Delete'))]),
          ));
        }));
    }),
    ])),
  );
}
