#!/usr/bin/env python3
"""asks.py: stage a+b of the ASKS database (launcher-ledger/asks.sqlite).

Builds a SQLite copy of ASKS.md, OPERATOR_TODO.md and operator-repeats.md without
writing the live ledger, then renders the files back and compares them byte-for-byte.

  build   --ledger DIR --db FILE [--force]  import the three files into SQLite
                                          (--force drops unrendered DB edits)
  render  --db FILE --out DIR            write ASKS.md, OPERATOR_TODO.md and
                                          operator-repeats.md
                                          (refused once a source or target changed)
  migrate [--ledger DIR] [--work DIR] [--parity]
                                         copy, build, render, cmp, asks-open parity
  open    --db FILE [--limit N]          rows with status open (legacy-import excluded)
  counts  --db FILE                     row counts by status and kind
  tidy    --db FILE                     refused open rows + a proposed tidy (read-only)
  note ID TEXT --db FILE                 add a dated note to a row's text cell
  next ID WHEN --db FILE                 set a row's next-check cell
  close ID --receipt TOKEN --db FILE     set a row's state to CLOSED
  add TEXT --db FILE                     new row after the last one; prints its id

note, close and add change the database and re-render the two files it was built
from in one step: if the render is refused or fails, the edit is undone.
note and close act only on rows of exactly 8 cells, where the columns are known.
close keeps the old state text in the words cell: asks-open reads status markers
in every later cell, so there it could make the row look open again.

Schema: asks(id TEXT, line, date, words, owner, owed_by, state, evidence,
next_check, ncols, cells JSON, raw, status open|closed|legacy-import, legacy)
keeps TEXT ids (901e, 902f ...) unchanged; PRIMARY KEY(id,line) because the
ledger has two rows sharing an id. legacy(source,line,kind,text) keeps every
non-row line and unparsed table line in order. todo(line,section,checked,body,
ask_id,grp,raw) keeps OPERATOR_TODO boxes. All three keep each line's terminator
(eol). meta holds source paths and sha256 values.

To edit a row, change cells (and the matching column, if it has one); for a
to-do box change checked or body. Render writes SQL status changes to an
explicit status column, or marks the state word when there is no such column.

Writes: render takes a stable sibling lock before the todo lock (ASKS_TODO_LOCK)
and exchanges staged files with their targets. Writers must lock before opening.

Reuse: ASKS.md rows come from asks-open --json when it is installed (the sole
parser, rook-report.py:152); otherwise lines are split with crss-ledger.py's
split_row. OPERATOR_TODO boxes follow asks-loop's "- [ ] " format.
"""
import argparse
import base64
import contextlib
import ctypes
import difflib
import fcntl
import hashlib
import importlib.machinery
import importlib.util
import json
import os
import re
import shutil
import sqlite3
import stat
import subprocess
import sys
import tempfile
import time
import uuid
from datetime import datetime, timezone
from pathlib import Path

HERE = Path(__file__).resolve().parent
FILES = ("ASKS.md", "OPERATOR_TODO.md", "operator-repeats.md")
REPEATS = "operator-repeats.md"
SCHEMA_VERSION = "3"
TOOL = "asks.py"
EOL = re.compile(r"(\r\n|\r|\n)")  # the breaks asks-open's universal newlines see
COLUMNS = ("id", "date", "words", "owner", "owed_by", "state", "evidence", "next_check")  # cells 0..7
REPEATS_COLUMNS = ("id", "rule", "said", "agents", "fix_location", "kind", "fix_date", "check", "status", "after_fix")
ROW_ID = re.compile(r"^\|\s*\d+[\w-]*\s*\|")
BOX = re.compile(r"^- \[([ xX])\] (.*)$")
ASK_REF = re.compile(r"\bASKS ([0-9]+[\w-]*)")
GRP = re.compile(r"\{g:([^}]+)\}")
# Mirrors asks-open's receipt token (asks-open:13-26); keep the two in step.
RECEIPT = re.compile(r"receipt:\s*(bus:\d+|(sha|merge):[0-9a-f]{7,40}\b|hash:[0-9a-f]{8,64}\b|keys:\d+|(https?://|/|~/)\S+\s+\d+\s*B\s+[0-9a-f]{7,40}\b)", re.I)
CLOSED = re.compile(r"^\W*(DONE|CLOSED|DROPPED|DEDUP|SUPERSEDED|ARCHIVED|FOLDED|MERGED)", re.I)
# Mirrors asks-open's STATUS: the words it accepts at the start of a state cell.
STATE_WORD = re.compile(r"^\W*(OPEN|PARTIAL|PARTLY|DONE|CLOSED|DROPPED|DEDUP|SUPERSEDED|ARCHIVED|FOLDED|MERGED"
                        r"|SENT|DELIVERED|SPAWNED|REOPENED|RELAYED|REPORTED|RECORDED|SWEPT|NOT)", re.I)

SCHEMA = """
BEGIN;
CREATE TABLE meta (key TEXT PRIMARY KEY, value TEXT NOT NULL);
CREATE TABLE asks (
  id TEXT NOT NULL, line INTEGER NOT NULL,
  date TEXT, words TEXT, owner TEXT, owed_by TEXT, state TEXT,
  evidence TEXT, next_check TEXT,
  ncols INTEGER NOT NULL, cells TEXT NOT NULL, raw TEXT NOT NULL,
  status TEXT NOT NULL CHECK (status IN ('open', 'closed', 'legacy-import')),
  legacy TEXT, eol TEXT NOT NULL DEFAULT '',
  PRIMARY KEY (id, line)
);
CREATE INDEX asks_line ON asks(line);
CREATE INDEX asks_status ON asks(status);
CREATE TABLE legacy (
  source TEXT NOT NULL, line INTEGER NOT NULL, kind TEXT NOT NULL,
  text TEXT NOT NULL, ask_id TEXT, eol TEXT NOT NULL DEFAULT '',
  PRIMARY KEY (source, line)
);
CREATE TABLE todo (
  line INTEGER PRIMARY KEY, section TEXT, checked INTEGER NOT NULL,
  body TEXT NOT NULL, ask_id TEXT, grp TEXT, raw TEXT NOT NULL, eol TEXT NOT NULL DEFAULT ''
);
CREATE TABLE repeats (
  id TEXT NOT NULL, line INTEGER NOT NULL,
  rule TEXT, said TEXT, agents TEXT, fix_location TEXT, kind TEXT,
  fix_date TEXT, "check" TEXT, status TEXT, after_fix TEXT,
  ncols INTEGER NOT NULL, cells TEXT NOT NULL, raw TEXT NOT NULL,
  eol TEXT NOT NULL DEFAULT '',
  PRIMARY KEY (id, line)
);
CREATE INDEX repeats_line ON repeats(line);
COMMIT;
"""


def ledger_module():
    """crss-ledger.py is the in-repo ledger reader; reuse its row splitter.

    Deployed beside this script as crss-ledger (install.sh drops the .py), so both
    names are tried; the one without .py loads through SourceFileLoader.
    """
    for name in ("crss-ledger.py", "crss-ledger"):
        path = HERE / name
        if not path.is_file():
            continue
        if name.endswith(".py"):
            spec = importlib.util.spec_from_file_location("crss_ledger", path)
            loader = spec.loader
        else:
            loader = importlib.machinery.SourceFileLoader("crss_ledger", str(path))
            spec = importlib.util.spec_from_loader("crss_ledger", loader)
        mod = importlib.util.module_from_spec(spec)
        loader.exec_module(mod)
        return mod
    raise SystemExit("asks.py: crss-ledger.py or crss-ledger not found beside this script")


LED = ledger_module()


def regular_file(path):
    try: st = path.stat()
    except OSError: return False
    return stat.S_ISREG(st.st_mode)


def read_regular(path, missing=None):
    """The file's bytes; missing returns missing; a FIFO, device or folder is refused."""
    try: st = path.stat()
    except FileNotFoundError: return missing
    except OSError as e:
        raise SystemExit(f"asks.py: {path} cannot be read: {e}; refused")
    if not stat.S_ISREG(st.st_mode):
        raise SystemExit(f"asks.py: {path} is not a regular file; refused")
    return path.read_bytes()


def read_source(path):
    """(text, sha256 of the bytes). Invalid UTF-8 is refused, never replaced."""
    data = read_regular(path)
    try:
        return data.decode("utf-8"), hashlib.sha256(data).hexdigest()
    except UnicodeDecodeError as e:
        raise SystemExit(f"build: {path.name}: invalid UTF-8 at byte {e.start}")


def file_sha(path):
    try:
        data = read_regular(path, None)
        return hashlib.sha256(data).hexdigest() if data is not None else None
    except (OSError, SystemExit):
        return None


def split_lines(text):
    """[(line, terminator)]; joining them gives the text back."""
    parts = EOL.split(text)
    return list(zip(parts[0::2], [*parts[1::2], ""]))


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


def connect(path, readonly=False):
    if readonly:
        # Not mode=ro: that leaves -wal/-shm behind on a WAL DB, which build then refuses.
        con = sqlite3.connect(Path(path).resolve().as_uri() + "?mode=rw", uri=True, timeout=2)
        con.execute("PRAGMA query_only=ON")
    else:
        con = sqlite3.connect(path, timeout=2)
    con.row_factory = sqlite3.Row
    return con


def db_version(path):
    """schema_version of a completed asks DB made by this tool, else None. Never writes."""
    if not Path(path).is_file():
        return None
    try:
        with contextlib.closing(connect(path, readonly=True)) as con:
            tables = {r[0] for r in con.execute("SELECT name FROM sqlite_master WHERE type='table'")}
            if not {"meta", "asks", "legacy", "todo"} <= tables:
                return None
            meta = dict(con.execute("SELECT key,value FROM meta").fetchall())
    except sqlite3.Error:
        return None
    tool = meta.get("tool")
    version = meta.get("schema_version")
    if tool != TOOL:
        if tool is not None or version is None or "source_sha256:ASKS.md" not in meta:
            return None
    return version or ""


