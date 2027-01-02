#!/usr/bin/env python3
"""crss ledger and file queries: print the few rows a session needs, not a whole file.

Subcommands (all stdlib, read each ledger once):
  tasks   --open [--owner X] [--limit N]   open rows from launcher-ledger/TASKS.md
  asks    --open [--owner X] [--id N|6xx] [--limit N]  open asks from launcher-ledger/ASKS_OPEN.json
  asks    --overdue [--owner X] [--id N|6xx] [--limit N]  open asks past their next check, oldest first
  asks    --id N --all [--owner X]         every row with that id, open or closed
  fleet   --mine [--owner X] [--limit N]   open fleet tasks owned by this session
  repeats --desk P [--limit N]             repeated operator rules for a desk (P/K/S/F)
  tool    NAME                             rows of tool-index.md matching NAME
  lanes                                    swarm lanes with cap and meters (routing.json, METERS.md)
  fable   --uses [--since D] [--file F]    dated rows of the fable-usage.md beside crss.env
  handoff show --section S [FILE]          one section of a HANDOFF.md

Env: LAUNCHER_LEDGER, CRSS_HOME, CRSS_CONFIG, CRSS_TOOL_INDEX, CRSS_REPEATS, CRSS_STATE, CRSS_NAME, CRSS_NOW,
CRSS_ROUTING (or SWARM_ROUTING), CRSS_METERS.
"""
import argparse, hashlib, json, os, re, signal, stat, subprocess, sys
from datetime import date, datetime, timedelta, timezone
from pathlib import Path

signal.signal(signal.SIGPIPE, signal.SIG_DFL)


def contained_read(path, errors="strict", binary=False):
    """read_regular, but only inside the roots an env-named ledger may read."""
    if not env_readable(path):
        raise OSError(f"{path} is outside the ledgers this session may read")
    return read_regular(path, errors=errors, binary=binary)


def in_root(p, r):
    """True when p is r or inside it; "/" is a root of everything."""
    return p == r or p.startswith("/" if r == "/" else r + os.sep)


def ledger_read(path, errors="strict", binary=False):
    """read_regular of a file the ledger itself names: the ledger root is allowed wherever it is."""
    try:
        rp = os.path.realpath(path)
    except OSError:
        raise OSError(f"{path} is outside the ledgers this session may read")
    roots = core_roots() + [os.path.realpath(LEDGER)]
    if not any(in_root(rp, r) for r in roots if r):
        raise OSError(f"{path} is outside the ledgers this session may read")
    return read_regular(path, errors=errors, binary=binary)


def read_regular(path, errors="strict", binary=False):
    """Read path only when it is a regular file: a FIFO or device must not hang a ledger query."""
    fd = os.open(path, os.O_RDONLY | getattr(os, "O_NONBLOCK", 0))
    try:
        if not stat.S_ISREG(os.fstat(fd).st_mode):
            raise OSError(f"{path} is not a regular file")
        if binary:
            with os.fdopen(fd, "rb") as f:
                fd = None
                return f.read()
        with os.fdopen(fd, encoding="utf-8", errors=errors) as f:
            fd = None
            return f.read()
    finally:
        if fd is not None:
            os.close(fd)


H = os.path.expanduser("~")
LEDGER = Path(os.environ.get("LAUNCHER_LEDGER") or f"{H}/.sessions/launcher-ledger")
CRSS_HOME = Path(os.environ.get("CRSS_HOME") or f"{os.environ.get('XDG_CONFIG_HOME') or H + '/.config'}/crss")
TOOL_INDEX = Path(os.environ.get("CRSS_TOOL_INDEX") or CRSS_HOME / "tool-index.md")
STATE = Path(os.environ.get("CRSS_STATE") or f"{os.environ.get('XDG_STATE_HOME') or H + '/.local/state'}/crss")
REPEATS = Path(os.environ.get("CRSS_REPEATS") or CRSS_HOME / "operator-repeats.md")
DEFAULT_REPEATS = Path(f"{H}/agent-memory/agents/claude/public/operator-repeats.md")

