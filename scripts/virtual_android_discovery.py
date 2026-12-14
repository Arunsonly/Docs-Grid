#!/usr/bin/env python3
"""Disposable emulator PDF discovery, resource and live-change acceptance.

No physical-device certification. Never run on a personal phone.
"""
import argparse
from datetime import datetime
import hashlib
import io
import json
import os
from pathlib import Path
import re
import statistics
import tarfile
import tempfile
import threading
import time

from benchmark_android_cold_launch import adb, PACKAGE, ACTIVITY, file_sha256
from profile_android_resources import sample, sample_memory, select
from activity_memory_profile import ActivityMemoryProfile
from smoke_android_fresh_grid import nodes, label, tap
from smoke_android_upgrade import fixture_pdf, home_ready, wait_node
from quality_release_evidence import MAX_PSS_KIB, MAX_PSS_DELTA_KIB

ROOT = "/sdcard/Download/DocsGridVirtualFixture"
PDF_COUNT = 10000
TEXT_COUNT = 40001
PREFIX = "vgpdf"
COUNT = re.compile(r"^\d+ folders · (\d+) PDFs$")
LIVE = "vglive"
TIMEOUT = 180


def require(condition, message):
    if not condition:
        raise RuntimeError(message)


def fixture_archive(path):
    """Create actual PDFs and non-PDFs, not mock MediaStore rows."""
    pdf = fixture_pdf()
    with tarfile.open(path, "w") as tar:
        def add(name, data):
            item = tarfile.TarInfo(name)
            item.size = len(data)
            item.mode = 0o644
            tar.addfile(item, io.BytesIO(data))
        add(".nomedia", b"")
        for i in range(PDF_COUNT):
            folder = f"arbitrary_{i // 100:03d}/Sent/Private/nested"
            add(f"{folder}/{PREFIX}{i:05d}.pdf", pdf)
        for i in range(TEXT_COUNT):
            add(f"noise_{i // 1000:03d}/entry{i:05d}.txt", b"x")
    return hashlib.sha256(pdf).hexdigest()


def count_from_labels(labels):
    values = [int(m.group(1)) for item in labels if (m := COUNT.fullmatch(item))]
    return values[0] if len(values) == 1 else None


def current_labels():
    return [" ".join(label(n).split()) for n in nodes() if n.get("package") == PACKAGE]


def wait_count(expected, *, timeout=TIMEOUT):
    started = time.monotonic()
    last = []
    while time.monotonic() - started < timeout:
        last = current_labels()
        if count_from_labels(last) == expected:
            return round((time.monotonic() - started) * 1000)
        time.sleep(.5)
    raise RuntimeError(f"Expected {expected} visible PDF rows; last labels: {last}")


def search(text):
    current = nodes()
    clear = [n for n in current if label(n) == "Clear search"]
    if clear:
        require(len(clear) == 1, "Ambiguous clear-search control")
        tap(clear[0])
    fields = [n for n in nodes() if n.get("package") == PACKAGE
              and n.get("class") == "android.widget.EditText"]
    require(len(fields) == 1, "Expected unique Phone search field")
    tap(fields[0])
    adb("shell", "input", "text", text)
    # Back closes IME; do not send it when the IME is already hidden.
    if "mInputShown=true" in adb("shell", "dumpsys", "input_method"):
        adb("shell", "input", "keyevent", "KEYCODE_BACK")


def stage_phone_move_pdfs():
    """Index real PDFs while the app is stopped, outside the .nomedia fixture."""
    folder = "/storage/emulated/0/Download/QuickShareMoveTest"
    target = "/storage/emulated/0/000MoveTarget"
    require(adb("shell", f"test ! -e {folder} && test ! -e {target} && echo clean") == "clean",
            "Move fixture already exists")
    adb("shell", "mkdir", "-p", folder, target)
    cases = {}
    with tempfile.TemporaryDirectory() as tmp:
        # Unique dates and sizes catch both swapped rows and freshly stamped copies.
        for name, length, stamp in (("dgmoveme.PDF", 1536, "202401020304.05"),
                                    ("dgbatch1.pdf", 659, "202507171233.42"),
                                    ("dgbatch2.pdf", 3072, "202311302358.17")):
            pdf = Path(tmp) / name
            body = fixture_pdf() + b"% " + name.encode()
            pdf.write_bytes(body.ljust(length - 1, b" ") + b"\n")
            source = f"{folder}/{name}"
            adb("push", str(pdf), source)
            adb("shell", "touch", "-t", stamp, source)
            original = int(adb("shell", "stat", "-c", "%Y", source))
            require(0 < original < int(adb("shell", "date", "+%s")) - 86400,
                    f"Not an old source timestamp: {name}")
            adb("shell", "am", "broadcast", "-a", "android.intent.action.MEDIA_SCANNER_SCAN_FILE",
                "-d", "file://" + source)
            cases[name] = (source, f"{target}/{name}", file_sha256(pdf), original)
    deadline = time.monotonic() + 40
    while time.monotonic() < deadline:
        rows = adb("shell", "content query --uri content://media/external_primary/file "
                   "--projection _id:_data:_size --where \"relative_path='Download/QuickShareMoveTest/'\"")
        if all(any(source in row and re.search(r"_size=[1-9]\d*", row)
                   for row in rows.splitlines()) for source, _, _, _ in cases.values()):
            return cases
        time.sleep(.5)
    raise RuntimeError("MediaStore did not index the Phone Move fixtures: " + rows)


