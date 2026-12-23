#!/usr/bin/env python3
"""asks.py: stage a+b of the ASKS database (launcher-ledger/asks.sqlite).

Builds a SQLite copy of ASKS.md and OPERATOR_TODO.md without writing the live
ledger, then renders both files back and compares them byte-for-byte.

  build   --ledger DIR --db FILE          import the two files into SQLite
  render  --db FILE --out DIR            write ASKS.md and OPERATOR_TODO.md
  migrate [--ledger DIR] [--work DIR] [--parity]
                                         copy, build, render, cmp, asks-open parity
  open    --db FILE [--limit N]          rows with status open (legacy-import excluded)
  counts  --db FILE                     row counts by status and kind

Schema: asks(id TEXT, line, date, words, owner, owed_by, state, evidence,
next_check, ncols, cells JSON, raw, status open|closed|legacy-import, legacy)
keeps TEXT ids (199e, 216f ...) unchanged; PRIMARY KEY(id,line) because the
ledger has two rows sharing an id. legacy(source,line,kind,text) keeps every
non-row line and unparsed table line in order. todo(line,section,checked,body,
ask_id,grp,raw) keeps OPERATOR_TODO boxes. meta holds source sha256 values.

Reuse: ASKS.md rows come from asks-open --json when it is installed (the sole
parser, rook-report.py:152); otherwise lines are split with crss-ledger.py's
split_row. OPERATOR_TODO boxes follow asks-loop's "- [ ] " format.
"""
import argparse
import fcntl
import hashlib
import importlib.util
import json
import os
import re
import shutil
import sqlite3
import subprocess
import sys
import tempfile
from pathlib import Path

HERE = Path(__file__).resolve().parent
FILES = ("ASKS.md", "OPERATOR_TODO.md")
SCHEMA_VERSION = "1"
ROW_ID = re.compile(r"^\|\s*\d+[\w-]*\s*\|")
BOX = re.compile(r"^- \[([ xX])\] (.*)$")
ASK_REF = re.compile(r"\bASKS ([0-9]+[\w-]*)")
GRP = re.compile(r"\{g:([^}]+)\}")
# Mirrors asks-open's receipt token (asks-open:13-26); keep the two in step.
RECEIPT = re.compile(r"receipt:\s*(bus:\d+|(sha|merge):[0-9a-f]{7,40}\b|hash:[0-9a-f]{8,64}\b|keys:\d+|(https?://|/|~/)\S+\s+\d+\s*B\s+[0-9a-f]{7,40}\b)", re.I)
CLOSED = re.compile(r"^\W*(DONE|CLOSED|DROPPED|DEDUP|SUPERSEDED|ARCHIVED|FOLDED|MERGED)", re.I)

SCHEMA = """
CREATE TABLE meta (key TEXT PRIMARY KEY, value TEXT NOT NULL);
CREATE TABLE asks (
  id TEXT NOT NULL, line INTEGER NOT NULL,
  date TEXT, words TEXT, owner TEXT, owed_by TEXT, state TEXT,
  evidence TEXT, next_check TEXT,
  ncols INTEGER NOT NULL, cells TEXT NOT NULL, raw TEXT NOT NULL,
  status TEXT NOT NULL CHECK (status IN ('open', 'closed', 'legacy-import')),
  legacy TEXT,
  PRIMARY KEY (id, line)
);
CREATE INDEX asks_line ON asks(line);
CREATE INDEX asks_status ON asks(status);
CREATE TABLE legacy (
  source TEXT NOT NULL, line INTEGER NOT NULL, kind TEXT NOT NULL,
  text TEXT NOT NULL, ask_id TEXT,
  PRIMARY KEY (source, line)
);
CREATE TABLE todo (
  line INTEGER PRIMARY KEY, section TEXT, checked INTEGER NOT NULL,
  body TEXT NOT NULL, ask_id TEXT, grp TEXT, raw TEXT NOT NULL
);
"""


def ledger_module():
    """crss-ledger.py is the in-repo ledger reader; reuse its row splitter."""
    spec = importlib.util.spec_from_file_location("crss_ledger", HERE / "crss-ledger.py")
    mod = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(mod)
    return mod


LED = ledger_module()


