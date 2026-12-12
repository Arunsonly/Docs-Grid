# Activity-wise RAM profiling

The existing Android API 30/34 virtual-device job now reports host workload
intervals using process-wide Android PSS. The 160 MiB peak and 32 MiB retained
delta checks keep their original sample definition and assertions. Existing
functional, startup and upgrade checks remain mandatory. No production app
code or dependencies are changed.

The continuous active/idle sampler records memory collection timestamps and
Android App Summary PSS categories where supplied by dumpsys meminfo.
Explicit end checkpoints sample short activities and background/resume and
restart. Samples crossing a phase boundary are not attributed; unavailable
categories are omitted and unsampled intervals are reported, never invented.
A restart has a separate process epoch. Checkpoints add diagnostic ADB work,
so compare subsequent runs using this same harness rather than treating
historical timings as exactly equivalent. Aggregate gate samples remain
separate from diagnostic checkpoints.

Both successful and failed runs print total RAM evidence and per-activity
RAM evidence in job logs and upload discovery.json. Per interval: first,
last and observed peak PSS, sample count, delta, and Android-reported Java,
native, graphics and other categories when available. Failure before a
stage is reached is not evidence for that stage. The existing resource gate
is evaluated before restart, so a failed RAM gate leaves restart untested.

Host phases include launch, loaded discovery and initial search, single
search, live create/rename/move/delete, broad search, navigation, background,
resume, idle and restart recovery. MediaStore, direct traversal, internal
index creation, Recent and JSON processing can overlap inside these phases;
the release APK does not expose those internal boundaries or Dart heap
allocations. These are not individually attributed by this first profiling
pass. A separate opt-in instrumented profile build would be needed for
internal operation and Dart allocation attribution; its memory is not the
release gate. Emulator PSS is sampled process-wide, not physical battery
energy or a memory-leak diagnosis.
