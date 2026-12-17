#!/usr/bin/env python3
"""Disposable Android emulator: actual install -r, file hash and UI retention."""
import argparse
import json
import os
from pathlib import Path, PurePosixPath
import shlex
import re
import time
from tempfile import TemporaryDirectory
from benchmark_android_cold_launch import ACTIVITY, PACKAGE, adb, file_sha256
from smoke_android_fresh_grid import nodes, label, tap, find_grid_tab, recover_launcher, grant_first_launch_storage
from profile_android_resources import select

FOLDER = "DocsGridUpgradeFixtureFolder"
FIXTURE_NAME = "DocsGridUpgradeFixture.pdf"
DOWNLOADS = "content://media/external_primary/downloads"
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
    current=[]
    recovered_launcher=False
    while time.monotonic()<end:
        current=nodes()
        # The old release may be hidden behind a system launcher ANR.
        # Recover only that known system dialog, once, and still require the
        # actual PDF import UI. Never dismiss a DocsGrid ANR or fake a pass.
        if text == "Save to DocsGrid" and not recovered_launcher and recover_launcher(current):
            recovered_launcher=True
            continue
        item=unique_node(current,text,prefix)
        if item is not None:
            return item
        time.sleep(.35)
    raise RuntimeError("Expected unique UI control not found: "+text+
                       "; last UI labels: "+repr([label(n) for n in current if label(n)]))

def folder_name_field(current):
    # Flutter exposes an editable field with either its hint or a focused
    # EditText without hint. Only accept it in the actual Create dialog,
    # not the PDF rename field of the underlying import dialog.
    if unique_node(current,"Create") is None:
        return None
    candidates=[n for n in current if n.get("package")==PACKAGE
                and n.get("class")=="android.widget.EditText"
                and n.get("enabled","true")=="true"]
    named=[n for n in candidates if normalized(n)=="folder name"
           or normalized(n).startswith("folder name ")]
    if len(named)==1:
        return named[0]
    if named:
        return None
    focused=[n for n in candidates if n.get("focused")=="true"]
    return focused[0] if len(focused)==1 else None

def enter_folder_name():
    deadline=time.monotonic()+40
    current=[]
    while time.monotonic()<deadline:
        current=nodes()
        field=folder_name_field(current)
        if field is not None and field.get("focused") == "true":
            # The dialog autofocuses this input. Opening the keyboard moves
            # the dialog, so tapping old bounds can dismiss it.
            adb("shell","input","text",FOLDER)
            while time.monotonic() < deadline:
                current = nodes()
                field = folder_name_field(current)
                if field is not None and field.get("text") == FOLDER:
                    return
                if unique_node(current, "Save PDF") is not None and field is None:
                    raise RuntimeError("Create folder dialog closed before the name was confirmed")
                time.sleep(.25)
            break
        time.sleep(.35)
    raise RuntimeError("Create folder dialog has no unique editable field: "+
                       repr([dict(n.attrib) for n in current]))

def click(text,timeout=40,prefix=False):
    tap(wait_node(text,timeout,prefix))

def home_ready(*, no_recovery_prompt=False):
    deadline=time.monotonic()+60
    recovered=False
    while time.monotonic()<deadline:
        current=nodes()
        skip_tour=unique_node(current,"Skip tour")
        fresh=unique_node(current,"Start fresh")
        if no_recovery_prompt and any(unique_node(current, x) is not None
                for x in ("Welcome Back!", "Restore My Data", "Start fresh", "Open settings")):
            raise RuntimeError("Unexpected recovery/permission prompt after ordinary upgrade")
        if skip_tour is not None:
            tap(skip_tour)
        elif fresh is not None:
            tap(fresh)
        elif not recovered and recover_launcher(current):
            recovered=True
        elif find_grid_tab(current) is not None:
            return
        time.sleep(.4)
    raise RuntimeError("Home navigation unavailable")

def launch(*, no_recovery_prompt=False):
    adb("shell","am","start","-W","-n",ACTIVITY)
    home_ready(no_recovery_prompt=no_recovery_prompt)

