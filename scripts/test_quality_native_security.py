import json
import unittest
from pathlib import Path
from tempfile import TemporaryDirectory
from quality_native_security import maven_queries,swift_queries,pod_inventory,android_manifest,pod_source_queries

class NativeSecurityTests(unittest.TestCase):
    def test_maven_graph_requires_resolved_versions(self):
        self.assertEqual(maven_queries([{"name":"a:b","version":"1.2"}])[0]["package"]["ecosystem"],"Maven")
        for value in ([],[{"name":"invalid","version":"1"}],[{"name":"a:b","version":""}]):
            with self.assertRaises(ValueError): maven_queries(value)

    def test_swift_and_pod_inventories(self):
        with TemporaryDirectory() as tmp:
            root=Path(tmp)
            lock=root/"Package.resolved"
            lock.write_text(json.dumps({"pins":[{"location":"https://github.com/example/library.git","state":{"version":"1.0.0"}},{"location":"local","state":{}}]}))
            q,unknown=swift_queries(lock)
            self.assertEqual(q[0]["package"]["name"],"https://github.com/example/library")
            self.assertEqual(unknown,["local"])
            pod=root/"Podfile.lock"
            pod.write_text("PODS:\n  - A (1.0):\n    - B\n  - B/Sub (2.0)\nDEPENDENCIES:\n  - A\n")
            self.assertEqual(pod_inventory(pod),[{"name":"A","version":"1.0"},{"name":"B/Sub","version":"2.0"}])

    def test_manifest_flags_insecure_release(self):
        with TemporaryDirectory() as tmp:
            path=Path(tmp)/"AndroidManifest.xml"
            path.write_text('<manifest xmlns:android="http://schemas.android.com/apk/res/android"><application android:debuggable="true"><provider android:name="Provider" android:authorities="app.docsgrid_grid_pdf" android:exported="true"/></application></manifest>')
            self.assertEqual(len(android_manifest(path)["findings"]),2)

    def test_resolved_pod_source_not_guessed_from_package_name(self):
        with TemporaryDirectory() as tmp:
            root=Path(tmp)
            local=root/"Pods"/"Local Podspecs"
            local.mkdir(parents=True)
            (local/"Alpha.podspec.json").write_text(json.dumps({"name":"Alpha","version":"1.2","source":{"git":"https://github.com/owner/different-repo.git","tag":"v1.2"}}))
            (local/"Binary.podspec.json").write_text(json.dumps({"name":"Binary","version":"2.0","source":{"http":"https://example.com/archive.zip"}}))
            queries,mapped,gaps=pod_source_queries([{"name":"Alpha/Sub","version":"1.2"},{"name":"Alpha","version":"1.2"},{"name":"Binary","version":"2.0"}],root)
            self.assertEqual(len(queries),1)
            self.assertEqual(queries[0]["package"]["name"],"https://github.com/owner/different-repo")
            self.assertEqual(len(mapped),1)
            self.assertEqual(gaps[0]["name"],"Binary")
            with self.assertRaises(ValueError):
                pod_source_queries([{"name":"Alpha","version":"9.0"}],root)