DONE_WORDS = r"DONE|CLOSED|VERIFIED|MERGED|COMPLETED"
DONE = re.compile(rf"\b(?:{DONE_WORDS})\b", re.I)
CLOSED = re.compile(rf"^\W*(?:DROPPED|DEDUP|SUPERSEDED|ARCHIVED|FOLDED|{DONE_WORDS})\b", re.I)
OPEN = re.compile(rf"\b(?:OPEN|PARTIAL|PARTLY|REOPENED|PENDING|BLOCKED|TODO|STILL DUE|WAITING|IN PROGRESS|NOT (?:YET )?(?:{DONE_WORDS}))\b", re.I)


def flat(s):
    return re.sub(r"\s+", " ", str(s).replace("\t", " ")).strip()


def cut(s, n):
    s = flat(s)
    return s if len(s) <= n else s[: n - 1].rstrip() + "…"


def owner_match(cell, who):
    if not who:
        return True
    norm = str(cell).lower()
    while "(" in norm:
        nxt = re.sub(r"\([^()]*\)", " ", norm)
        if nxt == norm:
            break
        norm = nxt
    toks = [t.strip(".:;") for t in re.split(r"[\s;,+/]+", norm) if t.strip(".:;")]
    w = who.lower()
    return any(t == w or t.startswith(w + "-") for t in toks)


def split_row(s):
    r"""Split a markdown pipe row, keeping escaped \| inside a cell."""
    s = s.strip()
    if s.startswith("|"):
        s = s[1:]
    if s.endswith("|") and not s.endswith(r"\|"):
        s = s[:-1]
    cells, cur, esc = [], [], False
    for ch in s:
        if esc:
            cur.append(ch if ch == "|" else "\\" + ch)
            esc = False
        elif ch == "\\":
            esc = True
        elif ch == "|":
            cells.append("".join(cur).strip())
            cur = []
        else:
            cur.append(ch)
    if esc:
        cur.append("\\")
    cells.append("".join(cur).strip())
    return cells


def table_rows(text):
    """Yield (line-no, cells, header) for markdown pipe tables and tab-separated rows, once."""
    header = None
    for n, line in enumerate(text.splitlines(), 1):
        s = line.strip()
        if not s or s.startswith("#"):
            header = None
            continue
        if s.startswith("|"):
            cells = split_row(s)
            if all(re.fullmatch(r":?-+:?", x.replace(" ", "")) for x in cells):
                continue
        elif "\t" in s:
            cells = [x.strip() for x in s.split("\t")]
        else:
            continue
        if header is None and not re.match(r"^\d", cells[0]) and not re.match(r"^[A-Za-z]+\d", cells[0]):
            header = [x.lower() for x in cells]
            continue
        yield n, cells, header


def col(header, cells, names, default):
    if header:
        for i, h in enumerate(header):
            if h in names:
                return cells[i] if i < len(cells) else ""
        return ""
    return cells[default] if default < len(cells) else ""


def cmd_tasks(args):
    path = LEDGER / "TASKS.tsv"
    if not path.is_file():
        path = LEDGER / "TASKS.md"
    try:
        text = ledger_read(path, errors="replace")
    except OSError as e:
        print(f"crss tasks: {path}: {e.strerror or e}", file=sys.stderr)
        return 1
    rows = []
    for _, cells, header in table_rows(text):
        rid = col(header, cells, {"id", "#", "row"}, 0)
        status = col(header, cells, {"status", "state"}, 4)
        owner = col(header, cells, {"owner", "owner session"}, 2)
        item = col(header, cells, {"item", "task"}, 1)
        if not rid or not re.match(r"^\d", rid):
            continue
        is_open = bool(OPEN.search(status)) and not CLOSED.match(status)
        if args.open and not is_open:
            continue
        if not owner_match(owner, args.owner):
            continue
        rows.append((rid, owner, status, item))
    limit = args.limit if args.limit is not None else 20
    print(f"{path.name}: {len(rows)} matching rows" + (f" (showing {limit})" if limit and len(rows) > limit else ""))
    for rid, owner, status, item in rows[:limit or None]:
        print(f"- {cut(rid, 12)} | {cut(owner, 32)} | {cut(status, 70)} | {cut(item, 140)}")
    if not rows:
        print("  (no open rows for this owner)")
    return 0


