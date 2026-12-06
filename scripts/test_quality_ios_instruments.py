from pathlib import Path
from tempfile import TemporaryDirectory
import unittest
from physical_ios_instruments import schema_names,trace_digest

class InstrumentsTests(unittest.TestCase):
    def test_only_actual_schema_tables(self):
        self.assertEqual(schema_names('<trace-toc><run><data><table schema="allocations"/><table schema="leaks"/><table schema="allocations"/></data></run></trace-toc>'),["allocations","leaks"])
        self.assertEqual(schema_names('<trace-toc><run/></trace-toc>'),[])

    def test_trace_digest_changes_with_bytes(self):
        with TemporaryDirectory() as d:
            path=Path(d)
            f=path/"table.data"
            f.write_bytes(b"first")
            before=trace_digest(path)
            self.assertEqual(before,trace_digest(path))
            f.write_bytes(b"second")
            self.assertNotEqual(before,trace_digest(path))