SQL_STATE = re.compile(r"^(OPEN|CLOSED|LEGACY-IMPORT) <!-- asks-status -->")


def row_status(cells, records, line):
    """(status, legacy marks) of a row: what asks-open says, else the fallback rule."""
    tail = cells[3:]
    has_receipt = bool(RECEIPT.search(" ".join(tail)))
    rec = records.get(line) if records is not None else None
    if rec is not None:
        status = "open" if rec.get("open_status") else "closed" if has_receipt else "legacy-import"
    else:
        closed = any(CLOSED.match(c) for c in tail) or any(c.startswith("[CLOSED") for c in tail)
        status = "legacy-import" if closed and not has_receipt else ("closed" if closed else "open")
    if len(cells) > 5 and (explicit := SQL_STATE.match(cells[5])):
        status = explicit[1].lower()
    marks = ["merged"] if re.search(r"\bMERGED\b", " ".join(cells), re.I) else []
    if status == "legacy-import":
        marks.append("close-no-receipt")
    return status, ",".join(marks) or None


def warn_fallback():
    print("asks.py: warning: asks-open unavailable or failed; row status uses the fallback rule", file=sys.stderr)


def restatus(con):
    """Set every row's status as a build of the edited ASKS.md would."""
    text = file_text(con, "ASKS.md")
    col = status_column(text)
    with tempfile.TemporaryDirectory(prefix="asksdb-") as d:
        copy = Path(d) / "ASKS.md"
        copy.write_bytes(text.encode("utf-8"))
        records = asks_open_json(copy)
    if records is None:
        warn_fallback()
    for r in con.execute("SELECT line,cells FROM asks").fetchall():
        cells = json.loads(r["cells"])
        status, legacy = row_status(cells, records, r["line"])
        if col is not None and col < len(cells):
            status = status_from_cell(cells[col]) or status
        con.execute("UPDATE asks SET status=?, legacy=? WHERE line=?", (status, legacy, r["line"]))
    remember_status(con)


def remember_status(con):
    baseline = dict(con.execute("SELECT line,status FROM asks"))
    con.execute("INSERT OR REPLACE INTO meta VALUES ('status_baseline',?)", (json.dumps(baseline),))


def status_edits(con, meta):
    if "status_baseline" in meta:
        baseline = json.loads(meta["status_baseline"])
    else:
        # Older schema-3 databases have no baseline. Parse the saved snapshot,
        # never a potentially newer ledger on disk.
        text = meta.get("rendered_text:ASKS.md", meta.get("source_text:ASKS.md"))
        if text is None:
            return []
        with tempfile.TemporaryDirectory() as d, contextlib.closing(connect(":memory:")) as copy:
            path = Path(d) / "ASKS.md"
            path.write_bytes(text.encode())
            copy.executescript(SCHEMA)
            import_asks(copy, path)
            baseline = {str(n): status for n, status in copy.execute("SELECT line,status FROM asks")}
    return [r for r in con.execute("SELECT * FROM asks") if baseline.get(str(r["line"]), r["status"]) != r["status"]]


def apply_status_edits(con, meta):
    edits = status_edits(con, meta)
    if not edits:
        return
    col = status_column(file_text(con, "ASKS.md"))
    for row in edits:
        cells = json.loads(row["cells"])
        idx = 5 if col is None else col
        cells.extend([""] * max(0, idx + 1 - len(cells)))
        if col is not None:
            cells[col] = row["status"]
        else:
            state = cells[5]
            word = SQL_STATE.match(state) or STATE_WORD.match(state)
            tail = state[word.end():] if word else (" " + state if state else "")
            cells[5] = row["status"].upper() + " <!-- asks-status -->" + tail
        save_cells(con, row["line"], cells)
    remember_status(con)


def status_from_cell(value):
    """An explicit markdown status-column value mapped to the asks.status values."""
    v = value.strip().lower().rstrip(":.")
    if not v:
        return None
    if v in ("legacy-import", "legacy"):
        return "legacy-import"
    if re.match(r"^(open|partial|partly|reopened|pending|blocked|todo|waiting)", v):
        return "open"
    if re.match(r"^(closed|done|dropped|dedup|superseded|archived|folded|merged)", v):
        return "closed"
    return None


def status_column(text):
    """Index of the ASKS.md table's own status column, or None."""
    for line, _ in split_lines(text):
        if not line.strip().startswith("|"):
            continue
        if ROW_ID.match(line):
            break
        hdr = LED.split_row(line)
        if hdr and all(re.fullmatch(r":?-+:?", x.replace(" ", "")) for x in hdr):
            continue
        names = [x.lower() for x in hdr]
        return names.index("status") if "status" in names else None
    return None


def import_asks(con, path):
    text, digest = read_source(path)
    records = asks_open_json(path)
    if records is None:
        warn_fallback()
    elif any(r.get("source_sha256", digest) != digest for r in records.values()):
        raise SystemExit(f"build: {path.name} changed while being read; run again")
    status_col = status_column(text)
    n_rows = 0
    for n, (line, eol) in enumerate(split_lines(text), 1):
        if ROW_ID.match(line):
            cells = LED.split_row(line)
            status, legacy = row_status(cells, records, n)
            if status_col is not None:
                val = cells[status_col] if status_col < len(cells) else ""
                mapped = status_from_cell(val)
                if mapped is not None:
                    status = mapped
                elif val.strip():
                    print(f"asks.py: warning: {path.name} line {n}: status column {val!r} is not open/closed; "
                          "the row's status was not imported", file=sys.stderr)
            cells8 = [*cells, *[""] * max(0, 8 - len(cells))]
            con.execute(
                "INSERT INTO asks (id,line,date,words,owner,owed_by,state,evidence,next_check,ncols,cells,raw,status,legacy,eol)"
                " VALUES (?,?,?,?,?,?,?,?,?,?,?,?,?,?,?)",
                (cells[0], n, cells8[1] or None, cells8[2] or None, cells8[3] or None, cells8[4] or None,
                 cells8[5] or None, cells8[6] or None, cells8[7] or None, len(cells),
                 json.dumps(cells, ensure_ascii=False), line, status, legacy, eol))
            n_rows += 1
        else:
            kind = ("heading" if line.startswith("#") else "blank" if not line.strip()
                    else "table" if line.startswith("|") else "freeform")
            con.execute("INSERT INTO legacy (source,line,kind,text,eol) VALUES (?,?,?,?,?)",
                        (path.name, n, kind, line, eol))
    record_source(con, path, digest, text)
    remember_status(con)
    return n_rows


def record_source(con, path, digest, text, name=None):
    name = name or path.name
    con.execute("INSERT INTO meta VALUES (?,?)", (f"source_path:{name}", str(path.absolute())))  # a symlink stays visible
    con.execute("INSERT INTO meta VALUES (?,?)", (f"source_sha256:{name}", digest))
    con.execute("INSERT INTO meta VALUES (?,?)", (f"source_text:{name}", text))


def import_todo(con, path):
    text, digest = read_source(path)
    section = None
    n_todo = 0
    for n, (line, eol) in enumerate(split_lines(text), 1):
        if line.startswith("## "):
            section = line[3:].strip()
        m = BOX.match(line)
        if m:
            body = m[2]
            ref = ASK_REF.search(body)
            grp = GRP.search(body)
            con.execute("INSERT INTO todo (line,section,checked,body,ask_id,grp,raw,eol) VALUES (?,?,?,?,?,?,?,?)",
                        (n, section, int(m[1].lower() == "x"), body, ref.group(1) if ref else None,
                         grp.group(1) if grp else None, line, eol))
            n_todo += 1
        else:
            kind = ("heading" if line.startswith("#") else "blank" if not line.strip()
                    else "box-unparsed" if re.match(r"^\s*[-*] \[", line) else "prose")
            con.execute("INSERT INTO legacy (source,line,kind,text,eol) VALUES (?,?,?,?,?)",
                        (path.name, n, kind, line, eol))
    record_source(con, path, digest, text)
    return n_todo


def import_repeats(con, path):
    """operator-repeats.md: every pipe row keeps all 10 columns, every other line in order."""
    text, digest = read_source(path)
    n_rows = 0
    for n, (line, eol) in enumerate(split_lines(text), 1):
        if ROW_ID.match(line):
            cells = LED.split_row(line)
            cells10 = [*cells, *[""] * max(0, 10 - len(cells))]
            con.execute(
                'INSERT INTO repeats (id,line,rule,said,agents,fix_location,kind,fix_date,"check",status,after_fix,'
                " ncols,cells,raw,eol) VALUES (?,?,?,?,?,?,?,?,?,?,?,?,?,?,?)",
                (cells[0], n, *[c or None for c in cells10[1:10]], len(cells),
                 json.dumps(cells, ensure_ascii=False), line, eol))
            n_rows += 1
        else:
            kind = ("heading" if line.startswith("#") else "blank" if not line.strip()
                    else "table" if line.startswith("|") else "freeform")
            con.execute("INSERT INTO legacy (source,line,kind,text,eol) VALUES (?,?,?,?,?)",
                        (REPEATS, n, kind, line, eol))
    record_source(con, path, digest, text, REPEATS)
    return n_rows


def crss_repeats():
    """The repeats path crss-ledger.py resolves: CRSS_REPEATS, CRSS_HOME, DEFAULT_REPEATS."""
    home = os.path.expanduser("~")
    crss_home = Path(os.environ.get("CRSS_HOME") or f"{os.environ.get('XDG_CONFIG_HOME') or home + '/.config'}/crss")
    repeats = Path(os.environ.get("CRSS_REPEATS") or crss_home / REPEATS)
    if repeats.is_file() or os.environ.get("CRSS_REPEATS"):
        return repeats
    DEFAULT_REPEATS = Path(f"{home}/agent-memory/agents/claude/public/operator-repeats.md")
    return DEFAULT_REPEATS


