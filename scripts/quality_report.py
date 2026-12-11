#!/usr/bin/env python3
"""Evidence-driven four-part report. Missing data is never a passing result."""
import json
import os
from pathlib import Path
import re
import urllib.request
from quality_coverage import coverage

# CI #2014 verified passing artifacts, not the failed attempt.
BASELINE = {"commit": "a1aef1187be56df023deb19defdd897384d1cbb1",
            "run_id": 47630108504, "dart_files": 79, "apk_bytes": 66983747,
            "android_coverage_percent": 51.4, "ios_coverage_percent": 51.4,
            "android_analyzer_infos": 252, "ios_analyzer_infos": 252,
            "android_tests": 635, "ios_tests": 635, "android_ttid_p50_ms": 3376,
            "android_ttid_p95_ms": 3839, "android_pss_delta_kib": 1500}
ROOT = Path("quality-collected")

def read_json(path):
    try:
        return json.loads(path.read_text())
    except (OSError, ValueError):
        return {}

def read_text(path):
    try:
        return path.read_text()
    except OSError:
        return ""

def metric_count(text, pattern):
    matches = re.findall(pattern, text, re.M)
    return int(matches[-1]) if matches else None

def fetch_jobs():
    url = (os.environ["GITHUB_API_URL"] + "/repos/" + os.environ["GITHUB_REPOSITORY"]
           + "/actions/runs/" + os.environ["GITHUB_RUN_ID"]
           + "/jobs?filter=latest&per_page=100")
    request = urllib.request.Request(url, headers={
        "Authorization": "Bearer " + os.environ["GH_TOKEN"],
        "Accept": "application/vnd.github+json",
        "X-GitHub-Api-Version": "2022-11-28"})
    with urllib.request.urlopen(request, timeout=30) as response:
        return json.load(response)["jobs"]

