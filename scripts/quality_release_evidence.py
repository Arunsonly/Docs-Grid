#!/usr/bin/env python3
"""Fail closed on missing or regressed CI evidence. Scoped emulator budgets."""
import argparse
import json
import re
from pathlib import Path
from quality_coverage import MIN_TESTS, validate_application_coverage

# Passing CI #2014 baseline: 51.4% coverage, 635 tests/platform,
# TTID 3376/3839 ms, maximum PSS 105181 KiB, delta 1500 KiB.
MAX_TTID_P50_MS = 5500
MAX_TTID_P95_MS = 6500
MAX_TTFD_P95_MS = 12000
MAX_PSS_KIB = 163840
MAX_PSS_DELTA_KIB = 32768
MAX_APK_BYTES = 80000000

# These Linux-only tests already existed in the verified baseline. They must
# execute on Linux; macOS may skip exactly this set, never arbitrary tests.
MACOS_LINUX_ONLY = (
    "Desktop backup export refuses unavailable managed root",
    "Desktop sharing rejects unavailable managed archive root",
    "Desktop cleaning rejects unavailable managed archive root",
    "Desktop cannot publish an archive into iOS recovery storage",
    "Desktop loose-file recovery rejects unsupported scanning without data mutation",
    "Desktop external-folder export fails safely without deleting archive",
    "Selected source without verified snapshot or archive refuses desktop recovery",
    "Failed selected snapshot on desktop does not report imported files or fall back silently",
    "Desktop Grid open forwards exact URI and requires native acceptance: /tmp/docsgrid/policy.pdf / true",
    "Desktop Grid open forwards exact URI and requires native acceptance: /tmp/docsgrid/policy.pdf / false",
    "Desktop Grid open forwards exact URI and requires native acceptance: file:///tmp/docsgrid/policy.pdf / true",
    "Desktop Grid open forwards exact URI and requires native acceptance: file:///tmp/docsgrid/policy.pdf / false",
    "Desktop storage access never invokes Android or iOS folder pickers",
    "Desktop rejects unsupported storage mutation and discovery requests without invoking native methods",
    "First-launch storage inspection cannot succeed on desktop without native permission",
    "Desktop old-storage discovery never scans unrestricted directories",
    "Desktop portable data setup refuses to invent native writable destinations",
)

def test_evidence(log, system):
    # Expanded Flutter reporter: each test starts on a progress line; a skip
    # increments the ~ counter on the next progress line.
    previous = ""
    skipped = []
    count = 0
    summary = None
    for line in log.splitlines():
        match = re.match(r"^\s*\d+:\d+\s+\+(\d+)(?:\s+~(\d+))?(?:\s+-(\d+))?:\s*(.*)$", line)
        if not match:
            continue
        passed, skip, failed, name = match.groups()
        skip = int(skip or 0)
        if skip != count:
            if skip != count + 1 or not previous:
                return False
            skipped.append(previous)
            count = skip
        if failed and int(failed):
            return False
        if name == "All tests passed!":
            summary = int(passed)
        previous = name
    if summary is None:
        return False
    expected = MACOS_LINUX_ONLY if system == "macOS" else ()
    if len(skipped) != len(expected):
        return False
    if any(sum(name.endswith(item) for name in skipped) != 1 for item in expected):
        return False
    return summary >= MIN_TESTS - len(expected) and summary + len(skipped) >= MIN_TESTS

def require(condition, message, errors):
    if not condition:
        errors.append(message)

