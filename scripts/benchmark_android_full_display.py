#!/usr/bin/env python3
"""Official Android fully-drawn launch time, on the normal release APK only."""
import argparse
import json
import os
from pathlib import Path
import re
import time
from benchmark_android_cold_launch import ACTIVITY, PACKAGE, adb, file_sha256, parse_ttid, summarize

# ActivityTaskManager formats durations as +3s123ms, +812ms, etc.
DURATION = re.compile(r"\+?(?:(\d+)m)?(?:(\d+)s)?(?:(\d+)ms)?$")
FULL = re.compile(r"Fully drawn\s+" + re.escape(PACKAGE) + r"/\S+:\s*(\+?\S+)")

def parse_full_display(log):
    # A system report without the app's readiness marker is not evidence of
    # this app-defined full display. Reject ambiguous/early framework reports.
    marker = False
    values = []
    for line in log.splitlines():
        if "DocsGridFullDisplay" in line and "core_home_ready" in line:
            marker = True
        match = FULL.search(line)
        if match:
            if not marker:
                raise ValueError("Android reported fully drawn before core Home readiness")
            duration = DURATION.fullmatch(match.group(1))
            if not duration or not any(duration.groups()):
                raise ValueError("Invalid fully-drawn duration")
            minute, second, ms = (int(x or 0) for x in duration.groups())
            value = minute * 60000 + second * 1000 + ms
            if not 0 < value < 120000:
                raise ValueError("Implausible full display time")
            values.append(value)
    if len(values) > 1:
        raise ValueError("Ambiguous fully-drawn events")
    return values[0] if values else None

def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--apk", required=True, type=Path)
    parser.add_argument("--output", required=True, type=Path)
    args = parser.parse_args()
    if adb("shell", "getprop", "ro.kernel.qemu") != "1":
        raise RuntimeError("Full display test requires disposable emulator")
    if not args.apk.is_file() or not adb("shell", "pm", "path", PACKAGE).startswith("package:"):
        raise RuntimeError("Candidate must already be installed by TTID benchmark")
    args.output.parent.mkdir(parents=True, exist_ok=True)
    samples = []
    report = {"metric": "Android reportFullyDrawn", "git_commit": os.getenv("GITHUB_SHA", "not specified"),
              "apk_sha256": file_sha256(args.apk), "dataset": "unlocked empty emulator",
              "scope": "Authoritative Home page, summary, recent, preferences and enabled Home cards rendered; no background Phone scan"}
    try:
        for i in range(8):
            adb("shell", "am", "force-stop", PACKAGE)
            adb("logcat", "-c")
            ttid = parse_ttid(adb("shell", "am", "start", "-S", "-W", "-a",
                    "android.intent.action.MAIN", "-c", "android.intent.category.LAUNCHER", "-n", ACTIVITY))
            deadline = time.monotonic() + 30
            value = None
            while time.monotonic() < deadline:
                value = parse_full_display(adb("logcat", "-d", "-v", "brief",
                    "ActivityTaskManager:I", "DocsGridFullDisplay:I", "*:S"))
                if value is not None:
                    break
                time.sleep(0.4)
            if value is None or value < ttid or not adb("shell", "pidof", PACKAGE):
                raise RuntimeError("Missing, premature or invalid full display sample")
            if i:
                samples.append(value)
                print(f"TTFD {i}/7: {value} ms (same launch TTID {ttid} ms)", flush=True)
        report.update(summarize(samples))
        report["warmups_excluded"] = 1
    except Exception as exc:
        report["error"] = str(exc)
        report["samples_ms"] = samples
        raise
    finally:
        args.output.write_text(json.dumps(report, indent=2) + "\n")

if __name__ == "__main__":
    main()
