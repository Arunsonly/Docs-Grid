#!/usr/bin/env python3
"""Fresh-install empty Grid acceptance check. Disposable CI emulator only."""
import argparse
import json
from pathlib import Path
import re
import time
import xml.etree.ElementTree as ET

from benchmark_android_cold_launch import adb, PACKAGE, ACTIVITY

def nodes():
    # uiautomator can exit successfully without producing XML during a window
    # transition. Never treat a previous dialog's bounds as the current UI.
    path = "/data/local/tmp/docsgrid-smoke.xml"
    adb("shell", "rm", "-f", path)
    for _ in range(3):
        result = adb("shell", "uiautomator", "dump", path, timeout=20)
        if "dumped to:" in result and "ERROR:" not in result:
            root = ET.fromstring(adb("shell", "cat", path))
            return list(root.iter("node"))
        time.sleep(.25)
    raise RuntimeError("Could not capture current Android UI: " + result)

def label(node):
    return (node.get("text", "") + " " + node.get("content-desc", "")).strip()

def find_grid_tab(current):
    """Flutter NavigationBar exposes the tab ordinal in its semantics label.

    Home also contains a plain "Grid" Recent filter. It must never be tapped
    as navigation. Fail closed if the actual destination is not identifiable.
    """
    matches = [
        node for node in current
        if re.fullmatch(r"Grid\s+Tab\s+3\s+of\s+3", " ".join(label(node).split()),
                        flags=re.IGNORECASE)
        and node.get("enabled", "true") == "true"
    ]
    if len(matches) > 1:
        clickable = [node for node in matches if node.get("clickable") == "true"]
        return clickable[0] if len(clickable) == 1 else None
    return matches[0] if matches else None


def grid_screen_visible(current):
    # Independent evidence of the actual screen, not just a Grid word on Home.
    labels = [label(node) for node in current]
    return any(
        item == "Folders" or "Search folders or PDF names" in item
        or item == "Create folder"
        for item in labels
    )