def main():
    out = Path("quality-report")
    out.mkdir(exist_ok=True)
    api_error = None
    try:
        jobs = fetch_jobs()
    except Exception as error:
        jobs = []
        api_error = str(error)
    steps = {job["name"]: {step["name"]: step.get("conclusion")
                           for step in job.get("steps", [])} for job in jobs}
    android = "Android analyze, test and APK"
    ios = "iOS analyze, test and unsigned build"
    emulator = "Release APK process-cold launch benchmark (Android emulator)"
    a = ROOT / "docsgrid-quality-evidence-Linux"
    i = ROOT / "docsgrid-quality-evidence-macOS"
    apk = read_json(a / "apk-audit.json")
    source = read_json(a / "source-audit.json")
    mutation = read_json(a / "mutation.json")
    cold = read_json(ROOT / "startup/cold-launch.json")
    fresh = read_json(ROOT / "startup/fresh-grid.json")
    resources = read_json(ROOT / "startup/resources.json")
    full_display = read_json(ROOT / "startup/full-display.json")
    evidence = read_json(ROOT / "required-evidence.json")
    upgrade = read_json(ROOT / "upgrade/upgrade.json")
    metrics = {"dart_files": source.get("dart_files"), "dart_lines": source.get("dart_lines"),
               "apk_bytes": apk.get("apk_bytes"), "apk_sha256": apk.get("apk_sha256"),
               "android_ttid_p50_ms": cold.get("p50_ms"), "android_ttid_p95_ms": cold.get("p95_ms"),
               "android_ttfd_p50_ms": full_display.get("p50_ms"),
               "android_ttfd_p95_ms": full_display.get("p95_ms"),
               "android_resource_samples": resources.get("samples"),
               "android_pss_delta_kib": resources.get("pss_delta_kib"),
               "mutation": mutation.get("mutants"), "source_audit": source,
               "apk_audit": apk}
    for platform, folder, os_name in (("android", a, "Linux"), ("ios", i, "macOS")):
        analyzer = read_text(folder / "analyzer.txt")
        info_count = len(re.findall(r"\binfo\s+[•-]", analyzer))
        metrics[platform + "_analyzer_infos"] = info_count if analyzer else None
        metrics[platform + "_analyzer_errors"] = len(re.findall(r"\berror\s+[•-]", analyzer)) if analyzer else None
        metrics[platform + "_analyzer_warnings"] = len(re.findall(r"\bwarning\s+[•-]", analyzer)) if analyzer else None
        metrics[platform + "_analyzer_diagnostics"] = [
            line.strip() for line in analyzer.splitlines()
            if re.search(r"\b(?:error|warning|info)\s+[•-]", line)]
        test_log = read_text(folder / "tests.txt")
        test_count = metric_count(test_log, r"\+(\d+)(?:\s+~\d+)?: All tests passed!")
        metrics[platform + "_skipped_tests"] = metric_count(test_log, r"~(\d+): All tests passed!") or 0 if test_count is not None else None
        if test_count is None:
            test_count = metric_count(test_log, r"(\d+) tests passed\.")
        metrics[platform + "_tests"] = test_count
        metrics[platform + "_performance_log"] = [
            line for line in read_text(folder / "performance.txt").splitlines()
            if "DOCSGRID_" in line]
        try:
            hit, total = coverage((ROOT / ("docsgrid-coverage-" + os_name) / "lcov.info").read_text())
            metrics[platform + "_coverage_percent"] = round(hit * 100 / total, 2)
        except (OSError, ValueError):
            metrics[platform + "_coverage_percent"] = None

    rows = []
    def add(name, status, scope):
        rows.append({"test": name, "status": status, "scope": scope})
    def result(names, success="PASS"):
        values = [steps.get(job, {}).get(step) for job, step in names]
        if any(v in ("failure", "timed_out", "action_required", "startup_failure") for v in values):
            return "FAIL"
        if all(v == "success" for v in values):
            return success
        if any(v in ("cancelled", "skipped") for v in values):
            return "BLOCKED"
        return "NOT_TESTED"
    def both(step, success="PASS"):
        return result([(android, step), (ios, step)], success)
    suites = "Widget and unit tests with line coverage"
    integration = "End-to-end integration workflow tests"
    perf = "Performance benchmark (10k documents)"
    fuzz = "Seeded fuzz and ZIP fault injection"
    android_build = "Build internal performance-evaluation Release APK"
    ios_build = "Build iOS without code signing"
    analyses = both("Analyze")
    if analyses == "PASS":
        counts = [metrics["android_analyzer_infos"], metrics["ios_analyzer_infos"]]
        analyses = "PARTIAL" if None in counts else ("PASS_WITH_ISSUES" if any(counts) else "PASS")
    add("Static code analysis", analyses, "Dart analyzer, all informational diagnostics retained")
    add("Unit testing", both(suites), "Both hosted test suites")
    add("Widget testing", both(suites), "Both hosted test suites")
    add("Integration testing", both(integration), "Host-side library integration")
    add("End-to-end testing", result([(android, integration), (ios, integration)], "PARTIAL"), "Not full real-device workflows")
    add("Regression testing", both(suites, "PARTIAL"), "Existing contracts and tested active features")
    add("Android functionality testing", result([(android, suites)], "PARTIAL"), "Host-side plus fresh Grid emulator evidence")
    add("iOS functionality testing", result([(ios, suites)], "PARTIAL"), "macOS host tests, not physical iPhone")
    add("Code coverage", both("Validate and summarize coverage", "PARTIAL"), "90% minimum measured Dart line coverage and complete Dart source inventory; native coverage remains unmeasured")
    add("Dead code re-audit", result([(android, "Retired feature source and dependency audit")], "PARTIAL"), "Known retired symbols and import reachability only")
    add("Unused dependency re-audit", result([(android, "Retired feature source and dependency audit")], "PARTIAL"), "Retired ML Kit only; complete dependency utilization not proven")
    add("Memory leakage testing", "PARTIAL" if resources.get("status") == "measured" else "NOT_TESTED", "PSS trend does not prove heap leak absence")
    add("RAM consumption testing", "PARTIAL" if resources.get("status") == "measured" else "NOT_TESTED", "Emulator PSS samples, no real-device baseline")
    add("CPU consumption testing", "PARTIAL" if any(s.get("cpu_percent_sample") is not None for s in resources.get("samples", [])) else "NOT_TESTED", "Emulator CPU samples only")
    add("Battery consumption testing", "PARTIAL" if resources.get("emulator_battery_diagnostic_available") else "NOT_TESTED", "Emulator diagnostics only; physical-device energy instrumentation still required")
    add("Mutation testing", result([(android, "Targeted mutation testing"),
        (android, "Major feature targeted mutation testing")], "PARTIAL"),
        "Four folder-validator and four major-feature mutants, not whole codebase")
    add("Fuzz testing", both(fuzz, "PARTIAL"), "Seeded folder graph and malformed ZIP scope")
    add("Fault injection testing", both(fuzz, "PARTIAL"), "ZIP truncation and existing durable-operation fault tests")
    add("Stress testing", both(perf, "PARTIAL"), "10k/100k database records; not 100k physical PDFs")
    add("Performance testing", both(perf), "Defined repository benchmarks; device performance separate")
    add("Security testing", result([(android, "OSV dependency scan (resolved Dart packages)"), (android, "Retired feature APK binary audit")], "PARTIAL"), "Dart known vulnerabilities and scoped APK audit")
    for platform,folder in (("Android",a),("iOS",i)):
        native=read_json(folder/"native-security.json")
        add(platform+" native dependency and manifest audit",
            {"passed":"PASS","partial":"PARTIAL","failed":"FAIL"}.get(native.get("status"),"NOT_TESTED"),
            "Resolved dependencies and supported OSV advisory coverage; unscanned dependencies remain explicitly listed")
    add("Data integrity testing", both(suites, "PARTIAL"), "Defined database, file and checksum tests")
    add("Backup and restore testing", both(suites), "Defined host-side backup/restore suite; devices separate")
    add("Crash recovery testing", both(suites, "PARTIAL"), "Durable journal fault simulation, not every device crash")
    add("Backward compatibility testing", both(suites, "PARTIAL"), "Schema and legacy backup tests; installed updates separate")
    add("Fresh installation testing", "PASS" if fresh.get("stage") == "passed" and fresh.get("empty_grid_visible") is True else ("FAIL" if fresh.get("error") else "NOT_TESTED"), "Android emulator only")
    add("Existing installation update testing", "PARTIAL" if upgrade.get("status") == "passed" else ("FAIL" if upgrade.get("error") else "NOT_TESTED"),
        "Authentic earlier Android APK and candidate re-signed with ephemeral test key; actual install -r and retained PDF. Physical phone and iOS signed upgrade separate")
    add("Native Android device credential testing", "PASS" if all(upgrade.get(k) is True for k in ("native_lock_enable_verified","native_lock_cancel_verified","native_lock_unlock_verified")) else "NOT_TESTED", "Disposable emulator PIN enable, canceled prompt and correct unlock; physical biometrics and iOS separate")
    add("Memory trim and retained PDF", "PASS" if upgrade.get("memory_trim_relaunch_verified") else "NOT_TESTED", "Android OS trim callback and fixture retention, not full physical low-RAM stress")
    add("Permission revocation and force-stop recovery", "PASS" if upgrade.get("permission_recovery_verified") and upgrade.get("force_stop_relaunch_verified") else "NOT_TESTED", "Android emulator fixture only")
    add("Android cold startup testing", "PASS" if cold.get("iterations") == 7 and cold.get("p50_ms") else "NOT_TESTED", "Seven measured emulator TTID launches, not TTFD")
    add("Android full display testing", "PASS" if full_display.get("iterations") == 7 and full_display.get("p50_ms") else "NOT_TESTED", "Android reportFullyDrawn; core Home readiness, unlocked empty emulator")
    add("Mandatory evidence and regression budgets", "PASS" if evidence.get("status") == "passed" else ("FAIL" if evidence.get("errors") else "NOT_TESTED"), "Coverage/test count, APK identity, fresh Grid, TTID/TTFD and PSS evidence")
    add("APK integrity testing", result([(android, "Validate Release APK integrity, identity and signing"), (android, "Retired feature APK binary audit")]), "Internal evaluation signing and retired OCR fingerprints")
    add("iOS build testing", result([(ios, ios_build)]), "Unsigned build, not signed IPA")
    add("Android-iOS feature parity testing", both(suites, "PARTIAL"), "Shared host suites, native device parity not certified")
    outcome = os.getenv("GATE_OUTCOME")
    add("Permanent automated quality gate", {"success":"PASS","failure":"FAIL","cancelled":"BLOCKED","skipped":"BLOCKED"}.get(outcome,"NOT_TESTED"), "Configured CI jobs only")
    add("Release APK compilation", result([(android, android_build)]), "Internal candidate, not production publication")
    protection=read_json(ROOT/"repository-protection.json")
    add("Automatic merge protection", "PASS" if all(protection.get("branches",{}).get(b,{}).get("verified") is True for b in ("main","development")) else "NOT_TESTED", "Actual read-only branch protection/ruleset evidence; admin setup separate")
    add("Production release protection", "PARTIAL" if evidence.get("status")=="passed" else "NOT_TESTED", "Candidate hash bound to successful automated gate; signing environment reviewer verification remains separate")
    add("Physical fingerprint and Face ID", "NOT_TESTED", "Executable physical_device_acceptance.py; dedicated authorized devices and operator required")
    add("Signed iOS physical upgrade", "NOT_TESTED", "Executable signed IPA in-place upgrade and fixture backup verification; provisioning and iPhone required")
    add("Physical Dart post-GC retained heap", "NOT_TESTED", "Executable physical_dart_heap.dart; physical profile build and 30-minute workload required")
    add("Physical iOS native allocations/leaks/energy", "NOT_TESTED", "Executable xctrace capture with real device/build verification; review actual instrument data separately")
    add("Strict physical device evidence gate", "NOT_TESTED", "Run quality_device_evidence.py after actual hardware tests; never substitute hosted evidence")
    add("Tracked Dart heap object leaks", both(suites,"PARTIAL"), "Flutter leak tracker on repeated major-feature lifecycle; native and whole-app physical retained heap are separate")
    if resources.get("error"):
        add("Emulator navigation/resource sampling", "FAIL", resources["error"])
    else:
        add("Emulator navigation/resource sampling", "PARTIAL" if resources.get("status") == "measured" else "NOT_TESTED", "Fifteen repeated tab-navigation cycles; bounded resource sampling")
    step_evidence = [
        {"job": job["name"], "step": step["name"], "conclusion": step.get("conclusion")}
        for job in jobs for step in job.get("steps", [])
    ]
    report = {"schema": 1, "run": os.getenv("GITHUB_RUN_ID"), "attempt": os.getenv("GITHUB_RUN_ATTEMPT"),
              "commit": os.getenv("GITHUB_SHA"), "baseline": BASELINE, "metrics": metrics,
              "api_error": api_error, "tests": rows, "step_evidence": step_evidence}
    (out / "report.json").write_text(json.dumps(report, indent=2) + "\n")
    parts = [
        ("1. Passed", {"PASS"}),
        ("2. Passed with observations", {"PASS_WITH_ISSUES"}),
        ("3. Pending / blocked", {"NOT_TESTED", "BLOCKED"}),
        ("4. Partial", {"PARTIAL"}),
        ("Failed", {"FAIL"}),
    ]
    lines = ["# DocsGrid detailed quality report", "", "Run " + str(report["run"]),
             "", "Scope is limited to observed evidence. Missing results are never PASS.", ""]
    if api_error:
        lines.extend(["Job evidence unavailable: " + api_error, ""])
    for heading, statuses in parts:
        lines.extend(["## " + heading, "", "| Test | Status | Scope |", "| --- | --- | --- |"])
        for row in rows:
            if row["status"] in statuses:
                lines.append("| " + " | ".join(str(row[k]).replace("|", "/").replace("\n", " ") for k in ("test","status","scope")) + " |")
        lines.append("")
    lines.extend(["## Before / after metrics", "", "| Metric | Baseline | Candidate |", "| --- | ---: | ---: |"])
    for key, old in BASELINE.items():
        if key in ("commit", "run_id"):
            continue
        new = metrics.get(key)
        lines.append(f"| {key} | {old} | {new if new is not None else 'NOT MEASURED'} |")
    lines.extend(["", "## Analyzer findings", "", "| Platform | Errors | Warnings | Info |", "| --- | ---: | ---: | ---: |"])
    for platform in ("android", "ios"):
        values = [metrics.get(platform + "_analyzer_" + suffix) for suffix in ("errors", "warnings", "infos")]
        lines.append("| " + platform + " | " + " | ".join("NOT MEASURED" if x is None else str(x) for x in values) + " |")
    lines.extend(["", "## Failed and skipped steps", "", "| Job | Step | Conclusion |", "| --- | --- | --- |"])
    for step in step_evidence:
        if step["conclusion"] in ("failure", "cancelled", "skipped", "timed_out"):
            lines.append("| " + " | ".join(str(step[k]).replace("|", "/") for k in ("job", "step", "conclusion")) + " |")
    content = "\n".join(lines) + "\n"
    (out / "report.md").write_text(content)
    if os.getenv("GITHUB_STEP_SUMMARY"):
        with Path(os.environ["GITHUB_STEP_SUMMARY"]).open("a") as summary:
            summary.write(content)
    if api_error:
        raise SystemExit("Could not obtain job evidence; report is incomplete.")

if __name__ == "__main__":
    main()
