"""Release APK audit. One scenario per disposable, rooted Google APIs AVD."""
import argparse
import hashlib
import json
from pathlib import Path
import re
import shlex
import sqlite3
import subprocess
import sys
import tempfile
import time
import traceback
from urllib.parse import unquote, urlparse

from benchmark_android_cold_launch import ACTIVITY, PACKAGE, adb
from smoke_android_fresh_grid import grid_screen_visible, label, nodes, tap

OUT = Path("document-audit")
SRC = "/sdcard/Download"
DST = "/sdcard/AuditTarget"
A, B, C, R = "auditA.pdf", "auditB.pdf", "auditC.pdf", "auditNew.pdf"
checks = []
last = []


def pdf(letter):
    stream = f"BT /F1 20 Tf 30 100 Td (Audit {letter}) Tj ET\n".encode()
    objects = [b"<< /Type /Catalog /Pages 2 0 R >>",
               b"<< /Type /Pages /Kids [3 0 R] /Count 1 >>",
               b"<< /Type /Page /Parent 2 0 R /MediaBox [0 0 300 300] "
               b"/Resources << /Font << /F1 4 0 R >> >> /Contents 5 0 R >>",
               b"<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica >>",
               b"<< /Length %d >>\nstream\n" % len(stream) + stream + b"endstream"]
    data = b"%PDF-1.4\n"
    offsets = []
    for i, obj in enumerate(objects, 1):
        offsets.append(len(data))
        data += b"%d 0 obj\n" % i + obj + b"\nendobj\n"
    start = len(data)
    data += b"xref\n0 6\n0000000000 65535 f \n"
    for offset in offsets:
        data += b"%010d 00000 n \n" % offset
    return data + b"trailer\n<< /Size 6 /Root 1 0 R >>\nstartxref\n%d\n%%%%EOF\n" % start


def digest(data):
    return hashlib.sha256(data).hexdigest()


def require(ok, detail):
    if not ok:
        raise AssertionError(detail)


def passed(detail):
    checks.append(detail)
    print("PASS", detail, flush=True)


def wait(description, probe, seconds=35):
    end = time.monotonic() + seconds
    while True:
        result = probe()
        if result is not None and result is not False:
            return result
        if time.monotonic() >= end:
            raise AssertionError("Timed out: " + description + " UI=" + str([norm(n) for n in last if norm(n)]))
        time.sleep(.4)


def capture():
    global last
    last = nodes()
    require(not any("isn't responding" in label(n) or "keeps stopping" in label(n)
                    for n in last), "Android crash or ANR")
    return [n for n in last if n.get("package") == PACKAGE]


def norm(node):
    return " ".join(label(node).split())


def one(items, description):
    require(len(items) <= 1, f"Ambiguous {description}: {[norm(n) for n in items]}")
    return items[0] if items else None


def match(current, name):
    return one([n for n in current if norm(n) == name and n.get("enabled") == "true"], name)


def rows_for(current, name):
    # Exclude 'Actions for ...', hints, snackbars and partial filename matches.
    return [n for n in current if label(n).splitlines()[:1] == [name]
                or norm(n).startswith(name + " ") and not name.endswith(".pdf")
                and " PDFs" in norm(n)]


def row(current, name):
    return one(rows_for(current, name), name)


def see(name):
    return wait(name, lambda: match(capture(), name))


def visible(name):
    result = wait("row " + name, lambda: row(capture(), name))
    passed("visible row " + name)
    return result


def click(name):
    print("Tap", name, flush=True)
    tap(see(name))


def phone_ready(current):
    labels = [norm(n) for n in current]
    return ("Sort by Name or Date" in labels and
            ("Back to folders" in labels or
             ("FOLDERS" in labels and "Folder details and actions" in labels)))


def tab(name):
    click(f"{name} Tab {['Phone', 'Home', 'Grid'].index(name)+1} of 3")
    if name == "Home":
        see("Your library")
    elif name == "Phone":
        wait("Phone browser", lambda: phone_ready(capture()))
    else:
        wait("Grid screen", lambda: grid_screen_visible(capture()))


