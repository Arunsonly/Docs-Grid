#!/usr/bin/env python3
"""Operator-assisted physical biometric and signed iOS upgrade acceptance.
Use only a dedicated fixture device and an already-authorized local Appium
session. The operator uses real system authentication; never enter or record
PINs, biometric samples or app contents. No uninstall, clear or reset.
"""
import argparse
import hashlib
import json
from pathlib import Path, PurePosixPath
import plistlib
import re
import subprocess
import tempfile
import time
import urllib.parse
import urllib.request
import xml.etree.ElementTree as ET
import zipfile

ANDROID="com.docsgrid.mobile"
DIGEST=re.compile(r"[a-f0-9]{64}")
DATA_TABLES=("folders","documents","categories","tags","document_tags","reminders","smart_collections","settings")
IDENTITY_FIELDS={
    "folders":("id","name","parent_id","deleted_at"),
    "documents":("id","name","original_name","size_bytes","sha256","folder_id","category_id","deleted_at","expiry_date","metadata_json"),
    "categories":("id","name"),
    "tags":("id","name"),
    "document_tags":("document_id","tag_id"),
    "reminders":("id","document_id","title","note","remind_at_utc","timezone_id","recurrence_rule","lead_days","enabled","status"),
    "smart_collections":("id","name","query_text","favorites_only","recent_only"),
    "settings":("key","value_json"),
}
# Ignore volatile operational settings; keep actual feature metadata.
FEATURE_SETTINGS={"quick_access_pins_v1"}

def run(*args):
    result=subprocess.run(args,capture_output=True,timeout=180)
    if result.returncode:
        raise RuntimeError("Command failed: "+args[0]+" "+args[1])
    return result.stdout

def file_hash(path):
    h=hashlib.sha256()
    with Path(path).open("rb") as f:
        for part in iter(lambda:f.read(1024*1024),b""): h.update(part)
    return h.hexdigest()

def canonical(value):
    if isinstance(value,str):
        try: return json.loads(value)
        except ValueError: pass
    return value

def snapshot(path):
    """Validate actual full backup bytes and compare logical fixture identities.
    Read only; do not extract paths or restore onto a user's device.
    """
    with zipfile.ZipFile(path) as z:
        names=z.namelist()
        if len(names)!=len(set(names)):
            raise ValueError("Duplicate backup entries")
        manifest=json.loads(z.read("manifest.json"))
        if manifest.get("format")!="DocsGridBackup" or manifest.get("backupType")!="full":
            raise ValueError("A full DocsGrid backup is required")
        tables={}
        metadata={x["entry"]:x for x in manifest.get("metadataFiles",[])}
        for table in DATA_TABLES:
            entry=table+".json"
            data=z.read(entry)
            evidence=metadata.get(entry)
            if not evidence or hashlib.sha256(data).hexdigest()!=evidence.get("sha256") or len(data)!=evidence.get("sizeBytes"):
                raise ValueError("Metadata checksum missing or invalid: "+entry)
            rows=json.loads(data)
            if not isinstance(rows,list): raise ValueError("Expected table rows")
            if table=="settings": rows=[x for x in rows if x.get("key") in FEATURE_SETTINGS]
            normalized=[]
            for row in rows:
                normalized.append({key:canonical(row.get(key)) if key in ("metadata_json","value_json") else row.get(key) for key in IDENTITY_FIELDS[table]})
            tables[table]=sorted(normalized,key=lambda x:json.dumps(x,sort_keys=True))
        docs=tables["documents"]
        if len(docs)<2 or not tables["folders"]:
            raise ValueError("At least two distinct fixture PDFs and a folder are required")
        if len({d["id"] for d in docs})!=len(docs): raise ValueError("Duplicate document IDs")
        payloads={}
        for item in manifest.get("files",[]):
            doc=item["documentId"]
            if doc in payloads: raise ValueError("Duplicate PDF manifest identity")
            with z.open(item["entry"]) as f:
                h=hashlib.sha256()
                size=0
                for part in iter(lambda:f.read(1024*1024),b""):
                    h.update(part);size+=len(part)
            digest=h.hexdigest()
            if item.get("sha256")!=digest: raise ValueError("PDF bytes changed")
            payloads[doc]=(digest,size)
        for d in docs:
            if d["id"] not in payloads or payloads[d["id"]]!=(d["sha256"],d["size_bytes"]):
                raise ValueError("Missing or inconsistent PDF content")
        # At least one nontrivial relation and personal note must survive.
        if not any(isinstance(d.get("metadata_json"),dict) and d["metadata_json"].get("personal_notes_v1") for d in docs):
            raise ValueError("Fixture must include a saved personal note")
        return tables,payloads

