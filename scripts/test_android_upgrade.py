import re
import unittest
import xml.etree.ElementTree as ET
from smoke_android_upgrade import (
    ACTIVITY, DOWNLOADS, FOLDER, credential_screen, fixture_pdf, folder_name_field,
    enter_folder_name, publish_fixture, show_fixture, start_fixture_share, unique_node,
    wait_thumbnail_revision,
)
from unittest.mock import patch
from prepare_android_upgrade_apks import fingerprint, version

def node(**attrs):
    return ET.Element("node",attrs)

class UpgradeTests(unittest.TestCase):
    def test_thumbnail_cache_evidence_requires_actual_marker(self):
        with patch("smoke_android_upgrade.adb", return_value=
                "I/flutter(123): DOCSGRID_THUMBNAIL revision_hit"):
            self.assertEqual(wait_thumbnail_revision("revision_hit"), "revision_hit")
        with patch("smoke_android_upgrade.time.monotonic", side_effect=[0, 1, 31]), \
                patch("smoke_android_upgrade.time.sleep"), \
                patch("smoke_android_upgrade.adb", return_value=
                      "I/flutter(123): DOCSGRID_THUMBNAIL revision_ready"):
            with self.assertRaisesRegex(RuntimeError, "No verified thumbnail"):
                wait_thumbnail_revision("revision_hit")

    def test_types_into_autofocused_folder_field_without_tapping_old_bounds(self):
        create = node(text="Create")
        attrs = {"package": "com.docsgrid.mobile", "class": "android.widget.EditText", "focused": "true"}
        for after in ([create, node(text=FOLDER, **attrs)], [node(text="Save PDF")]):
            with self.subTest(after=after), patch("smoke_android_upgrade.nodes",
                    side_effect=[[create, node(**attrs)], after]), patch("smoke_android_upgrade.tap") as tap, \
                    patch("smoke_android_upgrade.adb") as adb:
                if len(after) == 1:
                    with self.assertRaisesRegex(RuntimeError, "closed"):
                        enter_folder_name()
                else:
                    enter_folder_name()
                adb.assert_called_once_with("shell", "input", "text", FOLDER)
                tap.assert_not_called()

    def test_share_launch_uses_verified_download_and_read_grant(self):
        digest = "ab" * 32
        uri = DOWNLOADS + "/42"
        with patch("smoke_android_upgrade.adb", side_effect=[
            "", "", "Row: 0 _id=42", "", digest + "  -", "Status: ok\nComplete",
        ]) as adb:
            self.assertEqual(publish_fixture("fixture.pdf", digest), uri)
            start_fixture_share(uri)
            adb.assert_called_with(
                "shell", "am", "start", "-S", "-W", "-n", ACTIVITY,
                "-a", "android.intent.action.SEND", "-t", "application/pdf",
                "--grant-read-uri-permission", "--eu", "android.intent.extra.STREAM", uri,
            )

    def test_share_rejects_missing_ambiguous_or_unreadable_download(self):
        for output in ("No result found.", "Row: 0 _id=1\nRow: 1 _id=2"):
            with self.subTest(output=output), patch("smoke_android_upgrade.adb",
                    side_effect=["", "", output]), self.assertRaisesRegex(RuntimeError, "one Downloads row"):
                publish_fixture("fixture.pdf", "ab" * 32)
        with patch("smoke_android_upgrade.adb", side_effect=["", "", "Row: 0 _id=42", "", "cd" * 32]), \
                self.assertRaisesRegex(RuntimeError, "wrong bytes"):
            publish_fixture("fixture.pdf", "ab" * 32)
        with patch("smoke_android_upgrade.adb", return_value="Error: activity not started"), \
                self.assertRaisesRegex(RuntimeError, "did not launch"):
            start_fixture_share(DOWNLOADS + "/42")

    def test_open_folder_only_from_grid_root(self):
        folder = node(text=FOLDER + "\nFolder · 1 PDFs")
        with patch("smoke_android_upgrade.select"), patch("smoke_android_upgrade.nodes",
                return_value=[node(text="Folders"), folder]), patch("smoke_android_upgrade.tap") as tap, \
                patch("smoke_android_upgrade.wait_node") as wait:
            show_fixture("sample.pdf")
            tap.assert_called_once_with(folder)
            wait.assert_called_once_with("sample.pdf", prefix=True)

        inside = [node(text=FOLDER), node(text="Folders"), node(text=FOLDER)]
        with patch("smoke_android_upgrade.select"), patch("smoke_android_upgrade.nodes",
                side_effect=[inside, inside + [node(text="sample.pdf\n1 KB")]]), \
                patch("smoke_android_upgrade.time.sleep"), patch("smoke_android_upgrade.tap") as tap:
            show_fixture("sample.pdf")
            tap.assert_not_called()

    def test_pdf_xref_points_to_actual_objects(self):
        data=fixture_pdf()
        self.assertTrue(data.startswith(b"%PDF-1.4"))
        start=int(re.search(rb"startxref\n(\d+)\n",data).group(1))
        self.assertTrue(data[start:].startswith(b"xref\n"))
        entries=data[start:].splitlines()[3:6]
        for i,entry in enumerate(entries,1):
            offset=int(entry.split()[0])
            self.assertTrue(data[offset:].startswith(f"{i} 0 obj".encode()))

    def test_duplicate_or_disabled_semantics_do_not_select(self):
        a=node(text="Folder",enabled="true",clickable="true")
        b=node(text="Folder",enabled="true",clickable="true")
        c=node(text="Folder",enabled="false",clickable="true")
        self.assertIsNone(unique_node([a,b],"Folder"))
        self.assertIs(unique_node([a,c],"Folder"),a)
        self.assertIsNone(unique_node([node(text="FolderOther")],"Folder",prefix=True))

    def test_folder_field_requires_create_dialog_and_app_editable(self):
        create=node(text="Create",enabled="true")
        field=node(package="com.docsgrid.mobile",enabled="true",
                   focused="true",**{"class":"android.widget.EditText"})
        pdf=node(package="com.docsgrid.mobile",enabled="true",
                 focused="false",text="PDF name",**{"class":"android.widget.EditText"})
        self.assertIs(folder_name_field([create,field,pdf]),field)
        self.assertIsNone(folder_name_field([field,pdf]))
        self.assertIsNone(folder_name_field([create,field,node(**field.attrib)]))
        self.assertIsNone(folder_name_field([create,node(package="com.android.systemui",
            focused="true",**{"class":"android.widget.EditText"})]))

    def test_only_native_credential_fields(self):
        fake=node(package="com.docsgrid.mobile",password="true")
        native=node(package="com.android.systemui",password="true")
        self.assertEqual(credential_screen([fake,native]),[native])

    def test_package_and_certificate_parsing(self):
        with patch("prepare_android_upgrade_apks.run",return_value="package: name='com.docsgrid.mobile' versionCode='12015'"):
            self.assertEqual(version("aapt","apk"),12015)
        with patch("prepare_android_upgrade_apks.run",return_value="package: name='other' versionCode='12015'"):
            with self.assertRaises(RuntimeError):
                version("aapt","apk")
        with patch("prepare_android_upgrade_apks.run",return_value="Number of signers: 1\nSigner #1 certificate SHA-256 digest: "+"ab"*32):
            self.assertEqual(fingerprint("apksigner","apk"),"ab"*32)

    def test_actual_apksigner_v3_output_and_reject_conflicts(self):
        digest="ab"*32
        report="Number of signers: 1\nV3.0 Signer: certificate SHA-256 digest: "+digest
        with patch("prepare_android_upgrade_apks.run",return_value=report):
            self.assertEqual(fingerprint("apksigner","apk"),digest)
        with patch("prepare_android_upgrade_apks.run",return_value=report+"\nV2 Signer: certificate SHA-256 digest: "+digest):
            self.assertEqual(fingerprint("apksigner","apk"),digest)
        for bad in (report.replace("signers: 1","signers: 2"),report+"\nV2 Signer: certificate SHA-256 digest: "+"cd"*32,report.replace(digest,"ab"),report.split("\n")[1]):
            with patch("prepare_android_upgrade_apks.run",return_value=bad):
                with self.assertRaises(RuntimeError):
                    fingerprint("apksigner","apk")
