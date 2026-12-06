import re
import unittest
import xml.etree.ElementTree as ET
from smoke_android_upgrade import fixture_pdf, unique_node, credential_screen
from unittest.mock import patch
from prepare_android_upgrade_apks import fingerprint, version

def node(**attrs):
    return ET.Element("node",attrs)

class UpgradeTests(unittest.TestCase):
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
        with patch("prepare_android_upgrade_apks.run",return_value="Signer #1 certificate SHA-256 digest: "+"ab"*32):
            self.assertEqual(fingerprint("apksigner","apk"),"ab"*32)
