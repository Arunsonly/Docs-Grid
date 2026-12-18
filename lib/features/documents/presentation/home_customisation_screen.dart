import 'package:flutter/material.dart';
import '../../../core/diagnostics/startup_timeline.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Local appearance preferences only; never affect stored PDFs or backup data.
class HomeSections {
  static const keys = ['quick_access', 'my_collections', 'upcoming_expiry', 'duplicates'];
  static const labels = ['Quick Access', 'My Collections', 'Upcoming Expiry', 'Duplicate Files'];
  static const icons = [Icons.push_pin_outlined, Icons.category_outlined,
    Icons.calendar_today_outlined, Icons.file_copy_outlined];
  // Existing optional dashboard sections remain separate from the activity views.
  static const activityKeys = ['recent', 'starred'];
  static const allKeys = [...keys, ...activityKeys];
  static const allLabels = [...labels, 'Recent', 'Starred'];
  static const allIcons = [...icons, Icons.history, Icons.star_outline];
  static const prefix = 'docsgrid_home_section_v1_';
  static final enabled = ValueNotifier<Set<String>>(allKeys.toSet());
  static int _revision = 0;

  static Future<void> load() async {
    final revision = _revision;
    final prefs = await SharedPreferences.getInstance();
    if (revision != _revision) return;
    enabled.value = {for (final key in allKeys) if (prefs.getBool(prefix + key) ?? true) key};
    StartupTimeline.setHomeSections(enabled.value);
  }

  static Future<void> setVisible(String key, bool visible) async {
    if (!allKeys.contains(key)) throw ArgumentError.value(key);
    _revision++;
    final prefs = await SharedPreferences.getInstance();
    if (!await prefs.setBool(prefix + key, visible)) throw StateError('Could not save preference');
    final next = {...enabled.value};
    if (visible) { next.add(key); } else { next.remove(key); }
    enabled.value = next;
    StartupTimeline.setHomeSections(next);
  }
}

class HomeCustomisationScreen extends StatefulWidget {
  const HomeCustomisationScreen({super.key});

  @override
  State<HomeCustomisationScreen> createState() => _HomeCustomisationScreenState();
}

class _HomeCustomisationScreenState extends State<HomeCustomisationScreen> {
  bool _busy = false, _loading = true, _error = false;

  @override
  void initState() { super.initState(); _load(); }

  Future<void> _load() async {
    try {
      await HomeSections.load();
      if (mounted) setState(() { _loading = false; _error = false; });
    } catch (_) {
      if (mounted) setState(() { _loading = false; _error = true; });
    }
  }

  Future<void> _change(String key, bool value) async {
    setState(() => _busy = true);
    try { await HomeSections.setVisible(key, value); }
    catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Could not save Home preference.')));
      }
    } finally { if (mounted) setState(() => _busy = false); }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('Home Customisation')),
    body: _loading ? const Center(child: CircularProgressIndicator())
      : _error ? Center(child: TextButton(onPressed: _load, child: const Text('Retry')))
      : ValueListenableBuilder<Set<String>>(valueListenable: HomeSections.enabled,
        builder: (context, enabled, _) => ListView(
          padding: const EdgeInsets.all(16), children: [
            const Text('Choose what appears on your Home screen.'),
            const SizedBox(height: 12),
            Card(child: Column(children: [
              for (var i = 0; i < HomeSections.allKeys.length; i++) ...[
                if (i != 0) const Divider(height: 1, indent: 56),
                SwitchListTile(key: ValueKey('tour-custom-${HomeSections.allKeys[i]}'),
                  secondary: Icon(HomeSections.allIcons[i]),
                  title: Text(HomeSections.allLabels[i]),
                  value: enabled.contains(HomeSections.allKeys[i]),
                  onChanged: _busy ? null : (value) => _change(HomeSections.allKeys[i], value)),
              ],
            ])),
            const SizedBox(height: 12),
            const Text('Hidden sections do not delete any documents or data.'),
          ],
        )),
  );
}
