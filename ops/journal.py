"""Record Alertmanager transitions, deduplicating retries for each alert lifecycle."""
import hmac
import json
import os
import re
import sqlite3
from contextlib import closing
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path

filename = os.getenv("JOURNAL_FILE", "events.sqlite")
if not re.fullmatch(r"[a-zA-Z0-9_-]+\.sqlite", filename):
    raise SystemExit("invalid journal filename")
DB = Path("/data") / filename


def record(path, alerts):
    with closing(sqlite3.connect(path)) as db, db:
        db.execute("""CREATE TABLE IF NOT EXISTS events (
            id INTEGER PRIMARY KEY, received TEXT DEFAULT CURRENT_TIMESTAMP,
            name TEXT NOT NULL, instance TEXT NOT NULL, fingerprint TEXT NOT NULL,
            started TEXT NOT NULL, status TEXT CHECK(status IN ('firing','resolved')) NOT NULL,
            UNIQUE(fingerprint, started, status))""")
        for a in alerts:
            db.execute("""INSERT INTO events(name,instance,fingerprint,started,status)
                        VALUES (?,?,?,?,?) ON CONFLICT(fingerprint,started,status) DO NOTHING""",
                       (a["labels"]["alertname"], a["labels"]["instance"], a["fingerprint"],
                        a["startsAt"], a["status"]))


def history(path):
    with closing(sqlite3.connect(path.resolve().as_uri() + "?mode=ro", uri=True)) as db:
        return db.execute("SELECT id,received,name,instance,status,started FROM events ORDER BY id").fetchall()


class Handler(BaseHTTPRequestHandler):
    def do_GET(self):
        if self.path != "/metrics":
            return self.send_error(404)
        with closing(sqlite3.connect(DB)) as db:
            total = db.execute("SELECT count(*) FROM events").fetchone()[0]
        self.send_response(200)
        self.send_header("Content-Type", "text/plain; version=0.0.4")
        self.end_headers()
        self.wfile.write(f"lab_incident_transitions_total {total}\n".encode())

    def do_POST(self):
        if self.path != "/events":
            return self.send_error(404)
        if not hmac.compare_digest(self.headers.get("Authorization", "").encode(), self.server.auth):
            return self.send_error(401)
        try:
            length = int(self.headers.get("Content-Length", "0"))
            if not 0 < length <= 65536:
                return self.send_error(413)
            record(DB, json.loads(self.rfile.read(length))["alerts"])
        except (ValueError, KeyError, TypeError, sqlite3.IntegrityError, sqlite3.ProgrammingError):
            return self.send_error(400)
        except sqlite3.OperationalError:
            return self.send_error(503)
        self.send_response(204)
        self.end_headers()


if __name__ == "__main__":
    token = Path("/run/secrets/webhook_token").read_bytes().strip()
    if not token:
        raise SystemExit("empty token")
    if filename != "events.sqlite" and not DB.is_file():
        raise SystemExit("requested restored journal not found")
    record(DB, [])
    server = ThreadingHTTPServer(("", 8001), Handler)
    server.auth = b"Bearer " + token
    server.serve_forever()