def repeats_source(src, given=None):
    """The repeats file to import: --repeats FILE, else beside ASKS.md, else crss_repeats().

    None when no repeats file is found at all.
    """
    if given:
        path = Path(given).expanduser()
        if not path.is_file():
            raise SystemExit(f"asks.py: --repeats {given} is not a file")
        return path
    beside = src / REPEATS
    if beside.is_file():
        return beside
    path = crss_repeats()
    return path if path.is_file() else None


def repeats_source_of(db):
    """The repeats source path a DB was built from, resolved, or None."""
    try:
        with contextlib.closing(connect(db, readonly=True)) as con:
            row = con.execute(f"SELECT value FROM meta WHERE key='source_path:{REPEATS}'").fetchone()
    except sqlite3.Error:
        return None
    return Path(row[0]).resolve() if row else None


def repeats_edited(con, meta):
    """True when the DB holds a repeats edit against what was last built or rendered."""
    if f"source_sha256:{REPEATS}" not in meta:
        return False
    try:
        now = hashlib.sha256(file_text(con, REPEATS).encode("utf-8")).hexdigest()
    except (Exception, SystemExit):  # an edit render refuses is still an edit
        return True
    return now != meta.get(f"rendered_sha256:{REPEATS}", meta[f"source_sha256:{REPEATS}"])


def pending_touches(db, target):
    """Whether a killed render's journal names target (the repeats source)."""
    try:
        raw = read_regular(pending_path(db), None)
        if raw is None: return False
        payload = json.loads(raw.decode("utf-8"))
    except (OSError, ValueError, SystemExit):
        return False
    return any(Path(item.get("path", "")).resolve() == target for item in payload.get("files", []))


def repeats_lock_needed(db, out):
    """Whether this run may check, restore or write the repeats source."""
    target = repeats_source_of(db)
    if target is None:
        return False
    if pending_touches(db, target):
        return True
    try:
        with contextlib.closing(connect(db, readonly=True)) as con:
            meta = dict(con.execute("SELECT key,value FROM meta").fetchall())
            if "source_path:ASKS.md" not in meta:
                return False
            to_ledger = out.resolve() == Path(meta["source_path:ASKS.md"]).parent.resolve()
            return to_ledger and repeats_edited(con, meta)
    except sqlite3.Error:
        return False


def same_file(a, b):
    return a.resolve() == b.resolve() or (a.exists() and b.exists() and os.path.samefile(a, b))


def under_root(path, root):
    """True when path resolves inside root (or is root)."""
    p, r = path.resolve(), Path(root).resolve()
    return p == r or r in p.parents


def write_roots(meta, out, to_ledger, name):
    """Folders a render of this DB may write name into."""
    ledger = meta.get("ledger_folder") or (Path(meta["source_path:ASKS.md"]).parent
                                           if "source_path:ASKS.md" in meta else None)
    roots = [] if to_ledger else [out]
    if ledger is not None:
        roots.append(ledger)
    if name != REPEATS:
        return roots
    home = Path(os.path.expanduser("~"))
    if os.environ.get("CRSS_REPEATS"):
        roots.append(os.environ["CRSS_REPEATS"])
    xdg = os.environ.get("XDG_CONFIG_HOME")
    crss_home = Path(os.environ.get("CRSS_HOME") or ((Path(xdg) if xdg else home / ".config") / "crss"))
    roots.append(crss_home)
    folder = meta.get("repeats_folder") or (Path(meta[f"source_path:{REPEATS}"]).parent
                                           if f"source_path:{REPEATS}" in meta else None)
    if folder:
        roots.append(folder)
    return roots


def confined_targets(meta, out, targets, to_ledger):
    """Refuse a write to any path outside the folders this run may write into."""
    for name, target in targets.items():
        roots = write_roots(meta, out, to_ledger, name)
        if name != REPEATS and target.name != name:
            raise SystemExit(f"asks.py: {target} is not {name}; nothing written")
        if any(under_root(target, r) for r in roots):
            continue
        raise SystemExit(f"asks.py: {target} is outside the folders this run may write into; nothing written")


def unrendered(db):
    """Names whose DB rows hold edits that build would lose.

    Safe means the DB renders what the source file holds now, or what render last
    wrote there (what was built, if it never has).
    """
    with contextlib.closing(connect(db, readonly=True)) as con:
        meta = dict(con.execute("SELECT key,value FROM meta").fetchall())
        lost = []
        for name in FILES:
            if f"source_sha256:{name}" not in meta:
                continue
            try:
                if name == "ASKS.md" and status_edits(con, meta):
                    lost.append(name)
                    continue
                now = hashlib.sha256(file_text(con, name).encode("utf-8")).hexdigest()
            except (Exception, SystemExit):  # an edit render refuses is still an edit
                lost.append(name)
                continue
            base = meta.get(f"rendered_sha256:{name}", meta[f"source_sha256:{name}"])
            if now not in (base, file_sha(Path(meta[f"source_path:{name}"]))):
                lost.append(name)
    return lost


def cmd_build(args):
    src = Path(args.ledger)
    given = Path(args.db)
    if given.is_symlink():
        raise SystemExit(f"build: --db {args.db} is a symlink; refused")
    for name in FILES:
        if same_file(given, src / name):
            raise SystemExit(f"build: --db is the source {name}; refused")
    db = given.resolve()
    if pending_path(db).exists():
        if not args.force:
            raise SystemExit(f"build: an earlier render of {args.db} was cut off; run render to put its files right, "
                             "or pass --force to take them as they are")
        if db.is_file():
            clear_journal(db)
    for suffix in ("-wal", "-journal"):  # SQLite would replay it into the new DB
        if os.path.lexists(f"{db}{suffix}"):
            raise SystemExit(f"build: {db}{suffix} exists; close the editor holding the DB, then run build again "
                             "(with no editor open, opening the DB once in sqlite3 and closing it clears a leftover)")
    if os.path.lexists(db):
        ver = db_version(db)
        if ver is None:
            raise SystemExit(f"build: {args.db} exists and is not an asks DB made by this tool; refused")
        if ver != SCHEMA_VERSION:
            print(f"build: rebuilding {args.db} (schema {ver or 'missing'} -> {SCHEMA_VERSION})", file=sys.stderr)
        lost = [] if args.force else unrendered(db)
        if lost:
            raise SystemExit(f"build: {args.db} holds unrendered edits to {', '.join(lost)}; "
                             "render them first, or pass --force to discard them")
    db.parent.mkdir(parents=True, exist_ok=True)
    fd, tmp = tempfile.mkstemp(dir=db.parent, prefix=".asksdb-")
    os.close(fd)
    try:
        with contextlib.closing(connect(tmp)) as con:
            con.executescript(SCHEMA)
            n_asks = import_asks(con, src / "ASKS.md")
            n_todo = 0
            if (src / "OPERATOR_TODO.md").is_file():
                n_todo = import_todo(con, src / "OPERATOR_TODO.md")
            n_repeats = 0
            rp = repeats_source(src, getattr(args, "repeats", None))
            if rp is not None:
                n_repeats = import_repeats(con, rp)
            if rp is None:
                print("repeats: none found")
            else:
                print(f"repeats: {rp}")
            con.execute("INSERT INTO meta VALUES ('tool',?)", (TOOL,))
            con.execute("INSERT INTO meta VALUES ('schema_version',?)", (SCHEMA_VERSION,))
            con.execute("INSERT INTO meta VALUES ('ledger_folder',?)", (str(Path(args.ledger).resolve()),))
            if rp is not None:
                con.execute("INSERT INTO meta VALUES ('repeats_folder',?)", (str(rp.resolve().parent),))
            con.commit()
            counts = dict(con.execute("SELECT status, count(*) FROM asks GROUP BY status").fetchall())
            n_legacy = con.execute("SELECT count(*) FROM legacy").fetchone()[0]
        clear_pending(db)  # it describes a render of the DB being replaced
        os.replace(tmp, db)
    finally:
        Path(tmp).unlink(missing_ok=True)
    print(f"db {db}: asks {n_asks} {counts} legacy {n_legacy} todo {n_todo} repeats {n_repeats}")
    return 0


def esc_cell(c):
    return c.replace("|", "\\|")


def format_row(cells):
    return "| " + " | ".join(esc_cell(c) for c in cells) + " |"


def multiline(text):
    """True when str.splitlines() would break text: \\n, \\r, U+2028 and the rest."""
    return len(f"{text}x".splitlines()) > 1


def row_line(r):
    """One ASKS.md row; an edit that cannot be written faithfully is refused."""
    where = f"render: ASKS.md line {r['line']}"
    cells, orig = json.loads(r["cells"]), LED.split_row(r["raw"])
    for i, col in enumerate(COLUMNS):
        have = r[col] or ""
        if have != (orig[i] if i < len(orig) else "") and have != (cells[i] if i < len(cells) else ""):
            raise SystemExit(f"{where}: column {col} was edited but cells was not; put the same value in cells")
        if i < len(cells) and cells[i] != (orig[i] if i < len(orig) else "") and cells[i] != have:
            raise SystemExit(f"{where}: cells changed but column {col} was not; set both")
    if cells == orig:
        return r["raw"]
    if any(multiline(c) for c in cells if c not in orig):
        raise SystemExit(f"{where}: newline in a cell")
    line = format_row(cells)
    if not ROW_ID.match(line) or LED.split_row(line) != cells:
        raise SystemExit(f"{where}: edited cells would not read back the same")
    return line


