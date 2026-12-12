import 'dart:async';

import 'package:docs_grid/features/documents/data/phone_resource_policy.dart';
import 'package:docs_grid/features/documents/data/phone_scan_batch_budget.dart';
import 'package:docs_grid/features/documents/data/phone_scan_coordinator.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('normal policy leaves prior budgets unchanged; pressure coalesces', () {
    var now = 0;
    final policy = PhoneResourcePolicy(monotonicMilliseconds: () => now);
    addTearDown(policy.dispose);
    var notices = 0;
    policy.addListener(() => notices++);
    expect(policy.scanLimit, 128);
    expect(policy.jsonLimit, 256);
    expect(policy.allowOptionalMaintenance, isTrue);
    policy.didHaveMemoryPressure();
    expect(policy.scanLimit, 32);
    expect(policy.jsonLimit, 64);
    expect(policy.allowOptionalMaintenance, isFalse);
    now = 29000;
    policy.didHaveMemoryPressure();
    expect(notices, 1);
    now = 30000;
    expect(policy.underPressure, isTrue);
    now = 59000;
    expect(policy.restricted, isFalse);
    expect(policy.scanLimit, 128);
    expect(policy.jsonLimit, 256);
    policy.didHaveMemoryPressure();
    expect(notices, 2);
    policy.reset();
    expect(policy.restricted, isFalse);
  });

  test('inactive is not background; hidden warning remains through resume', () {
    var now = 0;
    final policy = PhoneResourcePolicy(monotonicMilliseconds: () => now);
    addTearDown(policy.dispose);
    policy.didChangeAppLifecycleState(AppLifecycleState.inactive);
    expect(policy.restricted, isFalse);
    policy.didChangeAppLifecycleState(AppLifecycleState.hidden);
    expect(policy.underPressure, isFalse);
    expect(policy.scanLimit, 64);
    expect(policy.jsonLimit, 128);
    policy.didChangeAppLifecycleState(AppLifecycleState.paused);
    policy.didHaveMemoryPressure();
    now = 120000;
    expect(policy.underPressure, isTrue);
    policy.didChangeAppLifecycleState(AppLifecycleState.resumed);
    expect(policy.underPressure, isTrue);
    now += 30000;
    expect(policy.restricted, isFalse);
    policy.didChangeAppLifecycleState(AppLifecycleState.detached);
    expect(policy.restricted, isTrue);
    policy.didChangeAppLifecycleState(AppLifecycleState.resumed);
    expect(policy.restricted, isFalse);
    policy.didHaveMemoryPressure();
    policy.didChangeAppLifecycleState(AppLifecycleState.hidden);
    now += 90000;
    expect(policy.underPressure, isTrue);
    policy.reset();
    expect(policy.restricted, isFalse);
  });

  test('in-flight scan responds at a boundary and grows back without losing entries', () {
    var now = 0;
    final policy = PhoneResourcePolicy(monotonicMilliseconds: () => now);
    addTearDown(policy.dispose);
    final budget = PhoneScanBatchBudget(ceiling: () => policy.scanLimit);
    for (var i = 0; i < 64; i++) {
      budget.record(1000);
    }
    expect(budget.limit, 128);
    for (var i = 0; i < 40; i++) {
      expect(budget.record(1000), isFalse);
    }
    policy.didHaveMemoryPressure();
    expect(budget.limit, 32);
    expect(budget.record(1000), isTrue);
    expect(budget.limit, 32);
    now = 30000;
    for (var i = 0; i < 31; i++) {
      expect(budget.record(1000), isFalse);
    }
    expect(budget.record(1000), isTrue);
    expect(budget.limit, 64);
  });

  testWidgets('one observer across clients; pressure preserves queued and active work',
      (tester) async {
    final coordinator = PhoneScanCoordinator();
    coordinator.attach(binding: tester.binding);
    coordinator.attach(binding: tester.binding);
    addTearDown(() {
      coordinator.detach();
      coordinator.detach();
    });
    coordinator.resources.reset();
    final revision = coordinator.revision;
    final gate = Completer<int>();
    final work = coordinator.run(key: 'full:a', work: () => gate.future,
        retain: (_) => true);
    coordinator.refreshQueue.add(null);
    tester.binding.handleMemoryPressure();
    expect(coordinator.resources.underPressure, isTrue);
    expect(coordinator.revision, revision);
    expect(coordinator.refreshQueue.hasPending, isTrue);
    gate.complete(10);
    expect((await work).value, 10);
    expect((await coordinator.run(key: 'full:a', reuseCurrent: true,
        work: () async => 20)).value, 10);
    coordinator.detach();
    coordinator.resources.reset();
    tester.binding.handleMemoryPressure();
    expect(coordinator.resources.underPressure, isTrue);
    coordinator.detach();
    tester.binding.handleMemoryPressure();
    expect(coordinator.resources.restricted, isFalse);
  });
}
