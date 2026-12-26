"""Batched importer for the PostgreSQL JSON buffer. No raw records in output."""

import json
import os
import re
import shutil
import threading
import time
from datetime import datetime, timezone
from http.server import BaseHTTPRequestHandler, HTTPServer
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
        or record.get("user") in ("query_history_importer", "ampere_cdc_monitor")
        or record.get("error_severity") != "LOG"
        or record.get("backend_type") != "client backend"
    ):
        return None
    match = DURATION.match(record.get("message", ""))
    if not match:
        return None
    app = record.get("application_name")
    # Invalid timestamps and null bytes must not poison a whole insert batch.
    stamp = record["timestamp"]
    if not stamp.endswith(" UTC"):
        raise ValueError("expected log_timezone UTC")
    datetime.fromisoformat(stamp[:-4])
    if any(isinstance(v, str) and "\x00" in v for v in record.values()):
        raise ValueError("invalid text")
    return (
        stamp,
        record["user"],
        record["dbname"],
        "[redacted]" if app and SENSITIVE.search(app) else app,
        record.get("remote_host"),
        float(match[1]),
        redact(match[2]),
        record["session_id"],
        int(record["line_num"]),
    )


# Export fixed numeric fields only. No query text, user labels or exception details.
METRICS = {}
BUDGET = 5 * 1024**3


class Handler(BaseHTTPRequestHandler):
    def do_GET(self):
        if self.path != "/metrics":
            self.send_error(404)
            return
        values = METRICS.copy()
        values["buffer_bytes"] = sum(
            p.stat().st_size for p in ROOT.glob("postgresql-*")
        )
        values["free_bytes"] = shutil.disk_usage(ROOT).free
        body = "".join(f"bohr_history_{k} {v}\n" for k, v in values.items()).encode()
        self.send_response(200)
        self.send_header("Content-Type", "text/plain; version=0.0.4")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def log_message(self, *args):
        pass