def tap(node):
    coordinates = [int(x) for x in re.findall(r"\d+", node.get("bounds", ""))]
    if len(coordinates) != 4:
        raise RuntimeError("Missing UI bounds")
    x1, y1, x2, y2 = coordinates
    if x2 <= x1 or y2 <= y1:
        raise RuntimeError("Empty UI bounds")
    adb("shell", "input", "tap", str((x1+x2)//2), str((y1+y2)//2))

def launcher_anr(current):
    return any("pixel launcher isn't responding" in label(n).casefold()
               for n in current)


def recover_launcher(current):
    # Only recover a specifically identified system launcher ANR.
    # Never dismiss a DocsGrid crash or ANR.
    if not launcher_anr(current):
        return False
    close = [n for n in current if label(n).strip().casefold() == "close app"
             and n.get("enabled", "true") == "true"]
    if len(close) != 1:
        raise RuntimeError("Pixel Launcher ANR has no unique Close app action")
    tap(close[0])
    adb("shell", "am", "start", "-W", "-n", ACTIVITY)
    return True


def home_display_ready():
    """Wait for authoritative Home before measuring the separate Grid transition."""
    output = adb("logcat", "-d", "-v", "brief", "DocsGridFullDisplay:I", "*:S")
    return any("DocsGridFullDisplay" in line and "core_home_ready" in line
               for line in output.splitlines())

def home_tab(current):
    matches = [n for n in current if n.get("package") == PACKAGE
               and n.get("enabled") == "true"
               and " ".join(label(n).split()) == "Home Tab 2 of 3"]
    return matches[0] if len(matches) == 1 else None

def verify_home_display_after_grid():
    home = home_tab(nodes())
    if home is None:
        raise RuntimeError("Home navigation unavailable after opening Grid")
    tap(home)
    deadline = time.monotonic() + 45
    while time.monotonic() < deadline:
        if home_display_ready():
            return
        time.sleep(.4)
    raise RuntimeError("Fresh install did not report core Home readiness")

def grant_first_launch_storage(*, require_missing_parent=False):
    """Verify the actual first prompt and Android Settings round-trip.
    Only used on disposable CI emulators; appops simulates the user grant.
    """
    deadline = time.monotonic() + 45
    recovered_launcher = False
    while time.monotonic() < deadline:
        current = nodes()
        if not recovered_launcher and recover_launcher(current):
            recovered_launcher = True
            continue
        labels = [label(n) for n in current]
        if any(x in labels for x in ("Restore My Data", "Start fresh", "Welcome Back!")):
            raise RuntimeError("Recovery appeared before storage permission: " + repr(labels))
        buttons = [n for n in current if label(n) == "Open settings"
                   and n.get("package") == PACKAGE]
        if "Allow storage access" in labels and len(buttons) == 1:
            if require_missing_parent:
                adb("shell", "test ! -e /sdcard/DocsGrid")
            tap(buttons[0])
            break
        time.sleep(.35)
    else:
        raise RuntimeError("First-launch storage permission popup not found: " + repr(labels))

    deadline = time.monotonic() + 30
    while time.monotonic() < deadline:
        current = nodes()
        if any(n.get("package") == "com.android.settings" for n in current):
            break
        time.sleep(.35)
    else:
        raise RuntimeError("Android all-files access Settings did not open")
    adb("shell", "appops", "set", PACKAGE, "MANAGE_EXTERNAL_STORAGE", "allow")
    if "allow" not in adb("shell", "appops", "get", PACKAGE, "MANAGE_EXTERNAL_STORAGE"):
        raise RuntimeError("Disposable emulator permission grant failed")
    adb("shell", "input", "keyevent", "KEYCODE_BACK")
    adb("shell", "am", "start", "-W", "-n", ACTIVITY)

def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--apk", required=True)
    parser.add_argument("--output", type=Path, required=True)
    args = parser.parse_args()
    if adb("shell", "getprop", "ro.kernel.qemu") != "1":
        raise RuntimeError("Refusing to run fresh-install smoke on a real device")
    if PACKAGE in adb("shell", "pm", "list", "packages"):
        raise RuntimeError("Fresh-install smoke requires a previously uninstalled app")
    adb("install", args.apk, timeout=240)
    adb("shell", "appops", "set", PACKAGE, "MANAGE_EXTERNAL_STORAGE", "deny")
    adb("logcat", "-c")
    adb("shell", "am", "start", "-W", "-n", ACTIVITY)
    # Save evidence on failures too, so a navigation failure is distinguishable
    # from a real Grid query timeout. Keep the original 18-second acceptance
    # limit, measured from the first tap of the actual destination.
    args.output.parent.mkdir(parents=True, exist_ok=True)
    report = {"fresh_install": True, "empty_grid_visible": False,
              "grid_screen_seen": False, "first_launch_tour_skipped": False, "stage": "home_navigation",
              "last_labels": []}
    start = None
    try:
        report["stage"] = "first_storage_permission"
        grant_first_launch_storage(require_missing_parent=True)
        report["first_launch_permission_verified"] = True
        report["stage"] = "home_navigation"
        deadline = time.monotonic() + 45
        grid = None
        launcher_recoveries = 0
        while time.monotonic() < deadline:
            current = nodes()
            report["last_labels"] = [label(n) for n in current if label(n)]
            if launcher_anr(current):
                if launcher_recoveries >= 1:
                    raise RuntimeError("Repeated Pixel Launcher ANR")
                if recover_launcher(current):
                    launcher_recoveries += 1
                    report["launcher_recoveries"] = launcher_recoveries
                    deadline = time.monotonic() + 45
                    continue
            skip_tour = next((n for n in current if label(n) == "Skip tour"), None)
            if skip_tour is not None:
                tap(skip_tour)
                report["first_launch_tour_skipped"] = True
                continue
            if any(x in report["last_labels"] for x in ("Start fresh", "Restore My Data", "Welcome Back!")):
                raise RuntimeError("A genuinely fresh install showed a recovery popup")
            grid = find_grid_tab(current)
            if (grid is not None and home_tab(current) is not None
                    and report["first_launch_tour_skipped"]
                    and "Your library" in report["last_labels"]):
                report["home_display_ready"] = home_display_ready()
                break
            grid = None
            time.sleep(0.3)
        if grid is None:
            raise RuntimeError("First-launch tour skip, Home readiness or actual Grid navigation tab not found: " +
                               repr(report["last_labels"]))
        report["navigation_label"] = label(grid)
        report["navigation_bounds"] = grid.get("bounds")
        print("Tapping actual Grid destination:", repr(label(grid)),
              grid.get("bounds"), flush=True)
        start = time.monotonic()
        report["stage"] = "grid_navigation"
        tap(grid)
        while time.monotonic() - start < 18:
            current = nodes()
            last = [label(n) for n in current if label(n)]
            report["last_labels"] = last
            if grid_screen_visible(current):
                report["grid_screen_seen"] = True
                report["stage"] = "grid_content"
            if any("Could not load folders" in x or "Could not load PDFs" in x for x in last):
                raise RuntimeError("Empty Grid reported a loading error: " + repr(last))
            if any("All Your Docs. One Smart Place." in " ".join(x.split()) for x in last):
                report["observed_ms"] = round((time.monotonic()-start)*1000)
                if not report["home_display_ready"]:
                    verify_home_display_after_grid()
                    report["home_display_ready"] = True
                report["empty_grid_visible"] = True
                report["no_restore_on_fresh_verified"] = True
                report["grid_screen_seen"] = True
                report["stage"] = "passed"
                print(report, flush=True)
                return
            time.sleep(0.2)
        if not report["grid_screen_seen"]:
            raise RuntimeError("Grid navigation did not reach Grid screen: " +
                               repr(report["last_labels"]))
        raise RuntimeError("Grid opened but empty content did not become visible within smoke limit: " +
                           repr(report["last_labels"]))
    except Exception as error:
        report["error"] = str(error)
        # Non-sensitive onboarding markers distinguish eligibility, geometry
        # and an actual accessibility/interaction failure on the next run.
        try:
            logs = adb("logcat", "-d", "-v", "brief", "flutter:I", "*:S")
            report["tour_diagnostics"] = [line for line in logs.splitlines() if "DOCSGRID_TOUR" in line][-20:]
            print("Tour diagnostics:", report["tour_diagnostics"], flush=True)
            report["startup_diagnostics"] = [line for line in logs.splitlines()
                if "DOCSGRID_STARTUP" in line or "DOCSGRID_ONBOARDING" in line or "Unhandled Exception" in line][-80:]
            print("Startup diagnostics:", report["startup_diagnostics"], flush=True)
            report["android_runtime"] = adb("logcat", "-d", "-v", "brief",
                "AndroidRuntime:E", "*:S")[-12000:]
        except Exception:
            pass
        try:
            report["last_ui_nodes"] = [dict(n.attrib) for n in nodes()]
        except Exception as diagnostic_error:
            report["diagnostic_error"] = str(diagnostic_error)
        raise
    finally:
        if start is not None and "observed_ms" not in report:
            report["observed_ms"] = round((time.monotonic()-start)*1000)
        args.output.write_text(json.dumps(report, indent=2)+"\n")


if __name__ == "__main__":
    main()