def publish_fixture(fixture, expected_hash):
    # Share a readable MediaStore item with a display name, as an Android
    # sender would. The shell's temporary copy is outside DocsGrid's library.
    staged = "/data/local/tmp/" + FIXTURE_NAME
    adb("push", str(fixture), staged)
    adb("shell", "content", "insert", "--uri", DOWNLOADS,
        "--bind", "_display_name:s:" + FIXTURE_NAME, "--bind", "mime_type:s:application/pdf",
        "--bind", "relative_path:s:Download/")
    selection = shlex.quote(f"_display_name='{FIXTURE_NAME}' AND relative_path='Download/'")
    rows = adb("shell", "content", "query", "--uri", DOWNLOADS,
               "--projection", "_id", "--where", selection)
    row = re.fullmatch(r"Row:\s*0\s+_id=(\d+)", rows)
    if row is None:
        raise RuntimeError(f"Expected one Downloads row for {FIXTURE_NAME}: {rows}")
    uri = f"{DOWNLOADS}/{row[1]}"
    adb("shell", f"content write --uri {uri} < {staged}")
    checksum = adb("shell", f"content read --uri {uri} | sha256sum")
    if checksum.split()[:1] != [expected_hash]:
        raise RuntimeError(f"Downloads provider returned the wrong bytes for {uri}: {checksum}")
    return uri

def start_fixture_share(uri):
    # Deliver SEND as the launch intent. Sending to an already resumed copy
    # of the previous release could leave it on Home with no import dialog.
    result = adb("shell", "am", "start", "-S", "-W", "-n", ACTIVITY,
                 "-a", "android.intent.action.SEND", "-t", "application/pdf",
                 "--grant-read-uri-permission", "--eu", "android.intent.extra.STREAM", uri)
    if "Status: ok" not in result.splitlines():
        raise RuntimeError(f"Android did not launch the PDF share: {result}")

def pdf_path():
    values=adb("shell","find "+shlex.quote(ROOT)+" -type f -name '*.pdf'").splitlines()
    if len(values)!=1 or not values[0].startswith(ROOT+"/"):
        raise RuntimeError("Fixture must have exactly one PDF at the expected folder")
    return values[0]

def digest(path):
    return adb("shell","sha256sum "+shlex.quote(path)).split()[0]

def show_fixture(name):
    select("Grid",3)
    deadline = time.monotonic() + 40
    while time.monotonic() < deadline:
        current = nodes()
        # A warm resume can retain the open folder and both its title and
        # breadcrumb. Neither of those controls is a folder row.
        if any(normalized(n) == FOLDER.casefold() for n in current):
            if unique_node(current, name, prefix=True) is not None:
                return
        rows = [n for n in current if n.get("long-clickable") == "true"
                or normalized(n).startswith(FOLDER.casefold() + " folder · ")]
        folder = unique_node(rows, FOLDER, prefix=True)
        if folder is not None:
            tap(folder)
            wait_node(name, prefix=True)
            return
        time.sleep(.35)
    raise RuntimeError(f"Grid did not show {FOLDER}/{name}: {[label(n) for n in current if label(n)]}")

def grant():
    adb("shell","appops","set",PACKAGE,"MANAGE_EXTERNAL_STORAGE","allow")

