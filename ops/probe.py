"""One readiness request per Prometheus scrape. No application payload is exported."""
from concurrent.futures import ThreadPoolExecutor
import json
import secrets
import time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from urllib.request import Request, urlopen


def post(url, payload):
    try:
        req = Request(url, json.dumps(payload).encode(), {"Content-Type": "application/json"})
        with urlopen(req, timeout=1):
            return
    except OSError as exc:
        print("telemetry delivery failed", url, exc)


clients = ThreadPoolExecutor(max_workers=3)


def ready():
    with urlopen("http://web:8080/readyz", timeout=1) as response:
        return response.status == 200 and b"GG VPN DevOps lab" in response.read(4096)


def probe():
    trace = secrets.token_hex(16)
    root, child = secrets.token_hex(8), secrets.token_hex(8)
    start = time.time_ns()
    # The socket timeout does not bound DNS resolution for a stopped Compose service.
    request = clients.submit(ready)
    try:
        ok = request.result(timeout=1.5)
    except (OSError, TimeoutError):
        request.cancel()
        ok = False
    end = time.time_ns()
    log = json.dumps({"trace_id": trace, "ok": ok, "duration_ms": (end-start)//10**6},
                     separators=(",", ":"))
    print(log)
    # OTLP/HTTP JSON. Both spans originate in this probe, including the HTTP client span.
    span = {"traceId": trace, "startTimeUnixNano": str(start), "endTimeUnixNano": str(end),
            "status": {"code": 1 if ok else 2}}
    resource = {"attributes": [{"key": "service.name", "value": {"stringValue": "web-probe"}}]}
    spans = [dict(span, name="readiness", spanId=root, kind=1),
             dict(span, name="GET /readyz", spanId=child, parentSpanId=root, kind=3)]
    payload = {"resourceSpans": [{"resource": resource, "scopeSpans": [{"spans": spans}]}]}
    stream = {"stream": {"job": "web-probe"}, "values": [[str(end), log]]}
    return ok, (end-start)/1e9, payload, stream


class Handler(BaseHTTPRequestHandler):
    def do_GET(self):
        if self.path != "/metrics":
            return self.send_error(404)
        ok, duration, payload, stream = probe()
        body = f"lab_probe_success {int(ok)}\nlab_probe_duration_seconds {duration}\n".encode()
        self.send_response(200)
        self.send_header("Content-Type", "text/plain; version=0.0.4")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)
        self.wfile.flush()
        # A telemetry backend outage must not change the probe result.
        post("http://jaeger:4318/v1/traces", payload)
        post("http://loki:3100/loki/api/v1/push", {"streams": [stream]})


if __name__ == "__main__":
    ThreadingHTTPServer(("", 8000), Handler).serve_forever()
