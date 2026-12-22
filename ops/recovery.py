"""Online SQLite backup and verified restore into a NEW file only."""
import argparse
import hashlib
import hmac
import os
import sqlite3
import tempfile
from contextlib import closing
from pathlib import Path


def digest(path):
    with path.open("rb") as f:
        return hashlib.file_digest(f, "sha256").hexdigest()


def snapshot(source, destination, expected=None):
    if expected is not None and not hmac.compare_digest(digest(source), expected):
        raise ValueError("checksum mismatch")
    with tempfile.TemporaryDirectory(dir=destination.parent) as tmp:
        staged = Path(tmp) / "copy"
        with closing(sqlite3.connect(source.resolve().as_uri() + "?mode=ro", uri=True)) as src, \
                closing(sqlite3.connect(staged)) as dst:
            src.backup(dst)
            if dst.execute("PRAGMA integrity_check").fetchall() != [("ok",)]:
                raise ValueError("integrity check failed")
            dst.execute("SELECT id,received,name,instance,fingerprint,started,status FROM events LIMIT 1")
        staged.chmod(0o600)
        os.link(staged, destination)  # Atomic, fails if destination exists.
    return digest(destination)


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("source", type=Path)
    parser.add_argument("destination", type=Path)
    parser.add_argument("--sha256")
    args = parser.parse_args()
    print(snapshot(args.source, args.destination, args.sha256))
