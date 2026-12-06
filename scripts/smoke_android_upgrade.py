#!/usr/bin/env python3
"""Disposable Android emulator: actual install -r, file hash and UI retention."""
import argparse
import hashlib
import json
import os
from pathlib import Path, PurePosixPath
import shlex
import re
import time
from tempfile import TemporaryDirectory
from benchmark_android_cold_launch import ACTIVITY, PACKAGE, adb, file_sha256
from smoke_android_fresh_grid import nodes, label, tap, find_grid_tab, recover_launcher
from profile_android_resources import select

FOLDER = "DocsGridUpgradeFixtureFolder"
SOURCE = "/sdcard/Download/DocsGridUpgradeFixture.pdf"
ROOT = "/sdcard/DocsGrid/My Files/Folders/" + FOLDER

def fixture_pdf():
    # Build a valid minimal, one-page PDF with a correct xref table.
    objects = [b"<< /Type /Catalog /Pages 2 0 R >>",
               b"<< /Type /Pages /Kids [3 0 R] /Count 1 >>",
               b"<< /Type /Page /Parent 2 0 R /MediaBox [0 0 200 200] /Resources << >> >>"]
    data = b"%PDF-1.4\n"
    offsets = [0]
    for i, body in enumerate(objects,1):
        offsets.append(len(data))
        data += f"{i} 0 obj\n".encode()+body+b"\nendobj\n"
    xref = len(data)
    data += f"xref\n0 {len(offsets)}\n0000000000 65535 f \n".encode()
    for offset in offsets[1:]:
        data += f"{offset:010} 00000 n \n".encode()
    return data+f"trailer\n<< /Size {len(offsets)} /Root 1 0 R >>\nstartxref\n{xref}\n%%EOF\n".encode()

def normalized(node):
    return " ".join(label(node).split()).casefold()

def unique_node(current, text, prefix=False):
    target = text.casefold()
    matches = [n for n in current if n.get("enabled","true")=="true" and
               (normalized(n)==target or (prefix and normalized(n).startswith(target+" ")))]
    if len(matches)>1:
        matches=[n for n in matches if n.get("clickable")=="true"]
    return matches[0] if len(matches)==1 else None

def wait_node(text, timeout=40, prefix=False):
    end=time.monotonic()+timeout
    while time.monotonic()<end:
        item=unique_node(nodes(),text,prefix)
        if item is not None:
            return item
        time.sleep(.35)
    raise RuntimeError("Expected unique UI control not found: "+text)

def click(text,timeout=40,prefix=False):
    tap(wait_node(text,timeout,prefix))

def home_ready():
    deadline=time.monotonic()+60
    recovered=False
    while time.monotonic()<deadline:
        current=nodes()
        fresh=unique_node(current,"Start fresh")
        if fresh is not None:
            tap(fresh)
        elif not recovered and recover_launcher(current):
            recovered=True
        elif find_grid_tab(current) is not None:
            return
        time.sleep(.4)
    raise RuntimeError("Home navigation unavailable")

def launch():
    adb("shell","am","start","-W","-n",ACTIVITY)
    home_ready()

def pdf_path():
    values=adb("shell","find "+shlex.quote(ROOT)+" -type f -name '*.pdf'").splitlines()
    if len(values)!=1 or not values[0].startswith(ROOT+"/"):
        raise RuntimeError("Fixture must have exactly one PDF at the expected folder")
    return values[0]

def digest(path):
    return adb("shell","sha256sum "+shlex.quote(path)).split()[0]

def show_fixture(name):
    select("Grid",3)
    click(FOLDER,prefix=True)
    wait_node(name,prefix=True)

def grant():
    adb("shell","appops","set",PACKAGE,"MANAGE_EXTERNAL_STORAGE","allow")