def todo_line(r):
    m = BOX.match(r["raw"])
    if m and int(m[1].lower() == "x") == r["checked"] and m[2] == r["body"]:
        return r["raw"]
    if multiline(r["body"]):
        raise SystemExit(f"render: OPERATOR_TODO.md line {r['line']}: newline in body")
    return f"- [{'x' if r['checked'] else ' '}] {r['body']}"


def repeats_line(r):
    """One operator-repeats.md row; untouched rows render back byte-for-byte."""
    where = f"render: {REPEATS} line {r['line']}"
    cells, orig = json.loads(r["cells"]), LED.split_row(r["raw"])
    for i, col in enumerate(REPEATS_COLUMNS):
        have = r[col] or ""
        was = orig[i] if i < len(orig) else ""
        cell = cells[i] if i < len(cells) else ""
        if have != was and cell == was:
            raise SystemExit(f"{where}: column {col} was edited but cells was not; put the same value in cells")
        if have != was and cell != was and cell != have:
            raise SystemExit(f"{where}: column {col} and cells disagree; put the same value in both")
    if cells == orig:
        return r["raw"]
    if any(multiline(c) for c in cells if c not in orig):
        raise SystemExit(f"{where}: newline in a cell")
    line = format_row(cells)
    if not ROW_ID.match(line) or LED.split_row(line) != cells:
        raise SystemExit(f"{where}: edited cells would not read back the same")
    return line


def file_text(con, name):
    items = {}
    if name == "ASKS.md":
        for r in con.execute("SELECT * FROM asks"):
            items[r["line"]] = (row_line(r), r["eol"])
    elif name == "OPERATOR_TODO.md":
        for r in con.execute("SELECT * FROM todo"):
            items[r["line"]] = (todo_line(r), r["eol"])
    elif name == REPEATS:
        for r in con.execute("SELECT * FROM repeats"):
            items[r["line"]] = (repeats_line(r), r["eol"])
    else:
        raise SystemExit(f"render: {name}: no rows table for this file")
    for r in con.execute("SELECT line,text,eol FROM legacy WHERE source=?", (name,)):
        items[r["line"]] = (r["text"], r["eol"])
    last = max(items, default=0)
    missing = [n for n in range(1, last + 1) if n not in items]
    if missing:
        raise SystemExit(f"render: {name}: no row for lines {missing[:5]}")
    return "".join("".join(items[n]) for n in range(1, last + 1))


def lock_holder(path):
    """Who holds the flock on path, from /proc/locks; '' when it cannot be read."""
    try:
        st = os.stat(path)
        lines = Path("/proc/locks").read_text().splitlines()
    except OSError:
        return ""
    want = f"{os.major(st.st_dev):02x}:{os.minor(st.st_dev):02x}:{st.st_ino}"
    for line in lines:
        parts = line.split()
        if len(parts) < 6 or parts[5] != want:
            continue
        pid = parts[4]
        try:
            comm = Path(f"/proc/{pid}/comm").read_text().strip()
        except OSError:
            comm = ""
        return f"pid {pid}{f' ({comm})' if comm else ''}"
    return ""


@contextlib.contextmanager
def flock_wait(path, label):
    """A shared-flock wait with a deadline, so a stale holder cannot hang asks for 20 minutes."""
    try:
        timeout = float(os.environ.get("ASKS_LOCK_TIMEOUT") or 30)
    except ValueError:
        timeout = 30
    try:
        fh = open(path, "a")
    except OSError as exc:
        raise SystemExit(f"asks.py: {label} lock {path} cannot be opened: {exc}; nothing written") from exc
    try:
        deadline = time.monotonic() + timeout
        while True:
            try:
                fcntl.flock(fh.fileno(), fcntl.LOCK_EX | fcntl.LOCK_NB)
                break
            except OSError:
                if time.monotonic() >= deadline:
                    holder = lock_holder(path)
                    raise SystemExit(f"asks.py: {label} lock {path} busy for {timeout:g}s"
                                     f"{f', held by {holder}' if holder else ''}; nothing written")
                time.sleep(0.1)
        yield
    finally:
        with contextlib.suppress(OSError):
            fcntl.flock(fh.fileno(), fcntl.LOCK_UN)
        fh.close()


@contextlib.contextmanager
def ledger_lock(path):
    with flock_wait(path.with_name(path.name + ".lock"), "ledger"):
        yield


@contextlib.contextmanager
def todo_lock():
    """asks-loop's todo_lock: same path, taken after (never around) the ledger lock."""
    path = Path(os.environ.get("ASKS_TODO_LOCK") or os.path.expanduser("~/.local/state/tgvnc/todo/lock"))
    path.parent.mkdir(parents=True, exist_ok=True)
    with flock_wait(path, "todo"):
        yield


@contextlib.contextmanager
def rsi_lock():
    """The flock other writers of operator-repeats.md hold (agent-memory scripts/self-improve/ledger.sh).

    They lock ${RSI_LEDGER_LOCK:-~/.local/state/self-improve/ledger.lock}, not the file, with
    flock -w ${RSI_LEDGER_LOCK_TIMEOUT:-30}; a busy lock is refused, nothing written.
    """
    path = Path(os.environ.get("RSI_LEDGER_LOCK") or os.path.expanduser("~/.local/state/self-improve/ledger.lock"))
    path.parent.mkdir(parents=True, exist_ok=True)
    try:
        timeout = float(os.environ.get("RSI_LEDGER_LOCK_TIMEOUT") or 30)
    except ValueError:
        timeout = 30
    try:
        fh = open(path, "a")
    except OSError as e:
        raise SystemExit(f"asks.py: repeats lock {path} cannot be opened: {e}; nothing written") from e
    try:
        deadline = time.monotonic() + timeout
        while True:
            try:
                fcntl.flock(fh.fileno(), fcntl.LOCK_EX | fcntl.LOCK_NB)
                break
            except OSError:
                if time.monotonic() >= deadline:
                    raise SystemExit(f"asks.py: repeats lock {path} busy for {timeout:g}s; nothing written")
                time.sleep(0.1)
        yield
    finally:
        with contextlib.suppress(OSError):
            fcntl.flock(fh.fileno(), fcntl.LOCK_UN)
        fh.close()


RENAME_NOREPLACE, RENAME_EXCHANGE = 1, 2
AT_FDCWD = -100


def rename(src, dst, flags):
    call = ctypes.CDLL(None, use_errno=True).renameat2
    if call(AT_FDCWD, os.fsencode(src), AT_FDCWD, os.fsencode(dst), flags):
        code = ctypes.get_errno()
        raise OSError(code, os.strerror(code), str(dst))


def merge_bytes(base, ours, editor):
    """Apply disjoint edits against the same snapshot. Refuse ambiguous overlap."""
    if editor == base or editor == ours:
        return ours
    if ours == base:
        return editor

    def edits(a, b):
        return [(i, j, b[k:l]) for op, i, j, k, l in
                difflib.SequenceMatcher(None, a, b, autojunk=False).get_opcodes() if op != "equal"]

    def combine(a, b, c, rows=True):
        changes = edits(a, b)
        for i, j, value in edits(a, c):
            for idx, (start, end, other) in enumerate(changes):
                if (i, j) == (start, end):
                    if value != other:
                        if rows and j == i + 1 and len(value) == len(other) == 1:
                            cells = [re.split(rb"(?<!\\)\|", line) for line in (a[i], other[0], value[0])]
                            changes[idx] = (i, j, [b"|".join(combine(*cells, rows=False))])
                        else:
                            raise ValueError("conflicting edits")
                    break
                if i < end and start < j:
                    raise ValueError("conflicting edits")
            else:
                changes.append((i, j, value))
        result = a[:]
        for i, j, value in sorted(changes, reverse=True):
            result = result[:i] + value + result[j:]
        return result

    return b"".join(combine(*(x.splitlines(True) for x in (base, ours, editor))))


def swap(target, expected, data, undo=False):
    """Each exchange captures the actual previous bytes, including racing writes."""
    backups = []
    cleanup = True
    conflict = False
    try:
        while True:
            fd, name = tempfile.mkstemp(dir=target.parent, prefix=f".{target.name}.")
            tmp = Path(name)
            try:
                with os.fdopen(fd, "wb") as fh:
                    fh.write(data)
                    fh.flush()
                    if expected is not None:
                        os.fchmod(fh.fileno(), target.lstat().st_mode & 0o777)
                    else:
                        mask = os.umask(0)
                        os.umask(mask)
                        os.fchmod(fh.fileno(), 0o666 & ~mask)
                    os.fsync(fh.fileno())
                rename(tmp, target, RENAME_NOREPLACE if expected is None else RENAME_EXCHANGE)
            except (FileNotFoundError, FileExistsError) as exc:
                tmp.unlink(missing_ok=True)
                raise SystemExit(f"render: {target} changed while it was being written") from exc
            except BaseException:
                tmp.unlink(missing_ok=True)
                raise
            if expected is None:
                return data
            backups.append(tmp)
            if tmp.is_symlink():
                rename(tmp, target, RENAME_EXCHANGE)
                raise SystemExit(f"render: {target} is a symlink; refused")
            actual = tmp.read_bytes()
            if hashlib.sha256(actual).digest() == hashlib.sha256(expected).digest():
                if conflict and not undo:
                    raise SystemExit(f"render: {target} changed while it was being written")
                return data
            try:
                merged = merge_bytes(expected, data, actual)
            except ValueError:
                conflict = True
                merged = actual
            expected, data = data, merged
    except BaseException:
        cleanup = False
        if backups:
            print(f"render: displaced copies retained: {backups}", file=sys.stderr)
        raise
    finally:
        if cleanup:
            for backup in backups:
                backup.unlink(missing_ok=True)


def restore_file(target, old, published):
    if old is not None:
        swap(target, published, old, undo=True)
        return
    # Capture a newly created file before deciding whether it is ours to remove.
    saved = target.with_name(f".{target.name}.{uuid.uuid4().hex}")
    rename(target, saved, RENAME_NOREPLACE)
    if saved.is_symlink() or saved.read_bytes() != published:
        rename(saved, target, RENAME_NOREPLACE)
    else:
        saved.unlink()


