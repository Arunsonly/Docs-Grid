import 'package:docs_grid/core/security/app_lock.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('docsgrid/app_lock_test');
  late bool authenticated;
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    authenticated = true;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
      if (call.method == 'available') return true;
      if (call.method == 'authenticate') return authenticated;
      throw MissingPluginException();
    });
  });
  tearDown(() => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
      .setMockMethodCallHandler(channel, null));

  test('disabled by default, enabling requires authentication, cold start locks', () async {
    final lock = AppLockController(channel: channel);
    await lock.load();
    expect(lock.locked, false);
    authenticated = false;
    expect(await lock.setEnabled(true), false);
    expect(lock.enabled, false);
    authenticated = true;
    expect(await lock.setEnabled(true), true);
    final restart = AppLockController(channel: channel);
    await restart.load();
    expect(restart.locked, true);
    authenticated = false;
    expect(await restart.unlock(), false);
    expect(restart.locked, true);
    authenticated = true;
    expect(await restart.unlock(), true);
    expect(restart.locked, false);
    restart.lifecycle(AppLifecycleState.paused);
    expect(restart.locked, true);
    lock.dispose(); restart.dispose();
  });

  testWidgets('locked gate hides document UI until successful device authentication', (tester) async {
    SharedPreferences.setMockInitialValues({AppLockController.enabledKey:true});
    final lock = AppLockController(channel: channel);
    await tester.runAsync(lock.load);
    await tester.pumpWidget(MaterialApp(home: AppLockGate(controller: lock,
      child: const Text('Private document contents'))));
    expect(find.text('Private document contents'), findsNothing);
    expect(find.text('Unlock'), findsOneWidget);
    authenticated = false;
    await tester.tap(find.text('Unlock'));
    await tester.pump();
    await tester.pump();
    expect(lock.locked, isTrue);
    expect(find.text('Private document contents'), findsNothing);
    authenticated = true;
    await tester.tap(find.text('Unlock'));
    await tester.pump();
    await tester.pump();
    expect(lock.locked, isFalse);
    expect(find.text('Private document contents'), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
    lock.dispose();
  });

  test('delay uses actual elapsed background time and rejects clock rollback', () async {
    final lock = AppLockController(channel: channel);
    await lock.load();
    await lock.setEnabled(true);
    await lock.setTimeout(30);
    final start = DateTime(2027,1,1,10);
    lock.lifecycle(AppLifecycleState.paused, now: start);
    lock.lifecycle(AppLifecycleState.resumed, now: start.add(const Duration(seconds: 29)));
    expect(lock.locked, false);
    lock.lifecycle(AppLifecycleState.paused, now: start);
    lock.lifecycle(AppLifecycleState.resumed, now: start.add(const Duration(seconds: 30)));
    expect(lock.locked, true);
    expect(AppLockController.shouldLock(start,start.subtract(const Duration(seconds:1)),300),true);
    lock.dispose();
  });
}