def validate(root, commit, source_root=Path('lib')):
    errors = []
    def load(relative):
        try:
            data = json.loads((root / relative).read_text())
            if not isinstance(data, dict):
                raise ValueError("expected JSON object")
            return data
        except (OSError, ValueError, TypeError) as exc:
            errors.append(f"Missing/invalid {relative}: {exc}")
            return {}
    def timing(data, name, median_limit, p95_limit):
        samples = data.get("samples_ms")
        valid = isinstance(samples, list) and len(samples) == 7 and all(
            type(x) is int and 0 < x <= 120000 for x in samples)
        require(valid and data.get("iterations") == 7, f"{name}: seven valid samples required", errors)
        if valid:
            ordered = sorted(samples)
            require(data.get("p50_ms") == ordered[3] and data.get("p95_ms") == ordered[-1],
                    f"{name}: inconsistent percentiles", errors)
            require(ordered[3] <= median_limit and ordered[-1] <= p95_limit,
                    f"{name} regression: median={ordered[3]}, p95={ordered[-1]} ms", errors)
    for system in ("Linux", "macOS"):
        try:
            validate_application_coverage(
                (root / f"docsgrid-coverage-{system}" / "lcov.info").read_text(), source_root)
            log = (root / f"docsgrid-quality-evidence-{system}" / "tests.txt").read_text()
            require(test_evidence(log, system), f"{system}: missing or reduced test count, or unexpected skipped tests", errors)
            analyzer = (root / f"docsgrid-quality-evidence-{system}" / "analyzer.txt").read_text()
            require(bool(analyzer.strip()) and "No issues found!" in analyzer and not re.search(r"\b(?:error|warning|info)\s+[•-]", analyzer),
                    f"{system}: analyzer findings or missing clean evidence", errors)
        except (OSError, ValueError) as exc:
            errors.append(f"{system}: missing/invalid test evidence: {exc}")
    apk = load("docsgrid-quality-evidence-Linux/apk-audit.json")
    cold = load("startup/cold-launch.json")
    full = load("startup/full-display.json")
    fresh = load("startup/fresh-grid.json")
    resources = load("startup/resources.json")
    upgrade = load("upgrade/upgrade.json")
    require(fresh.get("stage") == "passed" and fresh.get("empty_grid_visible") is True
            and fresh.get("grid_screen_seen") is True, "Fresh Grid not verified", errors)
    observed = fresh.get("observed_ms")
    require(type(observed) is int and 0 <= observed <= 18000, "Fresh Grid exceeded 18-second limit", errors)
    sha = apk.get("apk_sha256")
    require(isinstance(sha, str) and re.fullmatch(r"[a-f0-9]{64}", sha) is not None,
            "Missing valid APK SHA256", errors)
    require(type(apk.get("apk_bytes")) is int and 1024 < apk["apk_bytes"] <= MAX_APK_BYTES,
            "APK size regression/missing size", errors)
    for name, data in (("TTID", cold), ("TTFD", full)):
        require(data.get("git_commit") == commit and data.get("apk_sha256") == sha,
                f"{name}: wrong candidate or commit", errors)
    require(upgrade.get("status")=="passed" and upgrade.get("candidate_commit")==commit and
            upgrade.get("candidate_original_sha256")==sha and
            all(upgrade.get(k) is True for k in ("permanent_baseline_verified","previous_fixture_verified",
                "in_place_upgrade_verified","permission_recovery_verified","force_stop_relaunch_verified",
                "memory_trim_relaunch_verified","native_lock_enable_verified",
                "native_lock_cancel_verified","native_lock_unlock_verified")),
            "In-place upgrade/permission recovery evidence missing or incorrect", errors)
    require(type(upgrade.get("previous_version")) is int and type(upgrade.get("candidate_version")) is int
            and upgrade["previous_version"] < upgrade["candidate_version"], "APK upgrade version did not increase", errors)
    timing(cold, "TTID", MAX_TTID_P50_MS, MAX_TTID_P95_MS)
    require(full.get("metric") == "Android reportFullyDrawn", "TTFD: wrong readiness metric", errors)
    timing(full, "TTFD", MAX_TTFD_P95_MS, MAX_TTFD_P95_MS)
    samples = resources.get("samples")
    valid = isinstance(samples, list) and len(samples) == 16 and all(
        isinstance(x, dict) and type(x.get("pss_kib")) is int and x["pss_kib"] > 0 for x in samples)
    require(valid and resources.get("status") == "measured" and resources.get("cycles") == 15,
            "Missing 15-cycle resource evidence", errors)
    if valid:
        values = [x["pss_kib"] for x in samples]
        delta = values[-1] - values[0]
        require(max(values) <= MAX_PSS_KIB and delta <= MAX_PSS_DELTA_KIB,
                f"PSS regression: peak={max(values)}, delta={delta} KiB", errors)
        require(resources.get("pss_delta_kib") == delta, "Inconsistent PSS delta", errors)
    idle = resources.get("idle_samples")
    require(isinstance(idle,list) and len(idle)==3,
            "Missing three idle resource observations", errors)
    # No historical CPU baseline exists. Require measurable evidence, without
    # inventing a baseline or equating emulator counters to physical battery.
    cpu = resources.get("cpu_samples_available")
    require(type(cpu) is int and cpu > 0,"CPU measurements unavailable",errors)
    return {"status": "failed" if errors else "passed", "errors": errors,
            "scope": "Measured Dart coverage and Android emulator budgets; not real-device battery or heap-leak certification"}

def main():
    p = argparse.ArgumentParser()
    p.add_argument("--root", type=Path, required=True)
    p.add_argument("--commit", required=True)
    p.add_argument("--output", type=Path, required=True)
    a = p.parse_args()
    result = validate(a.root, a.commit)
    a.output.parent.mkdir(parents=True, exist_ok=True)
    a.output.write_text(json.dumps(result, indent=2) + "\n")
    print(json.dumps(result, indent=2))
    if result["errors"]:
        raise SystemExit(1)

if __name__ == "__main__":
    main()
