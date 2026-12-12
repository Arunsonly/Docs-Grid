import unittest
from virtual_android_discovery import count_from_labels, verify_resources
from quality_release_evidence import MAX_PSS_KIB, MAX_PSS_DELTA_KIB


class VirtualGateTests(unittest.TestCase):
    def test_count_must_be_unambiguous(self):
        self.assertEqual(count_from_labels(["100 folders · 10000 PDFs"]), 10000)
        self.assertIsNone(count_from_labels(["10000 PDFs"]))
        self.assertIsNone(count_from_labels(["1 folders · 1 PDFs", "2 folders · 2 PDFs"]))

    def test_resources_fail_closed(self):
        ok = {"pss_kib": 100000, "cpu_percent_sample": 2.0}
        self.assertEqual(verify_resources([ok]*3, [ok]*3)["peak_pss_kib"], 100000)
        with self.assertRaises(RuntimeError):
            verify_resources([ok], [ok]*3)
        with self.assertRaises(RuntimeError):
            verify_resources([ok]*3, [{**ok, "cpu_percent_sample": None}]*3)
        with self.assertRaises(RuntimeError):
            verify_resources([ok]*3, [{**ok, "pss_kib": MAX_PSS_KIB+1}]*3)
        with self.assertRaises(RuntimeError):
            verify_resources([ok]*3, [{**ok, "pss_kib": 100000+MAX_PSS_DELTA_KIB+1}]*3)