def id_match(cell, query):
    cell = cell.strip()
    for q in query.split(","):
        q = q.strip()
        m = re.fullmatch(r"(\d*)([xX*]+)", q)
        if m:
            if re.fullmatch(re.escape(m.group(1)) + r"[0-9A-Za-z]{" + str(len(m.group(2))) + r"}", cell):
                return True
        elif cell == q:
            return True
    return False


def older_than(digest, source):
    """True when a snapshot's recorded sha256 no longer matches its source."""
    try:
        return bool(digest) and hashlib.sha256(ledger_read(source, binary=True)).hexdigest() != digest
    except OSError:
        return False


def ask_cells(r):
    cells = r.get("cells") if isinstance(r, dict) else None
    if not isinstance(cells, list) or not cells:
        return None
    return [flat(c) for c in cells] + [""] * 8


def show_all(args, records):
    """--all: every row with the id, open or closed, one block each; unknown id exits 1."""
    hits = []
    for r in records:
        cells = ask_cells(r)
        if cells is None or not id_match(cells[0], args.id) or not owner_match(cells[3], args.owner):
            continue
        hits.append((bool(r.get("open_status")), cells))
    if not hits:
        owner = f" matching owner {cut(args.owner, 40)}" if args.owner else ""
        print(f"crss asks: no ask with id {cut(args.id, 40)}{owner} in ASKS_OPEN.json (open or closed)", file=sys.stderr)
        return 1
    for i, (is_open, c) in enumerate(hits):
        if i:
            print()
        state = "open" if is_open else "closed"
        for label, val, n in (("id", c[0], 12), ("date", c[1], 18), ("ask", c[2], 200), ("owner", c[3], 40),
                              ("waiting-on", c[4], 40), ("status", f"{state} ({c[5]})" if c[5] else state, 60), ("due", c[7], 40)):
            print(f"{label}: {cut(val, n) or '-'}")
    return 0


def cmd_asks(args):
    path = LEDGER / "ASKS_OPEN.json"
    try:
        records = json.loads(ledger_read(path))
    except OSError as e:
        print(f"crss asks: {path}: {e.strerror or e} (run asks-open)", file=sys.stderr)
        return 1
    except ValueError as e:
        print(f"crss asks: {path}: bad JSON: {e}", file=sys.stderr)
        return 1
    except RecursionError:
        print(f"crss asks: {path}: bad JSON: nesting too deep", file=sys.stderr)
        return 1
    if not isinstance(records, list):
        print(f"crss asks: {path}: expected a JSON array", file=sys.stderr)
        return 1
    first = records[0] if records and isinstance(records[0], dict) else {}
    if older_than(first.get("source_sha256"), LEDGER / "ASKS.md"):
        print("crss asks: ASKS_OPEN.json is older than ASKS.md; rows may be missing or closed (run asks-open)", file=sys.stderr)
    if args.overdue:
        return show_overdue(args, records)
    if args.all:
        if not args.id:   # every row of the ledger would flood a session
            print("crss asks: --all needs --id", file=sys.stderr)
            return 2
        return show_all(args, records)
    rows = []
    for r in records:
        cells = ask_cells(r)
        if cells is None or not r.get("open_status"):
            continue
        rid = cells[0]
        if args.id and not id_match(rid, args.id):
            continue
        if not owner_match(cells[3], args.owner):
            continue
        rows.append((rid, cells[1], cells[3], r["open_status"], cells[2]))

    def key(row):
        m = re.match(r"(\d+)", row[0])
        d = (m.group(1).lstrip("0") or "0") if m else "0"
        return (len(d), d, row[0])

    rows.sort(key=key, reverse=True)
    total = sum(1 for r in records if isinstance(r, dict) and r.get("open_status"))
    limit = args.limit if args.limit is not None else 15
    shown = rows[: limit or None]
    print(f"ASKS_OPEN.json: {len(rows)} matching of {total} open ({len(shown)} shown, newest first)")
    for rid, date, owner, status, ask in shown:
        print(f"- {cut(rid, 12)} | {cut(date, 18)} | {cut(owner, 24)} | {cut(status, 46)} | {cut(ask, 100)}")
    if not rows:
        print("  (no open ask matches)")
    return 0


