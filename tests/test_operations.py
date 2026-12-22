import json
from pathlib import Path
import subprocess
import tempfile
import unittest
from unittest.mock import patch
from urllib.error import URLError

import yaml

from ops import journal, probe, recovery

ROOT = Path(__file__).resolve().parents[1]
OPS = ROOT / "ops"


class JournalTests(unittest.TestCase):
    def test_backup_copies_committed_events_and_rejects_bad_inputs(self):
        alert = {"labels": {"alertname": "WebUnavailable", "instance": "probe:8000"},
                 "fingerprint": "abc", "startsAt": "2026-01-01T10:00:00Z", "status": "firing"}
        with tempfile.TemporaryDirectory() as tmp:
            db, backup, restored = [Path(tmp) / s for s in ("db", "copy", "new")]
            journal.record(db, [alert, alert, dict(alert, status="resolved")])
            events = journal.history(db)
            self.assertEqual([r[4] for r in events], ["firing", "resolved"])
            sha = recovery.snapshot(db, backup)
            journal.record(db, [dict(alert, startsAt="2026-01-01T11:00:00Z")])
            recovery.snapshot(backup, restored, sha)
            self.assertEqual(journal.history(restored), events)
            with self.assertRaises(FileExistsError):
                recovery.snapshot(backup, db, sha)
            self.assertEqual(len(journal.history(db)), 3)
            backup.write_bytes(b"damaged")
            with self.assertRaisesRegex(ValueError, "checksum"):
                recovery.snapshot(backup, Path(tmp) / "bad", sha)
            self.assertFalse((Path(tmp) / "bad").exists())


class ProbeTests(unittest.TestCase):
    @patch("ops.probe.urlopen", side_effect=URLError("offline"))
    def test_error_log_refers_to_failed_client_span(self, _):
        ok, _, payload, stream = probe.probe()
        self.assertFalse(ok)
        trace = json.loads(stream["values"][0][1])["trace_id"]
        parent, child = payload["resourceSpans"][0]["scopeSpans"][0]["spans"]
        self.assertEqual(parent["spanId"], child["parentSpanId"])
        for span in (parent, child):
            self.assertEqual(span["traceId"], trace)
            self.assertEqual(span["status"]["code"], 2)


class EnvironmentTests(unittest.TestCase):
    def test_applications(self):
        for env, replicas in (("dev", 1), ("stage", 2)):
            with self.subTest(env=env):
                app = yaml.safe_load((OPS / "gitops" / f"{env}.yaml").read_text())
                spec = app["spec"]
                source = spec["source"]
                name = app["metadata"]["name"]
                self.assertEqual(name, "ggvpn-" + env)
                self.assertEqual(spec["destination"]["namespace"], name)
                self.assertEqual("automated" in spec["syncPolicy"], env == "dev")
                self.assertEqual(source["repoURL"], "https://github.com/Traaaable/ggvpn-devops-portfolio.git")
                chart = ROOT / source["path"]
                values, = source["helm"]["valueFiles"]
                path = (chart / values).resolve()
                self.assertEqual(path, ROOT / f"values-{env}.yaml")
                rendered = subprocess.check_output(
                    ["helm", "template", name, str(chart), "-f", str(path)], text=True)
                resources = {r["kind"]: r for r in yaml.safe_load_all(rendered) if r}
                self.assertEqual(resources["Deployment"]["spec"]["replicas"], replicas)
                self.assertEqual("PodDisruptionBudget" in resources, env == "stage")
                self.assertIn("— " + env, resources["ConfigMap"]["data"]["index.html"])
