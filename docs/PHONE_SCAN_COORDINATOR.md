# Phone scan coordination (Point 1)

Home and Phone now share a storage-service-scoped event-driven executor for
the full PDF scan pipeline and precise native change queries. Full results
are immutable snapshots; a matching in-flight job can be joined, and a
completed verified Android result can be reused on the first visit to another
tab if no storage event or resume invalidated it. Grant/root/boundary checks
are repeated before final UI adoption. Different jobs wait for the active
lease; errors release the lease. No permanent thread, timer, or service is
introduced. Existing bounded observer hint queues and native permission rules
remain in force. A result is not retained when the last client detaches.

This is an incremental coordinator integration, not a replacement of every
existing screen-level refresh path. Per-screen delta application, observer
queues and UI state remain; scope/sequence checks prevent an older completed
operation from overwriting a newer completed one. In-flight native work is
not falsely treated as cancelled. Existing cooperative scanner yields remain.
True end-to-end live-event preemption, one global event queue and per-stage
cancellation/recovery need further validation/integration before describing
the entire design as complete.

No SQLite migration, compact metadata conversion, thumbnail change, Recent
history redesign or JSON format change. No changed limits. Verify existing
CI, API 30/34 10k-PDF/50k-entry workloads, live events, resource budgets,
startup and upgrade. Emulator CPU and battery diagnostics are proxies, not
physical battery certification.

## Shared observer backlog follow-up

Android Home and Phone consume one bounded change queue and resume flag; a refresh lease prevents a tab transition from launching two event pipelines. Complete current-revision publications share the same immutable list with already-authorized matching-scope tabs; stale publications trigger reconciliation. The publication bus does not retain historical snapshots. Avoid an extra intermediate Android inventory publication before final scope validation. No changes to metadata representation, Recent algorithms, JSON format, view/thumbnail cache or resource budgets. Native cancellation and full priority preemption remain unimplemented; test the integration on both emulator APIs. This targets duplicated work but is not a measured PSS improvement until CI reports it.
