#!/usr/bin/env python3
"""Validate LCOV evidence and the initial regression inventory; no runtime imports."""
import argparse
import os
from pathlib import Path

MIN_COVERAGE = 90
MIN_TESTS = 1928

REQUIRED_TESTS = (
    "test/smart_collection_selection_test.dart",
    "test/smart_collection_editor_contract_test.dart",
    "test/phone_storage_browser_screen_test.dart",
    "test/pdf_details_dialog_test.dart",
    "test/reminder_inbox_sheet_test.dart",
    "test/fresh_grid_database_test.dart",
    "test/grid_first_load_timeout_test.dart",
    "test/document_backup_restore_integration_test.dart",
    "test/backup_validation_test.dart",
    "test/zip_restore_regression_contract_test.dart",
    "test/durable_file_operations_test.dart",
    "test/grid_storage_boundary_test.dart",
    "test/ios_recovery_parity_contract_test.dart",
    "scripts/smoke_android_fresh_grid.py",
    "scripts/benchmark_android_cold_launch.py",
    "test/app_lock_test.dart",
    "test/document_profile_repository_test.dart",
    "test/quick_access_repository_test.dart",
    "test/major_feature_regression_test.dart",
    "test/major_feature_ui_test.dart",
    "test/major_feature_security_contract_test.dart",
    "scripts/quality_release_evidence.py",
    "scripts/test_quality_release_evidence.py",
    "scripts/benchmark_android_full_display.py",
    "scripts/test_android_full_display.py",
    "scripts/test_quality_emulator_health.py",
    "scripts/quality_major_mutation.py",
    "test/performance/major_feature_scale_test.dart",
    "scripts/prepare_android_upgrade_apks.py",
    "scripts/smoke_android_upgrade.py",
    "scripts/test_android_upgrade.py",
    "docs/QUALITY_PHYSICAL_DEVICE_ACCEPTANCE.md",
    "scripts/native_dependency_inventory.gradle",
    "scripts/quality_native_security.py",
    "scripts/test_quality_native_security.py",
    "test/major_feature_heap_leak_test.dart",
    "scripts/quality_repository_protection.py",
    "scripts/test_quality_repository_protection.py",
    "scripts/physical_android_resources.py",
    "scripts/test_quality_physical_resources.py",
    "scripts/physical_dart_heap.dart",
    "scripts/physical_device_acceptance.py",
    "scripts/test_quality_physical_device.py",
    "scripts/quality_device_evidence.py",
    "scripts/test_quality_device_evidence.py",
    "scripts/physical_ios_instruments.py",
    "scripts/test_quality_ios_instruments.py",
)

def application_records(text):
    # LCOV may contain multiple records per file. Merge by source and line.
    records = {}
    source = None
    for line in text.splitlines():
        if line.startswith("SF:"):
            source = line[3:].strip().replace("\\", "/")
        elif line == "end_of_record":
            source = None
        elif line.startswith("DA:"):
            if not source:
                raise ValueError("DA outside source record")
            parts = line[3:].split(",")
            if len(parts) not in (2, 3):
                raise ValueError("Invalid DA record")
            number, hits = int(parts[0]), int(parts[1])
            if number < 1 or hits < 0:
                raise ValueError("Invalid line number or hit count")
            if source.startswith("lib/") or "/lib/" in source:
                # Normalize absolute and checkout-relative LCOV paths.
                canonical = source if source.startswith("lib/") else "lib/" + source.rsplit("/lib/", 1)[1]
                key = (canonical, number)
                records[key] = max(hits, records.get(key, 0))
    return records

def coverage(text):
    records = application_records(text)
    total = len(records)
    hit = sum(value > 0 for value in records.values())
    if not total or not hit:
        raise ValueError("Missing or empty application coverage")
    return hit, total

def validate_application_coverage(text, source_root=Path("lib")):
    hit, total = coverage(text)
    records = application_records(text)
    expected = {"lib/" + path.relative_to(source_root).as_posix()
                for path in source_root.rglob("*.dart") if path.is_file()}
    measured = {path for path, _ in records}
    if not expected:
        raise ValueError("Application source inventory is missing")
    missing = sorted(expected - measured)
    unexpected = sorted(measured - expected)
    if missing or unexpected:
        raise ValueError(f"LCOV source inventory mismatch: missing={missing}, unexpected={unexpected}")
    if hit * 100 < MIN_COVERAGE * total:
        raise ValueError(f"Coverage regression: {hit}/{total} ({100 * hit / total:.2f}%) < {MIN_COVERAGE}%")
    return hit, total

def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("lcov", nargs="?", type=Path)
    parser.add_argument("--inventory", action="store_true")
    args = parser.parse_args()
    if args.inventory:
        missing = [p for p in REQUIRED_TESTS if not Path(p).is_file() or not Path(p).stat().st_size]
        if missing:
            raise SystemExit("Regression inventory missing: " + ", ".join(missing))
        print(f"{len(REQUIRED_TESTS)} regression files present; presence is not proof of full coverage.")
    else:
        if not args.lcov:
            parser.error("LCOV file is required")
        hit, total = validate_application_coverage(args.lcov.read_text())
        percent = 100 * hit / total
        report = f"Application line coverage: {hit}/{total} ({percent:.2f}%). Minimum measured Dart line coverage: {MIN_COVERAGE}%; complete Dart source inventory verified."
        print(report)
        if os.getenv("GITHUB_STEP_SUMMARY"):
            with Path(os.environ["GITHUB_STEP_SUMMARY"]).open("a") as out:
                out.write(report + "\n")

if __name__ == "__main__":
    main()