def read_text(path):
    return path.read_bytes().decode("utf-8", errors="replace")


def sha(text):
    return hashlib.sha256(text.encode("utf-8")).hexdigest()


def asks_open_json(path):
    """The sole parser's rows, keyed by source line; None when asks-open is not installed."""
    exe = os.environ.get("ASKS_OPEN_BIN") or shutil.which("asks-open")
    if not exe:
        return None
    try:
        p = subprocess.run([exe, "--json", str(path)], capture_output=True, text=True, timeout=180)
    except (OSError, subprocess.SubprocessError):
        return None
    if p.returncode != 0:
        return None
    try:
        records = json.loads(p.stdout)
    except ValueError:
        return None
    if not isinstance(records, list):
        return None
    return {r["line"]: r for r in records if isinstance(r, dict) and isinstance(r.get("line"), int)}


def connect(path):
    con = sqlite3.connect(path)
    con.row_factory = sqlite3.Row
    return con


def create(db):
    db.parent.mkdir(parents=True, exist_ok=True)
    if db.exists():
        db.unlink()
    con = connect(db)
    con.executescript(SCHEMA)
    return con


def import_asks(con, path):
    text = read_text(path)
    records = asks_open_json(path)
    n_rows = 0
    for n, line in enumerate(text.split("\n"), 1):
        if ROW_ID.match(line):
            cells = LED.split_row(line)
            tail = cells[3:]
            has_receipt = bool(RECEIPT.search(" ".join(tail)))
            rec = records.get(n) if records is not None else None
            if rec is not None:
                if rec.get("open_status"):
                    status = "open"
                else:
                    status = "closed" if has_receipt else "legacy-import"
            else:
                closed = any(CLOSED.match(c) for c in tail) or any(c.startswith("[CLOSED") for c in tail)
                status = "legacy-import" if closed and not has_receipt else ("closed" if closed else "open")
            legacy = []
            if re.search(r"\bMERGED\b", " ".join(cells), re.I):
                legacy.append("merged")
            if status == "legacy-import":
                legacy.append("close-no-receipt")
            cells8 = [*cells, *[""] * max(0, 8 - len(cells))]
            con.execute(
                "INSERT INTO asks (id,line,date,words,owner,owed_by,state,evidence,next_check,ncols,cells,raw,status,legacy)"
                " VALUES (?,?,?,?,?,?,?,?,?,?,?,?,?,?)",
                (cells[0], n, cells8[1] or None, cells8[2] or None, cells8[3] or None, cells8[4] or None,
                 cells8[5] or None, cells8[6] or None, cells8[7] or None, len(cells),
                 json.dumps(cells, ensure_ascii=False), line, status, ",".join(legacy) or None))
            n_rows += 1
        else:
            kind = ("heading" if line.startswith("#") else "blank" if not line.strip()
                    else "table" if line.startswith("|") else "freeform")
            con.execute("INSERT INTO legacy (source,line,kind,text) VALUES (?,?,?,?)", (path.name, n, kind, line))
    con.execute("INSERT INTO meta VALUES (?,?)", (f"source_sha256:{path.name}", sha(text)))
    return n_rows


def import_todo(con, path):
    text = read_text(path)
    section = None
    n_todo = 0
    for n, line in enumerate(text.split("\n"), 1):
        if line.startswith("## "):
            section = line[3:].strip()
        m = BOX.match(line)
        if m:
            body = m[2]
            ref = ASK_REF.search(body)
            grp = GRP.search(body)
            con.execute("INSERT INTO todo (line,section,checked,body,ask_id,grp,raw) VALUES (?,?,?,?,?,?,?)",
                        (n, section, int(m[1].lower() == "x"), body, ref.group(1) if ref else None,
                         grp.group(1) if grp else None, line))
            n_todo += 1
        else:
            kind = ("heading" if line.startswith("#") else "blank" if not line.strip()
                    else "box-unparsed" if re.match(r"^\s*[-*] \[", line) else "prose")
            con.execute("INSERT INTO legacy (source,line,kind,text) VALUES (?,?,?,?)", (path.name, n, kind, line))
    con.execute("INSERT INTO meta VALUES (?,?)", (f"source_sha256:{path.name}", sha(text)))
    return n_todo