def bounds(n):
    x, y, right, bottom = map(int, re.findall(r"-?\d+", n.get("bounds", "")))
    require(0 <= x < right and 0 <= y < bottom, "Invalid bounds")
    return x, y, right, bottom


def menu_for(current, name, tooltip):
    targets = [bounds(n) for n in rows_for(current, name)]
    buttons = []
    for n in current:
        if norm(n) != tooltip or n.get("enabled") != "true":
            continue
        left, top, _, end = bounds(n)
        if any(left > x and y <= (top + end) / 2 <= bottom for x, y, _, bottom in targets):
            buttons.append(n)
    return one(buttons, "menu for " + name)


def action(name, choice, tooltip="Show menu"):
    tap(wait(f"{name} menu ({tooltip})", lambda: menu_for(capture(), name, tooltip)))
    click(choice)


def back():
    adb("shell", "input", "keyevent", "BACK")


def restart():
    adb("shell", "am", "force-stop", PACKAGE)
    adb("shell", "am", "start", "-W", "-n", ACTIVITY)
    see("Your library")
    passed("cold launch to Home")


originals = {}


def disk_metadata(path):
    return tuple(map(int, adb("shell", "stat -c '%s %Y' " + shlex.quote(path)).split()))


def matches_metadata(screen, name, date, size):
    item = row(screen, name)
    return item is not None and norm(item) == f"{name} {date} · {size} B"


def verify_moved(folder, name):
    path = folder + "/" + name
    check_file(path, name[5])
    size, stamp, date = originals[name]
    actual = disk_metadata(path)
    require(actual == (size, stamp), f"Wrong size/mtime {path}: {actual}, expected {(size, stamp)}")
    wait(f"{name} exact metadata {date} · {size} B",
         lambda: matches_metadata(capture(), name, date, size))
    passed(f"{path} UI and disk match original: {date} · {size} B, mtime={stamp}")


def seed(name, letter, historical=False):
    data = pdf(letter)
    f = OUT / name
    f.write_bytes(data)
    path = SRC + "/" + name
    adb("shell", "test ! -e " + path)
    adb("push", str(f), path)
    # Set distinct historical times so replacing the timestamp with 'now'
    # or using the first member's timestamp for a batch cannot pass.
    if historical:
        when = "202404031234.12" if name == A else "202305020907.18"
        adb("shell", "touch", "-t", when, path)
        size, stamp = disk_metadata(path)
        require(size == len(data), "Fixture size mismatch")
        date = adb("shell", f"date -d @{stamp} '+%d-%b-%Y %H:%M'")
        require(date == ("03-Apr-2024 12:34" if name == A else "02-May-2023 09:07"),
                f"Fixture clock mismatch: {date}")
        originals[name] = (size, stamp, date)
    scan(path)
    check_file(path, letter)


def scan(path):
    adb("shell", "am", "broadcast", "-a", "android.intent.action.MEDIA_SCANNER_SCAN_FILE",
        "-d", "file://" + path)


def file_hash(path):
    quoted = shlex.quote(path)
    probe = f"if test -e {quoted}; then sha256sum {quoted}; else echo ABSENT; fi"
    try:
        result = adb("shell", probe)
    except RuntimeError as error:
        # A move can unlink the source between test -e and sha256sum.
        # Recheck once. Never infer absence from an adb error alone.
        if f"sha256sum: {path}: No such file or directory" not in str(error):
            raise
        result = adb("shell", probe)
    return None if result == "ABSENT" else result.split()[0]


def check_file(path, letter):
    expected = None if letter is None else digest(pdf(letter))
    wait(f"{path} expected {expected}", lambda: file_hash(path) == expected)
    passed(f"{path} SHA256 {expected or 'absent'}")


