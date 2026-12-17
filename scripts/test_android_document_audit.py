"""Fault injection for the device audit itself. No APK result is inferred here."""
import unittest
from unittest.mock import patch
from xml.etree.ElementTree import Element

import android_document_audit as audit


def node(text, rect="[0,10][500,100]", enabled=True):
    return Element("node", {"content-desc": text, "bounds": rect,
                            "package": audit.PACKAGE, "enabled": str(enabled).lower()})


class FileProbeTests(unittest.TestCase):
    path = "/sdcard/Download/auditA.pdf"

    def test_move_during_hash_requires_fresh_observation(self):
        missing = RuntimeError(f"sha256sum: {self.path}: No such file or directory")
        digest = audit.digest(audit.pdf("A"))
        for observation, expected in [("ABSENT", None), (f"{digest}  {self.path}", digest)]:
            with self.subTest(observation=observation), patch.object(
                    audit, "adb", side_effect=[missing, observation]) as adb:
                self.assertEqual(audit.file_hash(self.path), expected)
                self.assertEqual(adb.call_count, 2)
                self.assertEqual(adb.call_args_list[0], adb.call_args_list[1])

    def test_access_failure_or_repeated_disappearance_cannot_pass_as_absence(self):
        missing = RuntimeError(f"sha256sum: {self.path}: No such file or directory")
        for failures in [[RuntimeError("Permission denied")], [missing, missing]]:
            with patch.object(audit, "adb", side_effect=failures) as adb:
                with self.assertRaises(RuntimeError):
                    audit.file_hash(self.path)
                self.assertEqual(adb.call_count, len(failures))


