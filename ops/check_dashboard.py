"""Verify provisioned panels and datasource access via the local Grafana API."""
import base64
import json
import os
from pathlib import Path
from urllib.request import Request, urlopen

password = (Path(os.environ["LAB_SECRETS"]) / "grafana_password").read_bytes().strip()
auth = base64.b64encode(b"admin:" + password).decode()


def get(path):
    req = Request("http://127.0.0.1:13000/api/" + path, headers={"Authorization": "Basic " + auth})
    with urlopen(req, timeout=5) as response:
        return json.load(response)


dashboard = get("dashboards/uid/ggvpn-ops")["dashboard"]
assert len(dashboard["panels"]) == 5
assert {ds["uid"] for ds in get("datasources")} == {"prom", "jaeger", "loki"}
assert get("datasources/proxy/uid/prom/api/v1/query?query=lab_probe_success")["data"]["result"]
print("PASS: dashboard, three data sources and live probe result")
