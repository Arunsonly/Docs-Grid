import unittest
from unittest.mock import patch
import xml.etree.ElementTree as ET
from smoke_android_fresh_grid import (PACKAGE, home_display_ready, home_tab, launcher_anr,
                                      nodes, recover_launcher, verify_home_display_after_grid)

def node(text):
    return ET.Element("node", {"text": text, "enabled": "true", "bounds": "[1,2][3,4]"})

class EmulatorHealthTests(unittest.TestCase):
    def test_ui_dump_failure_cannot_reuse_previous_screen(self):
        with patch("smoke_android_fresh_grid.adb",
                   side_effect=["", "ERROR: null root", "UI hierchary dumped to: file",
                                '<hierarchy><node text="new"/></hierarchy>']) as adb, \
                patch("smoke_android_fresh_grid.time.sleep"):
            self.assertEqual(nodes()[0].get("text"), "new")
            self.assertEqual(adb.call_args_list[0].args[:3], ("shell", "rm", "-f"))
            self.assertEqual(adb.call_args_list[-1].args[:2], ("shell", "cat"))

    def test_home_return_requires_actual_navigation_and_display_signal(self):
        home = node("Home\nTab 2 of 3")
        home.set("package", PACKAGE)
        self.assertIsNone(home_tab([node("Home")]))
        self.assertIsNone(home_tab([home, home]))
        with patch("smoke_android_fresh_grid.nodes", return_value=[home]), \
                patch("smoke_android_fresh_grid.tap") as tap, \
                patch("smoke_android_fresh_grid.home_display_ready", side_effect=[False, True]) as ready, \
                patch("smoke_android_fresh_grid.time.sleep"):
            verify_home_display_after_grid()
            tap.assert_called_once_with(home)
            self.assertEqual(ready.call_count, 2)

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
