import unittest
from pathlib import Path
from tempfile import TemporaryDirectory
from quality_coverage import coverage, validate_application_coverage

class CoverageTests(unittest.TestCase):
    def test_counts_unique_lines_and_merges_hits(self):
        self.assertEqual(coverage("SF:lib/a.dart\nDA:1,0\nDA:2,1\nend_of_record\nSF:lib/a.dart\nDA:1,2\nend_of_record\n"), (2, 2))

    def test_ignores_non_application_records(self):
        self.assertEqual(coverage("SF:test/a.dart\nDA:1,4\nend_of_record\nSF:lib/b.dart\nDA:1,1\nDA:2,0\nend_of_record\n"), (1, 2))

    def test_invalid_or_empty_evidence_fails(self):
        for value in ("", "DA:1,1", "SF:lib/a.dart\nDA:1,0", "SF:lib/a.dart\nDA:0,1", "SF:lib/a.dart\nDA:1,-1", "SF:lib/a.dart\nDA:1"):
            with self.subTest(value=value), self.assertRaises(ValueError):
                coverage(value)

    def test_strict_inventory_and_exact_coverage_floor(self):
        with TemporaryDirectory() as d:
            root = Path(d)
            (root / "a.dart").write_text("// fixture")
            exact = "SF:lib/a.dart\n" + "".join(
                f"DA:{n},{int(n <= 9)}\n" for n in range(1, 11)) + "end_of_record\n"
            self.assertEqual(validate_application_coverage(exact, root), (9, 10))
            below = exact.replace("DA:9,1", "DA:9,0")
            with self.assertRaisesRegex(ValueError, "Coverage regression"):
                validate_application_coverage(below, root)
            (root / "b.dart").write_text("// missing from LCOV")
            with self.assertRaisesRegex(ValueError, "inventory mismatch"):
                validate_application_coverage(exact, root)

    def test_relative_and_absolute_paths_do_not_double_count(self):
        text = ("SF:lib/a.dart\nDA:1,1\nend_of_record\n"
                "SF:/checkout/lib/a.dart\nDA:1,0\nend_of_record\n")
        self.assertEqual(coverage(text), (1, 1))