def rollback(entries):
    restored = True
    while entries:
        try:
            restore_file(*entries.pop())
        except BaseException:
            restored = False
    return restored


@contextlib.contextmanager
def render_locks(db, out):
    """Stable sibling locks, then the todo lock, for a render of db into out."""
    try:
        with contextlib.closing(connect(db, readonly=True)) as con:
            meta = dict(con.execute("SELECT key,value FROM meta").fetchall())
            reps_edited = repeats_edited(con, meta)
    except sqlite3.Error as e:
        raise SystemExit(f"asks.py: database {db} is locked or read-only: {e}; nothing written")
    to_ledger = (("source_path:ASKS.md" in meta
                  and out.resolve() == Path(meta["source_path:ASKS.md"]).parent.resolve()))
    ledgers = {Path(meta["source_path:ASKS.md"]), (out / "ASKS.md").resolve()}
    if f"source_sha256:{REPEATS}" in meta and not (to_ledger and not reps_edited):
        ledgers |= {Path(meta[f"source_path:{REPEATS}"]), (out / REPEATS).resolve()}
    out.mkdir(parents=True, exist_ok=True)
    with contextlib.ExitStack() as locks:
        for p in sorted({p.resolve() for p in ledgers}):
            locks.enter_context(ledger_lock(p))
        if "source_sha256:OPERATOR_TODO.md" in meta:
            locks.enter_context(todo_lock())
        yield


def next_id(con):
    ids = [r[0] for r in con.execute("SELECT id FROM asks")]
    return str(max((int(m[0]) for i in ids if (m := re.match(r"\d+", i))), default=0) + 1)


def last_line(con, name):
    row = con.execute(
        "SELECT max(l) FROM (SELECT max(line) l FROM asks UNION ALL "
        "SELECT max(line) FROM legacy WHERE source=?)", (name,)).fetchone()
    return row[0] or 0


def appended_suffix(base_text, src_bytes):
    """The text appended after base_text, or None when src_bytes is not an exact append."""
    base = base_text.encode("utf-8")
    if not src_bytes.startswith(base) or len(src_bytes) == len(base):
        return None
    suffix_bytes = src_bytes[len(base):]
    try:
        suffix = suffix_bytes.decode("utf-8")
    except UnicodeDecodeError:
        return None
    if not base_text.endswith(("\n", "\r")) and not suffix.startswith(("\n", "\r")):
        return None
    return suffix


def import_appended(con, name, base_text, suffix):
    """Import appended ASKS.md lines into con; returns the number of ask rows added."""
    entries = split_lines(suffix)
    last = last_line(con, name)
    if last and entries and not base_text.endswith(("\n", "\r")) and entries[0][0] == "" and entries[0][1]:
        eol = entries.pop(0)[1]
        if last and con.execute("SELECT 1 FROM asks WHERE line=?", (last,)).fetchone():
            con.execute("UPDATE asks SET eol=? WHERE line=?", (eol, last))
        elif last:
            con.execute("UPDATE legacy SET eol=? WHERE source=? AND line=?", (eol, name, last))
    nid = int(next_id(con))
    count = 0
    for line, eol in entries:
        if line == "" and not eol:
            continue
        nxt = last + 1
        if not line.strip():
            con.execute("INSERT INTO legacy (source,line,kind,text,eol) VALUES (?,?,?,?,?)",
                        (name, nxt, "blank", line, eol))
            last = nxt
            continue
        if line.strip().startswith("|"):
            cells = LED.split_row(line)
            if all(re.fullmatch(r":?-+:?", x.replace(" ", "")) for x in cells):
                con.execute("INSERT INTO legacy (source,line,kind,text,eol) VALUES (?,?,?,?,?)",
                            (name, nxt, "table", line, eol))
                last = nxt
                continue
            if not cells:
                cells = [""]
            cells[0] = str(nid)
        else:
            cells = [str(nid), today(), line.strip(), "", "", "OPEN", "", ""]
        raw = format_row(cells)
        if LED.split_row(raw) != cells:
            raise SystemExit("render: appended line in ASKS.md would not read back the same")
        cells8 = [*cells, *[""] * max(0, 8 - len(cells))]
        con.execute(
            "INSERT INTO asks (id,line,date,words,owner,owed_by,state,evidence,next_check,ncols,cells,raw,status,legacy,eol)"
            " VALUES (?,?,?,?,?,?,?,?,?,?,?,?,?,?,?)",
            (cells[0], nxt, cells8[1] or None, cells8[2] or None, cells8[3] or None, cells8[4] or None,
             cells8[5] or None, cells8[6] or None, cells8[7] or None, len(cells),
             json.dumps(cells, ensure_ascii=False), raw, "open", None, eol))
        nid += 1
        count += 1
        last = nxt
    if count:
        restatus(con)
    return count


def merge_appended(con, meta):
    """Import lines appended to ASKS.md after the last render as new ask rows.

    Only an exact append to the stored rendered (or built) bytes is merged; any other
    source edit is left for publish's mismatch refusal. Returns (rows added, the source
    bytes consumed or None) so publish pins its check to those bytes, not a fresh read.
    """
    name = "ASKS.md"
    if f"source_sha256:{name}" not in meta:
        return 0, None
    source = Path(meta[f"source_path:{name}"])
    src_bytes = read_regular(source, None)
    if src_bytes is None:
        return 0, None
    base_text = meta.get(f"rendered_text:{name}", meta.get(f"source_text:{name}"))
    if base_text is None:
        return 0, None
    suffix = appended_suffix(base_text, src_bytes)
    if suffix is None:
        return 0, None
    count = import_appended(con, name, base_text, suffix)
    return count, src_bytes


def pending_path(db):
    return Path(str(Path(db).resolve()) + "-render-pending.json")


def write_whole(path, data):
    """Write a recovery file so that a kill leaves it whole or absent."""
    if path.is_symlink():
        raise SystemExit(f"asks.py: {path} is a symlink; refused")
    fd, tmpname = tempfile.mkstemp(dir=path.parent, prefix=f".{path.name}.{os.getpid()}.")
    tmp = Path(tmpname)
    try:
        with os.fdopen(fd, "wb") as fh:
            fh.write(data)
            fh.flush()
            os.fsync(fh.fileno())
        os.replace(tmp, path)
    finally:
        tmp.unlink(missing_ok=True)


def write_pending(db, token, files):
    write_whole(pending_path(db), json.dumps({"token": token, "files": files, "atomic": True}, ensure_ascii=False).encode("utf-8"))


def clear_journal(db):
    """Clear the journal a killed render can leave: SQLite drops it at the next real write."""
    try:
        with contextlib.closing(connect(db)) as con:
            con.isolation_level = None
            con.execute("BEGIN IMMEDIATE")
            con.execute("UPDATE meta SET value=value || ' '")  # value=value would write nothing
            con.execute("ROLLBACK")
    except sqlite3.Error as e:
        raise SystemExit(f"asks.py: database {db} cannot be written: {e}; close what holds it or "
                         "make it writable, then run this again") from e


def clear_pending(db):
    path = pending_path(db)
    for name in FILES:
        before_path(path, Path(name)).unlink(missing_ok=True)
    path.unlink(missing_ok=True)


def before_path(pending, target):
    return pending.with_name(f"{pending.name}.{target.name}.before")


def interrupted_state(old, new, current):
    """What a file holds after a render that wrote new over old was killed: same (old, perhaps with
    text added after it), restore (new, or a write cut short), unknown (anything else)."""
    if current == old:
        return "same"
    if current is None:
        return "unknown"
    # A kill cuts short the render's write of new, or an earlier recovery's write of old.
    if any(b is not None and b.startswith(current) for b in (new, old)):
        return "restore"
    if old is not None and current.startswith(old):
        # When new goes on from old the same way, the tail may be the render's, not an appended row.
        n = len(old)
        if new is None or not (new.startswith(old) and new[n:n + 1] == current[n:n + 1]):
            return "same"
    return "unknown"


def recover_pending(db, out):
    """Roll back a render killed between writing files and committing.

    A file that holds the render's bytes, whole or cut short, gets its old bytes back, and what it
    held is kept in <db>-undone-*: a row someone added can look the same as the render's own. A file
    that holds its old bytes, perhaps with text after them, is left alone. If any file holds
    anything else, nothing is merged or written: the run stops and names a copy of the old bytes.
    """
    path = pending_path(db)
    try:
        raw = read_regular(path, None)
        if raw is None: return
        payload = json.loads(raw.decode("utf-8"))
    except (OSError, ValueError, UnicodeDecodeError) as e:
        raise SystemExit(f"asks.py: an earlier render was cut off and its record {path} cannot be read ({e}). "
                         "Check the two files, then keep them as they are with build --force; nothing written") from e
    with contextlib.closing(connect(db, readonly=True)) as con:
        row = con.execute("SELECT value FROM meta WHERE key='render_token'").fetchone()
        committed = row is not None and row[0] == payload.get("token")
        meta = dict(con.execute("SELECT key,value FROM meta").fetchall())
    if committed:
        path.unlink(missing_ok=True)
        return
    to_ledger = ("source_path:ASKS.md" in meta
                 and out.resolve() == Path(meta["source_path:ASKS.md"]).parent.resolve())
    expected = {name: (Path(meta[f"source_path:{name}"])
                       if to_ledger and f"source_path:{name}" in meta else out / name)
                for name in FILES}
    restore, unknown = [], []
    for item in reversed(payload.get("files", [])):
        target = Path(item["path"])
        old = base64.b64decode(item["old"]) if item.get("old") is not None else None
        new = base64.b64decode(item["new"]) if item.get("new") is not None else None
        name = next((n for n, p in expected.items() if target.resolve() == p.resolve()), None)
        if name is None:
            if target.name not in FILES:
                raise SystemExit(f"asks.py: {target} is not a source file; refused")
            raise SystemExit(f"asks.py: {target} is outside the folders this run may write into; nothing written")
        if target.is_symlink():
            raise SystemExit(f"asks.py: {target} is a symlink; refused")
        current = read_regular(target, None)
        what = interrupted_state(old, new, current)
        # Only legacy in-place journals can describe torn writes. A shorter
        # prefix after atomic publication is an editor deletion.
        if payload.get("atomic") and what == "restore" and current != new:
            what = "unknown"
        if what == "restore":
            restore.append((target, old, current))
        elif what == "unknown":
            unknown.append((target, old, name))
    if unknown:  # change nothing, and stay stopped until the file is put right
        for target, old, name in unknown:
            write_whole(before_path(path, Path(name)), old or b"")
        raise SystemExit("asks.py: an earlier render was cut off and "
                         + "; ".join(f"{t} was changed after it: its bytes from before are in "
                                     f"{before_path(path, Path(name))}" for t, _, name in unknown)
                         + ". Copy that file back, run this again, then add any newer rows at the end; or keep the "
                         "files as they are with build --force; nothing written")
    for target, old, current in restore:
        undone = path.with_name(f"{Path(db).resolve().name}-undone-{str(payload.get('token'))[:8]}.{target.name}")
        if current:
            if not undone.exists():  # a second recovery must not replace the first copy
                write_whole(undone, current)
            print(f"asks.py: undid an unfinished render of {target}; what it held is in {undone}", file=sys.stderr)
        restore_file(target, old, current)
    clear_journal(db)
    clear_pending(db)