ZONES = {"CET": 1, "CEST": 2, "UTC": 0, "GMT": 0, "Z": 0}
DUE = re.compile(r"(?<![\d-])(?:(\d{4})-)?(\d\d)-(\d\d)(?![\d-])(?:[ T]+(\d{1,2}):(\d\d))?"
                 r"(?:\s*(CEST|CET|UTC|GMT|Z)(?![A-Za-z])(?:([+-][01]?\d)(?!\d))?|(?:\s+([+-][01]\d)(?::?(\d\d))?|((?:(?<=\d)(?:\+[01]\d|-(?:0\d|1[0-2]))|(?<!\d)[+-][01]\d)))(?![\d:-]))?")  # a range end glued to a time (09:00-17) is not an offset


def operator_zone():
    """The zone named in CRSS_HOME/operator-tz, else None (this host's zone)."""
    try:
        from zoneinfo import ZoneInfo
        return ZoneInfo(contained_read(CRSS_HOME / "operator-tz").strip())
    except (OSError, ValueError, ImportError, LookupError):
        return None


def next_check_due(cell, now):
    """(when, text) of the first date in a next-check cell, else None. No year: the nearest one; no time: the end of that day."""
    for m in DUE.finditer(flat(cell)):
        year, month, day, hour, minute, name, plus, off, offmin, glued = m.groups()
        zone, off = now.tzinfo, off or glued
        if off:
            zone = timezone(timedelta(hours=int(off), minutes=int(off[0] + (offmin or "0"))))
        elif name:
            zone = timezone(timedelta(hours=ZONES[name] + int(plus or 0)))
        found = []
        for y in [int(year)] if year else [now.year - 1, now.year, now.year + 1]:
            try:
                found.append(datetime(y, int(month), int(day), int(hour or 23), int(minute or 59), tzinfo=zone))
            except ValueError:   # not a date, e.g. 02-29 or 13-40
                pass
        if found:
            due = min(found, key=lambda d: abs(d - now))
            return due, due.strftime("%Y-%m-%d %H:%M" if hour else "%Y-%m-%d")
    return None


def show_overdue(args, records):
    raw = os.environ.get("CRSS_NOW")
    try:
        now = datetime.fromisoformat(raw) if raw else datetime.now(timezone.utc)
    except ValueError:
        return fail(f"asks: bad CRSS_NOW: {raw}", 2)
    zone = operator_zone()
    now = now.replace(tzinfo=zone) if zone and now.tzinfo is None else now.astimezone(zone)
    rows, nodate, owners = [], [], {}
    for r in records:
        cells = ask_cells(r)
        if cells is None or not r.get("open_status") or not owner_match(cells[3], args.owner):
            continue
        if args.id and not id_match(cells[0], args.id):
            continue
        due = next_check_due(cells[7] if len(cells) > 7 else "", now)
        if not due:
            nodate.append(cells[0])
        elif due[0] < now:
            rows.append((*due, cells))
            who = flat(cells[3]) or "-"
            owners[who] = owners.get(who, 0) + 1
    rows.sort(key=lambda r: r[0])
    shown = rows[: args.limit or None]
    print(f"{len(rows)} overdue open asks" + (f" (showing {len(shown)})" if len(shown) < len(rows) else ""))
    for who in sorted(owners, key=str.lower):
        print(f"{who}: {owners[who]}")
    for due, text, cells in shown:
        hours = (now - due).total_seconds() / 3600
        late = f"{int(hours // 24)}d" if hours >= 24 else f"{max(1, round(hours))}h"
        print(f"- {cut(cells[0], 12)} | {text} | {late} late | {cut(cells[3], 24)} | {cut(cells[2], 80)}")
    if nodate:
        print("no date: " + " ".join(nodate))
    return 0


def current_name():
    for var in ("CRSS_NAME", "CRSS_SESSION", "CRSS_OWNER"):
        v = os.environ.get(var)
        if v:
            return v
    sid = os.environ.get("CLAUDE_CODE_SESSION_ID")
    if sid:
        try:
            for f in sorted(STATE.glob("*.env")) if env_readable(STATE) else []:
                body = f"\n{read_regular(f, errors='replace')}\n"
                if f"\nSID={sid}\n" in body:
                    return f.stem
        except OSError:
            pass
    try:
        out = subprocess.run(["tmux", "display-message", "-p", "#S"], capture_output=True, text=True, timeout=2).stdout.strip()
        if out:
            return out[3:] if out.startswith("ah_") else out
    except Exception:
        pass
    return ""