def compare_backups(before,after):
    a,b=snapshot(before),snapshot(after)
    if a!=b: raise ValueError("Fixture metadata, stable identities or PDF bytes changed")
    return {"document_count":len(a[0]["documents"]),"table_counts":{k:len(v) for k,v in a[0].items()},
            "before_backup_sha256":file_hash(before),"after_backup_sha256":file_hash(after)}

def extract_ipa(path,root):
    # Only explicitly authorized, signed test IPAs are accepted. Reject
    # traversal, symlinks, duplicate entries and ambiguous application roots.
    with zipfile.ZipFile(path) as z:
        names=set()
        for info in z.infolist():
            p=PurePosixPath(info.filename)
            if p.is_absolute() or ".." in p.parts or "\\" in info.filename or info.filename in names or (info.external_attr>>16)&0o170000==0o120000:
                raise ValueError("Unsafe IPA archive entry")
            names.add(info.filename)
        z.extractall(root)
    apps=list((Path(root)/"Payload").glob("*.app"))
    if len(apps)!=1: raise ValueError("Expected exactly one application in signed IPA")
    app=apps[0]
    run("codesign","--verify","--deep","--strict",str(app))
    info=plistlib.loads((app/"Info.plist").read_bytes())
    entitlements=plistlib.loads(run("codesign","-d","--entitlements",":-",str(app)))
    team=entitlements.get("com.apple.developer.team-identifier")
    bundle=info["CFBundleIdentifier"]
    if not team or entitlements.get("application-identifier")!=team+"."+bundle:
        raise ValueError("Application signing identity does not match bundle")
    return app,{"bundle":bundle,"team":team,"version":str(info["CFBundleVersion"]),
                "sha256":file_hash(path)}

def version_key(value):
    if not re.fullmatch(r"\d+(?:\.\d+)*",value):
        raise ValueError("Invalid bundle version")
    parts=[int(x) for x in value.split(".")]
    while len(parts)>1 and parts[-1]==0: parts.pop()
    return tuple(parts)

def compatible(old,new):
    return old["bundle"]==new["bundle"] and old["team"]==new["team"] and version_key(new["version"])>version_key(old["version"])

def device_apps(udid,bundle):
    with tempfile.TemporaryDirectory() as d:
        result=Path(d)/"apps.json"
        run("xcrun","devicectl","device","info","apps","--device",udid,"--json-output",str(result))
        data=json.loads(result.read_text())
        rows=data.get("result",{}).get("apps",[])
        matches=[a for a in rows if a.get("bundleIdentifier")==bundle]
        if len(matches)!=1: raise ValueError("Unique installed iOS app not found")
        return matches[0]

def installed_version(row):
    value=row.get("bundleVersion",row.get("version"))
    if not isinstance(value,str): raise ValueError("Installed bundle version missing")
    return value

