import 'dart:async';
import '../diagnostics/startup_timeline.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Only device-owned authentication is used. No app PIN, biometric data,
/// recovery secret, document encryption or storage-path changes.
class AppLockController extends ChangeNotifier {
  AppLockController({Future<SharedPreferences> Function()? preferences,
    MethodChannel? channel})
      : _preferences = preferences ?? SharedPreferences.getInstance,
        _channel = channel ?? const MethodChannel('docsgrid/app_lock');

  static final instance = AppLockController();
  static const enabledKey = 'docsgrid_app_lock_v1';
  static const timeoutKey = 'docsgrid_app_lock_timeout_seconds_v1';
  static const choices = [0, 30, 60, 300];
  final Future<SharedPreferences> Function() _preferences;
  final MethodChannel _channel;
  bool _ready = false, _enabled = false, _locked = true, _authenticating = false;
  bool _backgrounded = false, _pendingUnlock = false;
  bool _readFailed = false;
  bool _configurationBusy = false;
  DateTime? _authenticatedAt;
  int _timeout = 0;
  DateTime? _backgroundAt;
  Future<void>? _loading;

  bool get ready => _ready;
  bool get enabled => _enabled;
  bool get locked => !_ready || (_enabled && _locked);
  bool get authenticating => _authenticating;
  bool get readFailed => _readFailed;
  int get timeoutSeconds => _timeout;

  static bool shouldLock(DateTime? backgroundAt, DateTime now, int seconds) =>
      backgroundAt != null && (now.isBefore(backgroundAt) ||
          now.difference(backgroundAt) >= Duration(seconds: seconds));

  Future<void> load() {
    if (_ready) return Future.value();
    return _loading ??= _load().whenComplete(() => _loading = null);
  }

  Future<void> _load() async {
    try {
      final prefs = await _preferences();
      _enabled = prefs.getBool(enabledKey) ?? false;
      final seconds = prefs.getInt(timeoutKey) ?? 0;
      _timeout = choices.contains(seconds) ? seconds : 0;
      _locked = _enabled;
      _ready = true;
      _readFailed = false;
    } catch (_) {
      // Unknown preference state must not expose an already locked library.
      _readFailed = true;
    }
    notifyListeners();
  }

  Future<bool> available() async {
    try { return await _channel.invokeMethod<bool>('available') == true; }
    catch (_) { return false; }
  }

  Future<bool> _authenticate() async {
    if (_authenticating) return false;
    _authenticating = true;
    notifyListeners();
    try { return await _channel.invokeMethod<bool>('authenticate') == true; }
    catch (_) { return false; }
    finally { _authenticating = false; notifyListeners(); }
  }

  void lifecycle(AppLifecycleState state, {DateTime? now}) {
    final time = now ?? DateTime.now();
    if (state == AppLifecycleState.hidden || state == AppLifecycleState.paused ||
        state == AppLifecycleState.detached) {
      if (!_backgrounded) {
        _backgrounded = true;
        _backgroundAt = time;
        _pendingUnlock = false;
        _authenticatedAt = null;
        if (_enabled && _timeout == 0) _locked = true;
        notifyListeners();
      }
      return;
    }
    if (state != AppLifecycleState.resumed || !_backgrounded) return;
    _backgrounded = false;
    if (_enabled && shouldLock(_backgroundAt, time, _timeout)) {
      _locked = true;
    }
    if (_enabled && _pendingUnlock && _authenticatedAt != null &&
        !time.isBefore(_authenticatedAt!) &&
        time.difference(_authenticatedAt!) <= const Duration(seconds: 10)) {
      // Permit the immediate return from a successful system credential
      // activity; a stale result cannot unlock a much later resume.
      _locked = false;
    }
    _pendingUnlock = false;
    _authenticatedAt = null;
    _backgroundAt = null;
    notifyListeners();
  }

  Future<bool> unlock() async {
    if (!_ready || !_enabled || !_locked || _authenticating || _configurationBusy) return false;
    if (!await _authenticate()) return false;
    if (_backgrounded) {
      _pendingUnlock = true;
      _authenticatedAt = DateTime.now();
    } else {
      _locked = false;
    }
    notifyListeners();
    return true;
  }

  Future<bool> setEnabled(bool value) async {
    if (!_ready || _authenticating || locked || _configurationBusy) return false;
    if (value == _enabled) return true;
    _configurationBusy = true;
    try {
      if (value && !await available()) return false;
      if (!await _authenticate()) return false;
      final prefs = await _preferences();
      if (!await prefs.setBool(enabledKey, value)) {
        throw StateError('Could not save App Lock');
      }
      _enabled = value;
      _pendingUnlock = value && _backgrounded;
      _authenticatedAt = _pendingUnlock ? DateTime.now() : null;
      _locked = value && _backgrounded;
      notifyListeners();
      return true;
    } finally {
      _configurationBusy = false;
    }
  }

  Future<void> setTimeout(int seconds) async {
    if (!_ready || !_enabled || locked || _authenticating || _configurationBusy ||
        !choices.contains(seconds)) {
      throw StateError('Invalid App Lock setting');
    }
    _configurationBusy = true;
    try {
      final prefs = await _preferences();
      if (!await prefs.setInt(timeoutKey, seconds)) throw StateError('Could not save lock timeout');
      _timeout = seconds;
      notifyListeners();
    } finally {
      _configurationBusy = false;
    }
  }

}