def database():
    # Copy a stable snapshot, including WAL if present. Never write to the device DB.
    base = f"/data/data/{PACKAGE}/app_flutter/docs_grid.db"
    def fingerprint():
        return adb("shell", f"sha256sum {base} && if test -f {base}-wal; then sha256sum {base}-wal; fi")
    with tempfile.TemporaryDirectory() as d:
        path = Path(d) / "docs_grid.db"
        before = fingerprint()
        adb("pull", base, str(path))
        if base + "-wal" in before:
            adb("pull", base + "-wal", str(path) + "-wal")
        if before != fingerprint():
            return None
        db = sqlite3.connect(path)
        try:
            require(db.execute("pragma quick_check").fetchall() == [("ok",)], "SQLite corruption")
            db.row_factory = sqlite3.Row
            return [dict(r) for r in db.execute(
                "select id,name,storage_uri,sha256,size_bytes,is_favorite,deleted_at,source,category_id, created_at, updated_at, "
                "(select count(*) from reminders where document_id=documents.id) as reminders from documents")]
        finally:
            db.close()


def verify_record(rows, name, star, deleted, identity=None):
    require(len(rows) == 1, f"Expected one record, got {rows}")
    r = rows[0]
    require(r["id"] and (identity is None or r["id"] == identity), f"Changed ID {r}")
    require(r["name"] == name[:-4] and r["sha256"] == digest(pdf("A"))
            and r["size_bytes"] == len(pdf("A")) and r["is_favorite"] == int(star)
            and bool(r["deleted_at"]) == deleted and r["storage_uri"], f"Bad record {r}")
    return r


def record(name=None, star=False, deleted=False, identity=None):
    rows = wait("stable database", database)
    if name is None:
        require(rows == [], f"Unexpected Grid/trash records {rows}")
        passed("no Grid or bin records")
        return
    r = verify_record(rows, name, star, deleted, identity)
    if identity is not None:
        require(r["category_id"] == "insurance" and r["reminders"] == 1,
                f"Category or reminder link lost/duplicated: {r}")
        passed("Insurance category and single linked reminder")
    uri = r["storage_uri"]
    if uri.startswith("content://"):
        data = subprocess.check_output(["adb", "exec-out", "content read --uri " + shlex.quote(uri)], timeout=15)
        require(data == pdf("A"), "Provider bytes differ from original")
    else:
        check_file(unquote(urlparse(uri).path), "A")
    passed(f"SQLite + bytes {name}, favorite={star}, deleted={deleted}, id={r['id']}")
    return r["id"]


def empty_panel(current, section, source):
    empty = f"No {section.lower()} {source} PDFs"
    labels = [norm(n) for n in current]
    return (section + " options" in labels and
            (empty in labels or section + " " + empty in labels) and
            not any(item.startswith("Actions for ") for item in labels))


def shortcut(section, source, name=None):
    current = "Recent" if match(capture(), "Recent options") is not None else "Starred"
    if current != section:
        click(current + " options")
        click(section)
    see(section + " options")
    click(source)
    if name:
        visible(name)
        if name == R:
            require(row(capture(), A) is None, "Stale shortcut after rename")
        see("Actions for " + (name if source == "Phone" else name[:-4]))
    else:
        wait(f"empty {section} {source}", lambda: empty_panel(capture(), section, source))
    passed(f"{section} {source}: {name or 'empty'}")


def bin_action(name=None, choice="Restore"):
    tap(wait("Recycle Bin card", lambda: row(capture(), "Recycle Bin")))
    see("Recycle Bin")
    if name:
        action(name, choice)
        if choice == "Delete permanently":
            see("Delete permanently?")
            click(choice)
    see("Recycle Bin is empty.")
    click("Close")
    passed(f"Recycle Bin empty after {choice if name else 'inspection'}")


def rename(name, button):
    see("Rename PDF")
    # The title can be visible before Android focuses the text editor.
    def editor():
        return one([n for n in capture() if n.get("class") == "android.widget.EditText"
                    and n.get("focused") == "true"], "focused rename field")

    field = wait("focused rename input", editor)
    require(field.get("text") == name[:-4], "Unexpected original PDF name")
    for _ in range(3):
        adb("shell", "input", "keyevent", "KEYCODE_MOVE_END")
        adb("shell", "input", "keyevent", *["KEYCODE_DEL"] * len(name[:-4]))
        field = wait("rename input after clearing", editor)
        # Some Android versions expose the label as text on an empty field.
        if field.get("text") in (None, "", "File name"):
            break
    else:
        raise AssertionError("Could not clear original PDF name")
    adb("shell", "input", "text", R[:-4])
    wait("exact rename input", lambda: any(n.get("text") == R[:-4] for n in capture()))
    click(button)


