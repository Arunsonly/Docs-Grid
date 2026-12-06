#!/usr/bin/env python3
"""Read-only check of actual GitHub branch protection and release environment.
An unavailable endpoint is UNVERIFIED, never proof of protection.
"""
import argparse
import json
import os
from pathlib import Path
import urllib.error
import urllib.request

REQUIRED="DocsGrid Quality Gate"

def get(repo,path):
    req=urllib.request.Request("https://api.github.com/repos/"+repo+"/"+path,headers={
        "Authorization":"Bearer "+os.environ["GH_TOKEN"],
        "Accept":"application/vnd.github+json",
        "X-GitHub-Api-Version":"2022-11-28"})
    try:
        with urllib.request.urlopen(req,timeout=20) as response:
            return json.load(response),None
    except urllib.error.HTTPError as error:
        return None,"HTTP "+str(error.code)
    except (OSError,ValueError) as error:
        return None,type(error).__name__

def legacy_checks(data):
    if not isinstance(data,dict):
        return False
    checks=data.get("required_status_checks") or {}
    names=set(checks.get("contexts",[]))|{c.get("context") for c in checks.get("checks",[])}
    return (REQUIRED in names and checks.get("strict") is True
            and (data.get("enforce_admins") or {}).get("enabled") is True
            and (data.get("allow_force_pushes") or {}).get("enabled") is False
            and (data.get("allow_deletions") or {}).get("enabled") is False
            and bool(data.get("required_pull_request_reviews")))

def rules_checks(rules, rulesets):
    if not isinstance(rules,list) or not isinstance(rulesets,list):
        return False
    active={r.get("ruleset_id") for r in rules if r.get("ruleset_id") is not None}
    details={r.get("id"):r for r in rulesets}
    # Do not certify if bypass actors were not returned by the API.
    if not active or any(i not in details or details[i].get("bypass_actors")!=[] for i in active):
        return False
    kinds={r.get("type") for r in rules}
    required=any(r.get("type")=="required_status_checks" and
        (r.get("parameters") or {}).get("strict_required_status_checks_policy") is True and
        any(c.get("context")==REQUIRED for c in (r.get("parameters") or {}).get("required_status_checks",[])) for r in rules)
    return required and {"non_fast_forward","deletion","pull_request"}.issubset(kinds)

def main():
    p=argparse.ArgumentParser()
    p.add_argument("--output",required=True,type=Path)
    p.add_argument("--require-protection",action="store_true")
    a=p.parse_args()
    repo=os.environ["GITHUB_REPOSITORY"]
    branches={}
    for branch in ("development","main"):
        legacy,legacy_error=get(repo,"branches/"+branch+"/protection")
        rules,rules_error=get(repo,"rules/branches/"+branch)
        details=[]
        if isinstance(rules,list):
            for rid in sorted({r.get("ruleset_id") for r in rules if r.get("ruleset_id") is not None}):
                info,error=get(repo,"rulesets/"+str(rid))
                if isinstance(info,dict): details.append(info)
        verified=legacy_checks(legacy) or rules_checks(rules,details)
        branches[branch]={"verified":verified,"legacy_api_error":legacy_error,
            "rules_api_error":rules_error,"active_rule_types":[r.get("type") for r in rules] if isinstance(rules,list) else None}
    env,error=get(repo,"environments/permanent-android-signing")
    env_verified=isinstance(env,dict) and any(r.get("type")=="required_reviewers" and r.get("reviewers") and r.get("prevent_self_review") is True for r in env.get("protection_rules",[])) and env.get("deployment_branch_policy") is not None
    status="passed" if all(x["verified"] for x in branches.values()) and env_verified else "unverified"
    report={"status":status,"branches":branches,"protected_signing_environment_verified":env_verified,
            "environment_api_error":error,"scope":"Actual read-only GitHub API evidence, not changes to settings"}
    a.output.parent.mkdir(parents=True,exist_ok=True)
    a.output.write_text(json.dumps(report,indent=2)+"\n")
    print(json.dumps(report,indent=2))
    if a.require_protection and status!="passed":
        raise SystemExit("Repository policy was not verified")

if __name__=="__main__":
    main()
