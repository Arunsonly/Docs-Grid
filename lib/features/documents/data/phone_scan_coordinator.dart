import 'dart:async';

import 'package:flutter/widgets.dart';

import 'phone_refresh_queue.dart';
import 'phone_index_cache.dart';
import 'phone_resource_policy.dart';

/// One event-driven executor per storage service. No background isolate,
/// persistent timer, or polling. Existing bounded observer queues are the
/// source of pending work. Jobs share a result only for the same scope and
/// revision; unlike jobs wait for the running operation to release its lease.
class PhoneScanCoordinator {
  static final _services = Expando<PhoneScanCoordinator>('phone scan');
  static PhoneScanCoordinator forStorage(Object storage) =>
      _services[storage] ??= PhoneScanCoordinator();

  int _clients = 0;
  int _revision = 0;
  int _sequence = 0;
  int _lastCompletedSequence = 0;
  _ScanFlight? _active;
  _ScanFlight? _current;

  /// A single bounded observer backlog for the Android Home/Phone pair.
  final refreshQueue = PhoneRefreshQueue();
  final resources = PhoneResourcePolicy();
  late final indexCache = PhoneIndexCache(resources: resources);
  WidgetsBinding? _resourceBinding;
  bool resumePending = false;
  bool _refreshBusy = false;
  final _publications = StreamController<Object>.broadcast(sync: true);
  final _refreshReleased = StreamController<void>.broadcast(sync: true);
  Stream<Object> get publications => _publications.stream;
  Stream<void> get refreshReleased => _refreshReleased.stream;

  int get revision => _revision;
  bool tryBeginRefresh() {
    if (_refreshBusy) return false;
    _refreshBusy = true;
    return true;
  }

  void endRefresh() {
    _refreshBusy = false;
    _refreshReleased.add(null);
  }

  /// Publication is synchronous and not retained by the bus. A stale
  /// operation may finish, but cannot replace the other tab's inventory.
  bool publish(Object value, {required int revision, required int sequence}) {
    if (revision != _revision || !isLatest(sequence)) return false;
    _publications.add(value);
    return true;
  }

  void attach({WidgetsBinding? binding}) {
    _clients++;
    if (binding != null && _resourceBinding == null) {
      _resourceBinding = binding;
      binding.addObserver(resources);
      final state = binding.lifecycleState;
      // Detached before the first view is attached is not background work.
      if (state != null && state != AppLifecycleState.detached) {
        resources.didChangeAppLifecycleState(state);
      }
    }
  }

  void detach() {
    if (_clients == 0) return;
    if (--_clients == 0) {
      _resourceBinding?.removeObserver(resources);
      _resourceBinding = null;
      resources.reset();
      invalidate();
      refreshQueue.take();
      indexCache.clear();
      resumePending = false;
    }
  }

  /// Storage notices, grant changes and explicit refreshes invalidate reuse.
  /// Running native operations are not falsely declared cancelled. Their
  /// consumers can finish safely, but their result cannot seed a later job.
  void invalidate() {
    _revision++;
    _current = null;
    indexCache.invalidateRead();
  }

  bool isLatest(int sequence) => sequence >= _lastCompletedSequence;

  Future<PhoneScanReceipt<T>> run<T extends Object>({
    required String key,
    required Future<T> Function() work,
    bool reuseCurrent = false,
    bool Function(T)? retain,
  }) async {
    while (true) {
      final revision = _revision;
      final running = _active;
      if (running != null) {
        if (running.key == key && running.revision == revision) {
          return PhoneScanReceipt<T>(
            (await running.future) as T, running.sequence, running.revision,
          );
        }
        // A failed operation must never poison the next queued operation.
        try { await running.future; } catch (_) {}
        continue;
      }

      final current = _current;
      if (reuseCurrent && current != null &&
          current.key == key && current.revision == revision) {
        return PhoneScanReceipt<T>(
          (await current.future) as T, current.sequence, current.revision,
        );
      }

      // A new operation supersedes any retained baseline; do not keep an
      // older full result alive across a later change query or scope change.
      _current = null;
      final done = Completer<Object>();
      final flight = _ScanFlight(key, revision, ++_sequence, done.future);
      _active = flight;
      // A listener is installed before starting even a synchronously
      // throwing callback. No unhandled asynchronous error is left behind.
      final result = done.future.then((value) =>
          PhoneScanReceipt<T>(value as T, flight.sequence, revision));
      unawaited(() async {
        try {
          final value = await work();
          _lastCompletedSequence = flight.sequence;
          if (_clients > 0 && revision == _revision &&
              retain != null && retain(value)) {
            _current = flight;
          }
          done.complete(value);
        } catch (error, stack) {
          done.completeError(error, stack);
        } finally {
          if (identical(_active, flight)) _active = null;
        }
      }());
      return result;
    }
  }
}

class PhoneScanReceipt<T extends Object> {
  const PhoneScanReceipt(this.value, this.sequence, this.revision);
  final T value;
  final int sequence;
  final int revision;
}

class _ScanFlight {
  const _ScanFlight(this.key, this.revision, this.sequence, this.future);
  final String key;
  final int revision;
  final int sequence;
  final Future<Object> future;
}
