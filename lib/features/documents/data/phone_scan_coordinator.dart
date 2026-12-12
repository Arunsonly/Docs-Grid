import 'dart:async';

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

  void attach() => _clients++;

  void detach() {
    if (_clients == 0) return;
    if (--_clients == 0) invalidate();
  }

  /// Storage notices, grant changes and explicit refreshes invalidate reuse.
  /// Running native operations are not falsely declared cancelled. Their
  /// consumers can finish safely, but their result cannot seed a later job.
  void invalidate() {
    _revision++;
    _current = null;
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