def cmd_build(args):
    src = Path(args.ledger)
    db = Path(args.db)
    con = create(db)
    try:
        n_asks = import_asks(con, src / "ASKS.md")
        n_todo = 0
        if (src / "OPERATOR_TODO.md").is_file():
            n_todo = import_todo(con, src / "OPERATOR_TODO.md")
        con.execute("INSERT INTO meta VALUES ('schema_version',?)", (SCHEMA_VERSION,))
        con.commit()
        counts = dict(con.execute("SELECT status, count(*) FROM asks GROUP BY status").fetchall())
        n_legacy = con.execute("SELECT count(*) FROM legacy").fetchone()[0]
    finally:
        con.close()
    print(f"db {db}: asks {n_asks} {counts} legacy {n_legacy} todo {n_todo}")
    return 0


def esc_cell(c):
    return c.replace("|", "\\|")


def format_row(cells):
    return "| " + " | ".join(esc_cell(c) for c in cells) + " |"


def cmd_render(args):
    db, out = Path(args.db), Path(args.out)
    out.mkdir(parents=True, exist_ok=True)
    con = connect(db)
    try:
        # Same exclusive lock asks-open:41 and asks-loop's append take. Both files
        # are written in place so a concurrent appender keeps the same inode.
        target = out / "ASKS.md"
        lock = open(target, "r+" if target.exists() else "w+", encoding="utf-8", newline="")
        try:
            fcntl.flock(lock, fcntl.LOCK_EX)
            for name in FILES:
                if name == "ASKS.md":
                    items = {r["line"]: r for r in con.execute("SELECT line,raw,cells FROM asks")}
                    for r in con.execute("SELECT line,text FROM legacy WHERE source='ASKS.md'"):
                        items[r["line"]] = r
                else:
                    if not con.execute("SELECT 1 FROM legacy WHERE source='OPERATOR_TODO.md' LIMIT 1").fetchone() \
                            and not con.execute("SELECT 1 FROM todo LIMIT 1").fetchone():
                        continue
                    items = {r["line"]: r for r in con.execute("SELECT line,raw,checked,body FROM todo")}
                    for r in con.execute("SELECT line,text FROM legacy WHERE source='OPERATOR_TODO.md'"):
                        items[r["line"]] = r
                last = max(items, default=0)
                missing = [n for n in range(1, last + 1) if n not in items]
                if missing:
                    raise SystemExit(f"render: {name}: no row for lines {missing[:5]}")
                lines = []
                for n in range(1, last + 1):
                    r = items[n]
                    if name == "ASKS.md" and "cells" in r.keys():
                        cells = json.loads(r["cells"])
                        lines.append(r["raw"] if cells == LED.split_row(r["raw"]) else format_row(cells))
                    elif name == "OPERATOR_TODO.md" and "body" in r.keys():
                        m = BOX.match(r["raw"])
                        same = m and int(m[1].lower() == "x") == r["checked"] and m[2] == r["body"]
                        lines.append(r["raw"] if same else f"- [{'x' if r['checked'] else ' '}] {r['body']}")
                    else:
                        lines.append(r["text"])
                text = "\n".join(lines)
                fh = lock if name == "ASKS.md" else open(out / name, "w+", encoding="utf-8", newline="")
                try:
                    fh.seek(0)
                    fh.truncate()
                    fh.write(text)
                    fh.flush()
                    os.fsync(fh.fileno())
                finally:
                    if fh is not lock:
                        fh.close()
        finally:
            fcntl.flock(lock, fcntl.LOCK_UN)
            lock.close()
    finally:
        con.close()
    print(f"render {out}: ASKS.md OPERATOR_TODO.md")
    return 0


def run_asks_open(path, extra=()):
    exe = os.environ.get("ASKS_OPEN_BIN") or shutil.which("asks-open")
    if not exe:
        return None
    try:
        return subprocess.run([exe, *extra, str(path)], capture_output=True, text=True, timeout=180)
    except (OSError, subprocess.SubprocessError):
        return None