def fleet_cells(text):
    rows = []
    for _, cells, header in table_rows(text):
        if header and "task" not in header and "owner" not in header:
            continue
        if not header and len(cells) < 5:
            continue
        rid = col(header, cells, {"id", "#"}, 0)
        task = col(header, cells, {"task", "item"}, 1)
        owner = col(header, cells, {"owner"}, 2)
        status = col(header, cells, {"status", "state"}, 3)
        source = col(header, cells, {"source"}, 4)
        if not rid or re.fullmatch(r"-+", rid):
            continue
        rows.append((rid, task, owner, status, source))
    return rows


def fleet_from_raw(text):
    """Same open-row test as the FLEET_TASKS_OPEN.md generator, for hosts without the snapshot."""
    rows = []
    for n, line in enumerate(text.splitlines(), 1):
        m = re.match(r"^- \[(.)\]\s+([^|\s]+)", line)
        if not m:
            continue
        c = [x.strip() for x in line.rstrip().removesuffix("|").split("|", 5)]
        state = c[-1] if len(c) >= 6 else ""
        checked = m.group(1).lower() == "x"
        opened = bool(OPEN.search(state))
        done = bool(DONE.search(state))
        if checked and not opened and done:
            continue
        label = "TWO STATES" if (checked and opened) or done else "OPEN" if m.group(1) == " " else "AMBIGUOUS"
        rows.append((m.group(2), cut(c[2], 120) if len(c) > 2 else "—", c[3] if len(c) > 3 else "unassigned", label, f"[L{n}](FLEET_TASKS.md#L{n})"))
    return rows


def cmd_fleet(args):
    view = LEDGER / "FLEET_TASKS_OPEN.md"
    raw = LEDGER / "FLEET_TASKS.md"
    try:
        text = ledger_read(view, errors="replace") if view.is_file() else None
        made = re.search(r"^Source: .*sha256:([0-9a-f]{64})", text or "", re.M)
        if made and older_than(made.group(1), raw):
            print("crss fleet: FLEET_TASKS_OPEN.md is older than FLEET_TASKS.md; reading FLEET_TASKS.md", file=sys.stderr)
            text = None
        if text is not None:
            source = view
            rows = fleet_cells(text)
        else:
            source = raw
            rows = fleet_from_raw(ledger_read(raw, errors="replace"))
    except OSError as e:
        print(f"crss fleet: {e.strerror or e}", file=sys.stderr)
        return 1
    who = args.owner or current_name()
    if not who:
        print("crss fleet: cannot tell which session is mine; set CRSS_NAME or pass --owner X", file=sys.stderr)
        return 2
    mine = [r for r in rows if owner_match(r[2], who)]
    limit = args.limit if args.limit is not None else 20
    shown = mine[: limit or None]
    print(f"{source.name}: {len(mine)} open rows for {who} ({len(shown)} shown" + (f", {len(rows)} open total)" if not args.mine and args.owner else ")"))
    for rid, task, owner, status, src in shown:
        print(f"- {cut(rid, 14)} | {cut(owner, 34)} | {cut(status, 18)} | {cut(task, 110)} | {cut(src, 31)}")
    if not mine:
        print(f"  (no open fleet rows owned by {who})")
    return 0


DATE = r"(?:(\d{4})-)?(\d{1,2})-(\d{1,2})"


def parse_date(s):
    """The date s starts with (YYYY-MM-DD, or MM-DD: its latest past one), or None."""
    m = re.match(DATE, s.strip())
    if not m:
        return None
    try:
        ref = date.fromisoformat(os.environ.get("CRSS_NOW", "")[:10])
    except ValueError:
        ref = datetime.now(timezone.utc).date()
    try:
        d = date(int(m.group(1) or ref.year), int(m.group(2)), int(m.group(3)))
        return d.replace(year=d.year - 1) if not m.group(1) and d > ref + timedelta(days=1) else d
    except ValueError:
        return None


