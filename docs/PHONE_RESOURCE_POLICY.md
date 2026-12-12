# Point 6 — OS-driven Phone resource policy

One resource policy belongs to Point 1's existing storage-scoped coordinator.
Its Flutter WidgetsBindingObserver is registered once across mounted clients
and removed when the last client detaches. No timer, new isolate, service,
periodic RAM reading or forced garbage collection. Flutter's memory-pressure
callback is best effort, not a reliable indicator of all native allocations.
Hidden/paused/detached lifecycle signals indicate visibility, not low RAM.
Inactive is ignored. Repeated warnings extend a 30-second monotonic cooldown;
if warned while hidden, retain that restriction into the next resume.
The next work boundary checks the clock; expiry is a bounded trial of normal
operation, not evidence that system memory has recovered.

Normal: existing 16–128 adaptive scan entries and 256-record JSON chunks.
Background: cap 64 scan entries and 128 JSON records.
Warning: cap 32 scan entries and 64 JSON records. Gradual scan growth uses the
existing measured-time algorithm on recovery. No arbitrary PSS thresholds.
The scan cap is a cooperative yield budget, not a limit on inventory size or
a guarantee about allocation size. The cache cap bounds one encoding chunk,
not the existing native portable-transfer allocation. Neither skips records.

Required live events, queries, master inventory, user operations, validated
writes and resume reconciliation keep their existing execution paths and
revision fences. Optional derived selected-folder preview cache writes are
skipped during restriction; they can be recreated on a subsequent normal
folder interaction. This is not the thumbnail cache. Release only obsolete
source-mismatched derived browser references; never flush active views or
force rescans. No new priority/preemption engine or Point 5 broad refactor.
Existing single-flight and bounded event queues remain authoritative.

Tests: deterministic clock and pressure/visibility transitions, dynamic
scan budgets, verified JSON under pressure, observer registration lifetime,
queued work/revision safety, real filesystem discovery and rename/move.
Normal Android 11/14 virtual resource gates remain unchanged; actual native
memory-pressure delivery and physical device battery/low-memory endurance
still require separate device evidence.
