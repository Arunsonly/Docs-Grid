"""Guard the Android source/target dispatch used by both Phone Move actions."""
from pathlib import Path
import unittest

ROOT = Path(__file__).resolve().parents[1]


class PhoneMoveTest(unittest.TestCase):
    def test_local_destination_accepts_provider_input(self):
        android = (ROOT / "platform/android/MainActivity.kt").read_text()
        copy = android.split("private fun copyFilePdf(", 1)[1].split("private fun ", 1)[0]
        self.assertIn("fileForUri(parent)", copy)
        self.assertNotIn("fileForUri(source,", copy)
        self.assertIn("openPdfSource(source, allowAppPrivateFile = true)", copy)
        self.assertIn("digest(source, allowAppPrivateFile = true)", copy)
        self.assertLess(copy.index("digest(Uri.fromFile(temporary))"),
                        copy.index("temporary.renameTo(destination)"))
        self.assertIn("temporary.delete()", copy)

    def test_verified_delete_stays_in_move_service(self):
        service = (ROOT / "lib/features/documents/data/phone_pdf_move_service.dart").read_text()
        copy = service.index("await storage.copyPdf(")
        identity = service.index("await storage.samePhysicalPdf(", copy)
        digest = service.index("await storage.sha256Pdf(destinationUri)", identity)
        recheck = service.index("await storage.sha256Pdf(sourceUri)", digest)
        self.assertLess(recheck, service.index("await storage.deletePdf(sourceUri)"))