def move_here():
    click("Internal storage")
    click("AuditTarget")
    click("Move here")


def phone():
    action(A, "Add to Star")
    tab("Home")
    shortcut("Starred", "Phone", A)
    tab("Phone")
    action(A, "Move")
    click("Cancel")
    visible(A)
    check_file(SRC + "/" + A, "A")
    check_file(DST + "/" + A, None)
    action(A, "Move")
    move_here()
    moved([A])
    tab("Home")
    shortcut("Starred", "Phone", A)
    click("Actions for " + A)
    click("Rename")
    rename(A, "Rename")
    check_file(DST + "/" + R, "A")
    check_file(DST + "/" + A, None)
    shortcut("Starred", "Phone", R)
    bin_action()
    restart()
    shortcut("Starred", "Phone", R)
    click("Actions for " + R)
    click("Remove from Star")
    shortcut("Starred", "Phone")
    check_file(DST + "/" + R, "A")
    record()


def moved(names):
    for name in names:
        check_file(SRC + "/" + name, None)
        check_file(DST + "/" + name, name[5])
    visible(C)
    def reconciled():
        screen = capture()
        return all(removed(screen, n, C) for n in names)
    wait("Download reconciled", reconciled)
    click("Back to folders")
    tap(visible("AuditTarget"))
    for name in names:
        verify_moved(DST, name)
    record()