def cmd_repeats(args):
    desk = (args.desk or "F").upper()
    if desk not in "PKSF" or len(desk) != 1:
        print("crss repeats: --desk must be one of P (perp-paper), K (kestrel), S (sterling), F (fleet)", file=sys.stderr)
        return 2
    path = REPEATS if REPEATS.is_file() or os.environ.get("CRSS_REPEATS") else DEFAULT_REPEATS
    if not env_readable(path):
        return fail(f"repeats: {path} is outside the ledgers this session may read")
    try:
        text = contained_read(path, errors="replace")
    except OSError as e:
        print(f"crss repeats: {path}: {e.strerror or e}", file=sys.stderr)
        return 1
    rows = []
    for line in text.splitlines():
        s = line.strip()
        if not s.startswith("|"):
            continue
        c = split_row(s)
        if len(c) < 10 or not c[0].isdigit() or not c[8].startswith("RECURRED"):
            continue
        m = re.search(rf"\b{desk} ([\d,-]+)", c[9])
        if not m:
            continue
        parts = [x.strip() for x in m.group(1).split(",") if x.strip()]
        dates = [d for raw in parts if (d := parse_date(raw))]
        if not dates:
            continue
        shown_dates = ",".join(re.sub(r"^\d{4}-", "", x) for x in parts)
        rows.append((max(dates), c[0], c[8], desk + " " + shown_dates, c[1]))
    rows.sort(key=lambda r: r[0], reverse=True)
    limit = args.limit if args.limit is not None else 12
    shown = rows[: limit or None]
    print(f"{path.name}: {len(rows)} repeated rules for desk {desk} ({len(shown)} shown, newest repeat first)")
    for _, num, status, repeats, rule in shown:
        print(f"- #{cut(num, 4)} {cut(status, 20)} | {cut(repeats, 80)} | {cut(rule, 120)}")
    if not rows:
        print(f"  (no RECURRED rows name desk {desk})")
    return 0


def cmd_tool(args):
    name = flat(" ".join(args.name))
    if not name:
        print("crss tool: usage: crss tool NAME", file=sys.stderr)
        return 2
    path = TOOL_INDEX
    if not env_readable(path):
        return fail(f"tool: {path} is outside the ledgers this session may read")
    try:
        text = contained_read(path, errors="replace")
    except OSError as e:
        print(f"crss tool: {path}: {e.strerror or e}", file=sys.stderr)
        return 1
    pattern = re.compile(re.escape(name), re.I)
    matches = []
    for line in text.splitlines():
        s = line.strip()
        if not s.startswith("|") or re.fullmatch(r"\|?[:\s|-]+\|?", s):
            continue
        if pattern.search(s):
            matches.append(cut(s, 260))
    print(f"{path.name}: {len(matches)} row(s) matching {name}")
    for row in matches[:12]:
        print(row)
    if len(matches) > 12:
        print(f"  ({len(matches) - 12} more; narrow the name)")
    if not matches:
        print(f"  (no tool-index row names or mentions {name})")
        return 1
    return 0


def fail(msg, rc=1):
    print(f"crss: {msg}", file=sys.stderr)
    return rc


def cmd_lanes(args):
    xdg = os.environ.get("XDG_CONFIG_HOME") or f"{H}/.config"
    routing = os.environ.get("CRSS_ROUTING") or os.environ.get("SWARM_ROUTING") or f"{xdg}/crss/routing.json"
    if not os.access(routing, os.R_OK):
        return fail(f"lanes: no routing file at {routing}")
    if not env_readable(routing):
        return fail(f"lanes: {routing} is outside the ledgers this session may read")
    try:
        lanes = json.loads(read_regular(routing))
        lanes = lanes.get("lanes", {}) if isinstance(lanes, dict) else None
        if not isinstance(lanes, dict):
            raise ValueError("lanes is not an object")
    except (OSError, ValueError, RecursionError) as e:
        return fail(f"lanes: cannot read {routing}: {e}")
    latest = {}
    meters_path = os.environ.get("CRSS_METERS") or LEDGER / "swarm/METERS.md"
    try:
        if os.environ.get("CRSS_METERS"):
            if not env_readable(meters_path):
                raise OSError(f"{meters_path} is outside the ledgers this session may read")
        meters = ledger_read(meters_path, errors="replace")
    except OSError:
        meters = ""
    for line in meters.splitlines():
        lane, _, rest = line.strip().partition(" ")
        if lane and not lane.startswith("#"):
            latest[lane] = rest.strip() or "-"
    for name, cfg in lanes.items():
        cap = cfg.get("cap", "-") if isinstance(cfg, dict) else "-"
        print(f"{name:<14} cap={str(cap):<3} meters={latest.get(name, '-')}")
    return 0