def move_metadata_matches(labels, expected):
    # Require one exact name/date/size combination per row. A date on a
    # different PDF, an old preview or a duplicated row must not pass.
    for name, details in expected.items():
        rows = [row for row in labels if row.startswith(name + " ") or row == name]
        if rows != [f"{name} {details}"]:
            return False
    return bool(expected)


def verify_move_folder(expected):
    search("movetarget")
    tap(wait_node("000MoveTarget", prefix=True))
    tap(wait_node("Clear search"))
    wait_node(f"{len(expected)} PDFs")
    deadline = time.monotonic() + 40
    while time.monotonic() < deadline:
        labels = current_labels()
        if move_metadata_matches(labels, expected):
            return
        time.sleep(.5)
    raise RuntimeError(f"Moved PDF metadata mismatch: expected {expected}, saw {labels}")


def verify_phone_move(cases):
    """Exercise the installed app's own picker and deletion, never shell mv."""
    expected_rows = {}
    device_zone = datetime.strptime(adb("shell", "date", "+%z"), "%z").tzinfo

    def move_to_target(names):
        tap(wait_node("Internal storage"))
        tap(wait_node("000MoveTarget"))
        wait_node("No subfolders here.")
        tap(wait_node("Move here"))
        for name in names:
            source, target, expected, original = cases[name]
            deadline = time.monotonic() + 30
            while time.monotonic() < deadline:
                if adb("shell", f"test ! -e {source} && test -f {target} && echo moved || echo pending") == "moved":
                    break
                time.sleep(.5)
            else:
                raise RuntimeError(f"Phone Move did not relocate {name}: {current_labels()}")
            require(adb("shell", "sha256sum", target).split()[0] == expected,
                    f"Phone Move changed the bytes of {name}")
            size, modified = map(int, adb("shell", f"stat -c '%s %Y' {target}").split())
            require(size > 0 and modified == original,
                    f"{name}: expected original mtime {original}, got {modified}, size {size}")
            stamp = datetime.fromtimestamp(original, device_zone).strftime("%d-%b-%Y %H:%M")
            display = f"{size} B" if size < 1024 else f"{size / 1024:.1f} KB"
            expected_rows[name] = f"{stamp} · {display}"

    search("dgmoveme")
    wait_count(1)
    wait_node("dgmoveme.PDF", prefix=True)
    tap(wait_node("Show menu"))
    tap(wait_node("Move"))
    move_to_target(["dgmoveme.PDF"])

    search("dgbatch")
    wait_count(2)
    first = wait_node("dgbatch1.pdf", prefix=True)
    x1, y1, x2, y2 = map(int, re.findall(r"\d+", first.get("bounds", "")))
    x, y = str((x1 + x2) // 2), str((y1 + y2) // 2)
    adb("shell", "input", "swipe", x, y, x, y, "850")
    tap(wait_node("Select all PDFs"))
    wait_node("2 selected")
    tap(wait_node("Move selected PDFs"))
    move_to_target(["dgbatch1.pdf", "dgbatch2.pdf"])
    verify_move_folder(expected_rows)
    return expected_rows


def verify_resources(active, idle):
    require(len(active) >= 3 and len(idle) >= 3, "Missing resource samples")
    for seq in (active, idle):
        require(all(type(x.get("pss_kib")) is int and x["pss_kib"] > 0 for x in seq),
                "Invalid PSS samples")
        require(any(type(x.get("cpu_percent_sample")) in (int, float)
                    and 0 <= x["cpu_percent_sample"] < float("inf") for x in seq),
                "No measured CPU in workload")
    peak = max(x["pss_kib"] for x in active + idle)
    delta = idle[-1]["pss_kib"] - active[0]["pss_kib"]
    require(peak <= MAX_PSS_KIB, f"Loaded-workload PSS peak {peak} exceeds {MAX_PSS_KIB} KiB")
    require(delta <= MAX_PSS_DELTA_KIB, f"Loaded-workload PSS delta {delta} exceeds {MAX_PSS_DELTA_KIB} KiB")
    return {"peak_pss_kib": peak, "retained_pss_delta_kib": delta,
            "active_cpu_median": statistics.median(x["cpu_percent_sample"] for x in active if x["cpu_percent_sample"] is not None),
            "idle_cpu_median": statistics.median(x["cpu_percent_sample"] for x in idle if x["cpu_percent_sample"] is not None)}


def main():
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument("--apk", required=True, type=Path)
    p.add_argument("--output", required=True, type=Path)
    p.add_argument("--api", required=True, type=int)
    a = p.parse_args()
    a.output.parent.mkdir(parents=True, exist_ok=True)
    report = {"status": "incomplete", "scope": "Android virtual device only",
              "commit": os.environ.get("GITHUB_SHA"), "apk_sha256": file_sha256(a.apk),
              "physical_battery_and_heat": "NOT_TESTED", "checks": {}}
    checks = report["checks"]
    profile = ActivityMemoryProfile()
    idle = []
    stop = threading.Event()
    active = []
    errors = []
    worker = None
    try:
        require(adb("shell", "getprop", "ro.kernel.qemu") == "1", "Disposable emulator required")
        require(adb("shell", "getprop", "ro.build.version.sdk") == str(a.api), "Wrong Android API")
        report["api"] = a.api
        report["model"] = adb("shell", "getprop", "ro.product.model")
        report["memory_info"] = adb("shell", "head", "-n", "1", "/proc/meminfo")
        report["cpu_count"] = adb("shell", "getconf", "_NPROCESSORS_ONLN")
        require(re.fullmatch(r"[0-9a-f]{40}", report["commit"] or "") is not None, "Missing commit")
        installed = adb("shell", "pm", "path", PACKAGE).splitlines()
        require(len(installed) == 1 and installed[0].startswith("package:"), "Expected installed single APK")
        require(adb("shell", "sha256sum", installed[0][8:]).split()[0] == report["apk_sha256"], "Installed APK differs")
        require(adb("shell", f"test ! -e {ROOT} && echo clean") == "clean", "Fixture already exists")
        adb("shell", "am", "force-stop", PACKAGE)
        with tempfile.TemporaryDirectory() as tmp:
            archive = Path(tmp) / "fixture.tar"
            checks["fixture_pdf_sha256"] = fixture_archive(archive)
            adb("push", str(archive), "/data/local/tmp/docsgrid-virtual.tar", timeout=240)
            adb("shell", "mkdir", "-p", ROOT)
            adb("shell", "tar", "-xf", "/data/local/tmp/docsgrid-virtual.tar", "-C", ROOT, timeout=240)
            adb("shell", "rm", "/data/local/tmp/docsgrid-virtual.tar")
        pdfs = int(adb("shell", f"find {ROOT} -type f -name '*.pdf' | wc -l", timeout=120))
        total = int(adb("shell", f"find {ROOT} -type f | wc -l", timeout=120))
        require(pdfs == PDF_COUNT and total == PDF_COUNT + TEXT_COUNT + 1, "Incomplete on-device fixture")
        checks["fixture_files"] = total
        checks["fixture_pdfs"] = pdfs
        # Begin measuring after launch, while discovery and UI interaction are active.
        profile.begin("cold_launch_and_home_ready")
        start = time.monotonic()
        adb("shell", "am", "start", "-W", "-n", ACTIVITY)
        def collect():
            while not stop.is_set():
                try:
                    active.append(sample(activity_profile=True))
                except Exception as error:
                    errors.append(str(error))
                stop.wait(1)
        worker = threading.Thread(target=collect, daemon=True)
        worker.start()
        home_ready(no_recovery_prompt=True)
        profile.checkpoint(sample_memory)
        profile.begin("phone_open_and_initial_discovery_search")
        select("Phone", 1)
        search(PREFIX)
        wait_count(PDF_COUNT)
        checks["cold_loaded_scan_ms"] = round((time.monotonic() - start) * 1000)
        profile.checkpoint(sample_memory)
        # The precise count proves every distinct fixture PDF is indexed once.
        checks["initial_pdf_count"] = PDF_COUNT
        profile.begin("single_pdf_search")
        search(PREFIX + "09999")
        wait_count(1)
        checks["last_fixture_visible"] = True
        profile.checkpoint(sample_memory)
        profile.begin("empty_live_search")
        # Create, rename, move and delete in an already discovered .nomedia tree.
        search(LIVE)
        wait_count(0)
        source = ROOT + "/arbitrary_000/Sent/Private/nested/" + PREFIX + "00000.pdf"
        live = ROOT + "/arbitrary_000/Sent/Private/nested/" + LIVE + ".pdf"
        renamed = ROOT + "/arbitrary_000/Sent/Private/nested/" + LIVE + "renamed.pdf"
        moved = ROOT + "/arbitrary_099/Sent/Private/nested/" + LIVE + "renamed.pdf"
        profile.checkpoint(sample_memory)
        profile.begin("live_create")
        start = time.monotonic()
        adb("shell", "cp", source, live)
        wait_count(1)
        checks["live_create_ms"] = round((time.monotonic() - start) * 1000)
        profile.checkpoint(sample_memory)
        profile.begin("live_rename_and_search")
        adb("shell", "mv", live, renamed)
        search(LIVE + "renamed")
        wait_count(1)
        checks["rename_visible"] = True
        search(LIVE + ".pdf")
        wait_count(0)
        search(LIVE + "renamed")
        wait_count(1)
        checks["old_name_absent"] = True
        profile.checkpoint(sample_memory)
        profile.begin("live_move")
        adb("shell", "mv", renamed, moved)
        wait_count(1)
        require(adb("shell", f"test ! -e {renamed} && test -f {moved} && echo moved") == "moved", "Move failed")
        checks["move_filesystem_and_unique_row"] = True
        # Copy identical bytes and name into another folder: the two physical
        # PDFs must remain separate; deleting the copy must not delete source.
        copied = ROOT + "/arbitrary_050/Sent/Private/nested/" + LIVE + "renamed.pdf"
        original_hash = adb("shell", "sha256sum", moved).split()[0]
        adb("shell", "cp", moved, copied)
        wait_count(2)
        require(adb("shell", "sha256sum", copied).split()[0] == original_hash,
                "Copied PDF bytes differ")
        require(adb("shell", "sha256sum", moved).split()[0] == original_hash,
                "Copy changed source")
        adb("shell", "rm", copied)
        wait_count(1)
        require(adb("shell", "sha256sum", moved).split()[0] == original_hash,
                "Deleting independent copy harmed source")
        checks["independent_copy_and_delete"] = True
        profile.checkpoint(sample_memory)
        profile.begin("live_delete")
        adb("shell", "rm", moved)
        wait_count(0)
        checks["delete_visible"] = True
        profile.checkpoint(sample_memory)
        profile.begin("search_all_10000_pdfs")
        search(PREFIX)
        wait_count(PDF_COUNT)
        profile.checkpoint(sample_memory)
        profile.begin("repeated_home_grid_phone_navigation")
        # Keep the large dataset loaded across repeated UI transitions.
        for _ in range(10):
            select("Home", 2)
            select("Grid", 3)
            select("Phone", 1)
            time.sleep(1)
        checks["navigation_cycles"] = 10
        stop.set()
        worker.join(timeout=30)
        require(not worker.is_alive(), "Resource sampler did not finish")
        require(not errors, f"Resource sampling failed: {errors}")
        profile.checkpoint(sample_memory)
        profile.begin("background")
        # The same process is retained across background and foreground.
        pid = adb("shell", "pidof", PACKAGE)
        require(bool(pid), "App process missing")
        adb("shell", "input", "keyevent", "KEYCODE_HOME")
        time.sleep(5)
        profile.checkpoint(sample_memory)
        profile.begin("foreground_resume")
        start = time.monotonic()
        adb("shell", "am", "start", "-W", "-n", ACTIVITY)
        home_ready(no_recovery_prompt=True)
        require(adb("shell", "pidof", PACKAGE) == pid, "Process restarted during resume")
        checks["foreground_resume_ms"] = round((time.monotonic() - start) * 1000)
        profile.checkpoint(sample_memory)
        profile.begin("return_home_and_idle")
        select("Home", 2)
        time.sleep(5)
        for _ in range(3):
            idle.append(sample(activity_profile=True))
            time.sleep(2)
        profile.end()
        report["active_samples"] = active
        report["idle_samples"] = idle
        # Write raw totals even when the existing budget assertion raises.
        report["observed_total_pss"] = {
            "peak_pss_kib": max(x["pss_kib"] for x in active + idle),
            "initial_pss_kib": active[0]["pss_kib"],
            "last_idle_pss_kib": idle[-1]["pss_kib"],
            "retained_pss_delta_kib": idle[-1]["pss_kib"] - active[0]["pss_kib"],
            "max_pss_kib": MAX_PSS_KIB, "max_delta_kib": MAX_PSS_DELTA_KIB}
        report["resources"] = verify_resources(active, idle)
        # Diagnostic only; no conversion to physical energy or temperature.
        report["battery_diagnostics"] = adb("shell", "dumpsys", "batterystats", PACKAGE)
        report["thermal_diagnostics"] = adb("shell", "dumpsys", "thermalservice")
        report["frame_diagnostics"] = adb("shell", "dumpsys", "gfxinfo", PACKAGE)
        require(all(report[k].strip() for k in ("battery_diagnostics", "thermal_diagnostics", "frame_diagnostics")),
                "Missing emulator diagnostics")
        profile.begin("process_restart_and_inventory_recovery", process_epoch=1)
        adb("shell", "am", "force-stop", PACKAGE)
        move_cases = stage_phone_move_pdfs()
        adb("shell", "am", "start", "-W", "-n", ACTIVITY)
        home_ready(no_recovery_prompt=True)
        select("Phone", 1)
        search(PREFIX)
        wait_count(PDF_COUNT)
        checks["restart_pdf_count"] = PDF_COUNT
        profile.checkpoint(sample_memory)
        profile.end()
        require(adb("shell", "sha256sum", source).split()[0] == checks["fixture_pdf_sha256"], "Original PDF modified")
        checks["original_pdf_preserved"] = True
        expected_rows = verify_phone_move(move_cases)
        checks["phone_move_visible_metadata"] = expected_rows
        adb("shell", "am", "force-stop", PACKAGE)
        adb("shell", "am", "start", "-W", "-n", ACTIVITY)
        home_ready(no_recovery_prompt=True)
        select("Phone", 1)
        verify_move_folder(expected_rows)
        for _, target, _, original in move_cases.values():
            require(int(adb("shell", "stat", "-c", "%Y", target)) == original,
                    f"Timestamp changed after restart: {target}")
        checks["phone_move_preserved_original_mtime"] = True
        checks["phone_move_metadata_after_restart"] = True
        checks["mediastore_single_and_bulk_phone_move"] = True
        report["status"] = "passed"
    except Exception as exc:
        report["error"] = str(exc)
        # Preserve actual fixture and UI evidence rather than guessing why a
        # .nomedia scan was partial. Never turn diagnostics into a passing test.
        try:
            report["failure_ui_labels"] = current_labels()
            report["failure_visible_count"] = count_from_labels(report["failure_ui_labels"])
            report["failure_fixture_pdf_count"] = int(adb("shell", f"find {ROOT} -type f -name '*.pdf' | wc -l", timeout=120))
            report["failure_nomedia_marker"] = adb("shell", f"test -f {ROOT}/.nomedia && echo present")
            report["failure_appops"] = adb("shell", "appops", "get", PACKAGE, "MANAGE_EXTERNAL_STORAGE")
            report["failure_runtime_log"] = adb("logcat", "-d", "-t", "1500", "-v", "brief", "flutter:I", "AndroidRuntime:E", "*:S")[-24000:]
            print("Virtual discovery failure evidence:", json.dumps({
                k: v for k, v in report.items() if k.startswith("failure_")
            }), flush=True)
        except Exception as diagnostic_error:
            report["failure_diagnostic_error"] = str(diagnostic_error)
        raise
    finally:
        stop.set()
        if worker is not None:
            worker.join(timeout=30)
        profile.end()
        report.setdefault("active_samples", active)
        report.setdefault("idle_samples", idle)
        report["sampling_errors"] = errors
        report["activity_memory_profile"] = profile.summarize(active + idle)
        a.output.write_text(json.dumps(report, indent=2) + "\n")
        # The artifact is retained even on failure; compact log output makes
        # phase analysis possible without downloading a private ZIP artifact.
        print("Total RAM evidence:", json.dumps(report.get("observed_total_pss", {})), flush=True)
        print("Activity RAM evidence:", json.dumps({
            k: v for k, v in report["activity_memory_profile"].items()
            if k != "checkpoint_samples"
        }), flush=True)


if __name__ == "__main__":
    main()
