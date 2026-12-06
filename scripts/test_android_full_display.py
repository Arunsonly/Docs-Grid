import unittest
from benchmark_android_full_display import parse_full_display
from benchmark_android_cold_launch import ACTIVITY

READY = "I/DocsGridFullDisplay: core_home_ready\n"
def drawn(duration, activity=ACTIVITY):
    return f"I/ActivityTaskManager: Fully drawn {activity}: {duration}\n"

class FullDisplayTests(unittest.TestCase):
    def test_real_android_duration_format(self):
        for duration, expected in [("+3s123ms",3123),("+812ms",812),("+4s",4000),("+1m2s",62000)]:
            with self.subTest(duration=duration):
                self.assertEqual(parse_full_display(READY+drawn(duration)),expected)

    def test_wrong_app_and_missing_evidence(self):
        self.assertIsNone(parse_full_display(READY+drawn("+1s","other/app")))
        self.assertIsNone(parse_full_display(READY))
        with self.assertRaises(ValueError):
            parse_full_display(drawn("+1s")+READY)

    def test_ambiguous_and_invalid_report(self):
        for value in (READY+drawn("+1s")+drawn("+2s"),READY+drawn("+0ms"),READY+drawn("invalid")):
            with self.assertRaises(ValueError):
                parse_full_display(value)
