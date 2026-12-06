import 'dart:async';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

/// Android full-display readiness and opt-in diagnostic timing markers.
/// Detailed diagnostic logging is disabled in ordinary APKs; no user data or paths.
class StartupTimeline {
  StartupTimeline._();

  static const bool enabled =
      bool.fromEnvironment('DOCSGRID_STARTUP_PROFILE', defaultValue: false);
  static final Stopwatch _clock = Stopwatch()..start();
  static final Set<String> _seen = <String>{};
  static const Set<String> _core = <String>{
    'home_first_frame', 'home_page_ready',
    'home_summary_ready', 'home_recent_ready',
  };
  static bool _coreMarked = false;

  // Production Android full-display signal: wait for authoritative Home
  // data, local section preferences, the enabled shortcut/expiry cards,
  // unlocked UI, and a subsequent rendered frame. Phone scans and thumbnail
  // decoding stay asynchronous; no PDF names or paths are emitted.
  static final Set<String> _displayStages = <String>{};
  static bool _homeVisible = false, _unlocked = false, _preferencesReady = false;
  static bool _quickRequired = true, _expiryRequired = true;
  static bool _scheduled = false, _reported = false;

  static bool get _android => !kIsWeb && defaultTargetPlatform == TargetPlatform.android;

  static void setHomeVisible(bool visible) {
    if (!_android || _reported) return;
    _homeVisible = visible;
    _maybeReportDisplay();
  }

  static void setDisplayUnlocked(bool unlocked) {
    if (!_android || _reported) return;
    _unlocked = unlocked;
    _maybeReportDisplay();
  }

  static void setHomeSections(Set<String> enabledSections) {
    if (!_android || _reported) return;
    _preferencesReady = true;
    _quickRequired = enabledSections.contains('quick_access');
    _expiryRequired = enabledSections.contains('upcoming_expiry');
    _maybeReportDisplay();
  }

  static bool get _displayReady => _homeVisible && _unlocked && _preferencesReady &&
      _core.every(_displayStages.contains) &&
      (!_quickRequired || _displayStages.contains('quick_access_ready')) &&
      (!_expiryRequired || _displayStages.contains('upcoming_expiry_ready'));

  static void _maybeReportDisplay() {
    if (!_android || _reported || _scheduled || !_displayReady) return;
    _scheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _scheduled = false;
      if (_reported || !_displayReady) return;
      _reported = true;
      unawaited(const MethodChannel('docsgrid/app_lifecycle')
          .invokeMethod<void>('reportFullDisplay').catchError((Object _) {}));
    });
    WidgetsBinding.instance.ensureVisualUpdate();
  }

  static void mark(String stage) {
    if (_android && !_reported && (_core.contains(stage) ||
        stage == 'quick_access_ready' || stage == 'upcoming_expiry_ready')) {
      _displayStages.add(stage);
      _maybeReportDisplay();
    }
    if (!enabled || !_seen.add(stage)) return;
    debugPrintSynchronously('DOCSGRID_STARTUP|v1|' +
        stage + '|' + _clock.elapsedMicroseconds.toString());
    // Four concurrent workstreams must all finish. No changes to rendering.
    if (!_coreMarked && _core.every(_seen.contains)) {
      _coreMarked = true;
      debugPrintSynchronously('DOCSGRID_STARTUP|v1|home_core_ready|' +
          _clock.elapsedMicroseconds.toString());
    }
  }
}