def main():
    p=argparse.ArgumentParser()
    p.add_argument("--input-dir",type=Path,required=True)
    p.add_argument("--output",type=Path,required=True)
    a=p.parse_args()
    if os.environ.get("GITHUB_ACTIONS")!="true" or adb("shell","getprop","ro.kernel.qemu")!="1":
        raise RuntimeError("Upgrade test refuses physical devices and non-CI execution")
    if PACKAGE in adb("shell","pm","list","packages"):
        raise RuntimeError("Upgrade test needs a new disposable emulator")
    base=json.loads((a.input_dir/"prepare.json").read_text())
    old,new=a.input_dir/"previous.apk",a.input_dir/"candidate.apk"
    if file_sha256(old)!=base["previous_test_sha256"] or file_sha256(new)!=base["candidate_test_sha256"]:
        raise RuntimeError("Prepared APK checksum mismatch")
    report={**base,"status":"incomplete","stage":"install_previous"}
    a.output.parent.mkdir(parents=True,exist_ok=True)
    try:
        adb("install",str(old),timeout=240)
        grant()
        launch()
        report["stage"]="create_fixture_in_previous_release"
        with TemporaryDirectory() as d:
            fixture=Path(d)/"fixture.pdf"
            fixture.write_bytes(fixture_pdf())
            expected=hashlib.sha256(fixture.read_bytes()).hexdigest()
            adb("push",str(fixture),SOURCE)
        adb("shell","am","start","-W","-a","android.intent.action.SEND","-t","application/pdf",
            "--eu","android.intent.extra.STREAM","file://"+SOURCE,"-n",ACTIVITY)
        wait_node("Save to DocsGrid")
        click("Create folder")
        wait_node("Folder name",prefix=True)
        adb("shell","input","text",FOLDER)
        click("Create")
        click("Save PDF")
        home_ready()
        deadline=time.monotonic()+30
        path=None
        while time.monotonic()<deadline:
            try:
                path=pdf_path()
                break
            except RuntimeError:
                time.sleep(.5)
        if path is None or digest(path)!=expected:
            raise RuntimeError("Old release did not import exact fixture PDF bytes")
        name=PurePosixPath(path).name
        show_fixture(name)
        report["previous_fixture_verified"]=True
        report["stage"]="install_candidate_without_uninstall"
        adb("shell","am","force-stop",PACKAGE)
        # Never uninstall or clear application data between these two installs.
        adb("install","-r",str(new),timeout=240)
        grant()
        launch()
        show_fixture(name)
        if pdf_path()!=path or digest(path)!=expected:
            raise RuntimeError("Upgrade changed the fixture PDF path or bytes")
        report["in_place_upgrade_verified"]=True
        report["stage"]="permission_revocation_relaunch"
        adb("shell","am","force-stop",PACKAGE)
        adb("shell","appops","set",PACKAGE,"MANAGE_EXTERNAL_STORAGE","deny")
        permission=adb("shell","appops","get",PACKAGE,"MANAGE_EXTERNAL_STORAGE")
        if "deny" not in permission:
            raise RuntimeError("Permission revocation did not take effect")
        adb("shell","am","start","-W","-n",ACTIVITY)
        time.sleep(2)
        if not adb("shell","pidof",PACKAGE) or digest(path)!=expected:
            raise RuntimeError("Permission revocation crashed app or changed PDF bytes")
        grant()
        adb("shell","am","force-stop",PACKAGE)
        launch()
        show_fixture(name)
        if pdf_path()!=path or digest(path)!=expected:
            raise RuntimeError("PDF not preserved after permission recovery")
        report["permission_recovery_verified"]=True
        report["stage"]="force_stop_relaunch"
        for _ in range(2):
            adb("shell","am","force-stop",PACKAGE)
            launch()
            show_fixture(name)
            if pdf_path()!=path or digest(path)!=expected:
                raise RuntimeError("PDF lost after force stop/relaunch")
        report["force_stop_relaunch_verified"]=True
        report["stage"]="memory_trim_relaunch"
        # Ask Android to dispatch a real trim notification; do not claim this
        # simulates the full kernel OOM killer or physical low-RAM hardware.
        adb("shell","input","keyevent","KEYCODE_HOME")
        time.sleep(2)
        trim=adb("shell","am","send-trim-memory",PACKAGE,"RUNNING_CRITICAL")
        if re.search(r"error|exception|unknown|not found|no process",trim,re.I):
            raise RuntimeError("Memory trim was rejected: "+trim)
        launch()
        show_fixture(name)
        if pdf_path()!=path or digest(path)!=expected:
            raise RuntimeError("Memory trim changed fixture bytes or identity")
        report["memory_trim_relaunch_verified"]=True
        report["pdf_sha256"]=expected
        report["status"]="passed"
        report["stage"]="passed"
    except Exception as error:
        report["error"]=str(error)
        raise
    finally:
        a.output.write_text(json.dumps(report,indent=2)+"\n")
        print(json.dumps(report,indent=2),flush=True)

if __name__=="__main__":
    main()