def db_path_from_con(con):
    row = con.execute("PRAGMA database_list").fetchone()
    return Path(row[2]).resolve() if row and row[2] else None


def remember_render(con, name, data):
    digest = hashlib.sha256(data).hexdigest()
    key = f"rendered_sha256:{name}"
    previous = con.execute("SELECT value FROM meta WHERE key=?", (key,)).fetchone()
    if previous and previous[0] != digest:
        con.execute("INSERT OR IGNORE INTO meta VALUES (?,?)",
                    (f"prior_render:{name}:{previous[0]}", "1"))
    con.execute("INSERT OR REPLACE INTO meta VALUES (?,?)", (key, digest))
    con.execute("INSERT OR REPLACE INTO meta VALUES (?,?)",
                (f"rendered_text:{name}", data.decode("utf-8")))


def publish(con, out, replaced, allow_append=False):
    """Write what con holds into out; call under render_locks.

    Each replaced file is noted in replaced as (target, old bytes, published bytes) so an edit can undo it.
    """
    meta = dict(con.execute("SELECT key,value FROM meta").fetchall())
    names = [n for n in FILES if f"source_sha256:{n}" in meta]
    ledger_folder = Path(meta["source_path:ASKS.md"]).parent.resolve() if "source_path:ASKS.md" in meta else None
    to_ledger = ledger_folder is not None and out.resolve() == ledger_folder
    if REPEATS in names and to_ledger and not repeats_edited(con, meta):
        names.remove(REPEATS)  # unchanged repeats: no check, journal entry, write or lock
    raw = {n: (Path(meta[f"source_path:{n}"]) if to_ledger and f"source_path:{n}" in meta else out / n)
           for n in names}
    for n in names:
        if raw[n].is_symlink():  # resolve() below would write through it
            raise SystemExit(f"render: {raw[n]} is a symlink; nothing written")
    targets = {n: raw[n].resolve() for n in names}
    confined_targets(meta, out, targets, to_ledger)
    merged, consumed = (0, None)
    if allow_append and "ASKS.md" in names:
        apply_status_edits(con, meta)
        merged, consumed = merge_appended(con, meta)
    if merged:
        print(f"render: merged {merged} appended line(s) from ASKS.md")
    data = {n: file_text(con, n).encode("utf-8") for n in names}  # encode all before any write
    olds = []
    for n in names:
        # What this DB renders (a half-finished render) or last wrote is ours to overwrite.
        built = meta[f"source_sha256:{n}"]  # never None: a missing file (file_sha None) must not match
        # Once rendered, the built bytes on the source mean someone reverted an edit: not ours.
        ok = (meta.get(f"rendered_sha256:{n}", built), hashlib.sha256(data[n]).hexdigest())
        source = Path(meta[f"source_path:{n}"])
        original = read_regular(source, None)
        if consumed is not None and n == "ASKS.md":
            approved = original == consumed
        else:
            approved = original is not None and hashlib.sha256(original).hexdigest() in ok
        if not approved:
            raise SystemExit(f"render: source {n} changed since build; nothing written. "
                             "Building again takes the file as it is and would lose this DB's edits that are not in it")
        target = targets[n]
        if target != source.resolve():
            original = read_regular(target, None)
            if original is not None and hashlib.sha256(original).hexdigest() not in (*ok, built):
                raise SystemExit(f"render: {target} differs from what was built; nothing written")
        olds.append((n, target, original))
    out.mkdir(parents=True, exist_ok=True)
    db = db_path_from_con(con)
    token = uuid.uuid4().hex
    con.execute("INSERT OR REPLACE INTO meta VALUES ('render_token',?)", (token,))
    # Note what reached the source files, so a later build knows those edits are out.
    for n in names:
        if targets[n] == Path(meta[f"source_path:{n}"]).resolve():
            remember_render(con, n, data[n])
        elif consumed is not None and n == "ASKS.md":
            remember_render(con, n, consumed)
    if db is not None:
        write_pending(db, token, [
            {"path": str(target),
             "old": base64.b64encode(old).decode("ascii") if old is not None else None,
             "new": base64.b64encode(data[n]).decode("ascii")}
            for n, target, old in olds])
    results = {}
    try:
        for n, target, old in olds:
            published = swap(target, old, data[n])
            results[target] = published
            replaced.append((target, old, data[n]))
            if published != data[n]:
                print(f"render: merged concurrent edits to {target}; rebuild to import them", file=sys.stderr)
        for target, published in results.items():
            if target.read_bytes() != published:
                raise SystemExit(f"render: {target} changed while it was being written")
    except BaseException as exc:
        exc.asks_write_restored = rollback(replaced)
        raise
    return names


def check_writable(db, out):
    """Before any lock or write: every target this run may write must be inside the folders it owns."""
    try:
        with contextlib.closing(connect(db, readonly=True)) as con:
            meta = dict(con.execute("SELECT key,value FROM meta").fetchall())
    except sqlite3.Error:
        return
    if "source_path:ASKS.md" not in meta:
        return
    ledger_folder = Path(meta["source_path:ASKS.md"]).parent.resolve()
    to_ledger = out.resolve() == ledger_folder
    targets = {}
    for name in FILES:
        if f"source_sha256:{name}" not in meta:
            continue
        raw = Path(meta[f"source_path:{name}"]) if to_ledger and f"source_path:{name}" in meta else out / name
        if raw.is_symlink():  # publish refuses it with its own message
            continue
        targets[name] = raw.resolve()
    confined_targets(meta, out, targets, to_ledger)


def require_db(path, cmd):
    ver = db_version(path)
    if ver == SCHEMA_VERSION:
        return
    if ver is None:
        raise SystemExit(f"{cmd}: {path} has no completed build by this version; run build")
    raise SystemExit(f"{cmd}: {path} was built by an older asks.py (schema {ver or 'missing'}, this tool "
                     f"needs {SCHEMA_VERSION}); rebuild it first: run build")


def cmd_render(args):
    if Path(args.db).is_symlink():
        raise SystemExit(f"render: --db {args.db} is a symlink; refused")
    require_db(args.db, "render")
    out = Path(args.out)
    check_writable(args.db, out)
    with render_locks(args.db, out):
        with rsi_lock() if repeats_lock_needed(args.db, out) else contextlib.nullcontext():
            recover_pending(args.db, out)
            con = connect(args.db)
            replaced = []
            con.isolation_level = None
            try:
                con.execute("BEGIN IMMEDIATE")
                # Force SQLite's read-only check before any source or target file is touched.
                con.execute("UPDATE meta SET value=value WHERE key='schema_version'")
                names = publish(con, out, replaced, allow_append=True)
                con.execute("COMMIT")
            except BaseException as exc:
                restored = rollback(replaced)
                with contextlib.suppress(sqlite3.Error):
                    con.execute("ROLLBACK")
                if restored and getattr(exc, "asks_write_restored", True):
                    clear_pending(args.db)
                if isinstance(exc, sqlite3.Error):
                    raise SystemExit(f"render: database {args.db} is locked or read-only: {exc}; nothing written")
                raise
            finally:
                con.close()
            clear_pending(args.db)
    print(f"render {out}: {' '.join(names)}")
    return 0


SKIP = object()


def reimport_text(con, name, text, meta):
    """Replace one file's rows in con with text, keeping its source metadata."""
    keep = {k: meta.get(k) for k in
            (f"source_path:{name}", f"source_sha256:{name}", f"source_text:{name}")}
    if name == "ASKS.md":
        con.execute("DELETE FROM asks")
    elif name == "OPERATOR_TODO.md":
        con.execute("DELETE FROM todo")
    elif name == REPEATS:
        con.execute("DELETE FROM repeats")
    con.execute("DELETE FROM legacy WHERE source=?", (name,))
    for key in keep:
        con.execute("DELETE FROM meta WHERE key=?", (key,))
    with tempfile.TemporaryDirectory(prefix="asksdb-") as d:
        path = Path(d) / name
        path.write_bytes(text.encode("utf-8"))
        if name == "ASKS.md":
            import_asks(con, path)
        elif name == "OPERATOR_TODO.md":
            import_todo(con, path)
        else:
            import_repeats(con, path)
    for key, value in keep.items():
        if value is None:
            con.execute("DELETE FROM meta WHERE key=?", (key,))
        else:
            con.execute("INSERT OR REPLACE INTO meta VALUES (?,?)", (key, value))