def scroll_settings_to_lock():
    deadline=time.monotonic()+25
    while time.monotonic()<deadline:
        current=nodes()
        item=unique_node(current,"App Lock",prefix=True)
        if item is not None:
            tap(item)
            return
        size=adb("shell","wm","size")
        matches=re.findall(r"(\d+)x(\d+)",size)
        if not matches:
            raise RuntimeError("Cannot determine disposable emulator display size")
        width,height=map(int,matches[-1])
        adb("shell","input","swipe",str(width//2),str(height*3//4),
            str(width//2),str(height//4),"350")
        time.sleep(.4)
    raise RuntimeError("App Lock setting not visible")

def credential_screen(current):
    return [n for n in current if
            n.get("package","") in ("com.android.systemui","com.android.settings")
            and (n.get("password")=="true" or
                 n.get("resource-id","").split("/")[-1] in ("pinEntry","lockPassword","passwordEntry"))]

def wait_credential():
    deadline=time.monotonic()+25
    while time.monotonic()<deadline:
        current=nodes()
        fields=credential_screen(current)
        if fields:
            return fields[0]
        for title in ("Use PIN","Use password","Use screen lock","Use device credential"):
            item=unique_node(current,title)
            if item is not None and item.get("package") in ("com.android.systemui","com.android.settings"):
                tap(item)
                break
        time.sleep(.4)
    raise RuntimeError("Android system credential screen did not appear")

def enter_test_pin(pin):
    # This is a disposable emulator's own newly configured credential,
    # never a user's actual PIN or an app authentication bypass.
    field=wait_credential()
    tap(field)
    for digit in pin:
        adb("shell","input","keyevent","KEYCODE_"+digit)
    time.sleep(.5)
    if credential_screen(nodes()):
        adb("shell","input","keyevent","KEYCODE_ENTER")

def locked_view():
    current=nodes()
    return unique_node(current,"Unlock") is not None and find_grid_tab(current) is None

def test_native_lock(name, path, expected, report):
    if os.environ.get("GITHUB_ACTIONS")!="true" or adb("shell","getprop","ro.kernel.qemu")!="1":
        raise RuntimeError("Native PIN test requires disposable CI emulator")
    pin="2468"
    configured=adb("shell","locksettings","set-pin",pin)
    if "set to" not in configured.lower():
        raise RuntimeError("Could not configure disposable device credential")
    select("Home",2)
    click("Settings")
    scroll_settings_to_lock()
    click("Enable App Lock",prefix=True)
    enter_test_pin(pin)
    wait_node("Unlock method",prefix=True)
    report["native_lock_enable_verified"]=True
    adb("shell","am","force-stop",PACKAGE)
    adb("shell","am","start","-W","-n",ACTIVITY)
    wait_node("Unlock")
    if not locked_view():
        raise RuntimeError("Locked app exposes navigation")
    click("Unlock")
    wait_credential()
    # Android may consume the first Back event to hide the credential IME.
    # A second Back is permitted only while the real system credential
    # dialog remains visible. Never send Back to the app's locked screen.
    adb("shell","input","keyevent","KEYCODE_BACK")
    deadline=time.monotonic()+12
    second_back=False
    while time.monotonic()<deadline:
        current=nodes()
        if unique_node(current,"Unlock") is not None and find_grid_tab(current) is None:
            break
        if find_grid_tab(current) is not None:
            raise RuntimeError("Canceled authentication exposed library")
        if not second_back and credential_screen(current):
            adb("shell","input","keyevent","KEYCODE_BACK")
            second_back=True
        time.sleep(.4)
    else:
        raise RuntimeError("Native credential cancellation did not return to the locked app")
    wait_node("Unlock")
    if not locked_view():
        raise RuntimeError("Canceled authentication exposed library")
    report["native_lock_cancel_verified"]=True
    click("Unlock")
    enter_test_pin(pin)
    home_ready()
    show_fixture(name)
    if pdf_path()!=path or digest(path)!=expected:
        raise RuntimeError("Authentication changed or lost fixture")
    report["native_lock_unlock_verified"]=True
    adb("shell","input","keyevent","HOME")
    time.sleep(4)
    adb("shell","am","start","-W","-n",ACTIVITY)
    wait_node("Unlock")
    if not locked_view() or any(name in str(n.attrib) for n in nodes()):
        raise RuntimeError("Private fixture or navigation visible after background")
    report["background_relock_verified"]=True
    click("Unlock")
    enter_test_pin(pin)
    home_ready()
    show_fixture(name)
    if pdf_path()!=path or digest(path)!=expected:
        raise RuntimeError("Background unlock did not preserve fixture")
    report["background_unlock_verified"]=True

def wait_thumbnail_revision(*markers, timeout=30):
    """Require evidence from the actual release process, not elapsed time alone."""
    end=time.monotonic()+timeout
    while time.monotonic()<end:
        lines=adb("logcat","-d","-v","brief","flutter:I","*:S",timeout=15).splitlines()
        for marker in markers:
            if any(line.rstrip().endswith("DOCSGRID_THUMBNAIL "+marker) for line in lines):
                return marker
        time.sleep(.5)
    raise RuntimeError("No verified thumbnail cache evidence: "+repr(markers))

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
        report["stage"]="publish_fixture_to_downloads"
        with TemporaryDirectory() as d:
            fixture=Path(d)/FIXTURE_NAME
            fixture.write_bytes(fixture_pdf())
            expected=file_sha256(fixture)
            uri=publish_fixture(fixture,expected)
        report["stage"]="open_share_in_previous_release"
        start_fixture_share(uri)
        wait_node("Save to DocsGrid")
        report["stage"]="create_fixture_in_previous_release"
        click("Create folder")
        enter_folder_name()
        click("Create")
        wait_node("Destination folder " + FOLDER)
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
        launch(no_recovery_prompt=True)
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
        report["stage"]="warm_thumbnail_cache"
        wait_thumbnail_revision("revision_ready","revision_hit")
        report["stage"]="force_stop_relaunch"
        for _ in range(2):
            adb("shell","am","force-stop",PACKAGE)
            adb("logcat","-c")
            launch()
            show_fixture(name)
            if pdf_path()!=path or digest(path)!=expected:
                raise RuntimeError("PDF lost after force stop/relaunch")
            wait_thumbnail_revision("revision_hit")
        report["force_stop_relaunch_verified"]=True
        report["cold_thumbnail_cache_hit_verified"]=True
        report["stage"]="memory_trim_relaunch"
        # Ask Android to dispatch a real trim notification; do not claim this
        # simulates the full kernel OOM killer or physical low-RAM hardware.
        adb("shell","input","keyevent","KEYCODE_HOME")
        time.sleep(2)
        trim=adb("shell","am","send-trim-memory",PACKAGE,"COMPLETE")
        if re.search(r"error|exception|unknown|not found|no process",trim,re.I):
            raise RuntimeError("Memory trim was rejected: "+trim)
        launch()
        show_fixture(name)
        if pdf_path()!=path or digest(path)!=expected:
            raise RuntimeError("Memory trim changed fixture bytes or identity")
        report["memory_trim_relaunch_verified"]=True
        report["stage"]="native_device_credential"
        test_native_lock(name,path,expected,report)
        report["pdf_sha256"]=expected
        # Only after all non-destructive in-place upgrade and lock checks.
        # This is a disposable CI emulator with synthetic fixture data.
        report["stage"]="clean_reinstall_previous_library"
        adb("uninstall",PACKAGE,timeout=120)
        if digest(path)!=expected:
            raise RuntimeError("Shared DocsGrid fixture did not survive uninstall")
        adb("install",str(new),timeout=240)
        adb("shell","appops","set",PACKAGE,"MANAGE_EXTERNAL_STORAGE","deny")
        adb("shell","am","start","-W","-n",ACTIVITY)
        grant_first_launch_storage()
        wait_node("Welcome Back!")
        wait_node("Restore My Data")
        # Declining recovery must leave the original bytes untouched.
        click("Start fresh")
        home_ready(no_recovery_prompt=True)
        if digest(path)!=expected:
            raise RuntimeError("First-launch choice modified previous PDF bytes")
        report["clean_reinstall_prompt_verified"]=True
        report["status"]="passed"
        report["stage"]="passed"
    except Exception as error:
        report["error"]=str(error)
        try:
            report["last_ui_nodes"]=[dict(n.attrib) for n in nodes()]
        except Exception as diagnostic_error:
            report["diagnostic_error"]=str(diagnostic_error)
        raise
    finally:
        a.output.write_text(json.dumps(report,indent=2)+"\n")
        print(json.dumps(report,indent=2),flush=True)

if __name__=="__main__":
    main()
