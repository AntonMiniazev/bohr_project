"""Batched importer for the PostgreSQL JSON buffer. No raw records in output."""

import json
import os
import re
import time
from pathlib import Path

import psycopg

ROOT = Path(os.getenv("PG_LOG_ROOT", "/var/log/postgresql"))
DURATION = re.compile(
    r"^duration:\s+([0-9]+(?:\.[0-9]+)?) ms\s+(?:statement|execute [^:\n]*):\s*(.*)$",
    re.S,
)
TOKENS = re.compile(
    r"""--[^\n]*|/\*.*?\*/|"(?:[^"]|"")*"|'(?:''|[^'])*'|"""
    r"""(?<![\w$])(?:0[xob][0-9a-f_]+|[\d_]+(?:\.[\d_]*)?(?:e[-+]?\d+)?)""",
    re.S | re.I,
)
SENSITIVE = re.compile(
    r"password|secret|token|credential|authorization|api[_-]?key|private[_-]?key", re.I
)


def redact(sql):
    # Ambiguous quoting, nested comments and credentials fail closed.
    if SENSITIVE.search(sql) or re.search(r"\\|\$(?!\d)|/\*|\*/", sql):
        return "[redacted]"
    safe = TOKENS.sub("?", sql)
    if "'" in safe or '"' in safe:
        return "[redacted]"
    return safe[:16384]


def execution(record):
    if (
        record.get("dbname") != "ampere_db"
        or record.get("user") == "query_history_importer"
        or record.get("error_severity") != "LOG"
        or record.get("backend_type") != "client backend"
    ):
        return None
    match = DURATION.match(record.get("message", ""))
    if not match:
        return None
    app = record.get("application_name")
    return (
        record["timestamp"],
        record["user"],
        record["dbname"],
        "[redacted]" if app and SENSITIVE.search(app) else app,
        record.get("remote_host"),
        float(match[1]),
        redact(match[2]),
        record["session_id"],
        int(record["line_num"]),
    )


def read_batch(stream):
    rows = []
    first = stream.tell()
    for _ in range(1000):
        offset = stream.tell()
        line = stream.readline(8 * 1024 * 1024)
        if not line.endswith(b"\n"):
            if len(line) >= 8 * 1024 * 1024:
                raise ValueError("oversized log entry")
            stream.seek(offset)
            break
        row = execution(json.loads(line))
        if row:
            rows.append(row)
        if stream.tell() - first >= 4 * 1024 * 1024:
            break
    return rows, stream.tell()


def ingest(db, path):
    with path.open("rb") as stream:
        stat = os.fstat(stream.fileno())
        key = f"{path.name}:{stat.st_ino}"
        state = db.execute(
            "SELECT byte_offset FROM monitoring.import_state WHERE file_id=%s", (key,)
        ).fetchone()
        offset = state[0] if state else 0
        if stat.st_size < offset:
            raise ValueError("buffer truncated")
        stream.seek(offset)
        while True:
            rows, end = read_batch(stream)
            if end == offset:
                return end
            with db.transaction():
                if rows:
                    with db.cursor() as c:
                        c.executemany(
                            """INSERT INTO monitoring.query_history VALUES
                            (%s,%s,%s,%s,%s,%s,%s,%s,%s)
                            ON CONFLICT (session_id,line_num) DO NOTHING""",
                            rows,
                        )
                    db.execute(
                        """UPDATE monitoring.import_health SET newest_record =
                        greatest(newest_record, %s::timestamptz)""",
                        (max(r[0] for r in rows),),
                    )
                db.execute(
                    """INSERT INTO monitoring.import_state(file_id,byte_offset) VALUES (%s,%s)
                    ON CONFLICT (file_id) DO UPDATE SET byte_offset=excluded.byte_offset, updated_at=now()""",
                    (key, end),
                )
            offset = end


def cycle(db):
    # Only a logged checkpoint survives crash truncation of the UNLOGGED table.
    with db.transaction():
        missing = db.execute("""SELECT newest_record IS NOT NULL AND
            newest_record >= now()-interval '30 days' AND NOT EXISTS
            (SELECT 1 FROM monitoring.query_history LIMIT 1) FROM monitoring.import_health FOR UPDATE""").fetchone()[
            0
        ]
        if missing:
            db.execute("""UPDATE monitoring.import_health SET gap_start=coalesce(
                (SELECT min(updated_at) FROM monitoring.import_state),newest_record),
                gap_detected_at=now(),newest_record=NULL""")
            db.execute("DELETE FROM monitoring.import_state")
    for path in sorted(ROOT.glob("postgresql-*.json")):
        if path.is_symlink():
            continue
        end = ingest(db, path)
        st = path.stat()
        if end < st.st_size and time.time() - st.st_mtime > 60:
            raise ValueError("partial record stalled")
        if end == st.st_size and time.time() - st.st_mtime > 86400:
            active = db.execute("SELECT monitoring.active_log()").fetchone()[0]
            if active and path.name != Path(active).name and path.stat().st_size == end:
                path.unlink()
    db.execute("UPDATE monitoring.import_health SET last_success=now()")


def main():
    while True:
        try:
            with psycopg.connect("", autocommit=True, connect_timeout=5) as db:
                if db.execute(
                    "SELECT current_user,current_database(),current_setting('log_min_duration_statement')"
                ).fetchone() != ("query_history_importer", "ampere_db", "-1"):
                    raise RuntimeError("invalid importer role or logging override")
                while True:
                    try:
                        cycle(db)
                    except Exception:
                        db.execute(
                            "UPDATE monitoring.import_health SET failures=failures+1"
                        )
                        raise
                    time.sleep(10)
        except Exception as exc:
            print("Importer retry", type(exc).__name__, flush=True)
            time.sleep(15)


if __name__ == "__main__":
    main()
