#!/usr/bin/env python3
"""Validate actual physical acceptance reports, separately from hosted CI."""
import argparse
import json
import math
from pathlib import Path
import re
import statistics
from physical_android_resources import metrics
from physical_device_acceptance import compatible
from physical_ios_instruments import trace_digest

HASH=re.compile("[a-f0-9]{64}")
COMMIT=re.compile("[a-f0-9]{40}")

def validate(root,commit,apk,ipa,baseline):
    errors=[]
    results={}
    def check(name,fn):
        try:
            results[name]={"status":"passed","metrics":fn()}
        except (OSError,ValueError,TypeError,KeyError,RuntimeError,IndexError) as exc:
            results[name]={"status":"failed","error":str(exc)}
            errors.append(name+": "+str(exc))
    def read(name):
        data=json.loads((root/name).read_text())
        if not isinstance(data,dict): raise ValueError("Evidence object required")
        return data
    def require(condition,message):
        if not condition: raise ValueError(message)
    def biom(platform,method,digest):
        d=read(platform+"-biometric.json")
        require(d.get("status")=="passed" and d.get("platform")==platform and
                d.get("method")==method and d.get("candidate_artifact_sha256")==digest,
                "Biometric evidence identity or result mismatch")
        require(all(d.get(k) is True for k in ("cold_start_locked","cancel_locked",
            "failed_biometric_locked","enrolled_biometric_unlocked","resume_locked")),
            "Incomplete physical biometric scenario")
        return {"method":method,"scope":d["scope"]}
    def upgrade():
        d=read("ios-upgrade.json")
        require(d.get("status")=="passed" and d.get("platform")=="ios" and
                d["candidate"]["sha256"]==ipa and compatible(d["previous"],d["candidate"]),
                "Wrong signed iOS upgrade evidence")
        require(d.get("in_place_upgrade") is True and d.get("installed_version_advanced") is True,
                "In-place installed version change not established")
        retention=d["fixture_retention"]
        require(type(retention.get("document_count")) is int and retention["document_count"]>=2,
                "Missing fixture retention")
        for k in ("before_backup_sha256","after_backup_sha256"):
            require(isinstance(retention.get(k),str) and HASH.fullmatch(retention[k]),"Missing backup digest")
        return retention
    def heap(platform):
        d=read(platform+"-heap.json")
        require(d.get("status")=="passed" and d.get("platform")==platform and d.get("commit")==commit,
                "Heap evidence not from candidate commit")
        require(isinstance(d.get("profile_artifact_sha256"),str) and HASH.fullmatch(d["profile_artifact_sha256"]),
                "Profile artifact digest missing")
        require(d.get("duration_seconds",0)>=1800,"Physical endurance duration too short")
        rows=d["samples"]
        require(len(rows)==11 and [x["cycle"] for x in rows]==list(range(11)),"Eleven post-GC heap samples required")
        require(all(type(x.get("heap_bytes")) is int and x["heap_bytes"]>0 and
            type(x.get("gc")) is int and x["gc"]>0 for x in rows),"Invalid post-GC evidence")
        require(len({x["gc"] for x in rows})==11,"Stale GC samples")
        growth=rows[-1]["heap_bytes"]-rows[0]["heap_bytes"]
        require(growth==d.get("retained_growth_bytes") and growth<=16*1024*1024,"Retained Dart heap regression")
        return {"growth_bytes":growth,"duration_seconds":d["duration_seconds"],"profile_artifact_sha256":d["profile_artifact_sha256"]}
    def resources():
        rows={}
        devices=set()
        for role,digest in (("baseline",baseline),("candidate",apk)):
            for workload in ("idle","fixture-workflow"):
                reports=[]
                for n in (1,2,3):
                    d=read(f"android-{role}-{workload}-{n}.json")
                    require(d.get("status")=="measured" and d.get("role")==role and d.get("workload")==workload and
                        d.get("repeat")==n and d.get("apk_sha256")==digest,"Wrong physical measurement identity")
                    require(len(d.get("samples",[]))==61,"61 physical samples required")
                    devices.add((d["device_alias"],d["os"]))
                    m=metrics(d["samples"])
                    require(m["cpu_sample_count"]>0,"Physical CPU evidence missing")
                    require(m["pss_delta_kib"]<=32768,"Physical PSS growth exceeds initial 32 MiB limit")
                    reports.append(m)
                rows[(role,workload)]=reports
        require(len(devices)==1,"Baseline and candidate must use same physical device and OS")
        comparison={}
        for workload in ("idle","fixture-workflow"):
            old=statistics.median(m["device_discharge_mwh"] for m in rows[("baseline",workload)])
            new=statistics.median(m["device_discharge_mwh"] for m in rows[("candidate",workload)])
            require(old>0 and new<=old*1.20,"Whole-device energy regression exceeds initial 20% budget")
            comparison[workload]={"baseline_median_mwh":old,"candidate_median_mwh":new}
        return comparison
    def native_ios():
        # Review is operator-assisted because Instruments schema/units differ
        # by Xcode and iOS. Require actual trace directories and matching hash,
        # not a self-declared pass flag or an empty trace.
        baseline_ipa=read("ios-upgrade.json")["previous"]["sha256"]
        require(isinstance(baseline_ipa,str) and HASH.fullmatch(baseline_ipa),"Missing prior IPA digest")
        def capture(stem,mode,role,digest,workload,repeat):
            d=read(stem+".json")
            require(d.get("status")=="captured_review_required" and d.get("platform")=="ios" and
                d.get("mode")==mode and d.get("role")==role and d.get("artifact_sha256")==digest and
                d.get("workload")==workload and d.get("repeat")==repeat and
                d.get("duration_seconds",0)>=1795,"Invalid native iOS capture identity")
            if role=="candidate":
                require(d.get("commit")==commit,"Stale candidate native trace")
            trace=root/(stem+".trace")
            require(trace.is_dir() and any(f.is_file() for f in trace.rglob("*")),"Actual Instruments trace missing")
            require(trace_digest(trace)==d.get("trace_sha256"),"Instruments trace digest mismatch")
            review=read(stem+"-review.json")
            require(review.get("trace_sha256")==d["trace_sha256"] and
                review.get("reviewed_actual_instrument_data") is True and
                isinstance(review.get("reviewer"),str) and review["reviewer"].strip(),
                "Actual instrument-data review required")
            return d,review
        heap,review=capture("ios-native-heap","heap","candidate",ipa,"fixture-workflow",1)
        require(any("alloc" in x.lower() for x in heap.get("schemas",[])) and
                any("leak" in x.lower() for x in heap.get("schemas",[])),"Both native instruments required")
        growth=review.get("retained_growth_bytes")
        require(type(growth) is int and growth<=32*1024*1024 and
                type(review.get("new_confirmed_app_leak_count")) is int and review["new_confirmed_app_leak_count"]==0,
                "Native iOS allocation growth or confirmed leak regression")
        values={}
        units=set()
        devices=set()
        for role,digest in (("baseline",baseline_ipa),("candidate",ipa)):
            for workload in ("idle","fixture-workflow"):
                observations=[]
                for n in (1,2,3):
                    d,review=capture(f"ios-native-energy-{role}-{workload}-{n}","energy",role,digest,workload,n)
                    require(any(re.search("power|energy",x,re.I) for x in d.get("schemas",[])),
                            "Actual power/energy instrument required")
                    unit=review.get("energy_unit")
                    value=review.get("energy_value")
                    require(unit in ("mWh","battery_percent_per_hour") and type(value) in (int,float) and
                            math.isfinite(value) and value>0,"Invalid measured native energy value or unit")
                    units.add(unit);devices.add(d["device_alias"]);observations.append(value)
                values[(role,workload)]=statistics.median(observations)
        require(len(units)==1 and len(devices)==1,"Energy traces require matched device and units")
        for workload in ("idle","fixture-workflow"):
            require(values[("candidate",workload)]<=values[("baseline",workload)]*1.20,
                    "Native iOS energy regression exceeds initial 20% budget")
        return {"retained_growth_bytes":growth,"energy_unit":next(iter(units)),
                "energy_medians":{role+"_"+workload:v for (role,workload),v in values.items()}}
    check("physical_ios_native_leaks_energy",native_ios)
    check("physical_android_fingerprint",lambda:biom("android","fingerprint",apk))
    check("physical_ios_face_id",lambda:biom("ios","face-id",ipa))
    check("signed_ios_upgrade",upgrade)
    check("physical_android_dart_heap",lambda:heap("android"))
    check("physical_ios_dart_heap",lambda:heap("ios"))
    check("physical_android_battery_cpu_ram",resources)
    return {"status":"failed" if errors else "passed","commit":commit,
            "apk_sha256":apk,"ipa_sha256":ipa,"baseline_apk_sha256":baseline,
            "results":results,"errors":errors,
            "scope":"Physical evidence acceptance for listed scenarios, operator-assisted; not universal native leak or iOS energy certification"}

def main():
    p=argparse.ArgumentParser()
    p.add_argument("--root",type=Path,required=True)
    p.add_argument("--commit",required=True)
    p.add_argument("--apk-sha256",required=True)
    p.add_argument("--ipa-sha256",required=True)
    p.add_argument("--baseline-apk-sha256",required=True)
    p.add_argument("--output",type=Path,required=True)
    a=p.parse_args()
    if not COMMIT.fullmatch(a.commit) or not all(HASH.fullmatch(h) for h in (a.apk_sha256,a.ipa_sha256,a.baseline_apk_sha256)):
        p.error("Exact candidate and baseline identities required")
    result=validate(a.root,a.commit,a.apk_sha256,a.ipa_sha256,a.baseline_apk_sha256)
    a.output.parent.mkdir(parents=True,exist_ok=True)
    a.output.write_text(json.dumps(result,indent=2)+"\n")
    print(json.dumps(result,indent=2))
    if result["errors"]: raise SystemExit(1)

if __name__=="__main__":
    main()
