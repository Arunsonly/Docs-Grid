import 'dart:async';
import 'package:flutter/material.dart';
import '../../../core/storage/portable_snapshot_events.dart';
import '../../../core/diagnostics/startup_timeline.dart';
import '../data/document_profile_repository.dart';
import 'document_expiry_screen.dart';

class UpcomingExpiryCard extends StatefulWidget {
  const UpcomingExpiryCard({super.key});
  @override
  State<UpcomingExpiryCard> createState() => _UpcomingExpiryCardState();
}

class _UpcomingExpiryCardState extends State<UpcomingExpiryCard> {
  int? _count;
  StreamSubscription<void>? _changes;
  Timer? _debounce;
  int _generation = 0;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _load();
    });
    _changes = PortableSnapshotEvents.changes.listen((_) {
      _debounce?.cancel();
      _debounce = Timer(const Duration(milliseconds: 400), _load);
    });
  }

  Future<void> _load() async {
    final generation = ++_generation;
    try {
      final count = await DocumentProfileRepository().upcomingCount(DateTime.now());
      if (mounted && generation == _generation) {
        setState(() => _count = count);
        StartupTimeline.mark('upcoming_expiry_ready');
      }
    } catch (_) {
      if (mounted && generation == _generation) setState(() => _count = null);
    }
  }

  @override
  void dispose() { _debounce?.cancel(); _changes?.cancel(); super.dispose(); }

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
    child: Card(elevation: 0, child: ListTile(
      leading: Icon(Icons.calendar_today_outlined, color: Theme.of(context).colorScheme.primary),
      title: const Text('Upcoming Expiry', style: TextStyle(fontWeight: FontWeight.w700)),
      subtitle: Text(_count == null ? 'View document expiry dates' : '$_count documents in next 30 days'),
      trailing: const Icon(Icons.chevron_right),
      onTap: () async {
        await Navigator.of(context).push(MaterialPageRoute<void>(
            builder: (_) => const DocumentExpiryScreen()));
        if (mounted) await _load();
      },
    )),
  );
}
