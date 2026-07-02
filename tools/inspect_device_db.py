"""Inspect the GIGABYTE Control Center device-support database (device.db).

device.db is SQLite, but it holds a single JSON document in devicelist.info that maps a
GPU key  VENDOR_SUBVENDOR_SUBSYSTEM_DEVICE  (e.g. 10DE_1458_xxxx_2D04) to model metadata
(ModelName, MKTName, Version, ...). A card whose exact key is missing falls onto an
unsupported path in GCC even if a sibling model of the same GPU is listed.

Usage:
    python inspect_device_db.py path/to/device.db 41BC N506T 5060
    python inspect_device_db.py path/to/device.db --key 10DE_1458_41BC_2D04

Standard library only. Read-only: the database is opened with mode=ro.
"""
from __future__ import annotations

import argparse
import json
import sqlite3
from pathlib import Path


def load(db: Path) -> dict:
    con = sqlite3.connect(f"file:{db.as_posix()}?mode=ro", uri=True)
    try:
        tables = [r[0] for r in con.execute("select name from sqlite_master where type='table'")]
        if "devicelist" not in tables:
            raise SystemExit(f"no devicelist table (tables: {tables})")
        rows = con.execute("select info from devicelist").fetchall()
    finally:
        con.close()
    if len(rows) != 1:
        print(f"note: devicelist has {len(rows)} rows; using the first")
    return json.loads(rows[0][0])


def main() -> None:
    ap = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    ap.add_argument("db", type=Path)
    ap.add_argument("queries", nargs="*", help="case-insensitive substrings to search keys and values for")
    ap.add_argument("--key", action="append", default=[], help="exact device key(s) to print")
    a = ap.parse_args()

    data = load(a.db)
    print("device_count", len(data))

    for key in a.key:
        print(key, "->", data.get(key, "(missing)"))

    for q in a.queries:
        hits = [(k, v) for k, v in data.items()
                if q.lower() in (k + " " + json.dumps(v, ensure_ascii=False)).lower()]
        print(f"QUERY {q!r}: {len(hits)} match(es)")
        for k, v in hits[:40]:
            print("  ", k, v)


if __name__ == "__main__":
    main()