def import_source_edits(con, name, meta):
    """Absorb direct markdown edits to one source into con.

    Merges the source against the last built/rendered text and the DB's own pending
    text, refusing a revert to the built bytes or edits that overlap. On import the
    rendered snapshot is pinned to the bytes now on disk so publish accepts them.
    Returns True when the source was imported.
    """
    if f"source_path:{name}" not in meta or f"source_sha256:{name}" not in meta:
        return False
    source = Path(meta[f"source_path:{name}"])
    if source.is_symlink():
        return False
    try:
        src = read_regular(source, None)
    except (OSError, SystemExit):
        return False
    if src is None:
        return False
    digest = hashlib.sha256(src).hexdigest()
    base_sha = meta.get(f"rendered_sha256:{name}", meta[f"source_sha256:{name}"])
    if digest == base_sha:
        return False
    if digest == meta[f"source_sha256:{name}"] or f"prior_render:{name}:{digest}" in meta:
        raise SystemExit(f"render: source {name} changed since build; nothing written. "
                         "Building again takes the file as it is and would lose this DB's edits that are not in it")
    base_text = meta.get(f"rendered_text:{name}", meta.get(f"source_text:{name}"))
    if base_text is None:
        return False
    if name == "ASKS.md" and status_edits(con, meta):
        apply_status_edits(con, meta)
    ours = file_text(con, name)
    try:
        merged = merge_bytes(base_text.encode("utf-8"), ours.encode("utf-8"), src)
    except ValueError:
        raise SystemExit(f"render: source {name} changed since build with edits overlapping the "
                         "database; nothing written. Reconcile them by hand and build again")
    try:
        merged_text = merged.decode("utf-8")
    except UnicodeDecodeError:
        raise SystemExit(f"render: source {name} changed since build; it is not valid UTF-8")
    reimport_text(con, name, merged_text, meta)
    remember_render(con, name, src)
    return True


def edit_and_render(db, cmd, change):
    """change(con) and the re-render of the source files: both happen or neither does."""
    if Path(db).is_symlink():
        raise SystemExit(f"{cmd}: --db is a symlink; refused")
    require_db(db, cmd)
    with contextlib.closing(connect(db, readonly=True)) as con:
        sources = [Path(r[0]) for r in con.execute("SELECT value FROM meta WHERE key GLOB 'source_path:*'")]
    if any(p.is_symlink() for p in sources):
        raise SystemExit(f"{cmd}: a source is a symlink; nothing written")
    ask = next((p for p in sources if p.name == "ASKS.md"), None)
    todo = next((p for p in sources if p.name == "OPERATOR_TODO.md"), None)
    if ask is not None and todo is not None and ask.parent.resolve() != todo.parent.resolve():
        raise SystemExit(f"{cmd}: ASKS.md and OPERATOR_TODO.md are in different folders; nothing written")
    out = ask.parent if ask is not None else sources[0].parent
    check_writable(db, out)
    with render_locks(db, out):
        with rsi_lock() if repeats_lock_needed(db, out) else contextlib.nullcontext():
            recover_pending(db, out)
            with contextlib.closing(connect(db)) as con:
                con.isolation_level = None
                replaced = []
                con.execute("BEGIN IMMEDIATE")
                try:
                    meta = dict(con.execute("SELECT key,value FROM meta").fetchall())
                    imported = [name for name in FILES if import_source_edits(con, name, meta)]
                    result = change(con)
                    if result is SKIP:
                        # A direct close may be why the requested close is a no-op.
                        con.execute("COMMIT" if imported else "ROLLBACK")
                        return SKIP
                    publish(con, out, replaced)
                    con.execute("COMMIT")
                except BaseException as exc:
                    restored = rollback(replaced)
                    rolled_back = True
                    try:
                        con.execute("ROLLBACK")
                    except sqlite3.Error:
                        rolled_back = False
                    if restored and getattr(exc, "asks_write_restored", True):
                        clear_pending(db)
                    raise
            clear_pending(db)
    return result


def one_line(cmd, text):
    text = text.strip()
    try:
        text.encode("utf-8")
    except UnicodeEncodeError:
        raise SystemExit(f"{cmd}: text is not valid UTF-8")
    if not text or multiline(text):
        raise SystemExit(f"{cmd}: text must be one non-empty line")
    if "|" in text:  # asks-open splits on every pipe, escaped or not
        raise SystemExit(f"{cmd}: text must not contain a pipe")
    return text


def one_row(con, cmd, rid):
    rows = con.execute("SELECT * FROM asks WHERE id=? ORDER BY line", (rid,)).fetchall()
    if len(rows) != 1:
        lines = ", ".join(str(r["line"]) for r in rows) or "none"
        raise SystemExit(f"{cmd}: id {rid} needs exactly one row (on lines: {lines})")
    return rows[0]


def full_row(con, cmd, rid):
    """(row, cells) of a row with all 8 cells; on any other length a column may be shifted."""
    r = one_row(con, cmd, rid)
    cells = json.loads(r["cells"])
    if len(cells) != 8:
        raise SystemExit(f"{cmd}: id {rid} has {len(cells)} cells, not 8, so its columns are unsure; "
                         "nothing changed, fix the row in ASKS.md and build again")
    return r, cells


def save_cells(con, line, cells):
    """Keep the named columns in step with cells, as row_line requires."""
    con.execute(
        f"UPDATE asks SET {', '.join(f'{c}=?' for c in COLUMNS)}, cells=?, ncols=? WHERE line=?",
        (cells[0], *[c or None for c in (cells + [""] * 8)[1:8]], json.dumps(cells, ensure_ascii=False), len(cells), line))


def today():
    return f"{datetime.now(timezone.utc):%m-%d}"  # asks-open reads row dates as UTC


def cmd_note(args):
    text = one_line("note", args.text)

    def change(con):
        r, cells = full_row(con, "note", args.id)
        cells[2] = f"{cells[2]} [{today()}: {text}]".lstrip()
        save_cells(con, r["line"], cells)
        restatus(con)

    edit_and_render(args.db, "note", change)
    print(f"noted {args.id}")
    return 0


def cmd_next(args):
    when = one_line("next", args.when)

    def change(con):
        r, cells = full_row(con, "next", args.id)
        cells[7] = when
        save_cells(con, r["line"], cells)
        restatus(con)

    edit_and_render(args.db, "next", change)
    print(f"next {args.id}: {when}")
    return 0


def cmd_close(args):
    receipt = re.sub(r"(?i)^receipt:\s*", "", one_line("close", args.receipt))
    if not RECEIPT.fullmatch(f"RECEIPT: {receipt}"):
        raise SystemExit("close: not a receipt token asks-open accepts")

    def change(con):
        r, cells = full_row(con, "close", args.id)
        if r["status"] == "closed":
            print(f"close: id {args.id} is already closed; nothing changed")
            return SKIP
        if "|" in cells[5]:
            raise SystemExit(f"close: the state cell of id {args.id} contains a pipe; fix the row in ASKS.md and build again")
        if not STATE_WORD.match(cells[5]):
            raise SystemExit(f"close: the state cell of id {args.id} does not start with a state word; nothing changed")
        cells[2] = f"{cells[2]} [{today()} state before close: {cells[5]}]".lstrip()
        cells[5] = f"CLOSED RECEIPT: {receipt}"
        save_cells(con, r["line"], cells)
        restatus(con)
        if con.execute("SELECT status FROM asks WHERE line=?", (r["line"],)).fetchone()[0] != "closed":
            raise SystemExit(f"close: asks-open would not read id {args.id} as closed; nothing changed")

    result = edit_and_render(args.db, "close", change)
    if result is not SKIP:
        print(f"closed {args.id}")
    return 0


def cmd_add(args):
    text = one_line("add", args.text)

    def change(con):
        ids = [r[0] for r in con.execute("SELECT id FROM asks")]
        new_id = str(max((int(m[0]) for i in ids if (m := re.match(r"\d+", i))), default=0) + 1)
        prev = con.execute("SELECT line,eol FROM asks ORDER BY line DESC LIMIT 1").fetchone()
        if prev is None:
            raise SystemExit("add: no ask row to add after; write the first row in ASKS.md")
        last, eol = prev
        if not eol:  # the last row ends the file without a newline: keep it that way
            found = con.execute("SELECT eol FROM legacy WHERE source='ASKS.md' AND eol<>'' ORDER BY line").fetchone()
            found = found or con.execute("SELECT eol FROM asks WHERE eol<>'' ORDER BY line").fetchone()
            con.execute("UPDATE asks SET eol=? WHERE line=?", (found[0] if found else "\n", last))
        # Shift in two steps: a direct line+1 would collide with the next key.
        for table, where in (("asks", "1"), ("legacy", "source='ASKS.md'")):
            con.execute(f"UPDATE {table} SET line=-line WHERE {where} AND line>?", (last,))
            con.execute(f"UPDATE {table} SET line=1-line WHERE {where} AND line<0")
        cells = [new_id, today(), text, "", "", "OPEN", "", ""]
        raw = format_row(cells)
        if LED.split_row(raw) != cells:
            raise SystemExit("add: text would not read back the same")
        con.execute("INSERT INTO asks (id,line,ncols,cells,raw,status,eol) VALUES (?,?,?,?,?,?,?)",
                    (new_id, last + 1, len(cells), "[]", raw, "open", eol))
        save_cells(con, last + 1, cells)
        restatus(con)
        return new_id

    print(edit_and_render(args.db, "add", change))
    return 0


