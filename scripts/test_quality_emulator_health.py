import unittest
from unittest.mock import patch
import xml.etree.ElementTree as ET
from smoke_android_fresh_grid import launcher_anr, recover_launcher, home_display_ready

def node(text):
    return ET.Element("node", {"text": text, "enabled": "true", "bounds": "[1,2][3,4]"})

class EmulatorHealthTests(unittest.TestCase):
    def test_only_pixel_launcher_is_recovered(self):
        self.assertTrue(launcher_anr([node("Pixel Launcher isn't responding")]))
        self.assertFalse(launcher_anr([node("DocsGrid isn't responding"), node("Close app")]))
        with patch("smoke_android_fresh_grid.tap") as tap, patch("smoke_android_fresh_grid.adb") as adb:
            self.assertFalse(recover_launcher([node("DocsGrid isn't responding"), node("Close app")]))
            tap.assert_not_called()
            adb.assert_not_called()
            self.assertTrue(recover_launcher([node("Pixel Launcher isn't responding"), node("Close app")]))
            tap.assert_called_once()
            adb.assert_called_once()

    def test_home_readiness_requires_real_marker(self):
        with patch("smoke_android_fresh_grid.adb",return_value="I/Other: core_home_ready"):
            self.assertFalse(home_display_ready())
        with patch("smoke_android_fresh_grid.adb",return_value="I/DocsGridFullDisplay: core_home_ready"):
            self.assertTrue(home_display_ready())

    def test_ambiguous_close_fails_closed(self):
        with self.assertRaises(RuntimeError):
            recover_launcher([node("Pixel Launcher isn't responding"), node("Close app"), node("Close app")])
