#!/usr/bin/env python3
"""Read resolved native dependency inventories and scan supported OSV ecosystems.
CocoaPods is inventoried separately; an unscanned package is never certified.
"""
import argparse
import hashlib
import json
import plistlib
import re
from pathlib import Path
import urllib.request
import urllib.parse
import urllib.error
import xml.etree.ElementTree as ET

ANDROID="{http://schemas.android.com/apk/res/android}"
OSV="https://api.osv.dev/v1/querybatch"

def maven_queries(rows):
    if not isinstance(rows,list) or not rows:
        raise ValueError("Android Maven inventory missing")
    result=[]
    for row in rows:
        name,version=row["name"],row["version"]
        if not re.fullmatch(r"[^:\s]+:[^:\s]+",name) or not isinstance(version,str) or not version.strip():
            raise ValueError("Invalid resolved Maven component")
        result.append({"package":{"ecosystem":"Maven","name":name},"version":version})
    return result

def swift_queries(lock):
    data=json.loads(lock.read_text())
    pins=data.get("pins",data.get("object",{}).get("pins"))
    if not isinstance(pins,list):
        raise ValueError("Invalid Swift resolved package list")
    queries=[]
    unknown=[]
    for pin in pins:
        location=pin.get("location",pin.get("repositoryURL",""))
        version=pin.get("state",{}).get("version")
        revision=pin.get("state",{}).get("revision")
        if location.startswith("https://") and (version or revision):
            # OSV SwiftURL uses a repository URL, not a CocoaPods name.
            if version:
                queries.append({"package":{"ecosystem":"SwiftURL","name":location.removesuffix(".git")},"version":version})
            elif re.fullmatch(r"[a-fA-F0-9]{40}",revision or ""):
                queries.append({"commit":revision})
            else:
                unknown.append(location)
        else:
            unknown.append(location or pin.get("identity","unknown"))
    return queries,unknown

def pod_inventory(lock):
    # CocoaPods lockfile PODS section lists the resolved versions (including
    # subspecs). Keep the original lockfile as evidence, do not guess versions.
    lines=lock.read_text().splitlines()
    result=set()
    if "PODS:" not in lines:
        raise ValueError("Missing PODS section")
    for line in lines[lines.index("PODS:")+1:]:
        if line and not line.startswith(" "):
            break
        match=re.match(r"^  - ([^\s(]+) \(([^)]+)\):?$",line)
        if match:
            result.add((match.group(1),match.group(2)))
    return [{"name":a,"version":b} for a,b in sorted(result)]

def pod_source_queries(rows, ios):
    """Map resolved CocoaPods root names to their actual source repositories.
    Use installed Local Podspecs JSON or the exact version on the official CDN.
    Do not evaluate third-party Ruby podspec code or infer a source from a name.
    """
    queries, mapped, gaps = [], [], []
    unique = sorted({(row["name"].split("/")[0],row["version"]) for row in rows})
    for name, version in unique:
        # CocoaPods permits development pods tied to the Flutter/Dart lock.
        local = ios / "Pods" / "Local Podspecs" / (name + ".podspec.json")
        if not re.fullmatch(r"[A-Za-z0-9_.+-]+",name) or not re.fullmatch(r"[A-Za-z0-9_.+-]+",version):
            gaps.append({"name":name,"version":version,"reason":"unsupported name/version"})
            continue
        if local.is_file():
            spec = json.loads(local.read_text())
        else:
            shard = hashlib.md5(name.encode(),usedforsecurity=False).hexdigest()[:3]
            url = "https://cdn.cocoapods.org/Specs/" + "/".join(shard) + "/" + urllib.parse.quote(name,safe="") + "/" + urllib.parse.quote(version,safe="") + "/" + urllib.parse.quote(name,safe="") + ".podspec.json"
            try:
                with urllib.request.urlopen(url,timeout=30) as response:
                    spec = json.load(response)
            except urllib.error.HTTPError as exc:
                if exc.code!=404: raise
                gaps.append({"name":name,"version":version,"reason":"podspec not available on official CDN"})
                continue
        if spec.get("name")!=name or str(spec.get("version"))!=version:
            raise ValueError("Podspec identity does not match locked pod: "+name)
        source = spec.get("source") or {}
        git = source.get("git","")
        commit = source.get("commit","")
        # Explicit source repository, not homepage. Repository-level OSV
        # advisory coverage may not include a CocoaPods-only vulnerability.
        parsed = urllib.parse.urlsplit(git)
        if parsed.scheme=="https" and parsed.hostname in ("github.com","gitlab.com","bitbucket.org") and len(parsed.path.strip("/").split("/"))>=2:
            url = "https://" + parsed.hostname + parsed.path.rstrip("/").removesuffix(".git")
            tag = source.get("tag","")
            query = {"package":{"ecosystem":"SwiftURL","name":url},"version":version}
            queries.append(query)
            if re.fullmatch(r"[a-fA-F0-9]{40}",commit):
                queries.append({"commit":commit})
            mapped.append({"name":name,"version":version,"repository":url,"tag":tag,"commit":commit})
        else:
            gaps.append({"name":name,"version":version,"reason":"local/binary/HTTP source; independent advisory review required"})
    return queries,mapped,gaps