def _try_close(ccon, line, cells):
    """Run restatus on a copy with cells as the row, then roll back; return its status."""
    ccon.execute("BEGIN")
    try:
        save_cells(ccon, line, cells)
        restatus(ccon)
        return ccon.execute("SELECT status FROM asks WHERE line=?", (line,)).fetchone()[0]
    finally:
        ccon.execute("ROLLBACK")


def cmd_tidy(args):
    """List open rows the note/close path refuses and a proposed tidy, all on a copy."""
    require_db(args.db, "tidy")
    with tempfile.TemporaryDirectory(prefix="asks-tidy-") as td, contextlib.closing(connect(args.db, readonly=True)) as con:
        copy = Path(td) / "asks.sqlite"
        with contextlib.closing(connect(copy)) as ccon:
            con.backup(ccon)  # a file copy would miss commits still in a -wal
            rows = ccon.execute("SELECT id,line,cells FROM asks WHERE status='open' ORDER BY line").fetchall()
            dup = {r[0]: r[1] for r in ccon.execute("SELECT id,count(*) FROM asks GROUP BY id HAVING count(*)>1")}
            fresh_id = int(next_id(ccon))
            refused = 0
            for r in rows:
                cells = json.loads(r["cells"])
                issue = proposal = None
                if r["id"] in dup:
                    issue = f"id appears {dup[r['id']]} times"
                    fixed = [str(fresh_id), *cells[1:]]
                    fresh_id += 1
                    proposal = "give this row a unique id: " + format_row(fixed)
                elif len(cells) != 8:
                    issue = f"{len(cells)} cells, not 8"
                    if len(cells) < 8:
                        fixed = [*cells, *[""] * (8 - len(cells))]
                        if not STATE_WORD.match(fixed[5]):
                            fixed[5] = f"OPEN: {fixed[5]}" if fixed[5].strip() else "OPEN"
                        proposal = format_row(fixed)
                    else:
                        proposal = format_row(cells[:8])
                elif "|" in cells[5]:
                    issue = "state cell contains a pipe"
                    fixed = list(cells)
                    fixed[5] = "CLOSED RECEIPT: bus:0"
                    if _try_close(ccon, r["line"], fixed) == "closed":
                        proposal = "close without the state-before-close note: " + format_row(fixed)
                    else:
                        proposal = ("asks-open still reads this row open; edit its other open status "
                                    "markers, then close: " + format_row(fixed))
                elif not STATE_WORD.match(cells[5]):
                    issue = "no state word"
                    fixed = list(cells)
                    fixed[5] = f"OPEN: {fixed[5]}" if fixed[5].strip() else "OPEN"
                    proposal = format_row(fixed)
                else:
                    closed = list(cells)
                    closed[2] = f"{closed[2]} [{today()} state before close: {closed[5]}]".lstrip()
                    closed[5] = "CLOSED RECEIPT: bus:0"
                    if _try_close(ccon, r["line"], closed) != "closed":
                        issue = "close would still read open"
                        plain = list(cells)
                        plain[5] = "CLOSED RECEIPT: bus:0"
                        if _try_close(ccon, r["line"], plain) == "closed":
                            proposal = ("close without the state-before-close note: " + format_row(plain))
                        else:
                            proposal = ("asks-open still reads this row open; edit its other open status "
                                        "markers, then close: " + format_row(plain))
                if issue:
                    refused += 1
                    print(f"line {r['line']} id {r['id']}: {issue}; tidy: {proposal}")
            print(f"{refused} open rows refused by note/close; nothing changed")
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
    if a is None or b is None:
        return "SKIP (asks-open not installed or did not run)"
    if a.returncode or b.returncode:
        return "FAIL (asks-open --json failed)"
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
    if args.work:
        return migrate(args, Path(args.work))
    with tempfile.TemporaryDirectory(prefix="asksdb-") as work:
        return migrate(args, Path(work))


def migrate(args, work):
    live = Path(args.ledger)
    src, out = work / "led", work / "out"
    for d in (src, out):
        if d.resolve() == live.resolve():
            raise SystemExit(f"migrate: --work would overwrite the ledger in {d}; refused")
        d.mkdir(parents=True, exist_ok=True)
        # A reused --work must not feed an earlier run's files into this one.
        for name in (*FILES, "ASKS_OPEN.md", "ASKS_OPEN.json", "ASKS_OPEN.sha256"):
            (d / name).unlink(missing_ok=True)
    for name in FILES:
        if (live / name).is_file():
            shutil.copy2(live / name, src / name)
    rp = repeats_source(live, getattr(args, "repeats", None))
    db = work / "asks.sqlite"
    rc = cmd_build(argparse.Namespace(ledger=src, db=db, force=args.force, repeats=rp))
    if rc:
        return rc
    rc = cmd_render(argparse.Namespace(db=db, out=out))
    if rc:
        return rc
    bad = []
    for name in FILES:
        ref = src / name if (src / name).is_file() else (rp if name == REPEATS else None)
        if ref is None:
            continue
        if not (out / name).is_file():
            bad.append(name)
            print(f"cmp {name}: DIFF")
            continue
        if ref.read_bytes() == (out / name).read_bytes():
            print(f"cmp {name}: OK")
        else:
            bad.append(name)
            print(f"cmp {name}: DIFF")
    if args.parity:
        p = parity(src, out)
        print(f"asks-open parity: {p}")
        if p.startswith("FAIL"):
            bad.append("parity")
    if args.work:
        print(f"work {work}")
    return 1 if bad else 0


def open_db(path):
    ver = db_version(path)
    if ver is None:
        raise SystemExit(f"asks.py: no asks DB at {path}; run build")
    if ver != SCHEMA_VERSION:
        raise SystemExit(f"asks.py: {path} was built by an older asks.py (schema {ver or 'missing'}, this tool "
                         f"needs {SCHEMA_VERSION}); rebuild it first: run build")
    return connect(path, readonly=True)


def cmd_open(args):
    con = open_db(args.db)
    try:
        rows = con.execute("SELECT id,line,date,owner,state FROM asks WHERE status='open' ORDER BY line LIMIT ?",
                           (args.limit or -1,)).fetchall()
        total = con.execute("SELECT count(*) FROM asks WHERE status='open'").fetchone()[0]
    finally:
        con.close()
    for r in rows:
        print(f"{r['id']:<6} line {r['line']:<4} {r['date'] or '':<10} {r['owner'] or '':<22} {r['state'] or ''}")
    count = total if len(rows) == total else f"showing {len(rows)} of {total}"
    print(f"{count} open (legacy-import is not open)")
    return 0


def cmd_counts(args):
    con = open_db(args.db)
    try:
        for status, n in con.execute("SELECT status, count(*) FROM asks GROUP BY status ORDER BY status"):
            print(f"asks {status}: {n}")
        for kind, n in con.execute("SELECT kind, count(*) FROM legacy GROUP BY kind ORDER BY kind"):
            print(f"legacy {kind}: {n}")
        print(f"todo: {con.execute('SELECT count(*) FROM todo').fetchone()[0]}")
        if con.execute("SELECT count(*) FROM sqlite_master WHERE type='table' AND name='repeats'").fetchone()[0]:
            print(f"repeats: {con.execute('SELECT count(*) FROM repeats').fetchone()[0]}")
    finally:
        con.close()
    return 0


def main(argv=None):
    p = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    sub = p.add_subparsers(dest="cmd", required=True)
    b = sub.add_parser("build", help="import ASKS.md, OPERATOR_TODO.md and operator-repeats.md into SQLite")
    b.add_argument("--ledger", required=True)
    b.add_argument("--db", required=True)
    b.add_argument("--repeats", help="operator-repeats.md to import; default beside ASKS.md, then CRSS_REPEATS/CRSS_HOME/~agent-memory")
    b.add_argument("--force", action="store_true", help="discard unrendered edits in the old DB")
    b.set_defaults(fn=cmd_build)
    r = sub.add_parser("render", help="write ASKS.md, OPERATOR_TODO.md and operator-repeats.md from SQLite")
    r.add_argument("--db", required=True)
    r.add_argument("--out", required=True)
    r.set_defaults(fn=cmd_render)
    m = sub.add_parser("migrate", help="copy the ledger, build, render and compare")
    m.add_argument("--ledger", default=os.environ.get("LAUNCHER_LEDGER") or os.path.expanduser("~/.sessions/launcher-ledger"))
    m.add_argument("--work")
    m.add_argument("--repeats", help="operator-repeats.md to import; default beside ASKS.md, then CRSS_REPEATS/CRSS_HOME/~agent-memory")
    m.add_argument("--force", action="store_true", help="discard unrendered edits in a reused --work DB")
    m.add_argument("--parity", action="store_true", help="also compare asks-open output")
    m.set_defaults(fn=cmd_migrate)
    o = sub.add_parser("open", help="open rows from the database")
    o.add_argument("--db", required=True)
    o.add_argument("--limit", type=int, default=15)
    o.set_defaults(fn=cmd_open)
    c = sub.add_parser("counts", help="row counts")
    c.add_argument("--db", required=True)
    c.set_defaults(fn=cmd_counts)
    t = sub.add_parser("tidy", help="list refused open rows and proposed tidies (read-only)")
    t.add_argument("--db", required=True)
    t.set_defaults(fn=cmd_tidy)
    for name, fn, helptext, operands in (
            ("note", cmd_note, "add a dated note to a row", ("id", "text")),
            ("next", cmd_next, "set a row's next-check cell", ("id", "when")),
            ("close", cmd_close, "close a row, with an optional receipt", ("id",)),
            ("add", cmd_add, "add a row and print its id", ("text",))):
        e = sub.add_parser(name, help=helptext)
        for operand in operands:
            e.add_argument(operand)
        e.add_argument("--db", required=True)
        if name == "close":
            e.add_argument("--receipt", required=True)
        e.set_defaults(fn=fn)
    a = p.parse_args(argv)
    return a.fn(a)


if __name__ == "__main__":
    sys.exit(main())
