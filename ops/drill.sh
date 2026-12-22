#!/usr/bin/env bash
# Isolated Compose project only. This never targets a running user project.
set -euo pipefail
cd "$(dirname "$0")/.."
tmp=$(mktemp -d)
unset JOURNAL_FILE
export LAB_SECRETS="$tmp/secrets"
bash ops/secrets.sh
dc=(docker compose -p "drill-$(openssl rand -hex 6)" -f compose.yaml -f ops/compose.yaml)
cleanup() {
  if (( $? != 0 )); then "${dc[@]}" logs --tail 20; fi
  "${dc[@]}" down -v --timeout 5
  rm -rf -- "$tmp"
}
trap cleanup EXIT
wait_for() {
  for i in {1..45}; do
    if "$@"; then return 0; fi
    sleep 2
  done
  echo "Timed out: $*" >&2
  return 1
}
journal() { "${dc[@]}" exec -T journal python -B "$@"; }
healthy() {
  curl -fsSG http://127.0.0.1:19090/api/v1/query --data-urlencode 'query=lab_probe_success == 1' |
    python3 -c 'import json,sys; sys.exit(not json.load(sys.stdin)["data"]["result"])'
}
transition() {
  journal -c 'import journal,sys; sys.exit(not any(r[2]=="WebUnavailable" and r[4]==sys.argv[1] for r in journal.history(journal.DB)))' "$1"
}
"${dc[@]}" up -d --build
"${dc[@]}" exec -T -w /etc/prometheus prometheus promtool test rules test.yml
wait_for healthy
journal - <<'PY'
from urllib.request import Request, urlopen
from urllib.error import HTTPError

try:
    urlopen(Request("http://journal:8001/events", data=b"{}"), timeout=3)
except HTTPError as exc:
    assert exc.code == 401
else:
    raise SystemExit("unauthenticated event accepted")
print("PASS: missing webhook token rejected")
PY
wait_for curl -fsS http://127.0.0.1:13000/api/health
"${dc[@]}" stop web
wait_for transition firing
"${dc[@]}" start web
wait_for transition resolved
wait_for python3 ops/check_dashboard.py
checksum=$(journal recovery.py /data/events.sqlite /data/backup.sqlite)
"${dc[@]}" cp journal:/data/backup.sqlite "$tmp/archive.sqlite"
"${dc[@]}" exec -T journal sh -c 'umask 077; cat > /data/archive.input' < "$tmp/archive.sqlite"
journal recovery.py /data/archive.input /data/restored.sqlite --sha256 "$checksum"
journal - <<'PY'
import json
from urllib.request import urlopen
from urllib.parse import urlencode
import journal
from pathlib import Path


def get(url, **params):
    with urlopen(url + "?" + urlencode(params), timeout=10) as response:
        return json.load(response)["data"]

streams = get("http://loki:3100/loki/api/v1/query_range", query='{job="web-probe"} |= "false"')["result"]
trace = json.loads(streams[0]["values"][-1][1])["trace_id"]
spans = get("http://jaeger:16686/api/traces/" + trace)[0]["spans"]
assert {s["operationName"] for s in spans} == {"readiness", "GET /readyz"}
assert all(s["traceID"].zfill(32) == trace for s in spans)
print("PASS: failed probe log matches trace", trace)
restore = Path("/data/restored.sqlite")
events = journal.history(restore)
print(events)
assert events == journal.history(journal.DB)
web = [r for r in events if r[2] == "WebUnavailable"]
assert [r[4] for r in web] == ["firing", "resolved"] and web[0][5] == web[1][5]
print("PASS: alert fired, resolved and survived a verified SQLite restore")
PY
export JOURNAL_FILE=restored.sqlite
"${dc[@]}" up -d --force-recreate journal
wait_for transition resolved
journal -c 'import journal; assert journal.DB.name == "restored.sqlite"'
echo "PASS: journal switched to the recovered database"