class Session:
    def __init__(self,url,session):
        u=urllib.parse.urlsplit(url)
        if u.scheme!="http" or u.hostname not in ("127.0.0.1","localhost","::1") or not re.fullmatch(r"[A-Za-z0-9_-]+",session):
            raise ValueError("Local authorized Appium session required")
        self.url=url.rstrip("/")+"/session/"+session
    def request(self,method,path="",body=None):
        data=json.dumps(body).encode() if body is not None else None
        request=urllib.request.Request(self.url+path,data=data,method=method,headers={"Content-Type":"application/json"})
        with urllib.request.urlopen(request,timeout=40) as response:
            answer=json.load(response)
        value=answer.get("value")
        if isinstance(value,dict) and value.get("error"): raise RuntimeError("Appium request failed")
        return value
    def labels(self):
        root=ET.fromstring(self.request("GET","/source"))
        labels=set()
        for item in root.iter():
            if item.get("visible")=="false" or item.get("displayed")=="false": continue
            for k in ("text","content-desc","label","name"):
                value=item.get(k)
                if value: labels.add(" ".join(value.split()))
        return labels
    def wait(self,condition,description,timeout=45):
        deadline=time.monotonic()+timeout
        while time.monotonic()<deadline:
            if condition(self.labels()): return
            time.sleep(.5)
        raise RuntimeError(description)
    def tap(self,label):
        result=self.request("POST","/elements",{"using":"accessibility id","value":label})
        if len(result)!=1: raise RuntimeError("Unique accessibility element required: "+label)
        key=result[0].get("element-6066-11e4-a52e-4f735466cecf")
        if not key: raise RuntimeError("Missing W3C element identity")
        self.request("POST","/element/"+key+"/click",{})
    def activate(self,app):
        self.request("POST","/appium/device/activate_app",{"appId":app})
    def terminate(self,app):
        self.request("POST","/appium/device/terminate_app",{"appId":app})

def locked(labels):
    return "Unlock" in labels and not any(s=="Grid" or "Tab 3 of 3" in s or s=="Your library" for s in labels)

def home(labels):
    return "Unlock" not in labels and ("Grid Tab 3 of 3" in labels or ("Grid" in labels and "Home" in labels and "Phone" in labels))

def operator(prompt):
    if input(prompt+" Type CONFIRM after completing the stated action: ").strip()!="CONFIRM":
        raise RuntimeError("Physical operator did not confirm the action")

def biometric(a):
    if a.platform=="android":
        if run("adb","-s",a.device,"shell","getprop","ro.kernel.qemu").decode().strip()=="1" or a.device.startswith("emulator-"):
            raise ValueError("Real Android device required")
        app=ANDROID
        paths=run("adb","-s",a.device,"shell","pm","path",app).decode().splitlines()
        if len(paths)!=1: raise ValueError("Expected one installed APK")
        installed=run("adb","-s",a.device,"shell","sha256sum",paths[0].removeprefix("package:")).decode().split()[0]
        if installed!=a.artifact_hash: raise ValueError("Physical APK hash mismatch")
        if a.method!="fingerprint": raise ValueError("Android fingerprint test required")
    else:
        if a.method not in ("face-id","touch-id"): raise ValueError("Physical Apple biometric required")
        app=a.bundle
        if not app: raise ValueError("iOS bundle required")
        device_apps(a.device,app) # CoreDevice physical hardware path, not simctl.
        # Apple does not expose installed IPA byte hashes via this API.
        operator("Confirm this provisioned iPhone has the exact signed fixture IPA under test installed")
    session=Session(a.appium,a.session)
    session.activate(app)
    operator("On the fixture device, enable App Lock with Immediate timeout using native authentication, then return to Home")
    session.wait(home,"Unlocked Home not visible")
    session.terminate(app)
    session.activate(app)
    session.wait(locked,"Cold start failed to show locked UI")
    session.tap("Unlock")
    operator("Cancel the actual native authentication prompt. Do not enter a PIN")
    session.wait(locked,"Canceled native prompt exposed the document library")
    session.tap("Unlock")
    operator("Use an unrecognized biometric once, then cancel the native prompt. Do not use passcode fallback")
    session.wait(locked,"Failed biometric exposed the library")
    session.tap("Unlock")
    operator("Authenticate with the enrolled "+a.method+" only, without passcode fallback")
    session.wait(home,"Successful biometric did not open library")
    # Use actual OS background/resume without touching private credentials.
    operator("Background DocsGrid and return to it with Immediate lock enabled")
    session.wait(locked,"Immediate lock on background/resume failed")
    return {"status":"passed","platform":a.platform,"method":a.method,
            "candidate_artifact_sha256":a.artifact_hash,
            "cold_start_locked":True,"cancel_locked":True,"failed_biometric_locked":True,
            "enrolled_biometric_unlocked":True,"resume_locked":True,
            "scope":"Automated accessibility assertions; physical biometric method and operator actions attested by on-device operator"}

