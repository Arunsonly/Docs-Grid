# Point 4: shared Phone index cache

Point 1's storage-scoped scan coordinator owns the cache manager. Concurrent
same-scope/revision readers share one decoded immutable inventory; the
completed read retains only a weak reference. The existing full scan and
incremental update paths submit their validated immutable rows after UI
publication. The manager serializes writes, keeps only one newest pending
request, fences obsolete revisions and validates live grants/roots/boundary.
No timer, polling, extra isolate, extra retained JSON or additional database.
Same canonical list, equal volume metadata and the same successfully written
destinations can skip a redundant encode/write if both cache destinations
still exist. Failed/missing portable writes are retried on a later valid save.
Native temporary-file verification/publication is unchanged; an interrupted
provider operation cannot be guaranteed atomic. Cache is derived metadata,
not actual PDFs. On restart the live storage scan remains authoritative.
The unchanged check does not prove external file contents have not been
edited; scope and live scan validation remain necessary. No JSON schema,
SharedPreferences key, backup, Recent history algorithm, thumbnail, or
resource gate changes. Immediate writes are preserved, with coalescing only
while another operation is active (no artificial debounce delay).
