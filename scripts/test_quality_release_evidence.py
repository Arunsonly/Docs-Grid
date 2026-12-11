import json
from pathlib import Path
from tempfile import TemporaryDirectory
import unittest
from quality_release_evidence import MACOS_LINUX_ONLY, test_evidence, validate

class EvidenceTests(unittest.TestCase):
    def fixture(self, root):
        def write(name, value):
            path = root / name
            path.parent.mkdir(parents=True, exist_ok=True)
            path.write_text(json.dumps(value) if isinstance(value, dict) else value)
        write("lib/a.dart", "// source inventory fixture")
        for system in ("Linux", "macOS"):
            write(f"docsgrid-coverage-{system}/lcov.info", "SF:lib/a.dart\nDA:1,1\nend_of_record\n")
            if system == "Linux":
                log = "00:00 +1928: All tests passed!\n"
            else:
                log = "\n".join(
                    f"00:00 +0" + (f" ~{i}" if i else "") + f": {name}"
                    for i, name in enumerate(MACOS_LINUX_ONLY))
                log += "\n00:01 +1911 ~17: All tests passed!\n"
            write(f"docsgrid-quality-evidence-{system}/tests.txt", log)
            write(f"docsgrid-quality-evidence-{system}/analyzer.txt", "No issues found!\n")
        sha = "a" * 64
        write("docsgrid-quality-evidence-Linux/apk-audit.json", {"apk_sha256":sha,"apk_bytes":66983747})
        timing = {"git_commit":"candidate","apk_sha256":sha,"iterations":7,
                  "samples_ms":[3000]*7,"p50_ms":3000,"p95_ms":3000}
        write("startup/cold-launch.json",timing)
        write("startup/full-display.json",{**timing,"metric":"Android reportFullyDrawn"})
        write("startup/fresh-grid.json",{"stage":"passed","empty_grid_visible":True,
              "grid_screen_seen":True,"observed_ms":3000})
        write("upgrade/upgrade.json",{"status":"passed","candidate_commit":"candidate","candidate_original_sha256":sha,
            "permanent_baseline_verified":True,"previous_fixture_verified":True,"in_place_upgrade_verified":True,
            "permission_recovery_verified":True,"force_stop_relaunch_verified":True,"memory_trim_relaunch_verified":True,
            "native_lock_enable_verified":True,"native_lock_cancel_verified":True,"native_lock_unlock_verified":True,
            "previous_version":12014,"candidate_version":12015})
        write("startup/resources.json",{"status":"measured","cycles":15,
              "samples":[{"pss_kib":100000}]*16,"pss_delta_kib":0,
              "idle_samples":[{"pss_kib":100000,"cpu_percent_sample":1.0}]*3,
              "cpu_samples_available":3})
        return write

    def test_valid_evidence(self):
        with TemporaryDirectory() as d:
            root=Path(d)
            self.fixture(root)
            self.assertEqual(validate(root,"candidate", root / "lib")["status"],"passed")

    def test_stale_and_missing_evidence_fails(self):
        with TemporaryDirectory() as d:
            root=Path(d)
            self.fixture(root)
            self.assertEqual(validate(root,"different", root / "lib")["status"],"failed")
            (root/"startup/full-display.json").unlink()
            self.assertEqual(validate(root,"candidate", root / "lib")["status"],"failed")

    def test_regression_and_empty_coverage_fail(self):
        with TemporaryDirectory() as d:
            root=Path(d)
            write=self.fixture(root)
            write("startup/cold-launch.json",{"git_commit":"candidate","apk_sha256":"a"*64,
                  "iterations":7,"samples_ms":[9000]*7,"p50_ms":9000,"p95_ms":9000})
            write("docsgrid-coverage-Linux/lcov.info","SF:lib/a.dart\nDA:1,0\nend_of_record\n")
            result=validate(root,"candidate", root / "lib")
            self.assertEqual(result["status"],"failed")
            self.assertTrue(any("TTID regression" in e for e in result["errors"]))
            self.assertTrue(any("Linux" in e for e in result["errors"]))

    def test_reduced_count_and_analyzer_info_fail(self):
        with TemporaryDirectory() as d:
            root = Path(d)
            write = self.fixture(root)
            write("docsgrid-quality-evidence-Linux/tests.txt", "00:00 +1927: All tests passed!\n")
            write("docsgrid-quality-evidence-macOS/analyzer.txt", "info • fixture finding\n")
            result = validate(root, "candidate", root / "lib")
            self.assertEqual(result["status"], "failed")
            self.assertTrue(any("reduced test count" in x for x in result["errors"]))
            self.assertTrue(any("analyzer findings" in x for x in result["errors"]))

    def test_platform_skips_are_exact_and_not_counted_as_passes(self):
        log = "\n".join(
            f"00:00 +0" + (f" ~{i}" if i else "") + f": {name}"
            for i, name in enumerate(MACOS_LINUX_ONLY))
        log += "\n00:01 +1911 ~17: All tests passed!\n"
        self.assertTrue(test_evidence(log, "macOS"))
        self.assertFalse(test_evidence(log, "Linux"))
        self.assertFalse(test_evidence(log.replace(MACOS_LINUX_ONLY[0], "unknown skipped test"), "macOS"))
        self.assertFalse(test_evidence(log.replace("+1911", "+1910"), "macOS"))
        self.assertFalse(test_evidence("00:00 +1928: All tests passed!\n", "macOS"))