def cmd_fable(args):
    if not args.uses:
        return fail("fable: usage: crss fable --uses [--since D] [--file F]")
    now = os.environ.get("CRSS_NOW", "")
    try:
        date.fromisoformat(now[:10] or "2000-01-01")
    except ValueError:
        return fail(f"fable: bad CRSS_NOW: {now}", 2)
    since = None
    if args.since:
        since = parse_date(args.since) if re.fullmatch(DATE, args.since.strip()) else None
        if since is None:
            return fail(f"fable: bad date (want MM-DD or YYYY-MM-DD): {args.since}", 2)
    if args.file:
        path = Path(args.file)
        if not env_readable(path):
            return fail(f"fable: {path} is outside the ledgers this session may read")
    else:  # fable-usage.md beside crss.env, else the only fable-*.md there
        home = Path(os.environ.get("CRSS_CONFIG") or f"{H}/.config/crss/crss.env").parent
        path = home / "fable-usage.md"
        if not path.is_file():
            found = list(home.glob("fable-*.md"))
            path = found[0] if len(found) == 1 else path
        if not env_readable(path):
            return fail(f"fable: {path} is outside the ledgers this session may read")
    if not path.is_file():
        return fail(f"fable: no ledger at {path}")
    try:
        lines = read_regular(path, errors="replace").splitlines()
    except OSError as e:
        return fail(f"fable: cannot read {path}: {e.strerror or e}")
    for n, line in enumerate(lines, 1):
        body = re.sub(r"^[-*]\s+", "", line.strip())  # "- 12-20 what | why", "| 12-20 | what | why |" or bare
        m = re.match(rf"(?:\|\s*)?({DATE})(?=$|[T\s|])", body)
        d = parse_date(m.group(1)) if m else None
        if d is None or (since and d < since):
            continue
        if body.startswith("|"):
            rest = " | ".join(c.strip() for c in body.strip("|").split("|")[1:])
        else:
            rest = body.partition(" ")[2].lstrip().lstrip("|").lstrip()
        print(f"{path.name}:{n}\t{d.isoformat()}\t{rest}")
    return 0


def core_roots():
    """$HOME, /tmp, this process's cwd, the TMP* dirs, and CRSS_LEDGER_ROOTS (crss.sh names the session's folder)."""
    try:
        roots = [os.path.realpath(os.path.expanduser("~")), os.path.realpath("/tmp"),
                 os.path.realpath(os.getcwd())]
    except OSError:
        roots = []
    for k in ("TMPDIR", "TMP", "TEMP"):
        v = os.environ.get(k)
        if v:
            try:
                roots.append(os.path.realpath(v))
            except OSError:
                pass
    for v in os.environ.get("CRSS_LEDGER_ROOTS", "").split(":"):
        if v:
            try:
                roots.append(os.path.realpath(v))
            except OSError:
                pass
    return [r for r in roots if r]


def env_readable(p):
    """Env-named ledgers stay inside the core roots: an env LAUNCHER_LEDGER widens only when it is one itself."""
    try:
        rp = os.path.realpath(p)
        led = os.path.realpath(LEDGER)
    except OSError:
        return False
    roots = core_roots()
    if any(in_root(led, r) for r in roots if r):
        roots.append(led)
    return any(in_root(rp, r) for r in roots if r)


