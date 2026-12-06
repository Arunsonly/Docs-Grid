import re
import unittest
import xml.etree.ElementTree as ET
from smoke_android_upgrade import fixture_pdf, unique_node, credential_screen, folder_name_field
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