class ScreenTests(unittest.TestCase):
    def test_rename_waits_for_focus_and_retries_a_dropped_delete(self):
        def frame(value, focused="true"):
            field = node("")
            field.attrib.update({"class": "android.widget.EditText", "focused": focused, "text": value})
            return [field]

        frames = [frame("auditA", "false"), frame("auditA"), frame("a"),
                  frame(""), frame("auditNew")]
        with patch.object(audit, "capture", side_effect=frames), patch.object(audit, "see"), \
                patch.object(audit.time, "sleep"), patch.object(audit, "adb") as adb, \
                patch.object(audit, "click") as click:
            audit.rename(audit.A, "Save")
            self.assertEqual(sum("KEYCODE_DEL" in c.args for c in adb.call_args_list), 2)
            adb.assert_called_with("shell", "input", "text", "auditNew")
            click.assert_called_once_with("Save")

    def test_move_requires_original_metadata_on_the_correct_row(self):
        date = "03-Apr-2024 12:34"
        correct = f"{date} · 582 B"
        self.assertTrue(audit.matches_metadata([node(audit.A + "\n" + correct)], audit.A, date, 582))
        for wrong in ["Date unavailable · 0 B", f"{date} · 0 B", "Date unavailable · 582 B",
                      "03-Apr-2024 12:35 · 582 B", f"{date} · 583 B", ""]:
            screen = [node(audit.A + "\n" + wrong), node(audit.B + "\n" + correct)]
            self.assertFalse(audit.matches_metadata(screen, audit.A, date, 582))


    def test_leaf_nodes_and_empty_database_are_valid_observations(self):
        leaf = node("Home")
        self.assertIs(audit.wait("leaf", lambda: leaf, 0), leaf)
        self.assertEqual(audit.wait("empty Grid", lambda: [], 0), [])
        for missing in (None, False):
            with self.assertRaises(AssertionError):
                audit.wait("absent", lambda: missing, 0)

    def test_phone_browser_without_android_hint(self):
        root = [node(""), node("Sort by Name or Date"), node("FOLDERS"),
                node("Download\n2 PDFs · 1.1 KB"), node("Folder details and actions")]
        self.assertTrue(audit.phone_ready(root))
        self.assertFalse(audit.phone_ready(root[:-1]))
        self.assertTrue(audit.phone_ready([root[1], node("Back to folders")]))

    def test_empty_panel_with_merged_heading_rejects_stale_actions(self):
        panel = [node("Starred options"), node("Starred\nNo starred Phone PDFs")]
        self.assertTrue(audit.empty_panel(panel, "Starred", "Phone"))
        self.assertFalse(audit.empty_panel(panel, "Recent", "Phone"))
        self.assertFalse(audit.empty_panel(panel, "Starred", "Grid"))
        self.assertFalse(audit.empty_panel(panel + [node("Actions for auditA.pdf")],
                                           "Starred", "Phone"))
        self.assertTrue(audit.empty_panel([node("Recent options"), node("No recent Grid PDFs")],
                                          "Recent", "Grid"))

    def test_navigation_not_filter(self):
        nav = node("Grid\nTab 3 of 3")
        self.assertIs(audit.match([node("Grid"), nav], "Grid Tab 3 of 3"), nav)
        self.assertIsNone(audit.match([node("Grid", enabled=False)], "Grid"))

    def test_wrong_menu_or_ambiguous_menu_never_tapped(self):
        row = node(audit.A + "\n12 KB")
        other = node("Show menu", "[400,140][480,220]")
        correct = node("Show menu", "[400,20][480,90]")
        self.assertIsNone(audit.menu_for([row, other], audit.A, "Show menu"))
        self.assertIs(audit.menu_for([row, other, correct], audit.A, "Show menu"), correct)
        with self.assertRaises(AssertionError):
            audit.menu_for([row, correct, correct], audit.A, "Show menu")

    def test_duplicate_group_header_and_row(self):
        title = node(audit.B, "[0,101][500,120]")
        copy = node(audit.B + "\nDownload")
        button = node("Show menu", "[400,20][480,90]")
        self.assertIs(audit.menu_for([title, copy, button], audit.B, "Show menu"), button)

    def test_ghost_or_blank_screen_is_not_removal(self):
        control, old = node(audit.C), node(audit.A)
        for screen in ([], [old], [old, control]):
            self.assertFalse(audit.removed(screen, audit.A, audit.C))
        self.assertTrue(audit.removed([control], audit.A, audit.C))

    def test_wrong_name_tooltip_and_duplicate_row(self):
        for title in ("Actions for " + audit.A, audit.A + ".bak", "old" + audit.A):
            self.assertIsNone(audit.row([node(title)], audit.A))
        with self.assertRaises(AssertionError):
            audit.row([node(audit.A), node(audit.A)], audit.A)

    def test_partial_or_stale_duplicate_scan(self):
        pair = ["2 copies · 1 extra · Phone", audit.A, audit.B]
        done = ["Last checked\nnow"]
        self.assertTrue(audit.duplicate_result(list(map(node, done + pair)), True))
        for bad in (pair, done + pair + [audit.C], done + pair[:-1],
                    done + pair + ["Finding your Phone PDFs. Previous results may be out of date."],
                    done + pair + ["1 PDFs could not be verified"], ["Last checked (partial)"] + pair,
                    done + pair + pair, done + ["3 copies · 2 extra · Phone", audit.A, audit.B]):
            self.assertFalse(audit.duplicate_result(list(map(node, bad)), True))
        empty = [node("No verified duplicate groups in this view.")]
        self.assertFalse(audit.duplicate_result(empty, False))
        self.assertTrue(audit.duplicate_result(empty + [node(done[0])], False))

    def test_crash_and_foreign_app(self):
        other = node(audit.A)
        other.set("package", "other")
        with patch.object(audit, "nodes", return_value=[other]):
            self.assertEqual(audit.capture(), [])
        with patch.object(audit, "nodes", return_value=[node("DocsGrid keeps stopping")]):
            with self.assertRaises(AssertionError):
                audit.capture()


class IntegrityTests(unittest.TestCase):
    def test_equal_size_changed_bytes(self):
        a, b = audit.pdf("A"), audit.pdf("B")
        self.assertEqual(len(a), len(b))
        self.assertNotEqual(audit.digest(a), audit.digest(b))
        with patch.object(audit, "file_hash", return_value=audit.digest(b)), \
                patch.object(audit.time, "monotonic", side_effect=[0, 36]):
            with self.assertRaises(AssertionError):
                audit.check_file("a", "A")

    def test_missing_double_changed_or_stale_rows(self):
        good = dict(id="known", name="auditA", sha256=audit.digest(audit.pdf("A")),
                    size_bytes=len(audit.pdf("A")), is_favorite=1, deleted_at=None,
                    storage_uri="file:///test.pdf")
        def verify(rows):
            return audit.verify_record(rows, audit.A, True, False, "known")
        self.assertEqual(verify([good]), good)
        for bad in ([], [good, good]):
            with self.assertRaises(AssertionError):
                verify(bad)
        for key, value in dict(name="old", id="other", sha256="bad", size_bytes=0,
                               is_favorite=0, deleted_at="2026", storage_uri="").items():
            with self.subTest(key=key), self.assertRaises(AssertionError):
                verify([{**good, key: value}])

    def test_refuse_real_device_before_writes(self):
        with patch.object(audit, "adb", return_value="0") as adb:
            with self.assertRaises(AssertionError):
                audit.run("trash", "x.apk")
            adb.assert_called_once_with("shell", "getprop", "ro.kernel.qemu")
