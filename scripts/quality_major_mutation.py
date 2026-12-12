#!/usr/bin/env python3
"""Targeted safety mutations for major features, disposable CI checkout."""
import json
from pathlib import Path
import subprocess

CASES = [
    ("self_link", "lib/features/documents/data/document_profile_repository.dart",
     "if (source == target) throw ArgumentError('Cannot link a PDF to itself');",
     "if (false) throw ArgumentError('Cannot link a PDF to itself');",
     "test/major_feature_regression_test.dart", "self links and version conflicts"),
    ("day_30", "lib/features/documents/data/document_profile_repository.dart",
     "today.day + 31", "today.day + 30",
     "test/major_feature_regression_test.dart", "expiry boundary includes day 30"),
    ("pin_order", "lib/features/documents/data/quick_access_repository.dart",
     "order.length != current.length ||\n          order.map((p) => p.key).toSet().length != current.length ||",
     "false ||",
     "test/major_feature_regression_test.dart", "concurrent shortcut writes"),
    ("lock_timeout", "lib/core/security/app_lock.dart",
     "if (_enabled && shouldLock(_backgroundAt, time, _timeout))",
     "if (_enabled && !_authenticating && shouldLock(_backgroundAt, time, _timeout))",
     "test/major_feature_security_contract_test.dart", "canceled native authentication"),
    ("discovery_skip_unindexed", "lib/features/documents/data/phone_whatsapp_pdf_discovery.dart",
     "if (seen.contains(key) ||", "if (!seen.contains(key) ||",
     "test/phone_pdf_path_independent_discovery_test.dart", "discovers actual nomedia descendants"),
    ("nomedia_only", "lib/features/documents/data/phone_whatsapp_pdf_discovery.dart",
     "if (!onlyNoMedia || excluded) {", "if (true) {",
     "test/phone_pdf_path_independent_discovery_test.dart", "healthy MediaStore reads PDFs only under actual nomedia markers"),
    ("watch_budget", "lib/features/documents/data/phone_whatsapp_pdf_discovery.dart",
     "watchDirectories: watch.take(maxWatchDirectories)", "watchDirectories: watch",
     "test/phone_pdf_path_independent_discovery_test.dart", "watcher budget does not truncate PDF discovery"),
    ("direct_alias", "lib/features/documents/data/phone_pdf_delta.dart",
     "registeredPaths.contains(oldPath)", "!registeredPaths.contains(oldPath)",
     "test/phone_pdf_delta_test.dart", "MediaStore registration replaces a direct URI"),
    ("direct_modified", "lib/features/documents/data/phone_pdf_delta.dart",
     "prior['lastModified'] != row['lastModified']", "false",
     "test/phone_pdf_delta_test.dart", "resume verification detects missing and modified direct files"),
]

def run(test):
    p = subprocess.run(["flutter", "test", "--machine", test],
                       capture_output=True, text=True, timeout=180)
    events = []
    for line in p.stdout.splitlines():
        try:
            event = json.loads(line)
            if isinstance(event, dict):
                events.append(event)
        except ValueError:
            continue
    return p.returncode, events

def main():
    report = {"scope":"nine major feature and PDF discovery targeted mutants", "mutants":[]}
    out = Path("quality-reports/major-mutation.json")
    out.parent.mkdir(exist_ok=True)
    try:
        for test in sorted({case[4] for case in CASES}):
            status, events = run(test)
            if status != 0 or not any(e.get("type")=="done" and e.get("success") is True for e in events):
                raise RuntimeError("Mutation baseline did not pass: "+test)
        for name, path, anchor, replacement, test, expected in CASES:
            source = Path(path)
            original = source.read_text()
            if original.count(anchor) != 1:
                raise RuntimeError("Ambiguous mutation anchor: "+name)
            try:
                source.write_text(original.replace(anchor, replacement, 1))
                status, events = run(test)
            finally:
                source.write_text(original)
            names = {e["test"]["id"]:e["test"]["name"] for e in events
                     if e.get("type")=="testStart" and isinstance(e.get("test"),dict)}
            killed = status != 0 and any(e.get("type")=="testDone"
                     and e.get("result") in ("failure","error")
                     and expected in names.get(e.get("testID"),"") for e in events)
            report["mutants"].append({"name":name,"killed_by_expected_test":killed})
            if not killed:
                raise RuntimeError("Mutant survived or expected evidence missing: "+name)
    finally:
        out.write_text(json.dumps(report,indent=2)+"\n")

if __name__=="__main__":
    main()