def ios_upgrade(a):
    if a.previous_ipa is None or a.candidate_ipa is None or a.before is None or a.after is None:
        raise ValueError("Both signed IPAs and before/after full fixture backup paths required")
    with tempfile.TemporaryDirectory() as d:
        old_app,old=extract_ipa(a.previous_ipa,Path(d)/"previous")
        new_app,new=extract_ipa(a.candidate_ipa,Path(d)/"candidate")
        if not compatible(old,new): raise ValueError("IPA signing team, bundle identity or version incompatible")
        if new["sha256"]!=a.artifact_hash: raise ValueError("Candidate IPA hash mismatch")
        if installed_version(device_apps(a.device,old["bundle"]))!=old["version"]:
            raise ValueError("Prior signed version must already be installed on the fixture phone")
        operator("Confirm the previous signed release is installed with only synthetic fixture data; export a fresh full backup to the specified before path")
        if not a.before.is_file() or time.time()-a.before.stat().st_mtime>900:
            raise ValueError("Fresh before-upgrade full backup missing")
        snapshot(a.before)
        if a.after.exists():
            raise ValueError("After-backup path must not exist before upgrade")
        session=Session(a.appium,a.session)
        session.activate(old["bundle"])
        session.wait(home,"Previous app Home unavailable")
        session.terminate(old["bundle"])
        # Install candidate over existing app using CoreDevice; no uninstall
        # or erase operation exists in this test.
        run("xcrun","devicectl","device","install","app","--device",a.device,str(new_app))
        if installed_version(device_apps(a.device,new["bundle"]))!=new["version"]:
            raise RuntimeError("Installed app version did not advance")
        session.activate(new["bundle"])
        session.wait(home,"Candidate app failed to launch")
        operator("Open the retained fixture PDFs and profile on the candidate, then export a new full backup to the specified after path. Do not import or restore the old backup")
        if not a.after.is_file(): raise ValueError("After-upgrade backup missing")
        data=compare_backups(a.before,a.after)
        return {"status":"passed","platform":"ios","previous":old,"candidate":new,
                "installed_version_advanced":True,"in_place_upgrade":True,
                "fixture_retention":data,"scope":"Signed IPA identity, physical device in-place install, accessibility and verified backup data; export actions operator-assisted"}

def main():
    p=argparse.ArgumentParser(description=__doc__)
    p.add_argument("test",choices=["biometric","ios-upgrade"])
    p.add_argument("--device",required=True)
    p.add_argument("--platform",choices=["android","ios"],required=True)
    p.add_argument("--method",choices=["fingerprint","face-id","touch-id"])
    p.add_argument("--bundle")
    p.add_argument("--appium",default="http://127.0.0.1:4723")
    p.add_argument("--session",required=True)
    p.add_argument("--artifact-hash",required=True)
    p.add_argument("--previous-ipa",type=Path)
    p.add_argument("--candidate-ipa",type=Path)
    p.add_argument("--before",type=Path)
    p.add_argument("--after",type=Path)
    p.add_argument("--output",type=Path,required=True)
    p.add_argument("--authorized-dedicated-device",action="store_true")
    a=p.parse_args()
    if not a.authorized_dedicated_device or not DIGEST.fullmatch(a.artifact_hash):
        p.error("Explicit dedicated-device authorization and artifact hash required")
    if a.test=="ios-upgrade" and a.platform!="ios": p.error("iOS required")
    report={"status":"incomplete","test":a.test}
    a.output.parent.mkdir(parents=True,exist_ok=True)
    try:
        report.update(biometric(a) if a.test=="biometric" else ios_upgrade(a))
    except Exception as error:
        report["status"]="failed"
        report["error"]=str(error)
        raise
    finally:
        a.output.write_text(json.dumps(report,indent=2)+"\n")

if __name__=="__main__":
    main()