def parity(src, out):
    """asks-open --json and ASKS_OPEN.json/rows_sha256 on the copy vs the rendered copy."""
    a, b = run_asks_open(src / "ASKS.md", ("--json",)), run_asks_open(out / "ASKS.md", ("--json",))
    if a is None or b is None or a.returncode or b.returncode:
        return "SKIP (asks-open or asks-loop not installed)"
    if a.stdout != b.stdout:
        return "FAIL (asks-open --json differs)"
    for d in (src, out):
        p = run_asks_open(d / "ASKS.md")
        if p is None or p.returncode:
            return "FAIL (asks-open publish on " + str(d) + ")"
    for name in ("ASKS_OPEN.json", "ASKS_OPEN.sha256"):
        if (src / name).read_bytes() != (out / name).read_bytes():
            return f"FAIL ({name} differs)"
    return "OK (json, ASKS_OPEN.json, rows_sha256 equal)"


def cmd_migrate(args):
    live = Path(args.ledger)
    work = Path(args.work) if args.work else Path(tempfile.mkdtemp(prefix="asksdb-"))
    src, out = work / "led", work / "out"
    for d in (src, out):
        d.mkdir(parents=True, exist_ok=True)
    for name in FILES:
        if (live / name).is_file():
            shutil.copy2(live / name, src / name)
    db = work / "asks.sqlite"
    rc = cmd_build(argparse.Namespace(ledger=src, db=db))
    if rc:
        return rc
    rc = cmd_render(argparse.Namespace(db=db, out=out))
    if rc:
        return rc
    bad = []
    for name in FILES:
        if not (src / name).is_file():
            continue
        if (src / name).read_bytes() == (out / name).read_bytes():
            print(f"cmp {name}: OK")
        else:
            bad.append(name)
            print(f"cmp {name}: DIFF")
    if args.parity:
        p = parity(src, out)
        print(f"asks-open parity: {p}")
        if p.startswith("FAIL"):
            bad.append("parity")
    print(f"work {work}")
    return 1 if bad else 0


def cmd_open(args):
    con = connect(Path(args.db))
    try:
        rows = con.execute("SELECT id,line,date,owner,state FROM asks WHERE status='open' ORDER BY line LIMIT ?",
                           (args.limit or -1,)).fetchall()
    finally:
        con.close()
    for r in rows:
        print(f"{r['id']:<6} line {r['line']:<4} {r['date'] or '':<10} {r['owner'] or '':<22} {r['state'] or ''}")
    print(f"{len(rows)} open (legacy-import is not open)")
    return 0


def cmd_counts(args):
    con = connect(Path(args.db))
    try:
        for status, n in con.execute("SELECT status, count(*) FROM asks GROUP BY status ORDER BY status"):
            print(f"asks {status}: {n}")
        for kind, n in con.execute("SELECT kind, count(*) FROM legacy GROUP BY kind ORDER BY kind"):
            print(f"legacy {kind}: {n}")
        print(f"todo: {con.execute('SELECT count(*) FROM todo').fetchone()[0]}")
    finally:
        con.close()
    return 0


def main(argv=None):
    p = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    sub = p.add_subparsers(dest="cmd", required=True)
    b = sub.add_parser("build", help="import ASKS.md and OPERATOR_TODO.md into SQLite")
    b.add_argument("--ledger", required=True)
    b.add_argument("--db", required=True)
    b.set_defaults(fn=cmd_build)
    r = sub.add_parser("render", help="write ASKS.md and OPERATOR_TODO.md from SQLite")
    r.add_argument("--db", required=True)
    r.add_argument("--out", required=True)
    r.set_defaults(fn=cmd_render)
    m = sub.add_parser("migrate", help="copy the ledger, build, render and compare")
    m.add_argument("--ledger", default=os.environ.get("LAUNCHER_LEDGER") or os.path.expanduser("~/.sessions/launcher-ledger"))
    m.add_argument("--work")
    m.add_argument("--parity", action="store_true", help="also compare asks-open output")
    m.set_defaults(fn=cmd_migrate)
    o = sub.add_parser("open", help="open rows from the database")
    o.add_argument("--db", required=True)
    o.add_argument("--limit", type=int, default=15)
    o.set_defaults(fn=cmd_open)
    c = sub.add_parser("counts", help="row counts")
    c.add_argument("--db", required=True)
    c.set_defaults(fn=cmd_counts)
    a = p.parse_args(argv)
    return a.fn(a)


if __name__ == "__main__":
    sys.exit(main())