/// Wrap the entire Navigator, not only Home. Routes remain mounted, so a
/// background authentication prompt cannot discard a pending share or picker.
/// No document UI, focus, or hit targets are exposed when locked.
class AppLockGate extends StatefulWidget {
  const AppLockGate({super.key, required this.child, this.controller});
  final Widget child;
  final AppLockController? controller;

  @override
  State<AppLockGate> createState() => _AppLockGateState();
}

class _AppLockGateState extends State<AppLockGate> with WidgetsBindingObserver {
  late final _lock = widget.controller ?? AppLockController.instance;
  String? _message;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _lock.addListener(_changed);
    StartupTimeline.setDisplayUnlocked(!_lock.locked);
    unawaited(_lock.load());
  }

  void _changed() {
    StartupTimeline.setDisplayUnlocked(!_lock.locked);
    if (mounted) setState(() {});
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) => _lock.lifecycle(state);

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _lock.removeListener(_changed);
    StartupTimeline.setDisplayUnlocked(false);
    super.dispose();
  }

  Future<void> _unlock() async {
    setState(() => _message = null);
    final success = await _lock.unlock();
    if (mounted && !success) {
      setState(() => _message =
        'Authentication was not completed. Use your device screen lock and try again.');
    }
  }

  @override
  Widget build(BuildContext context) {
    final blocked = _lock.locked;
    return Stack(fit: StackFit.expand, children: [
      Offstage(offstage: blocked, child: TickerMode(enabled: !blocked,
        child: ExcludeFocus(excluding: blocked, child: widget.child))),
      if (blocked) Material(
        color: Theme.of(context).scaffoldBackgroundColor,
        child: SafeArea(child: Center(child: SingleChildScrollView(
          padding: const EdgeInsets.all(28),
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            Icon(Icons.lock_outline, size: 64, color: Theme.of(context).colorScheme.primary),
            const SizedBox(height: 16),
            Text('DocsGrid', style: Theme.of(context).textTheme.headlineMedium),
            const SizedBox(height: 12),
            if (!_lock.ready && !_lock.readFailed) const CircularProgressIndicator()
            else if (_lock.readFailed) ...[
              const Text('Could not read App Lock settings.'),
              const SizedBox(height: 12),
              FilledButton(onPressed: _lock.load, child: const Text('Retry')),
            ] else ...[
              const Text('Unlock DocsGrid to continue.', textAlign: TextAlign.center),
              const SizedBox(height: 16),
              FilledButton.icon(onPressed: _lock.authenticating ? null : _unlock,
                icon: const Icon(Icons.fingerprint),
                label: const Text('Unlock')),
              if (_message != null) Padding(padding: const EdgeInsets.only(top: 16),
                child: Text(_message!, textAlign: TextAlign.center)),
            ],
          ]),
        ))),
      ),
    ]);
  }
}

class AppLockScreen extends StatefulWidget {
  const AppLockScreen({super.key});
  @override
  State<AppLockScreen> createState() => _AppLockScreenState();
}

class _AppLockScreenState extends State<AppLockScreen> {
  final _lock = AppLockController.instance;
  bool _busy = false;

  Future<void> _toggle(bool value) async {
    setState(() => _busy = true);
    try {
      if (!await _lock.setEnabled(value) && mounted) {
        ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
          content: Text('Unlock was not completed. Set up your phone’s screen lock if needed.')));
      }
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Could not save App Lock.')));
      }
    } finally { if (mounted) setState(() => _busy = false); }
  }

  Future<void> _timeout(int seconds) async {
    setState(() => _busy = true);
    try { await _lock.setTimeout(seconds); }
    catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Could not save lock timeout.')));
      }
    } finally { if (mounted) setState(() => _busy = false); }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('App Lock')),
    body: ListenableBuilder(listenable: _lock, builder: (context, _) => ListView(
      padding: const EdgeInsets.all(16), children: [
        Icon(Icons.fingerprint, size: 72, color: Theme.of(context).colorScheme.primary),
        const SizedBox(height: 16),
        Text('Protect your DocsGrid', textAlign: TextAlign.center,
          style: Theme.of(context).textTheme.titleLarge),
        const SizedBox(height: 8),
        const Text('Use your fingerprint, Face ID, PIN, pattern or password, depending on your device.',
            textAlign: TextAlign.center),
        const SizedBox(height: 16),
        Card(child: Column(children: [
          SwitchListTile(title: const Text('Enable App Lock'),
              value: _lock.enabled, onChanged: _busy || !_lock.ready ? null : _toggle),
          if (_lock.enabled) ...[
            const Divider(height: 1),
            const ListTile(title: Text('Unlock method'), subtitle: Text('Device screen lock')),
            for (final seconds in AppLockController.choices)
              ListTile(
                title: Text(seconds == 0 ? 'Immediately' : seconds == 30
                    ? 'After 30 seconds' : 'After ${seconds ~/ 60} minute${seconds == 60 ? '' : 's'}'),
                leading: Icon(seconds == _lock.timeoutSeconds
                    ? Icons.radio_button_checked : Icons.radio_button_off),
                onTap: _busy ? null : () => _timeout(seconds),
              ),
          ],
        ])),
        const SizedBox(height: 12),
        const Text('App Lock protects access to DocsGrid, not PDF files in other apps. '
          'Keep your device screen lock configured. The setting is local to this device.'),
      ],
    )),
  );
}
