#!/usr/bin/env python3
"""Read-only physical-device charge-counter/CPU/PSS sampling.
Run via wireless ADB on an explicitly authorized disposable test phone.
No app installation, credential entry, charging override, storage fill or reset.
The operator performs the identical fixture workflow in baseline/candidate sessions.
"""
import argparse
import json
import math
from pathlib import Path
import re
import statistics
import subprocess
import time

PACKAGE="com.docsgrid.mobile"

def adb(serial,*args):
    return subprocess.check_output(["adb","-s",serial,*args],
        text=True,stderr=subprocess.STDOUT,timeout=30).strip()

def parse_battery(text):
    values={}
    for line in text.splitlines():
        k,sep,v=line.strip().partition(":")
        if sep: values[k.strip().lower()]=v.strip().lower()
    for key in ("ac powered","usb powered","wireless powered"):
        if values.get(key)!="false":
            raise ValueError("Device must be physically unplugged; use wireless ADB")
    if values.get("dock powered","false")!="false":
        raise ValueError("Device must be unplugged")
    charge=int(values.get("charge counter","0"))
    voltage=int(values.get("voltage","0"))
    temperature=int(values.get("temperature","0"))
    level=int(values.get("level","-1"))
    if charge<=0 or not 2500<=voltage<=5000 or not 0<=level<=100:
        raise ValueError("Usable physical charge counter/voltage/level is not available")
    if not 100<=temperature<=450:
        raise ValueError("Device temperature outside controlled test conditions")
    return {"charge_uah":charge,"voltage_mv":voltage,"temperature_tenths_c":temperature,"level":level}

def metrics(samples):
    if len(samples)<2:
        raise ValueError("At least two samples needed")
    seconds=samples[-1]["elapsed_s"]-samples[0]["elapsed_s"]
    if seconds<1795:
        raise ValueError("A full 30-minute observation is required")
    charges=[x["battery"]["charge_uah"] for x in samples]
    if charges[0]<=charges[-1]:
        raise ValueError("No measurable discharge or fuel-gauge recalibration")
    if any(b>a for a,b in zip(charges,charges[1:])):
        raise ValueError("Charge counter increased: unstable baseline, charging or recalibration")
    temperatures=[x["battery"]["temperature_tenths_c"] for x in samples]
    if max(temperatures)-min(temperatures)>50:
        raise ValueError("Temperature varied by more than 5 C")
    # Integrate charge loss times average terminal voltage. This is total
    # device discharge, not an app-specific power-rail or energy estimate.
    energy=sum((a["battery"]["charge_uah"]-b["battery"]["charge_uah"])*
        (a["battery"]["voltage_mv"]+b["battery"]["voltage_mv"])/2/1e6
        for a,b in zip(samples,samples[1:]))
    cpu=[x["cpu_percent"] for x in samples if x["cpu_percent"] is not None]
    return {"duration_s":seconds,"device_discharge_uah":charges[0]-charges[-1],
            "device_discharge_mwh":round(energy,3),
            "device_average_mw":round(energy*3600/seconds,3),
            "pss_peak_kib":max(x["pss_kib"] for x in samples),
            "pss_delta_kib":samples[-1]["pss_kib"]-samples[0]["pss_kib"],
            "cpu_sample_count":len(cpu),"cpu_median_percent":statistics.median(cpu) if cpu else None}

def sample(serial,start):
    battery=parse_battery(adb(serial,"shell","dumpsys","battery"))
    mem=adb(serial,"shell","dumpsys","meminfo",PACKAGE)
    m=re.search(r"TOTAL PSS:\s*(\d+)",mem) or re.search(r"^\s*TOTAL\s+(\d+)",mem,re.M)
    if not m or int(m.group(1))<=0:
        raise ValueError("DocsGrid PSS measurement missing")
    raw=adb(serial,"shell","dumpsys","cpuinfo")
    match=re.search(r"([\d.]+)%\s+\d+/"+re.escape(PACKAGE)+r"\s*:",raw)
    cpu=float(match.group(1)) if match else None
    if cpu is not None and (cpu<0 or not math.isfinite(cpu)): raise ValueError("Invalid CPU measurement")
    return {"elapsed_s":round(time.monotonic()-start,2),"battery":battery,"pss_kib":int(m.group(1)),"cpu_percent":cpu}

def main():
    p=argparse.ArgumentParser(description=__doc__)
    p.add_argument("--serial",required=True)
    p.add_argument("--fixture-device",required=True,help="Non-sensitive operator-assigned device alias")
    p.add_argument("--role",choices=["baseline","candidate"],required=True)
    p.add_argument("--workload",choices=["idle","fixture-workflow"],required=True)
    p.add_argument("--repeat",type=int,choices=[1,2,3],required=True)
    p.add_argument("--apk-sha256",required=True,help="Previously verified installed APK hash")
    p.add_argument("--output",required=True,type=Path)
    p.add_argument("--confirm-disposable-authorized-phone",action="store_true")
    a=p.parse_args()
    if not a.confirm_disposable_authorized_phone or not re.fullmatch("[a-f0-9]{64}",a.apk_sha256):
        p.error("Explicit authorization and verified APK hash required")
    if adb(a.serial,"shell","getprop","ro.kernel.qemu")=="1" or a.serial.startswith("emulator-"):
        p.error("Physical device required; emulator data is not accepted")
    if not adb(a.serial,"shell","pidof",PACKAGE): p.error("Start installed DocsGrid before sampling")
    # Verify actual APK bytes, not only an operator-entered version label.
    path=adb(a.serial,"shell","pm","path",PACKAGE).splitlines()
    if len(path)!=1 or not path[0].startswith("package:"):
        p.error("Expected a single installed APK, not an ambiguous split package")
    installed=adb(a.serial,"shell","sha256sum",path[0].removeprefix("package:")).split()[0]
    if installed!=a.apk_sha256: p.error("Installed APK does not match verified candidate")
    pid=adb(a.serial,"shell","pidof",PACKAGE)
    report={"status":"incomplete","device_alias":a.fixture_device,"role":a.role,"workload":a.workload,
            "repeat":a.repeat,"apk_sha256":installed,"scope":"physical whole-device energy, PSS and sampled CPU; not isolated app power",
            "os":adb(a.serial,"shell","getprop","ro.build.version.release"),"samples":[]}
    a.output.parent.mkdir(parents=True,exist_ok=True)
    start=time.monotonic()
    try:
        for i in range(61):
            deadline=start+i*30
            time.sleep(max(0,deadline-time.monotonic()))
            if adb(a.serial,"shell","pidof",PACKAGE)!=pid:
                raise RuntimeError("App process restarted during measurement")
            report["samples"].append(sample(a.serial,start))
        report["metrics"]=metrics(report["samples"])
        if report["metrics"]["cpu_sample_count"]==0: raise RuntimeError("CPU evidence unavailable")
        report["status"]="measured"
    except Exception as error:
        report["error"]=str(error)
        raise
    finally:
        a.output.write_text(json.dumps(report,indent=2)+"\n")

if __name__=="__main__":
    main()
