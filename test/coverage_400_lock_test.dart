import 'package:docs_grid/core/security/app_lock.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('docsgrid/app_lock_matrix');
  final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  late int authCalls;
  late Object? authentication;
  late Object? availability;
  setUp(() {
    authCalls = 0;
    authentication = true;
    availability = true;
    SharedPreferences.setMockInitialValues({});
    messenger.setMockMethodCallHandler(channel, (call) async {
      if (call.method == 'available') {
        if (availability is Exception) throw availability!;
        return availability;
      }
      if (call.method == 'authenticate') {
        authCalls++;
        if (authentication is Exception) throw authentication!;
        return authentication;
      }
      throw MissingPluginException(call.method);
    });
  });
  tearDown(() => messenger.setMockMethodCallHandler(channel, null));
  AppLockController controller() {
    final lock = AppLockController(channel: channel);
    addTearDown(lock.dispose);
    return lock;
  }
  test('App Lock timeout 0s, resume -1s preserves privacy boundary', () async {
    SharedPreferences.setMockInitialValues({AppLockController.enabledKey:true, AppLockController.timeoutKey:0});
    final lock = controller();
    await lock.load();
    expect(lock.locked, isTrue);
    expect(await lock.unlock(), isTrue);
    expect(lock.locked, isFalse);
    final start = DateTime.utc(2026, 6, 1);
    lock.lifecycle(AppLifecycleState.paused, now: start);
    lock.lifecycle(AppLifecycleState.resumed, now: start.add(const Duration(seconds:-1)));
    expect(lock.locked, true);
    expect(lock.timeoutSeconds, 0);
    expect(authCalls, 1);
  });

  test('App Lock timeout 0s, resume 0s preserves privacy boundary', () async {
    SharedPreferences.setMockInitialValues({AppLockController.enabledKey:true, AppLockController.timeoutKey:0});
    final lock = controller();
    await lock.load();
    expect(lock.locked, isTrue);
    expect(await lock.unlock(), isTrue);
    expect(lock.locked, isFalse);
    final start = DateTime.utc(2026, 6, 1);
    lock.lifecycle(AppLifecycleState.paused, now: start);
    lock.lifecycle(AppLifecycleState.resumed, now: start.add(const Duration(seconds:0)));
    expect(lock.locked, true);
    expect(lock.timeoutSeconds, 0);
    expect(authCalls, 1);
  });

  test('App Lock timeout 0s, resume 1s preserves privacy boundary', () async {
    SharedPreferences.setMockInitialValues({AppLockController.enabledKey:true, AppLockController.timeoutKey:0});
    final lock = controller();
    await lock.load();
    expect(lock.locked, isTrue);
    expect(await lock.unlock(), isTrue);
    expect(lock.locked, isFalse);
    final start = DateTime.utc(2026, 6, 1);
    lock.lifecycle(AppLifecycleState.paused, now: start);
    lock.lifecycle(AppLifecycleState.resumed, now: start.add(const Duration(seconds:1)));
    expect(lock.locked, true);
    expect(lock.timeoutSeconds, 0);
    expect(authCalls, 1);
  });

  test('App Lock timeout 0s, resume 300s preserves privacy boundary', () async {
    SharedPreferences.setMockInitialValues({AppLockController.enabledKey:true, AppLockController.timeoutKey:0});
    final lock = controller();
    await lock.load();
    expect(lock.locked, isTrue);
    expect(await lock.unlock(), isTrue);
    expect(lock.locked, isFalse);
    final start = DateTime.utc(2026, 6, 1);
    lock.lifecycle(AppLifecycleState.paused, now: start);
    lock.lifecycle(AppLifecycleState.resumed, now: start.add(const Duration(seconds:300)));
    expect(lock.locked, true);
    expect(lock.timeoutSeconds, 0);
    expect(authCalls, 1);
  });

  test('App Lock timeout 30s, resume -1s preserves privacy boundary', () async {
    SharedPreferences.setMockInitialValues({AppLockController.enabledKey:true, AppLockController.timeoutKey:30});
    final lock = controller();
    await lock.load();
    expect(lock.locked, isTrue);
    expect(await lock.unlock(), isTrue);
    expect(lock.locked, isFalse);
    final start = DateTime.utc(2026, 6, 1);
    lock.lifecycle(AppLifecycleState.paused, now: start);
    lock.lifecycle(AppLifecycleState.resumed, now: start.add(const Duration(seconds:-1)));
    expect(lock.locked, true);
    expect(lock.timeoutSeconds, 30);
    expect(authCalls, 1);
  });

  test('App Lock timeout 30s, resume 29s preserves privacy boundary', () async {
    SharedPreferences.setMockInitialValues({AppLockController.enabledKey:true, AppLockController.timeoutKey:30});
    final lock = controller();
    await lock.load();
    expect(lock.locked, isTrue);
    expect(await lock.unlock(), isTrue);
    expect(lock.locked, isFalse);
    final start = DateTime.utc(2026, 6, 1);
    lock.lifecycle(AppLifecycleState.paused, now: start);
    lock.lifecycle(AppLifecycleState.resumed, now: start.add(const Duration(seconds:29)));
    expect(lock.locked, false);
    expect(lock.timeoutSeconds, 30);
    expect(authCalls, 1);
  });

  test('App Lock timeout 30s, resume 30s preserves privacy boundary', () async {
    SharedPreferences.setMockInitialValues({AppLockController.enabledKey:true, AppLockController.timeoutKey:30});
    final lock = controller();
    await lock.load();
    expect(lock.locked, isTrue);
    expect(await lock.unlock(), isTrue);
    expect(lock.locked, isFalse);
    final start = DateTime.utc(2026, 6, 1);
    lock.lifecycle(AppLifecycleState.paused, now: start);
    lock.lifecycle(AppLifecycleState.resumed, now: start.add(const Duration(seconds:30)));
    expect(lock.locked, true);
    expect(lock.timeoutSeconds, 30);
    expect(authCalls, 1);
  });

  test('App Lock timeout 30s, resume 31s preserves privacy boundary', () async {
    SharedPreferences.setMockInitialValues({AppLockController.enabledKey:true, AppLockController.timeoutKey:30});
    final lock = controller();
    await lock.load();
    expect(lock.locked, isTrue);
    expect(await lock.unlock(), isTrue);
    expect(lock.locked, isFalse);
    final start = DateTime.utc(2026, 6, 1);
    lock.lifecycle(AppLifecycleState.paused, now: start);
    lock.lifecycle(AppLifecycleState.resumed, now: start.add(const Duration(seconds:31)));
    expect(lock.locked, true);
    expect(lock.timeoutSeconds, 30);
    expect(authCalls, 1);
  });

  test('App Lock timeout 60s, resume -1s preserves privacy boundary', () async {
    SharedPreferences.setMockInitialValues({AppLockController.enabledKey:true, AppLockController.timeoutKey:60});
    final lock = controller();
    await lock.load();
    expect(lock.locked, isTrue);
    expect(await lock.unlock(), isTrue);
    expect(lock.locked, isFalse);
    final start = DateTime.utc(2026, 6, 1);
    lock.lifecycle(AppLifecycleState.paused, now: start);
    lock.lifecycle(AppLifecycleState.resumed, now: start.add(const Duration(seconds:-1)));
    expect(lock.locked, true);
    expect(lock.timeoutSeconds, 60);
    expect(authCalls, 1);
  });

  test('App Lock timeout 60s, resume 59s preserves privacy boundary', () async {
    SharedPreferences.setMockInitialValues({AppLockController.enabledKey:true, AppLockController.timeoutKey:60});
    final lock = controller();
    await lock.load();
    expect(lock.locked, isTrue);
    expect(await lock.unlock(), isTrue);
    expect(lock.locked, isFalse);
    final start = DateTime.utc(2026, 6, 1);
    lock.lifecycle(AppLifecycleState.paused, now: start);
    lock.lifecycle(AppLifecycleState.resumed, now: start.add(const Duration(seconds:59)));
    expect(lock.locked, false);
    expect(lock.timeoutSeconds, 60);
    expect(authCalls, 1);
  });

  test('App Lock timeout 60s, resume 60s preserves privacy boundary', () async {
    SharedPreferences.setMockInitialValues({AppLockController.enabledKey:true, AppLockController.timeoutKey:60});
    final lock = controller();
    await lock.load();
    expect(lock.locked, isTrue);
    expect(await lock.unlock(), isTrue);
    expect(lock.locked, isFalse);
    final start = DateTime.utc(2026, 6, 1);
    lock.lifecycle(AppLifecycleState.paused, now: start);
    lock.lifecycle(AppLifecycleState.resumed, now: start.add(const Duration(seconds:60)));
    expect(lock.locked, true);
    expect(lock.timeoutSeconds, 60);
    expect(authCalls, 1);
  });

  test('App Lock timeout 60s, resume 61s preserves privacy boundary', () async {
    SharedPreferences.setMockInitialValues({AppLockController.enabledKey:true, AppLockController.timeoutKey:60});
    final lock = controller();
    await lock.load();
    expect(lock.locked, isTrue);
    expect(await lock.unlock(), isTrue);
    expect(lock.locked, isFalse);
    final start = DateTime.utc(2026, 6, 1);
    lock.lifecycle(AppLifecycleState.paused, now: start);
    lock.lifecycle(AppLifecycleState.resumed, now: start.add(const Duration(seconds:61)));
    expect(lock.locked, true);
    expect(lock.timeoutSeconds, 60);
    expect(authCalls, 1);
  });

  test('App Lock timeout 300s, resume -1s preserves privacy boundary', () async {
    SharedPreferences.setMockInitialValues({AppLockController.enabledKey:true, AppLockController.timeoutKey:300});
    final lock = controller();
    await lock.load();
    expect(lock.locked, isTrue);
    expect(await lock.unlock(), isTrue);
    expect(lock.locked, isFalse);
    final start = DateTime.utc(2026, 6, 1);
    lock.lifecycle(AppLifecycleState.paused, now: start);
    lock.lifecycle(AppLifecycleState.resumed, now: start.add(const Duration(seconds:-1)));
    expect(lock.locked, true);
    expect(lock.timeoutSeconds, 300);
    expect(authCalls, 1);
  });

  test('App Lock timeout 300s, resume 299s preserves privacy boundary', () async {
    SharedPreferences.setMockInitialValues({AppLockController.enabledKey:true, AppLockController.timeoutKey:300});
    final lock = controller();
    await lock.load();
    expect(lock.locked, isTrue);
    expect(await lock.unlock(), isTrue);
    expect(lock.locked, isFalse);
    final start = DateTime.utc(2026, 6, 1);
    lock.lifecycle(AppLifecycleState.paused, now: start);
    lock.lifecycle(AppLifecycleState.resumed, now: start.add(const Duration(seconds:299)));
    expect(lock.locked, false);
    expect(lock.timeoutSeconds, 300);
    expect(authCalls, 1);
  });

  test('App Lock timeout 300s, resume 300s preserves privacy boundary', () async {
    SharedPreferences.setMockInitialValues({AppLockController.enabledKey:true, AppLockController.timeoutKey:300});
    final lock = controller();
    await lock.load();
    expect(lock.locked, isTrue);
    expect(await lock.unlock(), isTrue);
    expect(lock.locked, isFalse);
    final start = DateTime.utc(2026, 6, 1);
    lock.lifecycle(AppLifecycleState.paused, now: start);
    lock.lifecycle(AppLifecycleState.resumed, now: start.add(const Duration(seconds:300)));
    expect(lock.locked, true);
    expect(lock.timeoutSeconds, 300);
    expect(authCalls, 1);
  });

  test('App Lock timeout 300s, resume 301s preserves privacy boundary', () async {
    SharedPreferences.setMockInitialValues({AppLockController.enabledKey:true, AppLockController.timeoutKey:300});
    final lock = controller();
    await lock.load();
    expect(lock.locked, isTrue);
    expect(await lock.unlock(), isTrue);
    expect(lock.locked, isFalse);
    final start = DateTime.utc(2026, 6, 1);
    lock.lifecycle(AppLifecycleState.paused, now: start);
    lock.lifecycle(AppLifecycleState.resumed, now: start.add(const Duration(seconds:301)));
    expect(lock.locked, true);
    expect(lock.timeoutSeconds, 300);
    expect(authCalls, 1);
  });

  test('App Lock preference read failure keeps private view blocked; retry recovers', () async {
    var fail = true;
    final lock = AppLockController(channel: channel, preferences: () async {
      if (fail) throw StateError('preferences unavailable');
      return SharedPreferences.getInstance();
    });
    addTearDown(lock.dispose);
    await lock.load();
    expect(lock.readFailed, isTrue);
    expect(lock.ready, isFalse);
    expect(lock.locked, isTrue);
    expect(await lock.unlock(), isFalse);
    expect(authCalls, 0);
    fail = false;
    await lock.load();
    expect(lock.ready, isTrue);
    expect(lock.readFailed, isFalse);
  });

  test('App Lock denied authentication cannot expose the library', () async {
    SharedPreferences.setMockInitialValues({AppLockController.enabledKey:true});
    authentication = false;
    final lock = controller();
    await lock.load();
    expect(await lock.unlock(), isFalse);
    expect(lock.locked, isTrue);
    expect(lock.authenticating, isFalse);
    expect(authCalls, 1);
  });

  test('App Lock missing authentication cannot expose the library', () async {
    SharedPreferences.setMockInitialValues({AppLockController.enabledKey:true});
    authentication = null;
    final lock = controller();
    await lock.load();
    expect(await lock.unlock(), isFalse);
    expect(lock.locked, isTrue);
    expect(lock.authenticating, isFalse);
    expect(authCalls, 1);
  });

  test('App Lock provider error authentication cannot expose the library', () async {
    SharedPreferences.setMockInitialValues({AppLockController.enabledKey:true});
    authentication = PlatformException(code: 'AUTH_ERROR');
    final lock = controller();
    await lock.load();
    expect(await lock.unlock(), isFalse);
    expect(lock.locked, isTrue);
    expect(lock.authenticating, isFalse);
    expect(authCalls, 1);
  });

  test('App Lock unavailable device credential never enables setting', () async {
    availability = false;
    final lock = controller();
    await lock.load();
    expect(await lock.setEnabled(true), isFalse);
    expect(lock.enabled, isFalse);
    expect(authCalls, 0);
    expect((await SharedPreferences.getInstance()).getBool(AppLockController.enabledKey), isNull);
  });

  test('App Lock invalid persisted timeout is normalized to immediate lock', () async {
    SharedPreferences.setMockInitialValues({AppLockController.enabledKey:true, AppLockController.timeoutKey:999});
    final lock = controller();
    await lock.load();
    expect(lock.timeoutSeconds, 0);
    expect(lock.locked, isTrue);
  });

  test('App Lock refuses timeout change before authentication', () async {
    SharedPreferences.setMockInitialValues({AppLockController.enabledKey:true});
    final lock = controller();
    await lock.load();
    await expectLater(lock.setTimeout(60), throwsStateError);
    expect(lock.timeoutSeconds, 0);
    expect(lock.locked, isTrue);
  });

  test('App Lock disable requires fresh credential and persists only after success', () async {
    final lock = controller();
    await lock.load();
    expect(await lock.setEnabled(true), isTrue);
    authentication = false;
    expect(await lock.setEnabled(false), isFalse);
    expect(lock.enabled, isTrue);
    authentication = true;
    expect(await lock.setEnabled(false), isTrue);
    expect(lock.enabled, isFalse);
    expect((await SharedPreferences.getInstance()).getBool(AppLockController.enabledKey), isFalse);
  });
}
