#!/usr/bin/env python3
"""Android disposable-emulator resource sampling; not heap-leak proof."""
import argparse
import json
import math
import statistics
from pathlib import Path
import re
import time
from benchmark_android_cold_launch import adb, PACKAGE, ACTIVITY
from smoke_android_fresh_grid import nodes, label, tap

def proc_cpu_snapshot(pid):
    # /proc counters are measured only on the disposable emulator.
    # Parse after the final ')' because the comm field may contain spaces.
    raw = adb("shell", "cat", f"/proc/{pid}/stat")
    close = raw.rfind(")")
    if close < 0 or raw.split(" ", 1)[0] != pid:
        raise ValueError("Unexpected process stat")
    fields = raw[close+1:].split()
    process_ticks = int(fields[11]) + int(fields[12])
    start_ticks = int(fields[19])
    rows = adb("shell", "cat", "/proc/stat").splitlines()
    total = next(row.split()[1:9] for row in rows if row.startswith("cpu "))
    cores = sum(bool(re.match(r"^cpu\d+\s", row)) for row in rows)
    if len(total) != 8 or cores < 1:
        raise ValueError("Incomplete system CPU counters")
    return process_ticks, start_ticks, sum(map(int, total)), cores

def measure_proc_cpu():
    pid = adb("shell", "pidof", PACKAGE).split()
    if len(pid) != 1:
        return None
    try:
        first = proc_cpu_snapshot(pid[0])
        time.sleep(1)
        second = proc_cpu_snapshot(pid[0])
        if adb("shell", "pidof", PACKAGE).split() != pid:
            return None
        if first[1] != second[1] or first[3] != second[3]:
            return None
        process_delta = second[0] - first[0]
        total_delta = second[2] - first[2]
        if process_delta < 0 or total_delta <= 0 or process_delta > total_delta:
            return None
        return 100.0 * first[3] * process_delta / total_delta
    except (RuntimeError, ValueError, IndexError, StopIteration):
        return None

def parse_memory(memory):
    """Parse only explicitly reported PSS values, never guess heap ownership."""
    match = re.search(r"TOTAL PSS:\s*(\d+)", memory)
    if not match:
        match = re.search(r"^\s*TOTAL\s+(\d+)", memory, re.M)
    if not match:
        raise RuntimeError("Could not read application PSS")
    summary = memory.split("App Summary", 1)
    categories = {}
    if len(summary) == 2:
        for name in ("Java Heap", "Native Heap", "Code", "Stack", "Graphics",
                     "Private Other", "System"):
            row = re.search(r"^\s*" + re.escape(name) + r":\s*(\d+)\b",
                            summary[1], re.M)
            if row:
                categories[name] = int(row.group(1))
    return {"pss_kib": int(match.group(1)),
            "app_summary_pss_kib": categories}


def sample_memory():
    started = time.monotonic_ns()
    memory = adb("shell", "dumpsys", "meminfo", PACKAGE)
    finished = time.monotonic_ns()
    return {**parse_memory(memory), "memory_start_ns": started,
            "memory_end_ns": finished}


def sample(*, activity_profile=False):
    if activity_profile:
        measured = sample_memory()
        memory = None
    else:
        memory = adb("shell", "dumpsys", "meminfo", PACKAGE)
        measured = {"pss_kib": parse_memory(memory)["pss_kib"]}
    cpu = adb("shell", "dumpsys", "cpuinfo")
    match_cpu = re.search(r"([\d.]+)%\s+\d+/" + re.escape(PACKAGE) + r"(?:\s*:|\s)", cpu)
    cpu_percent = float(match_cpu.group(1)) if match_cpu else None
    if cpu_percent is None:
        pid = adb("shell", "pidof", PACKAGE).split()
        if len(pid) == 1:
            try:
                top = adb("shell", "top", "-b", "-n", "2", "-d", "1", "-p", pid[0], timeout=15)
                index = None
                for line in top.splitlines():
                    fields = line.split()
                    if fields and fields[0] == "PID":
                        index = next((i for i, f in enumerate(fields) if f in ("%CPU", "CPU%")), None)
                    elif fields and fields[0] == pid[0] and index is not None and len(fields) > index:
                        cpu_percent = float(fields[index].rstrip("%"))
            except (RuntimeError, ValueError):
                pass
    if cpu_percent is None:
        cpu_percent = measure_proc_cpu()
    if cpu_percent is not None and (not math.isfinite(cpu_percent) or cpu_percent < 0):
        raise RuntimeError("Invalid CPU sample")
    return {**measured, "cpu_percent_sample": cpu_percent}

def select(name, ordinal):
    target = f"{name} Tab {ordinal} of 3"
    deadline = time.monotonic() + 20
    while time.monotonic() < deadline:
        matches = [n for n in nodes()
                   if " ".join(label(n).split()).casefold() == target.casefold()
                   and n.get("enabled", "true") == "true"]
        if len(matches) > 1:
            matches = [n for n in matches if n.get("clickable") == "true"]
        if len(matches) == 1:
            tap(matches[0])
            time.sleep(0.8)
            return
        time.sleep(0.3)
    raise RuntimeError("Could not identify unique navigation tab: " + target)

def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--output", type=Path, required=True)
    args = parser.parse_args()
    if adb("shell", "getprop", "ro.kernel.qemu") != "1":
        raise RuntimeError("Resource test requires disposable emulator")
    report = {"scope": "empty-library repeated tab navigation, PSS and sampled CPU; no leak or battery certification",
              "samples": [], "status": "incomplete"}
    args.output.parent.mkdir(parents=True, exist_ok=True)
    try:
        adb("shell", "am", "start", "-W", "-n", ACTIVITY)
        time.sleep(2)
        pid = adb("shell", "pidof", PACKAGE)
        if not pid:
            raise RuntimeError("Application process is missing")
        select("Home", 2)
        report["samples"].append(sample())
        for cycle in range(15):
            select("Phone", 1)
            select("Grid", 3)
            select("Home", 2)
            if adb("shell", "pidof", PACKAGE) != pid:
                raise RuntimeError("Application process restarted during navigation")
            report["samples"].append(sample())
        # Idle observations are separate from transition-heavy tab samples.
        time.sleep(5)
        idle = []
        for _ in range(3):
            idle.append(sample())
            time.sleep(2)
        report["idle_samples"] = idle
        idle_cpu = [s["cpu_percent_sample"] for s in idle if s["cpu_percent_sample"] is not None]
        report["idle_cpu_median_percent"] = statistics.median(idle_cpu) if idle_cpu else None
        report["cpu_samples_available"] = sum(s["cpu_percent_sample"] is not None
                                              for s in report["samples"] + idle)
        # Emulator energy counters do not represent physical battery drain.
        battery = adb("shell", "dumpsys", "batterystats", PACKAGE)
        report["emulator_battery_diagnostic_available"] = bool(battery.strip())
        report["battery_scope"] = "emulator diagnostics only; physical energy testing required"
        if report["cpu_samples_available"] == 0:
            raise RuntimeError("No measured CPU samples; emulator counters unavailable")
        report["status"] = "measured"
        report["cycles"] = 15
        report["pss_delta_kib"] = report["samples"][-1]["pss_kib"] - report["samples"][0]["pss_kib"]
    except Exception as error:
        report["error"] = str(error)
        raise
    finally:
        args.output.write_text(json.dumps(report, indent=2) + "\n")
        print(json.dumps(report, indent=2))

if __name__ == "__main__":
    main()
