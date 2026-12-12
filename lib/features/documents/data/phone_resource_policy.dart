import 'package:flutter/foundation.dart' show ChangeNotifier;
import 'package:flutter/widgets.dart' show AppLifecycleState, WidgetsBindingObserver;

/// OS signals, not arbitrary PSS targets. No polling, timers, forced GC,
/// native memory probes or cancellation of user-visible work.
class PhoneResourcePolicy extends ChangeNotifier with WidgetsBindingObserver {
  PhoneResourcePolicy({int Function()? monotonicMilliseconds})
    : _now = monotonicMilliseconds ?? _clock;

  static final _stopwatch = Stopwatch()..start();
  static int _clock() => _stopwatch.elapsedMilliseconds;
  static const pressureCooldown = Duration(seconds: 30);

  final int Function() _now;
  int? _pressureUntil;
  bool _background = false;
  bool _pressureWhileHidden = false;

  bool get underPressure {
    final until = _pressureUntil;
    return _pressureWhileHidden || (until != null && _now() < until);
  }

  bool get restricted => _background || underPressure;

  // Normal budgets are exactly the previous implementation's ceilings.
  int get scanLimit => underPressure ? 32 : (_background ? 64 : 128);
  int get jsonLimit => underPressure ? 64 : (_background ? 128 : 256);

  // Optional, derived folder metadata only. Never suppress the actual index
  // or portable cache writes, observer events, search, or file operations.
  bool get allowOptionalMaintenance => !restricted;

  @override
  void didHaveMemoryPressure() {
    final wasRestricted = restricted;
    _pressureUntil = _now() + pressureCooldown.inMilliseconds;
    if (_background) _pressureWhileHidden = true;
    if (!wasRestricted) {
      notifyListeners();
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    final hidden = state == AppLifecycleState.hidden ||
        state == AppLifecycleState.paused ||
        state == AppLifecycleState.detached;
    if (state == AppLifecycleState.inactive) return;
    if (hidden == _background) return;
    _background = hidden;
    if (hidden) {
      if (underPressure) _pressureWhileHidden = true;
      notifyListeners();
    } else if (_pressureWhileHidden) {
      // Resume is not a proof of memory recovery. Hold a short, conservative
      // cooldown; subsequent actual work re-evaluates at its next boundary.
      _pressureUntil = _now() + pressureCooldown.inMilliseconds;
      _pressureWhileHidden = false;
    }
  }

  void reset() {
    _background = false;
    _pressureWhileHidden = false;
    _pressureUntil = null;
  }
}
