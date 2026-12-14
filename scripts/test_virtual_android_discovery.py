import unittest
from virtual_android_discovery import count_from_labels, verify_resources
from activity_memory_profile import ActivityMemoryProfile
from profile_android_resources import parse_memory
from quality_release_evidence import MAX_PSS_KIB, MAX_PSS_DELTA_KIB


class VirtualGateTests(unittest.TestCase):
    def test_phone_move_requires_size_and_date_on_the_correct_row(self):
        from virtual_android_discovery import move_metadata_matches
        expected = {"first.pdf": "14-Dec-2026 12:24 · 1.5 KB",
                    "other.pdf": "14-Dec-2026 12:25 · 659 B"}
        rows = ["first.pdf " + expected["first.pdf"], "other.pdf " + expected["other.pdf"]]
        self.assertTrue(move_metadata_matches(rows, expected))
        for bad in ["first.pdf Date unavailable · 0 B",
                    "first.pdf 14-Dec-2026 12:24 · 0 B",
                    "first.pdf 14-Dec-2026 12:23 · 1.5 KB",
                    "first.pdf 14-Dec-2026 12:24 · 1.5 KB0",
                    "first.pdf " + expected["other.pdf"]]:
            self.assertFalse(move_metadata_matches([bad, rows[1]], expected))
        self.assertFalse(move_metadata_matches(rows + rows[:1], expected))
        self.assertFalse(move_metadata_matches(rows[1:], expected))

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


    def test_parse_explicit_memory_categories(self):
        parsed = parse_memory("TOTAL PSS: 123456\nApp Summary\n"
                              " Java Heap: 1234\n Native Heap: 2345\n"
                              " Graphics: 3456\n System: 789\n")
        self.assertEqual(parsed["pss_kib"], 123456)
        self.assertEqual(parsed["app_summary_pss_kib"],
                         {"Java Heap": 1234, "Native Heap": 2345,
                          "Graphics": 3456, "System": 789})
        self.assertEqual(parse_memory(" TOTAL 1234 99\n")["app_summary_pss_kib"], {})
        with self.assertRaises(RuntimeError):
            parse_memory("No process found")

    def test_activity_attribution_excludes_cross_boundary_samples(self):
        p = ActivityMemoryProfile()
        p.begin("scan", now=0)
        p.begin("search", now=100)
        p.begin("idle", now=200)
        p.begin("restart", process_epoch=1, now=300)
        p.end(now=400)
        def reading(start, end, pss):
            return {"memory_start_ns": start, "memory_end_ns": end, "pss_kib": pss}
        p.checkpoints.append(reading(180, 190, 140))
        report = p.summarize([reading(10, 20, 100), reading(40, 50, 130),
                              reading(90, 110, 999), reading(310, 320, 90)])
        scan, search, idle, restart = report["activities"]
        self.assertEqual(scan["observed_peak_pss_kib"], 130)
        self.assertEqual(scan["within_phase_delta_kib"], 30)
        self.assertEqual(search["delta_from_previous_phase_kib"], 10)
        self.assertEqual(search["periodic_sample_count"], 0)
        self.assertEqual(idle["status"], "NOT_SAMPLED")
        self.assertNotIn("delta_from_previous_phase_kib", restart)
        self.assertEqual(report["unattributed_sample_count"], 1)

    def test_checkpoint_failure_is_explicit(self):
        p = ActivityMemoryProfile()
        p.begin("scan", now=0)
        def fail():
            raise RuntimeError("process unavailable")
        p.checkpoint(fail)
        p.end(now=100)
        report = p.summarize([])
        self.assertEqual(report["activities"][0]["status"], "NOT_SAMPLED")
        self.assertEqual(report["checkpoint_errors"][0]["activity"], "scan")
