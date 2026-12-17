#!/usr/bin/env python3
"""Get a verified earlier release and re-sign both APKs with one disposable key.
Never access the permanent signing key during an upgrade test.
"""
import argparse
import json
import os
from pathlib import Path
import re
import subprocess
from tempfile import TemporaryDirectory
from benchmark_android_cold_launch import PACKAGE, file_sha256

CERT = "6bdcf7b2702812d6bdb38b3dddc45d998004c08dd7935bd9b720b696241b74c8"

def run(*args):
    return subprocess.check_output(args, text=True, stderr=subprocess.STDOUT, timeout=180).strip()

def gh_json(endpoint):
    return json.loads(run("gh", "api", endpoint))

def prior_release(repo, current_number):
    runs = gh_json(f"repos/{repo}/actions/workflows/flutter-ci.yml/runs?branch=development&status=success&per_page=50")["workflow_runs"]
    for candidate in sorted(runs, key=lambda r:r["run_number"], reverse=True):
        if candidate["run_number"] >= current_number or candidate["id"] == int(os.environ["GITHUB_RUN_ID"]):
            continue
        artifacts = gh_json(f"repos/{repo}/actions/runs/{candidate['id']}/artifacts?per_page=100")["artifacts"]
        signed = [a for a in artifacts if a["name"]=="docsgrid-permanent-signed-apk" and not a["expired"]]
        if len(signed) == 1:
            return candidate
        if len(signed) > 1:
            raise RuntimeError("Ambiguous permanent release artifact")
    raise RuntimeError("No retained earlier permanently signed Release; supply a verified baseline before releasing.")

def tool(name):
    sdk = Path(os.environ.get("ANDROID_SDK_ROOT") or os.environ["ANDROID_HOME"])
    paths = sorted((sdk/"build-tools").glob(f"*/{name}"),
                   key=lambda p:tuple(map(int,re.findall(r"\d+",p.parent.name))))
    if not paths:
        raise RuntimeError("Missing Android tool "+name)
    return str(paths[-1])

def version(aapt, apk):
    text=run(aapt,"dump","badging",str(apk))
    match=re.search(r"package: name='([^']+)' versionCode='(\d+)'",text)
    if not match or match.group(1)!=PACKAGE:
        raise RuntimeError("Wrong APK package identity")
    return int(match.group(2))

def fingerprint(signer,apk):
    result=run(signer,"verify","--verbose","--print-certs",str(apk))
    counts=re.findall(r"^Number of signers: *([0-9]+) *$",result,re.M)
    values=re.findall(r"^(?:Signer #1 |V[0-9]+(?:\.[0-9]+)* Signer: )certificate SHA-256 digest: *([0-9a-fA-F:]+) *$",result,re.M)
    digests={v.replace(":","").lower() for v in values}
    if counts!=["1"] or len(digests)!=1 or not all(re.fullmatch("[a-f0-9]{64}",v) for v in digests):
        raise RuntimeError("Expected one verified APK certificate with matching scheme digests")
    return next(iter(digests))

def main():
    p=argparse.ArgumentParser()
    p.add_argument("--candidate",type=Path,required=True)
    p.add_argument("--output-dir",type=Path,required=True)
    a=p.parse_args()
    if os.environ.get("GITHUB_ACTIONS")!="true":
        raise RuntimeError("Upgrade signing is CI-only")
    out=a.output_dir.resolve()
    out.mkdir(parents=True,exist_ok=True)
    candidate=a.candidate.resolve()
    signer,aapt=tool("apksigner"),tool("aapt")
    # Release versions are 10000 + Flutter CI run number. Other workflows
    # have independent counters, so compare to the actual candidate version.
    source=prior_release(os.environ["GITHUB_REPOSITORY"],version(aapt,candidate)-10000)
    with TemporaryDirectory() as d:
        work=Path(d)
        run("gh","run","download",str(source["id"]),"--repo",os.environ["GITHUB_REPOSITORY"],
            "--name","docsgrid-permanent-signed-apk","--dir",d)
        old=work/"DocsGrid-signed.apk"
        if fingerprint(signer,old)!=CERT:
            raise RuntimeError("Prior release does not have DocsGrid's permanent certificate")
        old_hash=file_sha256(old)
        checksum=(work/"SHA256SUMS").read_text().split()
        if not checksum or checksum[0]!=old_hash:
            raise RuntimeError("Prior release checksum does not match")
        old_version,new_version=version(aapt,old),version(aapt,candidate)
        if old_version>=new_version:
            raise RuntimeError("Upgrade candidate version must be higher than previous release")
        key=work/"disposable.p12"
        password="ci-test-only"
        run("keytool","-genkeypair","-keystore",str(key),"-storetype","PKCS12",
            "-storepass",password,"-keypass",password,"-alias","ci",
            "-keyalg","RSA","-keysize","2048","-validity","2","-dname","CN=Disposable CI upgrade")
        for original,name in ((old,"previous.apk"),(candidate,"candidate.apk")):
            run(signer,"sign","--ks",str(key),"--ks-pass","pass:"+password,
                "--ks-key-alias","ci","--out",str(out/name),str(original))
        if fingerprint(signer,out/"previous.apk")!=fingerprint(signer,out/"candidate.apk"):
            raise RuntimeError("Disposable APK signing identity mismatch")
        report={"source_run":source["id"],"previous_version":old_version,"candidate_version":new_version,
                "previous_original_sha256":old_hash,"candidate_original_sha256":file_sha256(candidate),
                "previous_test_sha256":file_sha256(out/"previous.apk"),
                "candidate_test_sha256":file_sha256(out/"candidate.apk"),
                "candidate_commit":os.environ["GITHUB_SHA"],"permanent_baseline_verified":True,
                "scope":"Previous authentic release + candidate, both re-signed by same ephemeral test key"}
        (out/"prepare.json").write_text(json.dumps(report,indent=2)+"\n")

if __name__=="__main__":
    main()
