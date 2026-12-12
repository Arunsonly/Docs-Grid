"""Host-side phase attribution for the existing installed-APK workload.

PSS samples are process-wide observations, not allocations attributable to a
Dart function. Intervals that cross a phase boundary are not attributed.
Explicit end checkpoints cover short activities; they are diagnostics, not
replacements for the pre-existing aggregate gate's sample series.
"""
import time


class ActivityMemoryProfile:
    def __init__(self):
        self.phases = []
        self.checkpoints = []
        self.errors = []

    def begin(self, name, *, process_epoch=0, now=None):
        stamp = time.monotonic_ns() if now is None else now
        if self.phases and self.phases[-1]["end_ns"] is None:
            self.phases[-1]["end_ns"] = stamp
        self.phases.append({"activity": name, "process_epoch": process_epoch,
                            "start_ns": stamp, "end_ns": None})

    def end(self, *, now=None):
        if self.phases and self.phases[-1]["end_ns"] is None:
            self.phases[-1]["end_ns"] = time.monotonic_ns() if now is None else now

    def checkpoint(self, measure):
        # No forced GC, waiting for memory to drop, or replacement of samples.
        if not self.phases:
            return
        try:
            self.checkpoints.append(measure())
        except Exception as exc:
            self.errors.append({"activity": self.phases[-1]["activity"],
                                "error": str(exc)})

    def summarize(self, samples):
        assigned = [[] for _ in self.phases]
        unattributed = 0
        for origin, group in (("periodic", samples), ("checkpoint", self.checkpoints)):
            for sample in group:
                start = sample.get("memory_start_ns")
                end = sample.get("memory_end_ns")
                if type(start) is not int or type(end) is not int or start > end:
                    unattributed += 1
                    continue
                match = next((i for i, phase in enumerate(self.phases)
                              if phase["end_ns"] is not None and
                              phase["start_ns"] <= start <= end <= phase["end_ns"]), None)
                if match is None:
                    unattributed += 1
                    continue
                assigned[match].append({**sample, "origin": origin})
        rows = []
        previous = None
        for phase, observations in zip(self.phases, assigned):
            observations.sort(key=lambda item: item["memory_start_ns"])
            row = {**phase, "sample_count": len(observations),
                   "periodic_sample_count": sum(s["origin"] == "periodic" for s in observations),
                   "status": "measured" if observations else "NOT_SAMPLED"}
            if observations:
                first, last = observations[0], observations[-1]
                peak = max(observations, key=lambda item: item["pss_kib"])
                row.update({"first_pss_kib": first["pss_kib"],
                            "last_pss_kib": last["pss_kib"],
                            "observed_peak_pss_kib": peak["pss_kib"],
                            "within_phase_delta_kib": last["pss_kib"] - first["pss_kib"],
                            "first_app_summary_pss_kib": first.get("app_summary_pss_kib", {}),
                            "last_app_summary_pss_kib": last.get("app_summary_pss_kib", {}),
                            "peak_app_summary_pss_kib": peak.get("app_summary_pss_kib", {})})
                if previous is not None and previous[0] == phase["process_epoch"]:
                    row["delta_from_previous_phase_kib"] = last["pss_kib"] - previous[1]
                previous = (phase["process_epoch"], last["pss_kib"])
            else:
                # Never pretend a later sample came from an unobserved phase.
                previous = None
            rows.append(row)
        return {"scope": "process-wide sampled PSS by host workload interval; not causal Dart heap attribution",
                "activities": rows, "unattributed_sample_count": unattributed,
                "checkpoint_errors": self.errors,
                "checkpoint_samples": self.checkpoints}