def read_batch(stream):
    rows = []
    first = stream.tell()
    rejected = 0
    for _ in range(1000):
        offset = stream.tell()
        line = stream.readline(8 * 1024 * 1024)
        oversized = len(line) >= 8 * 1024 * 1024
        if oversized:
            while line and not line.endswith(b"\n"):
                line = stream.readline(65536)
        if not line.endswith(b"\n"):
            stream.seek(offset)
            break
        try:
            if oversized:
                raise ValueError("oversized")
            record = json.loads(line)
            severity = record.get("error_severity")
            code = str(record.get("state_code", "00000"))
            # Forward only fixed categories. Operational details remain in the
            # restricted JSON buffer, accessible to the database administrator.
            if severity in ("PANIC", "FATAL", "ERROR", "WARNING"):
                print(
                    "PostgreSQL",
                    severity,
                    code if re.fullmatch("[0-9A-Z]{5}", code) else "unknown",
                    flush=True,
                )
            elif str(record.get("message", "")).startswith("checkpoint complete:"):
                print("PostgreSQL checkpoint complete", flush=True)
            row = execution(record)
            if row:
                rows.append(row)
        except (
            ValueError,
            TypeError,
            KeyError,
            AttributeError,
            RecursionError,
            OverflowError,
        ):
            rejected += 1
        if stream.tell() - first >= 4 * 1024 * 1024:
            break
    return rows, stream.tell(), rejected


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
            if offset < stat.st_size:
                first = stream.readline(65536)
                stream.seek(offset)
                match = re.search(rb'"timestamp"\s*:\s*"([0-9-]+ [0-9:]+)', first)
                if match:
                    try:
                        stamp = datetime.fromisoformat(match[1].decode())
                    except ValueError:
                        pass  # read_batch accounts for malformed records.
                    else:
                        METRICS["oldest_pending_seconds"] = int(
                            stamp.replace(tzinfo=timezone.utc).timestamp()
                        )
            rows, end, rejected = read_batch(stream)
            if end == offset:
                return end, key
            with db.transaction():
                if rejected:
                    db.execute(
                        """UPDATE monitoring.import_health SET
                         rejected_records=rejected_records+%s,gap_detected_at=now()""",
                        (rejected,),
                    )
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
                        greatest(newest_record, %s::timestamptz),
                        earliest_record=least(earliest_record,%s::timestamptz)""",
                        (max(r[0] for r in rows), min(r[0] for r in rows)),
                    )
                db.execute(
                    """INSERT INTO monitoring.import_state(file_id,byte_offset) VALUES (%s,%s)
                    ON CONFLICT (file_id) DO UPDATE SET byte_offset=excluded.byte_offset, updated_at=now()""",
                    (key, end),
                )
            offset = end
            if end >= stat.st_size:
                return end, key


def cycle(db):
    with db.transaction():
        missing = db.execute("""SELECT newest_record IS NOT NULL AND
            newest_record >= now()-interval '30 days' AND NOT EXISTS
            (SELECT 1 FROM monitoring.query_history LIMIT 1)
            FROM monitoring.import_health FOR UPDATE OF import_health""").fetchone()[0]
        if missing:
            db.execute("""UPDATE monitoring.import_health SET
                gap_start=greatest(earliest_record,now()-interval '30 days'),
                gap_end=newest_record, gap_detected_at=now(),
                earliest_record=NULL,newest_record=NULL""")
            db.execute("DELETE FROM monitoring.import_state")
    stalled = False
    paths = sorted(ROOT.glob("postgresql-*.json"))
    pressure = sum(p.stat().st_size for p in paths) > BUDGET * 0.65
    for path in paths:
        if path.is_symlink():
            continue
        end, key = ingest(db, path)
        st = path.stat()
        if end < st.st_size and time.time() - st.st_mtime > 60:
            active = db.execute("SELECT monitoring.active_log()").fetchone()[0]
            if not active or path.name >= Path(active).name or path.stat() != st:
                stalled = True
            else:
                # A closed log can end mid-record after shutdown. Record the
                # rejected tail and checkpoint it so later logs can be read.
                with db.transaction():
                    db.execute(
                        """UPDATE monitoring.import_health SET
                           rejected_records=rejected_records+1,gap_detected_at=now()"""
                    )
                    db.execute(
                        """INSERT INTO monitoring.import_state(file_id,byte_offset)
                           VALUES (%s,%s) ON CONFLICT (file_id) DO UPDATE SET
                           byte_offset=excluded.byte_offset,updated_at=now()""",
                        (key, st.st_size),
                    )
                print("Rejected incomplete record at end of closed PostgreSQL log", flush=True)
                continue
        if end == st.st_size and (pressure or time.time() - st.st_mtime > 86400):
            active = db.execute("SELECT monitoring.active_log()").fetchone()[0]
            # A timestamped filename can be reused by a second rotation in
            # the same second. Keep recent files even under pressure.
            if (
                active
                and path.name < Path(active).name
                and time.time() - st.st_mtime > 60
                and path.stat().st_size == end
            ):
                # Remove only an empty collector companion, never server diagnostics.
                companion = path.with_suffix(".log")
                if (
                    companion.is_file()
                    and not companion.is_symlink()
                    and companion.stat().st_size == 0
                ):
                    companion.unlink()
                path.unlink()
                db.execute(
                    "DELETE FROM monitoring.import_state WHERE file_id=%s", (key,)
                )
    if stalled:
        raise ValueError("partial record stalled")
    if missing:
        db.execute("""UPDATE monitoring.import_health SET
            gap_end=greatest(gap_start,least(gap_end,earliest_record))
            WHERE earliest_record IS NOT NULL""")
    METRICS["oldest_pending_seconds"] = 0
    row = db.execute("""UPDATE monitoring.import_health SET last_success=now()
       RETURNING extract(epoch from last_success)::bigint,
       coalesce(extract(epoch from last_cleanup)::bigint,0),failures,rejected_records,
       (paused_at IS NOT NULL)::int,
       pg_total_relation_size('monitoring.query_history'),
       pg_indexes_size('monitoring.query_history'),
       coalesce(extract(epoch from gap_detected_at)::bigint,0)""").fetchone()
    METRICS.update(
        zip(
            (
                "last_success_seconds",
                "last_cleanup_seconds",
                "failures_total",
                "rejected_total",
                "paused",
                "table_and_index_bytes",
                "index_bytes",
                "gap_detected_seconds",
            ),
            row,
            strict=True,
        )
    )


def main():
    threading.Thread(
        target=HTTPServer(("", 9188), Handler).serve_forever, daemon=True
    ).start()
    while True:
        try:
            with psycopg.connect("", autocommit=True, connect_timeout=5) as db:
                if db.execute(
                    "SELECT current_user,current_database(),current_setting('log_min_duration_statement')"
                ).fetchone() != ("query_history_importer", "ampere_db", "-1"):
                    raise RuntimeError("invalid importer role or logging override")
                if not db.execute("SELECT pg_try_advisory_lock(1807001)").fetchone()[0]:
                    raise RuntimeError("another importer is active")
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
