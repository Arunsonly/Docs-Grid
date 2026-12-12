import 'dart:async';

import 'package:docs_grid/features/documents/data/phone_scan_coordinator.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('same revision and scope join one full operation', () async {
    final coordinator = PhoneScanCoordinator()..attach();
    final gate = Completer<List<int>>();
    var calls = 0;
    Future<List<int>> work() {
      calls++;
      return gate.future;
    }
    final home = coordinator.run(key: 'full:a', work: work,
        retain: (_) => true);
    final phone = coordinator.run(key: 'full:a', work: work);
    expect(calls, 1);
    gate.complete([1, 2]);
    final a = await home;
    final b = await phone;
    expect(identical(a.value, b.value), isTrue);
    final cached = await coordinator.run(key: 'full:a', work: work,
        reuseCurrent: true);
    expect(identical(cached.value, a.value), isTrue);
    expect(calls, 1);
    coordinator.detach();
  });

  test('changed revision cannot join or reuse obsolete full result', () async {
    final coordinator = PhoneScanCoordinator()..attach();
    final gate = Completer<int>();
    final old = coordinator.run(key: 'full:a', work: () => gate.future,
        retain: (_) => true);
    coordinator.invalidate();
    var calls = 0;
    final fresh = coordinator.run(key: 'full:a', work: () async => ++calls + 20,
        retain: (_) => true);
    expect(calls, 0);
    gate.complete(1);
    final first = await old;
    final second = await fresh;
    expect(second.value, 21);
    expect(coordinator.isLatest(first.sequence), isFalse);
    expect(coordinator.isLatest(second.sequence), isTrue);
    expect((await coordinator.run(key: 'full:a', work: () async => 99,
        reuseCurrent: true)).value, 21);
  });

  test('different scopes and delta queries never share or overlap', () async {
    final coordinator = PhoneScanCoordinator()..attach();
    final gate = Completer<int>();
    final full = coordinator.run(key: 'full:a', work: () => gate.future);
    var deltaStarted = false;
    final delta = coordinator.run(key: 'delta:a', work: () async {
      deltaStarted = true;
      return 'delta';
    });
    expect(deltaStarted, isFalse);
    gate.complete(7);
    expect((await full).value, 7);
    expect((await delta).value, 'delta');
    expect(deltaStarted, isTrue);
    expect((await coordinator.run(key: 'full:b', work: () async => 8,
        reuseCurrent: true)).value, 8);
  });

  test('a newer change query drops an older reusable baseline', () async {
    final coordinator = PhoneScanCoordinator()..attach();
    await coordinator.run(key: 'full:a', work: () async => 1,
        retain: (_) => true);
    final gate = Completer<int>();
    final delta = coordinator.run(key: 'delta:a', work: () => gate.future);
    var freshCalls = 0;
    final fresh = coordinator.run(key: 'full:a', reuseCurrent: true,
        work: () async => ++freshCalls + 8);
    expect(freshCalls, 0);
    gate.complete(2);
    await delta;
    expect((await fresh).value, 9);
    expect(freshCalls, 1);
  });

  test('failed operation releases the executor and allows recovery', () async {
    final coordinator = PhoneScanCoordinator()..attach();
    final gate = Completer<int>();
    final broken = coordinator.run(key: 'full:a', work: () => gate.future);
    final checked = expectLater(broken, throwsStateError);
    final next = coordinator.run(key: 'full:b', work: () async => 4);
    gate.completeError(StateError('provider failed'));
    await checked;
    expect((await next).value, 4);
  });

  test('last client detaches, retained result is not reused on reopen', () async {
    final coordinator = PhoneScanCoordinator()..attach();
    await coordinator.run(key: 'full:a', work: () async => 1,
        retain: (_) => true);
    coordinator.detach();
    coordinator.attach();
    expect((await coordinator.run(key: 'full:a', work: () async => 2,
        reuseCurrent: true)).value, 2);
  });

  test('one refresh lease across tab switches, with a shared bounded queue', () {
    final coordinator = PhoneScanCoordinator()..attach()..attach();
    expect(coordinator.tryBeginRefresh(), isTrue);
    coordinator.refreshQueue.add(null);
    expect(coordinator.tryBeginRefresh(), isFalse);
    expect(coordinator.refreshQueue.hasPending, isTrue);
    coordinator.endRefresh();
    expect(coordinator.tryBeginRefresh(), isTrue);
    expect(coordinator.refreshQueue.take().requiresFullRefresh, isTrue);
    expect(coordinator.refreshQueue.hasPending, isFalse);
    coordinator.endRefresh();
    coordinator.detach();
    coordinator.detach();
  });

  test('publication shares identity and rejects invalidated revisions', () async {
    final coordinator = PhoneScanCoordinator()..attach();
    final seen = <Object>[];
    final listener = coordinator.publications.listen(seen.add);
    final receipt = await coordinator.run(key: 'full:a',
        work: () async => [1, 2]);
    expect(coordinator.publish(receipt.value, revision: receipt.revision,
        sequence: receipt.sequence), isTrue);
    expect(identical(seen.single, receipt.value), isTrue);
    coordinator.invalidate();
    expect(coordinator.publish(receipt.value, revision: receipt.revision,
        sequence: receipt.sequence), isFalse);
    expect(seen, hasLength(1));
    await listener.cancel();
    coordinator.detach();
  });

  test('partial result never becomes reusable complete baseline', () async {
    final coordinator = PhoneScanCoordinator()..attach();
    await coordinator.run(key: 'full:a', work: () async => false,
        retain: (complete) => complete);
    expect((await coordinator.run(key: 'full:a', work: () async => true,
        reuseCurrent: true)).value, isTrue);
  });
}