def batch():
    x, y, right, bottom = bounds(visible(A))
    point = [str((x + right)//2), str((y + bottom)//2)]
    adb("shell", "input", "swipe", *point, *point, "900")
    see("1 selected")
    tap(visible(B))
    see("2 selected")
    click("Move selected PDFs")
    move_here()
    moved([A, B])
    restart()
    tab("Phone")
    tap(visible("AuditTarget"))
    verify_moved(DST, A)
    verify_moved(DST, B)


def rootmove():
    # Cover both directions, including the virtual Internal root and a
    # user-created folder outside the fixed FileObserver directory list.
    action(A, "Move")
    click("Internal storage")
    click("Move here")
    check_file(SRC + "/" + A, None)
    click("Back to folders")
    tap(visible("Internal"))
    verify_moved("/sdcard", A)
    action(A, "Move")
    click("Internal storage")
    click("New folder")
    see("Create Phone folder")
    adb("shell", "input", "text", "AuditFresh")
    click("Create")
    see("No subfolders here.")
    click("Move here")
    check_file("/sdcard/" + A, None)
    click("Back to folders")
    tap(visible("AuditFresh"))
    verify_moved("/sdcard/AuditFresh", A)
    action(A, "Move")
    move_here()
    check_file("/sdcard/AuditFresh/" + A, None)
    click("Back to folders")
    tap(visible("AuditTarget"))
    verify_moved(DST, A)
    restart()
    tab("Phone")
    tap(visible("AuditTarget"))
    verify_moved(DST, A)
    record()


def grid():
    action(A, "Move to Grid")
    see("Move PDF to Grid")
    click("Move")
    check_file(SRC + "/" + A, None)
    visible(C)
    wait("Phone no longer lists Grid import", lambda: removed(capture(), A, C))
    identity = record(A)
    imported = wait("stable Grid move database", database)[0]
    uri = imported["storage_uri"]
    require(uri.startswith("file://") or uri.startswith("/"),
            "Default emulator Grid import should use local file storage")
    path = unquote(urlparse(uri).path)
    size, stamp = disk_metadata(path)
    expected_size, source_stamp, _ = originals[A]
    now = int(adb("shell", "date", "+%s"))
    require(size == expected_size and stamp != source_stamp and abs(now - stamp) < 300,
            f"Phone to Grid must use new import time: {stamp}, source={source_stamp}, now={now}")
    passed(f"Phone-to-Grid new physical mtime {stamp}; original={source_stamp}")
    tab("Grid")
    action(A, "Set category", "PDF actions")
    click("Insurance")
    action(A, "Add to reminder", "PDF actions")
    click("Save")
    action(A, "Add to Star", "PDF actions")
    tab("Home")
    see("1 Grid PDFs")
    shortcut("Recent", "Grid", A)
    shortcut("Starred", "Grid", A)
    record(A, True, identity=identity)
    click("Actions for " + A[:-4])
    click("Rename")
    rename(A, "Save")
    shortcut("Starred", "Grid", R)
    shortcut("Recent", "Grid", R)
    record(R, True, identity=identity)
    tab("Grid")
    visible(R)
    require(row(capture(), A) is None, "Grid retained old name")
    action(R, "Move to Recycle Bin", "PDF actions")
    wait("empty Grid", lambda: any("All Your Docs. One Smart Place." in norm(n) for n in capture()))
    record(R, True, True, identity)
    tab("Home")
    see("0 Grid PDFs")
    shortcut("Recent", "Grid")
    shortcut("Starred", "Grid")
    bin_action(R)
    see("1 Grid PDFs")
    shortcut("Recent", "Grid", R)
    shortcut("Starred", "Grid", R)
    restart()
    tab("Grid")
    visible(R)
    record(R, True, identity=identity)
    # Exercise the production Grid Move dialog, not a repository mock.
    old_row = wait("stable Grid record before folder move", database)[0]
    old_uri = old_row["storage_uri"]
    require(old_uri.startswith("file://") or old_uri.startswith("/"), "Expected local Grid PDF")
    old_path = unquote(urlparse(old_uri).path)
    old_metadata = disk_metadata(old_path)
    tab("Home")
    shortcut("Recent", "Grid", R)
    click("Actions for " + R[:-4])
    click("Move to folder")
    see("Move PDF")
    click("Create folder")
    see("Create")
    adb("shell", "input", "text", "AuditMoveFolder")
    click("Create")
    click("Move")
    def moved_record():
        rows = database()
        return rows and len(rows) == 1 and rows[0]["storage_uri"] != old_uri
    wait("Grid move committed new location", moved_record)
    record(R, True, identity=identity)
    new_row = wait("stable Grid record after folder move", database)[0]
    new_uri = new_row["storage_uri"]
    new_path = unquote(urlparse(new_uri).path)
    require(new_row["created_at"] == old_row["created_at"] and new_row["updated_at"] == old_row["updated_at"],
            "Grid Move changed displayed document date")
    require(disk_metadata(new_path) == old_metadata, "Grid Move changed physical size or mtime")
    check_file(old_path, None)
    passed(f"Grid-to-Grid preserved ID, links and physical size/mtime={old_metadata}")


def trash():
    action(A, "Delete")
    click("Cancel")
    visible(A)
    record()
    check_file(SRC + "/" + A, "A")
    for choice in ("Restore", "Delete permanently"):
        action(A, "Delete")
        click("Move to recycle bin")
        check_file(SRC + "/" + A, None)
        visible(C)
        record(A, deleted=True)
        tab("Home")
        bin_action(A, choice)
        check_file(SRC + "/" + A, "A" if choice == "Restore" else None)
        record()
        tab("Phone")
        visible(C)
        if choice == "Restore":
            visible(A)
        else:
            require(row(capture(), A) is None, "Ghost Phone row after permanent delete")
    restart()
    bin_action()
    record()


def duplicate_result(current, pair):
    labels = [norm(n) for n in current]
    if not any(s.startswith("Last checked") for s in labels) or any(
            s.startswith(("Checking PDFs", "Finding your Phone", "Last checked (partial)"))
            or "could not be verified" in s or "Could not check duplicates" in s for s in labels):
        return False
    groups = [s for s in labels if " copies · " in s]
    if not pair:
        return not groups and "No verified duplicate groups in this view." in labels
    return (len(groups) == 1 and groups[0].endswith("2 copies · 1 extra · Phone")
            and all(any(name in s for s in labels) for name in (A, B))
            and all(C not in s for s in labels))


def duplicates():
    tab("Home")
    click("Duplicate Files")
    see("Phone vs Grid")
    wait("only identical pair, same-size control excluded", lambda: duplicate_result(capture(), True))
    passed("exact duplicate pair only")
    action(B, "Move to Recycle Bin")
    click("Verify and move")
    check_file(SRC + "/" + B, None)
    check_file(SRC + "/" + A, "A")
    record(B, deleted=True)
    click("Refresh")
    wait("completed empty duplicate scan", lambda: duplicate_result(capture(), False))
    back()
    bin_action(B)
    check_file(SRC + "/" + B, "A")
    check_file(SRC + "/" + A, "A")
    record()
    restart()
    click("Duplicate Files")
    wait("pair rediscovered after restore", lambda: duplicate_result(capture(), True))
    passed("keeper intact and duplicate group restored")


def external():
    # No refresh, restart or navigation between external edits and Phone observations.
    seed(A, "A")
    visible(A)
    old, new = SRC + "/" + A, SRC + "/" + R
    adb("shell", "mv", old, new)
    scan(old)
    scan(new)
    visible(R)
    require(row(capture(), A) is None, "Stale row after external rename")
    check_file(new, "A")
    tab("Home")
    shortcut("Recent", "Phone", R)
    tap(wait("Home search", lambda: one([n for n in capture() if
        n.get("class") == "android.widget.EditText"], "search")))
    adb("shell", "input", "text", "auditNew")
    tap(wait("Phone search filter", lambda: one([n for n in capture()
        if norm(n).startswith("Phone Storage")], "Phone source")))
    visible(R)
    see("Actions for " + R)
    click("Clear search")
    tab("Phone")
    visible(R)
    adb("shell", "rm", new)
    scan(new)
    wait("external delete", lambda: removed(capture(), R, C))
    check_file(new, None)
    record()


def removed(current, name, control):
    return row(current, control) is not None and row(current, name) is None


CASES = {f.__name__: f for f in (phone, batch, rootmove, grid, trash, duplicates, external)}


def run(case, apk):
    case_needs_metadata = case in ("phone", "batch", "rootmove", "grid")
    require(adb("shell", "getprop", "ro.kernel.qemu") == "1"
            and adb("shell", "id", "-u") == "0", "Require rooted disposable AVD")
    require(PACKAGE not in adb("shell", "pm", "list", "packages"), "Require fresh install")
    adb("shell", "test ! -e /sdcard/DocsGrid && test ! -e " + DST +
        " && test ! -e " + SRC + "/" + R)
    adb("shell", "wm", "size", "1080x3200")
    adb("shell", "wm", "density", "280")
    subprocess.run([sys.executable, str(Path(__file__).with_name("smoke_android_fresh_grid.py")),
                    "--apk", apk, "--output", str(OUT / "startup.json")], check=True)
    if case == "grid":
        adb("shell", "pm", "grant", PACKAGE, "android.permission.POST_NOTIFICATIONS")
    adb("shell", "mkdir", DST)
    seed(C, "C")
    if case != "external":
        seed(A, "A", historical=case_needs_metadata)
    if case in ("batch", "duplicates"):
        seed(B, "A" if case == "duplicates" else "B", historical=case_needs_metadata)
    restart()
    tab("Phone")
    tap(visible("Download"))
    visible(C)
    if case != "external":
        visible(A)
    CASES[case]()
    check_file(SRC + "/" + C, "C")
    passed("unrelated same-size document unchanged")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("case", choices=CASES)
    parser.add_argument("apk")
    args = parser.parse_args()
    OUT.mkdir(exist_ok=True)
    report = {"scenario": args.case, "passed_checks": checks, "status": "failed"}
    try:
        run(args.case, args.apk)
        report["status"] = "passed"
    except Exception:
        report["error"] = traceback.format_exc()
        report["last_ui"] = [(label(n), n.get("bounds")) for n in last]
        if last:
            (OUT / "nodes.json").write_text(json.dumps([dict(n.attrib) for n in last], indent=2))
        if checks:
            for name, command in [("failure.png", ["exec-out", "screencap", "-p"]),
                                  ("logcat.txt", ["logcat", "-d", "-t", "500"])]:
                with (OUT / name).open("wb") as out:
                    subprocess.run(["adb", *command], stdout=out, timeout=15, check=False)
        raise
    finally:
        (OUT / "report.json").write_text(json.dumps(report, indent=2))
