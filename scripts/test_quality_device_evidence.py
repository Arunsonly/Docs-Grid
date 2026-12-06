import json
from pathlib import Path
from tempfile import TemporaryDirectory
import unittest
from quality_device_evidence import validate

class DeviceEvidenceTests(unittest.TestCase):
    def test_missing_hardware_evidence_cannot_pass(self):
        with TemporaryDirectory() as d:
            report=validate(Path(d),"a"*40,"b"*64,"c"*64,"d"*64)
            self.assertEqual(report["status"],"failed")
            self.assertEqual(len(report["errors"]),6)

    def test_stale_heap_and_incomplete_biometric_rejected(self):
        with TemporaryDirectory() as d:
            root=Path(d)
            (root/"android-heap.json").write_text(json.dumps({"status":"passed","platform":"android","commit":"f"*40}))
            (root/"android-biometric.json").write_text(json.dumps({"status":"passed","platform":"android","method":"fingerprint","candidate_artifact_sha256":"b"*64,"cold_start_locked":True}))
            result=validate(root,"a"*40,"b"*64,"c"*64,"d"*64)
            self.assertEqual(result["status"],"failed")
            self.assertEqual(result["results"]["physical_android_dart_heap"]["status"],"failed")
            self.assertEqual(result["results"]["physical_android_fingerprint"]["status"],"failed")
