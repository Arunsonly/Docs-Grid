import 'dart:async';
import 'dart:io';
import 'package:docs_grid/core/security/app_lock.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel=MethodChannel('docsgrid/security_regression');
  final messenger=TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  tearDown(()=>messenger.setMockMethodCallHandler(channel,null));

  test('failed preference read remains locked and does not authenticate', () async {
    final lock=AppLockController(preferences:() async => throw StateError('read failed'),channel:channel);
    await lock.load();
    expect(lock.ready,isFalse);
    expect(lock.locked,isTrue);
    expect(await lock.unlock(),isFalse);
    lock.dispose();
  });

  test('canceled native authentication cannot bypass elapsed background timeout', () async {
    SharedPreferences.setMockInitialValues({});
    Completer<bool>? result;
    final authenticationEntered=Completer<void>();
    messenger.setMockMethodCallHandler(channel,(call) async {
      if(call.method=='available') return true;
      if(call.method=='authenticate') {
        if(result==null) return true;
        authenticationEntered.complete();
        return await result!.future;
      }
      return null;
    });
    final lock=AppLockController(channel:channel);
    await lock.load();
    expect(await lock.setEnabled(true),isTrue);
    await lock.setTimeout(30);
    result=Completer<bool>();
    final disabling=lock.setEnabled(false);
    await authenticationEntered.future;
    final at=DateTime(2030,1,1);
    lock.lifecycle(AppLifecycleState.paused,now:at);
    lock.lifecycle(AppLifecycleState.resumed,now:at.add(const Duration(seconds:31)));
    result.complete(false);
    expect(await disabling,isFalse);
    expect(lock.enabled,isTrue);
    expect(lock.locked,isTrue);
    lock.dispose();
  });

  test('native Android and iOS enforce device owner authentication; no custom PIN', () {
    final android=File('platform/android/MainActivity.kt').readAsStringSync();
    final ios=File('platform/ios/AppDelegate.swift').readAsStringSync();
    final workflow=File('.github/workflows/flutter-ci.yml').readAsStringSync();
    expect(android,contains('override fun onFlutterUiDisplayed()'));
    expect(android,isNot(contains('super.onFlutterUiDisplayed()')));
    expect(android,contains('if (!fullDisplayReported)'));
    expect(android,contains('keyguard.isDeviceSecure'));
    expect(android,contains('BIOMETRIC_STRONG'));
    expect(android,contains('DEVICE_CREDENTIAL'));
    expect(android,contains('createConfirmDeviceCredentialIntent'));
    expect(android,contains('finishAppLock(resultCode == Activity.RESULT_OK)'));
    expect(ios,contains('canEvaluatePolicy(.deviceOwnerAuthentication'));
    expect(ios,contains('evaluatePolicy(.deviceOwnerAuthentication'));
    expect(workflow,contains('android.permission.USE_BIOMETRIC'));
    expect(workflow,contains('NSFaceIDUsageDescription'));
    // Static native contracts are not physical fingerprint/Face ID tests.
  });
}