def query_osv(queries):
    results=[]
    for offset in range(0,len(queries),100):
        batch=queries[offset:offset+100]
        req=urllib.request.Request(OSV,data=json.dumps({"queries":batch}).encode(),
            headers={"Content-Type":"application/json"},method="POST")
        with urllib.request.urlopen(req,timeout=45) as response:
            rows=json.load(response)["results"]
        if not isinstance(rows,list) or len(rows)!=len(batch):
            raise ValueError("Incomplete OSV response")
        for query,row in zip(batch,rows):
            if not isinstance(row,dict) or row.get("next_page_token"):
                raise ValueError("Unverified or paginated OSV response")
            results.append({"query":query,"advisories":[v["id"] for v in row.get("vulns",[])]})
    return results

def android_manifest(path):
    root=ET.parse(path).getroot()
    app=root.find("application")
    if app is None:
        raise ValueError("Missing application manifest")
    findings=[]
    if app.get(ANDROID+"debuggable")=="true":
        findings.append("Release is debuggable")
    if app.get(ANDROID+"usesCleartextTraffic")=="true":
        findings.append("Release explicitly enables cleartext traffic")
    components=[]
    for tag in ("activity","activity-alias","service","receiver","provider"):
        for node in app.findall(tag):
            name=node.get(ANDROID+"name","")
            exported=node.get(ANDROID+"exported")
            # Android's explicit exported requirements and provider defaults
            # differ by target SDK. Keep all components for review.
            components.append({"type":tag,"name":name,"exported":exported,
                               "permission":node.get(ANDROID+"permission")})
            if tag=="provider" and "docsgrid_grid_pdf" in node.get(ANDROID+"authorities","") and exported!="false":
                findings.append("DocsGrid cache provider must not be exported")
    return {"components":components,"permissions":[n.get(ANDROID+"name") for n in root.findall("uses-permission")],
            "findings":findings}

def ios_plist(path):
    with path.open("rb") as f:
        info=plistlib.load(f)
    findings=[]
    if not info.get("NSFaceIDUsageDescription"):
        findings.append("Missing Face ID usage description")
    if info.get("NSAppTransportSecurity",{}).get("NSAllowsArbitraryLoads") is True:
        findings.append("iOS explicitly disables ATS globally")
    return {"findings":findings,"bundle_id":info.get("CFBundleIdentifier"),
            "ats":info.get("NSAppTransportSecurity",{})}

def main():
    p=argparse.ArgumentParser()
    p.add_argument("--platform",choices=["android","ios"],required=True)
    p.add_argument("--inventory",type=Path)
    p.add_argument("--manifest",type=Path)
    p.add_argument("--root",type=Path,default=Path("ios"))
    p.add_argument("--plist",type=Path)
    p.add_argument("--output",type=Path,required=True)
    a=p.parse_args()
    report={"platform":a.platform,"status":"incomplete","unscanned":[]}
    a.output.parent.mkdir(parents=True,exist_ok=True)
    try:
        if a.platform=="android":
            queries=maven_queries(json.loads(a.inventory.read_text()))
            report["manifest"]=android_manifest(a.manifest)
        else:
            queries=[]
            locks=[x for x in a.root.rglob("Package.resolved") if "Pods" not in x.parts]
            pods=a.root/"Podfile.lock"
            report["swift_lockfiles"]=[str(x) for x in locks]
            for lock in locks:
                found,unknown=swift_queries(lock)
                queries.extend(found)
                report["unscanned"].extend(unknown)
            report["cocoapods"]=pod_inventory(pods) if pods.is_file() else []
            if report["cocoapods"]:
                pod_queries,pod_sources,pod_gaps=pod_source_queries(report["cocoapods"],a.root)
                queries.extend(pod_queries)
                report["cocoapods_source_mappings"]=pod_sources
                report["cocoapods_unmapped"]=pod_gaps
                report["unscanned"].extend(pod_gaps)
                # CocoaPods has no comprehensive native advisory ecosystem.
                # Known repository advisories are now actually scanned; local
                # and vendored binary packages require separate review.
                report["cocoapods_advisory_scope"]="Resolved podspec source repository OSV SwiftURL and explicit commit queries; no universal CocoaPods advisory coverage"
            if not locks and not pods.is_file():
                report["unscanned"].append("No external native lockfile found; Flutter local plugin coverage is via Dart lockfile")
            report["manifest"]=ios_plist(a.plist)
        queries=list({json.dumps(q,sort_keys=True):q for q in queries}.values())
        report["results"]=query_osv(queries)
        report["scanned_count"]=len(queries)
        report["findings"]=report["manifest"]["findings"]+[f"{r['query']}: {', '.join(r['advisories'])}" for r in report["results"] if r["advisories"]]
        report["status"]="failed" if report["findings"] else ("partial" if report["unscanned"] else "passed")
        if report["findings"]:
            raise RuntimeError("Native security findings require review")
    except Exception as error:
        report["error"]=str(error)
        raise
    finally:
        a.output.write_text(json.dumps(report,indent=2)+"\n")
        print(json.dumps(report,indent=2))

if __name__=="__main__":
    main()
