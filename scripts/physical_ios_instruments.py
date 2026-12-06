#!/usr/bin/env python3
"""Record real iPhone native allocation/leak and energy traces using Xcode.
No simulation, no reset, no private document data, no automatic leak-free claim.
"""
import argparse
import hashlib
import json
from pathlib import Path
import re
import subprocess
import time
import xml.etree.ElementTree as ET
from physical_device_acceptance import device_apps, installed_version

def schema_names(xml):
    root=ET.fromstring(xml)
    return sorted({x.get("schema") for x in root.iter("table") if x.get("schema")})

def trace_digest(path):
    h=hashlib.sha256()
    for f in sorted(path.rglob("*")):
        if f.is_symlink(): raise ValueError("Unexpected trace symlink")
        if not f.is_file(): continue
        h.update(str(f.relative_to(path)).encode()+b"\0")
        with f.open("rb") as inp:
            for part in iter(lambda:inp.read(1024*1024),b""): h.update(part)
    return h.hexdigest()

def record(a):
    if installed_version(device_apps(a.device,a.bundle))!=a.build:
        raise ValueError("Installed physical iPhone build mismatch")
    templates=subprocess.check_output(["xcrun","xctrace","list","templates"],text=True,timeout=45)
    if not a.template.endswith(".tracetemplate") and a.template not in templates.splitlines() and a.template.strip() not in [x.strip() for x in templates.splitlines()]:
        raise ValueError("Selected Instruments template unavailable; choose an installed template")
    if a.trace.exists(): raise ValueError("Trace destination already exists")
    a.trace.parent.mkdir(parents=True,exist_ok=True)
    start=time.monotonic()
    # Operator repeats the matching fixture workload during the recording.
    # The template may be an authorized custom Power Profiler + CPU template.
    subprocess.run(["xcrun","xctrace","record","--device",a.device,
        "--template",a.template,"--attach",a.process,"--time-limit","30m",
        "--output",str(a.trace)],check=True,timeout=2100)
    duration=round(time.monotonic()-start)
    if duration<1795 or not a.trace.is_dir():
        raise RuntimeError("Native trace did not complete a full observation")
    toc=subprocess.check_output(["xcrun","xctrace","export","--input",str(a.trace),"--toc"],timeout=180)
    schemas=schema_names(toc)
    if not schemas: raise ValueError("No trace data tables")
    if a.mode=="heap":
        required=[s for s in schemas if re.search("alloc|leak",s,re.I)]
        if not any("alloc" in s.lower() for s in required) or not any("leak" in s.lower() for s in required):
            raise ValueError("Trace does not contain both allocation and leak instruments")
    else:
        required=[s for s in schemas if re.search("power|energy|cpu",s,re.I)]
        if not any(re.search("power|energy",s,re.I) for s in required):
            raise ValueError("Trace does not contain an energy/power instrument")
    return {"status":"captured_review_required","platform":"ios","mode":a.mode,
            "commit":a.commit,"artifact_sha256":a.artifact_hash,"build":a.build,
            "role":a.role,"workload":a.workload,"repeat":a.repeat,"device_alias":a.fixture_device,
            "duration_seconds":duration,"trace_sha256":trace_digest(a.trace),
            "schemas":required,"scope":"Physical Xcode Instruments trace. Review actual native allocations/leak or energy tables before certification; wall time is not a power measurement."}

def main():
    p=argparse.ArgumentParser(description=__doc__)
    p.add_argument("--device",required=True)
    p.add_argument("--fixture-device",required=True)
    p.add_argument("--bundle",required=True)
    p.add_argument("--build",required=True)
    p.add_argument("--process",required=True)
    p.add_argument("--template",required=True)
    p.add_argument("--mode",choices=["heap","energy"],required=True)
    p.add_argument("--role",choices=["baseline","candidate"],required=True)
    p.add_argument("--workload",choices=["idle","fixture-workflow"],required=True)
    p.add_argument("--repeat",type=int,choices=[1,2,3],required=True)
    p.add_argument("--artifact-hash",required=True)
    p.add_argument("--commit",required=True)
    p.add_argument("--trace",type=Path,required=True)
    p.add_argument("--output",type=Path,required=True)
    p.add_argument("--authorized-dedicated-device",action="store_true")
    a=p.parse_args()
    if not a.authorized_dedicated_device or not re.fullmatch("[a-f0-9]{64}",a.artifact_hash) or not re.fullmatch("[a-f0-9]{40}",a.commit):
        p.error("Dedicated-device authorization and exact artifact/commit identities required")
    a.output.parent.mkdir(parents=True,exist_ok=True)
    report={"status":"failed","platform":"ios","mode":a.mode}
    try:
        report=record(a)
    except Exception as exc:
        report["error_type"]=type(exc).__name__
        raise
    finally:
        a.output.write_text(json.dumps(report,indent=2)+"\n")

if __name__=="__main__":
    main()