def cmd_handoff(args):
    path = Path(args.file)
    if not path.is_file():
        return fail(f"handoff: no such file: {path}")
    if not env_readable(path):
        return fail(f"handoff: {path} is outside the ledgers this session may read")
    try:
        lines = read_regular(path, errors="replace").splitlines()
    except OSError as e:
        return fail(f"handoff: cannot read {path}: {e.strerror or e}")

    def norm(s):
        return " ".join(re.sub(r"^#+\s*", "", s.strip()).lower().split())

    heads, fence = [], False
    for i, line in enumerate(lines):
        if line.lstrip().startswith("```"):
            fence = not fence
        elif not fence and (m := re.match(r"(#{1,6})\s+(.*?)\s*#*\s*$", line)):
            heads.append((i, len(m.group(1)), m.group(2).strip()))
    want = norm(args.section)
    hit = next((h for h in heads if norm(h[2]) == want), None) or next((h for h in heads if want in norm(h[2])), None)
    if hit is None:
        fail(f"handoff: no section matching {args.section!r} in {path}")
        if heads:
            print("sections: " + ", ".join(h[2] for h in heads), file=sys.stderr)
        return 1
    start, level, _ = hit
    end = next((h[0] for h in heads if h[0] > start and h[1] <= level), len(lines))
    print("\n".join(lines[start:end]).rstrip())
    return 0


def main(argv=None):
    p = argparse.ArgumentParser(prog="crss", description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    sub = p.add_subparsers(dest="cmd", required=True)

    t = sub.add_parser("tasks", help="open rows from TASKS.md")
    t.add_argument("--open", action="store_true", help="only rows whose status is open")
    t.add_argument("--owner", help="match rows assigned to this owner")
    t.add_argument("--limit", type=int, help="max rows (default 20; 0 = all)")
    t.set_defaults(fn=cmd_tasks)

    a = sub.add_parser("asks", help="open asks from ASKS_OPEN.json")
    a.add_argument("--open", action="store_true", help="only open asks (ASKS_OPEN.json open_status)")
    a.add_argument("--overdue", action="store_true", help="open asks past their next check, oldest first")
    a.add_argument("--owner", help="match asks assigned to this owner")
    a.add_argument("--id", help="ask id, comma list, or prefix wildcard like 6xx")
    a.add_argument("--all", action="store_true", help="with --id: also closed rows; one block per row, open or closed")
    a.add_argument("--limit", type=int, help="max rows (default 15, all with --overdue; 0 = all)")
    a.set_defaults(fn=cmd_asks)

    f = sub.add_parser("fleet", help="open fleet tasks for this session or an owner")
    f.add_argument("--mine", action="store_true", help="mine = CRSS_NAME, session id, or tmux session name")
    f.add_argument("--owner", help="owner to match instead of mine")
    f.add_argument("--limit", type=int, default=20, help="max rows (default 20; 0 = all)")
    f.set_defaults(fn=cmd_fleet)

    r = sub.add_parser("repeats", help="repeated operator rules for a desk")
    r.add_argument("--desk", default="F", help="P perp-paper, K kestrel, S sterling, F rest of fleet")
    r.add_argument("--limit", type=int, default=12, help="max rows (default 12; 0 = all)")
    r.set_defaults(fn=cmd_repeats)

    o = sub.add_parser("tool", help="rows of tool-index.md matching NAME")
    o.add_argument("name", nargs="+")
    o.set_defaults(fn=cmd_tool)

    n = sub.add_parser("lanes", help="swarm lanes with cap and meters")
    n.set_defaults(fn=cmd_lanes)

    u = sub.add_parser("fable", help="dated rows of fable-usage.md")
    u.add_argument("--uses", action="store_true", help="print the use rows (required)")
    u.add_argument("--since", help="only rows from this day on (MM-DD or YYYY-MM-DD)")
    u.add_argument("--file", help="ledger to read (default fable-usage.md beside crss.env)")
    u.set_defaults(fn=cmd_fable)

    h = sub.add_parser("handoff", help="one section of a HANDOFF.md")
    h = h.add_subparsers(required=True, metavar="show").add_parser("show", help="print the section")
    h.add_argument("--section", required=True, help="heading to print, or part of one")
    h.add_argument("file", nargs="?", default="HANDOFF.md", help="file or session name (default ./HANDOFF.md)")
    h.set_defaults(fn=cmd_handoff)

    args = p.parse_args(argv)
    for key in ("limit",):
        if getattr(args, key, None) is not None and getattr(args, key) < 0:
            print(f"crss {args.cmd}: --{key} must be >= 0", file=sys.stderr)
            return 2
    return args.fn(args)


if __name__ == "__main__":
    sys.exit(main())
