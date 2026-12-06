import hashlib
import json
from pathlib import Path
from tempfile import TemporaryDirectory
import unittest
import zipfile
from physical_device_acceptance import compare_backups,compatible,version_key,locked,home,DATA_TABLES

class PhysicalDeviceTests(unittest.TestCase):
    def test_identity_and_version(self):
        old={"bundle":"a","team":"T","version":"3.1"}
        self.assertTrue(compatible(old,{**old,"version":"3.2"}))
        self.assertFalse(compatible(old,{**old,"version":"3.1.0"}))
        self.assertFalse(compatible(old,{**old,"team":"Other","version":"4"}))
        self.assertFalse(compatible(old,{**old,"bundle":"b","version":"4"}))
        self.assertGreater(version_key("3.10"),version_key("3.2"))

    def test_lock_ui_must_not_expose_navigation(self):
        self.assertTrue(locked({"Unlock","DocsGrid"}))
        self.assertFalse(locked({"Unlock","Grid Tab 3 of 3"}))
        self.assertTrue(home({"Grid Tab 3 of 3"}))
        self.assertFalse(home({"Unlock","Grid Tab 3 of 3"}))

    def fixture(self,path,note="fixture"):
        pdfs={"a":b"%PDF-1.4 a","b":b"%PDF-1.4 b"}
        rows={t:[] for t in DATA_TABLES}
        rows["folders"]=[{"id":"f","name":"Fixture"}]
        rows["documents"]=[{"id":k,"name":k,"folder_id":"f","size_bytes":len(v),
           "sha256":hashlib.sha256(v).hexdigest(),"metadata_json":json.dumps({"personal_notes_v1":note})} for k,v in pdfs.items()]
        manifest={"format":"DocsGridBackup","backupType":"full","metadataFiles":[],"files":[]}
        with zipfile.ZipFile(path,"w") as z:
            for table,values in rows.items():
                entry=table+".json"
                data=json.dumps(values).encode()
                z.writestr(entry,data)
                manifest["metadataFiles"].append({"entry":entry,"sha256":hashlib.sha256(data).hexdigest(),"sizeBytes":len(data)})
            for k,v in pdfs.items():
                entry="pdfs/"+k+".pdf"
                z.writestr(entry,v)
                manifest["files"].append({"documentId":k,"entry":entry,"sha256":hashlib.sha256(v).hexdigest()})
            z.writestr("manifest.json",json.dumps(manifest))

    def test_upgrade_checks_actual_pdf_bytes_and_metadata(self):
        with TemporaryDirectory() as d:
            a,b=Path(d)/"before.zip",Path(d)/"after.zip"
            self.fixture(a)
            self.fixture(b)
            self.assertEqual(compare_backups(a,b)["document_count"],2)
            self.fixture(b,note="changed")
            with self.assertRaises(ValueError): compare_backups(a,b)
