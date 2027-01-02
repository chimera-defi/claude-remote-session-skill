#!/usr/bin/env python3
"""rook-report [fleet|clusters|timers|timercost|money|prs|branches|asks|blockers|forgotten|messages|all]: one scannable report for the launcher.

Reads `crss ls --json`, $CRSS_STATE/NAME.env (model), session transcripts (idle time),
`systemctl --user` timers, `gh` (open PRs), `git` (session dirs), and the ledger files ASKS.md, DEADLINES.tsv, OPERATOR_TODO.md, FLEET_TABLE.md.
Runs asks-open to refresh a missing or stale ASKS_OPEN.json. The messages section runs `whoowns --dups 24`.
Env: LAUNCHER_LEDGER (default ~/.sessions/launcher-ledger), CRSS_STATE (default ~/.local/state/crss),
CLAUDE_PROJECTS (default ~/.claude/projects), ROOK_REPORT_NOW (fixed clock, e.g. 2027-01-02T00:00Z),
ROOK_REPORT_CLUSTERS (groups for session names, "Cluster=prefix,Cluster=prefix", also read from crss.env;
default none: every session is in Other; set but empty turns the crss.env value off). A failed read prints
UNAVAILABLE for its section and the exit code is 1. Every item ends with its source file:line.
"""
import hashlib, json, os, re, signal, stat, subprocess, sys, time
from datetime import datetime, timezone
from io import StringIO

signal.signal(signal.SIGPIPE, signal.SIG_DFL)

H = os.path.expanduser("~")
LED = os.environ.get("LAUNCHER_LEDGER", f"{H}/.sessions/launcher-ledger")
STATE = os.environ.get("CRSS_STATE", f"{H}/.local/state/crss")
PROJ = os.environ.get("CLAUDE_PROJECTS", f"{H}/.claude/projects")
def _now():
    v = os.environ.get("ROOK_REPORT_NOW")
    if not v: return time.time()
    try:
        return datetime.strptime(v, "%Y-%m-%dT%H:%MZ").replace(tzinfo=timezone.utc).timestamp()
    except ValueError:
        print(f"rook-report: bad ROOK_REPORT_NOW: {v} (want YYYY-MM-DDTHH:MMZ)", file=sys.stderr)
        raise SystemExit(2)
NOW = _now()
FAILED = {}  # cmd -> "UNAVAILABLE: ..." text
NO_KEY = object()
UTC = datetime.fromtimestamp(NOW, timezone.utc)
STALE_DAYS, PARK_H = 3, 24

def clusters():
    """[(cluster, [prefix, ...])] from ROOK_REPORT_CLUSTERS: the environment, else crss.env (shell, so bash sources it, as crss does)."""
    v = os.environ.get("ROOK_REPORT_CLUSTERS")
    cfg = os.environ.get("CRSS_CONFIG") or f"{H}/.config/crss/crss.env"
    if v is None and os.path.isfile(cfg):
        try:
            got = subprocess.run(["bash", "-c", '. "$0" >/dev/null 2>&1; printf "ok:%s" "${ROOK_REPORT_CLUSTERS:-}"', cfg],
                                 stdin=subprocess.DEVNULL, capture_output=True, text=True, errors="replace", timeout=10).stdout
            if got.startswith("ok:"): v = got[3:]
            else: print(f"rook-report: no clusters, {cfg} stops before its end", file=sys.stderr)
        except (OSError, subprocess.SubprocessError) as e:
            print(f"rook-report: no clusters, {cfg} could not be read: {e}", file=sys.stderr)
    out = {}
    for kv in (v or "").split(","):
        c, _, p = kv.strip().partition("=")
        if p: out.setdefault(c, []).append(p)
    return list(out.items())

CLUSTERS = clusters()  # first match wins
WORDS = {p.rstrip("-"): c for c, ps in reversed(CLUSTERS) for p in reversed(ps)}  # a bare "wren" in an owner cell counts as wren-

def cluster(name):
    for c, ps in CLUSTERS:
        if any(name.startswith(p) for p in ps):
            return c
    return "Other"

def sh(*a, env=None):
    cmd = " ".join(a[:3])
    argv = a
    if a and a[0] == "git":
        argv = ("git", "-c", "core.fsmonitor=false", "-c", "core.hooksPath=/dev/null",
                "-c", "log.showSignature=false", *a[1:])
    try:
        p = subprocess.run(argv, capture_output=True, text=True, errors="replace", timeout=30, env=env)
    except Exception as e:
        FAILED.setdefault(a[0], f"UNAVAILABLE: {cmd} {type(e).__name__}: {e}")
        return ""
    if p.returncode != 0:
        errors = p.stderr.strip().splitlines() or [""]
        # A Python traceback puts the exception and failing ledger path last.
        err = errors[-1] if a[0] == "asks-open" or errors[0].startswith("Traceback") else errors[0]
        FAILED.setdefault(a[0], f"UNAVAILABLE: {cmd} exit {p.returncode}: {err}")
        return ""
    return p.stdout

def _reg(path):
    """Raise OSError unless path names a regular file; a FIFO or device must not block the report."""
    if not stat.S_ISREG(os.stat(path).st_mode):
        raise OSError(f"{path} is not a regular file")


def lines(path, key=None):
    """Read lines; with key, a missing or unreadable file is recorded as UNAVAILABLE under key."""
    try:
        _reg(path)
        with open(path, errors="replace") as f:
            return f.read().splitlines()
    except OSError as e:
        if key:
            FAILED.setdefault(key, f"UNAVAILABLE: {path} {type(e).__name__}: {e.strerror or e}")
        return []

def src(fn, n):
    return f"{fn}:{n}"

def age(sec):
    if sec is None: return "?"
    sec = max(0, int(sec))
    return f"{sec//86400}d" if sec >= 86400 * 2 else f"{sec//3600}h" if sec >= 3600 else f"{sec//60}m"

def trunc(s, n=70):
    s = " ".join(s.split())
    s = re.sub(r"[\x00-\x1f\x7f-\x9f]", " ", s)
    return s if len(s) <= n else s[: n - 1] + "~"

def mmdd_to_ts(mm, dd):
    m, d = int(mm), int(dd)
    for year in range(UTC.year + 1, UTC.year - 9, -1):  # a leap day can be up to 8 years back
        try:
            t = datetime(year, m, d, tzinfo=timezone.utc).timestamp()
        except ValueError:  # e.g. 02-29 in a non-leap year, or 02-30
            continue
        if t <= NOW + 86400:
            return t
    return None

# ---------- data ----------
def sessions():
    try:
        raw = sh("crss", "ls", "--json")
        data = json.loads(raw) if "crss" not in FAILED else []
        if not isinstance(data, list) or not all(
                isinstance(s, dict) and isinstance(s.get("name"), str)
                and re.fullmatch(r"[a-z0-9][a-z0-9-]*", s["name"]) for s in data):
            raise ValueError("malformed session rows")
    except (ValueError, TypeError, RecursionError) as e:
        FAILED.setdefault("crss", f"UNAVAILABLE: crss ls --json malformed output: {e}")
        data = []
    out = []
    for s in data:
        n = s["name"]
        env = "\n".join(lines(f"{STATE}/{n}.env"))
        m = re.search(r"--model(?:=|\s+)([^\s)]+)", env)
        model = (m.group(1) if m else "default").replace("claude-", "")
        d = s.get("dir") if isinstance(s.get("dir"), str) else ""
        slug = re.sub(r"[^A-Za-z0-9]", "-", d)  # Claude's project dir name: every non-alphanumeric becomes "-"
        sid = s.get("sid")
        try:
            if not isinstance(sid, str) or not re.fullmatch(r"[A-Za-z0-9._-]+", sid):
                raise KeyError("sid")
            idle = NOW - os.path.getmtime(f"{PROJ}/{slug}/{sid}.jsonl")
        except (OSError, KeyError, TypeError):
            idle = None
        out.append(dict(name=n, dir=d, status=s.get("status") if isinstance(s.get("status"), str) else "?", model=model, idle=idle,
                        by=s.get("by") if isinstance(s.get("by"), str) else "", title=s.get("title") if isinstance(s.get("title"), str) else "", cl=cluster(n)))
    return sorted(out, key=lambda x: (x["cl"], x["name"]))

def working(s):
    return s["status"] in ("busy", "shell")

def parked(s):
    return not working(s) and s["idle"] is not None and s["idle"] > PARK_H * 3600

def ask_cells():
    """Use asks-open as the sole parser of ASKS.md."""
    path, source = f"{LED}/ASKS_OPEN.json", f"{LED}/ASKS.md"

    def snapshot():
        try:
            _reg(path)
            with open(path, encoding="utf-8") as f:
                records = json.load(f)
        except (OSError, ValueError, RecursionError):
            return None
        if not isinstance(records, list):
            return None
        raw = json.dumps(records, ensure_ascii=False, sort_keys=True, separators=(",", ":"))  # asks-open's rows digest
        try:
            _reg(source)
            with open(source, "rb") as f:
                data = f.read()
        except FileNotFoundError:
            data = None
        except OSError:
            return None
        for record in records:
            if not isinstance(record, dict) or type(record.get("line")) is not int or record["line"] < 1:
                return None
            cells = record.get("cells")
            if not isinstance(cells, list) or not cells:
                return None
            if data is None:  # Legacy standalone JSON uses null for blank cells.
                cells = record["cells"] = ["" if cell is None else cell for cell in cells]
            if not all(isinstance(cell, str) for cell in cells):
                return None
        if data is None:
            return records
        # Match asks-loop, including empty snapshots, which have no hash.
        # asks-open preserves short rows and extra columns, so widths vary by line.
        text = StringIO(data.decode("utf-8", errors="replace"), newline=None)
        def row_shape(line):
            m = re.match(r"^\|\s*(\d+[\w-]*)\s*\|", line)
            if not m:
                return None
            s = line.strip()
            if s.startswith("|"): s = s[1:]
            if s.endswith("|") and not s.endswith("\\|"): s = s[:-1]
            n, esc = 1, False
            for ch in s:
                if esc: esc = False
                elif ch == "\\": esc = True
                elif ch == "|": n += 1
            return m[1], n
        shape = [x for line in text if (x := row_shape(line))]
        if shape != [(r["cells"][0], len(r["cells"])) for r in records]:
            return None
        if records and records[0].get("source_sha256") != hashlib.sha256(data).hexdigest():
            return None
        try:  # rows sidecar: a row edited in the JSON alone (say flipped to CLOSED) is stale, not intact
            _reg(path[:-5] + ".sha256")
            with open(path[:-5] + ".sha256", encoding="utf-8") as f:
                side = f.read().split()
        except (OSError, ValueError):
            side = []
        if side != ["rows_sha256", hashlib.sha256(raw.encode()).hexdigest()]:
            return None
        return records

    try:
        records = snapshot()
        if records is None:
            try:
                _reg(source)
            except FileNotFoundError:
                pass
            except OSError as e:
                FAILED.setdefault("ASKS.md", f"UNAVAILABLE: {source} {type(e).__name__}: {e.strerror or e}")
                return []
            sh("asks-open", env=dict(os.environ, ASKS_DIR=LED))
            if "asks-open" in FAILED:
                FAILED["ASKS.md"] = FAILED["asks-open"]
                return []
            records = snapshot()
            if records is None:
                raise ValueError("asks-open did not refresh ASKS_OPEN.json")
        return [(r["line"], r["cells"], r.get("open_status", NO_KEY)) for r in records if re.fullmatch(r"\d+[\w-]*", r["cells"][0])]
    except (OSError, ValueError, RecursionError) as e:
        FAILED.setdefault("ASKS.md", f"UNAVAILABLE: {path} {e}")
        return []

# A padded MM-DD, or YYYY-MM-DD, not part of a longer number, id or path.
DATE_CELL_RE = re.compile(r"(?<![\w/.-])(?:(\d{4})-)?(0[1-9]|1[0-2])-(0[1-9]|[12]\d|3[01])(?![\w/]|-\d)")
# "items 10-12" and "PR 11-20" are ranges, not dates.
RANGE_WORD_RE = re.compile(r"(?:\b(?:prs?|items?|steps?|rows?|lines?|pages?|asks?|parts?|tests?|phases?)|#)\s*$", re.I)


def asks():
    """Rows of ASKS.md: (line_no, id, date, words, owner, owed, state_text, last_update_ts)."""
    rows = []
    for i, c, status in ask_cells():
        c = c + [""] * (6 - len(c))  # short rows still count
        ts = []
        for cell in c:
            for m in DATE_CELL_RE.finditer(cell):
                if not m.group(1) and RANGE_WORD_RE.search(cell[max(0, m.start() - 12):m.start()]):
                    continue
                y, mo, d = m.group(1), m.group(2), m.group(3)
                try:
                    if y:
                        t = datetime(int(y), int(mo), int(d), tzinfo=timezone.utc).timestamp()
                    else:
                        t = mmdd_to_ts(mo, d)
                except ValueError:
                    continue
                if t is not None and t <= NOW + 86400:  # a due date ahead is not an update
                    ts.append(t)
        rows.append(dict(line=i, id=c[0], date=c[1], words=c[2], owner=c[3], owed=c[4],
                         state=" | ".join(c[5:]), last=max(ts) if ts else None, status=status))
    return rows

def is_open(r):
    if r["status"] is NO_KEY:  # no open_status key (standalone snapshot); None means closed
        return r["state"].upper().startswith("OPEN")
    return bool(r["status"])

def owner_cluster(owner, names):
    for tok in re.findall(r"[a-z0-9]+(?:-[a-z0-9]+)+", owner.lower()):
        if tok in names or any(tok.startswith(p) for _, ps in CLUSTERS for p in ps):
            return cluster(tok)
    for w in re.findall(r"[a-z]+", owner.lower()):
        if w in WORDS: return WORDS[w]
    return "Other"

def deadlines():
    out = []
    path = f"{LED}/DEADLINES.tsv"
    for i, ln in enumerate(lines(path, key="DEADLINES.tsv"), 1):
        if not ln.strip() or ln.startswith("#"):
            continue
        p = ln.split("\t")
        try:
            t = datetime.strptime(p[0].strip(), "%Y-%m-%dT%H:%MZ").replace(tzinfo=timezone.utc)
        except ValueError:
            FAILED.setdefault("DEADLINES.tsv", f"UNAVAILABLE: {path}:{i} malformed deadline timestamp")
            continue
        out.append(dict(line=i, t=t, owner=p[1] if len(p) > 1 else "", what=p[2] if len(p) > 2 else ""))
    return out

def timers(names):
    raw = sh("systemctl", "--user", "list-timers", "--all", "--output=json")
    def good_next(v):
        if v is None: return True
        if isinstance(v, bool) or not isinstance(v, (int, float)): return False
        try:
            datetime.fromtimestamp(v / 1e6, timezone.utc)
            return True
        except (OverflowError, OSError, ValueError):
            return False
    try:
        tl = json.loads(raw or "[]")
        if not isinstance(tl, list) or not all(
                isinstance(t, dict) and isinstance(t.get("unit"), str)
                and good_next(t.get("next"))
                for t in tl):
            raise ValueError("malformed timers")
    except (ValueError, TypeError, RecursionError):
        if raw:
            FAILED.setdefault("systemctl", "UNAVAILABLE: systemctl --user list-timers malformed output")
        tl = []
    def svc(t):  # the unit the timer starts: Unit= can name any service, so trust "activates"
        a = t.get("activates")
        return a if isinstance(a, str) and a else t["unit"].replace(".timer", ".service")
    units = [t for t in tl if t.get("next")]
    cat = sh("systemctl", "--user", "cat", *[u for t in units for u in (t["unit"], svc(t))]) if units else ""
    blocks, cur = {}, None
    for ln in cat.splitlines():
        m = re.match(r"# (/\S+\.(?:timer|service))\s*$", ln)
        if m:
            cur = os.path.basename(m.group(1)); blocks[cur] = []
        elif cur:
            blocks[cur].append(ln)
    out = []
    for t in tl:
        u, nx = t["unit"], t.get("next")
        if not nx or not isinstance(nx, (int, float)): continue
        tb, sb = "\n".join(blocks.get(u, [])), "\n".join(blocks.get(svc(t), []))
        dated = re.search(r"^OnCalendar=\d{4}-\d\d-\d\d\b", tb, re.M)
        sends = re.search(r'^ExecStart=.*?\bcrss"?\s+"?send"?\s+"?([\w.-]+)', sb, re.M)
        if not (dated or sends or re.match(r"(rook|kestrel-wake|crypto-dir-wake)-", u)):
            continue
        tgt = sends.group(1) if sends else "(script)"
        out.append(dict(unit=u, t=datetime.fromtimestamp(nx / 1e6, timezone.utc), tgt=tgt,
                        wakes=tgt in names, once=bool(dated)))
    return sorted(out, key=lambda x: x["t"])

def todos():
    out = []
    for i, ln in enumerate(lines(f"{LED}/OPERATOR_TODO.md", key="OPERATOR_TODO.md"), 1):
        if re.match(r"\s*[-*]\s*\[ \]", ln):
            out.append((i, re.sub(r"^\s*[-*]\s*\[ \]\s*", "", ln)))
    return out

def checks(rollup):
    """pass/fail/pending/none from a statusCheckRollup list."""
    st = set()
    for c in rollup or []:
        v = (c.get("conclusion") or c.get("state") or c.get("status") or "").upper()
        st.add("fail" if v in ("FAILURE", "ERROR", "CANCELLED", "TIMED_OUT", "STARTUP_FAILURE") else
               "pass" if v in ("SUCCESS", "NEUTRAL", "SKIPPED") else "pending")
    return "fail" if "fail" in st else "pending" if "pending" in st else "pass" if st else "none"

PRS_TOTAL = [0]

def prs(cap=25, fetch=200):
    raw = sh("gh", "search", "prs", "--author", "@me", "--state", "open", "--limit", str(fetch),
             "--json", "repository,number,title,updatedAt")
    try:
        found = json.loads(raw or "[]")
        if not isinstance(found, list) or not all(
                isinstance(p, dict) and isinstance(p.get("repository"), dict)
                and isinstance(p["repository"].get("nameWithOwner"), str)
                and isinstance(p.get("number"), int) and not isinstance(p.get("number"), bool)
                and isinstance(p.get("title"), str)
                for p in found):
            raise ValueError("malformed rows")
    except ValueError:
        FAILED.setdefault("gh", "UNAVAILABLE: gh search prs malformed output"); return []
    except RecursionError:
        FAILED.setdefault("gh", "UNAVAILABLE: gh search prs malformed output"); return []
    out = []
    PRS_TOTAL[0] = f"{len(found)}+" if len(found) >= fetch else len(found)
    for p in found[:cap]:
        repo = p["repository"]["nameWithOwner"]
        try:
            v = json.loads(sh("gh", "pr", "view", str(p["number"]), "-R", repo, "--json",
                              "statusCheckRollup,reviewDecision") or "{}")
            if not isinstance(v, dict): raise ValueError("not an object")
            rollup = v.get("statusCheckRollup")
            if rollup is not None:
                if not isinstance(rollup, list) or any(not isinstance(c, dict) for c in rollup):
                    raise ValueError("bad statusCheckRollup")
                if any(c.get(k) is not None and not isinstance(c.get(k), str)
                       for c in rollup for k in ("conclusion", "state", "status")):
                    raise ValueError("bad statusCheckRollup")
            rev = v.get("reviewDecision")
            if rev is not None and not isinstance(rev, str):
                raise ValueError("bad reviewDecision")
        except (ValueError, RecursionError) as e:
            FAILED.setdefault("gh", f"UNAVAILABLE: gh pr view malformed output: {e}")
            v = {}
        try:
            up = datetime.strptime(p["updatedAt"], "%Y-%m-%dT%H:%M:%SZ").replace(tzinfo=timezone.utc).timestamp()
        except (KeyError, TypeError, ValueError):
            up = None
        out.append(dict(ref=f"{repo}#{p['number']}", title=p["title"], checks=checks(v.get("statusCheckRollup")),
                        review=v.get("reviewDecision") or "none", age=None if up is None else NOW - up))
    return out

# ---------- sections ----------
SHOWN = []  # UNAVAILABLE messages printed; any makes the exit code 1

def down(title, *keys):
    bad = [FAILED[k] for k in keys if k in FAILED]
    if bad:
        SHOWN.extend(bad)
        print(f"## {title}\n  " + "\n  ".join(bad) + "\n"); return True

def sec_fleet(S):
    if down("FLEET", "crss"): return
    print(f"## FLEET  ({len(S)} sessions; idle = last transcript write; spawned-by from crss ls; table: FLEET_TABLE.md)")
    ft = lines(f"{LED}/FLEET_TABLE.md")
    if ft: print(f"   campaign table: {src('FLEET_TABLE.md', 1)} {trunc(ft[0], 90)}")
    cur = None
    for s in S:
        if s["cl"] != cur:
            cur = s["cl"]; print(f"\n[{cur}]")
        st = "parked" if parked(s) else s["status"]
        print(f"  {s['name']:<24} {st:<7} {s['model']:<14} {age(s['idle']):>4}  {trunc(s['title'], 48)}  <- {trunc(s['by'], 28)}")
    print()

def sec_clusters(S, A):
    if down("CLUSTERS", "crss", "ASKS.md"): return
    print("## CLUSTERS  (sessions idle/busy/parked | OPEN ASKS rows by owner cluster)")
    names = {s["name"] for s in S}
    oc = {}
    for r in A:
        if is_open(r):
            l = oc.setdefault(owner_cluster(r["owner"], names), [])
            if r["id"] not in l: l.append(r["id"])
    cs = sorted({s["cl"] for s in S} | set(oc))
    for c in cs:
        g = [s for s in S if s["cl"] == c]
        n = lambda f, group=g: sum(1 for s in group if f(s))
        ids = oc.get(c, [])
        print(f"  {c:<14} idle {n(lambda s: not working(s) and not parked(s))}  busy {n(working)}  "
              f"parked {n(parked)}  | open asks {len(ids)}" + (f" (#{', #'.join(ids[:8])}{'..' if len(ids)>8 else ''})" if ids else ""))
    print(f"  source: {src('ASKS.md', 1)} ({len(A)} rows parsed)\n")

def sec_timers(T, limit=10):
    if down("TIMERS", "systemctl", "crss"): return
    print(f"## TIMERS  (next {limit} dated/send timers, UTC; now {UTC:%m-%d %H:%MZ})")
    for t in T[:limit]:
        w = "WAKES session" if t["wakes"] else ("no session found" if t["tgt"] != "(script)" else "script, no wake")
        print(f"  {t['t']:%m-%d %H:%MZ}  {t['unit']:<42} -> {t['tgt']:<20} {w}   [systemctl --user cat {t['unit']}]")
    if not T: print("  none")
    print()

MONEY_RE = re.compile(r"\$|USDC|order|sheet|IBKR|stop|close", re.I)

def sec_money(B):
    if down("MONEY", "OPERATOR_TODO.md"): return
    m = [(i, t) for i, t in B if MONEY_RE.search(t)]
    print(f"## MONEY  ({len(m)} cash/order items in OPERATOR_TODO.md)")
    for i, t in m: print(f"  [ ] {trunc(t, 100)}  [{src('OPERATOR_TODO.md', i)}]")
    if not m: print("  none")
    print()

def sec_prs(P):
    if down("PRS", "gh"): return
    tot = PRS_TOTAL[0]
    print(f"## PRS  ({len(P)} shown of {tot} open, operator-authored; checks | review | age since update)")
    for p in P:
        print(f"  {trunc(p['ref'], 36):<36} {p['checks']:<7} {trunc(p['review'].lower(), 17):<17} {age(p['age']):>4}  {trunc(p['title'], 40)}")
    if not P: print("  none")
    print()

def sec_messages():
    raw = sh("whoowns", "--dups", "24")
    if down("MESSAGES", "whoowns"): return
    print("## MESSAGES  (24h duplicate messages; whoowns --dups 24)")
    for ln in raw.splitlines():
        print(f"  {ln}")
    print()

def sec_branches(S):
    rows, n, tot = [], 0, 0
    for s in S:
        d = s["dir"]
        if not d or not os.path.exists(f"{d}/.git"): continue
        n += 1
        if not sh("git", "-C", d, "remote").strip():
            rows.append(f"  {s['name']:<24} no remote"); continue
        ahead = len(sh("git", "-C", d, "log", "HEAD", "--not", "--remotes", "--oneline").splitlines())
        dirty = len(sh("git", "-C", d, "--no-optional-locks", "status", "--porcelain").splitlines())
        if ahead or dirty:
            tot += 1; rows.append(f"  {s['name']:<24} unpushed {ahead}  dirty {dirty}")
    if down("BRANCHES", "git", "crss"): return
    print("## BRANCHES  (sessions with unpushed commits or dirty files)")
    print("\n".join(rows))
    print(f"  total: {tot} of {n} git sessions have unsaved work\n")

def sec_timercost(T, hours=48):
    if down("TIMERCOST", "systemctl", "crss"): return
    print(f"## TIMERCOST  (listed timers firing in the next {hours}h: session wakes per target, scripts)")
    w, sc = {}, 0
    for t in T:
        if not NOW <= t["t"].timestamp() < NOW + hours * 3600: continue
        if t["wakes"]: w[t["tgt"]] = w.get(t["tgt"], 0) + 1
        else: sc += 1
    for k, v in sorted(w.items(), key=lambda kv: (-kv[1], kv[0]))[:8]: print(f"  {k:<28} {v} wakes")
    print(f"  total: {sum(w.values())} wakes, {sc} script runs" + ("" if w else "  (no session wakes)") + "\n")

def sec_asks(A, D):
    if down("ASKS", "ASKS.md", "DEADLINES.tsv"): return
    o = [r for r in A if is_open(r)]
    print(f"## ASKS  ({len(o)} OPEN of {len(A)} rows)")
    for r in o:
        print(f"  #{r['id']:<4} {r['date']:<6} owner {trunc(r['owner'], 22):<22} owed-by {trunc(r['owed'], 18):<18} {trunc(r['words'], 40)}  [{src('ASKS.md', r['line'])}]")
    over = [d for d in D if d["t"].timestamp() < NOW]
    print(f"  -- overdue DEADLINES ({len(over)}; a past row is not done until confirmed and deleted)")
    for d in over:
        print(f"  {d['t']:%m-%d %H:%MZ} {d['owner']:<20} {trunc(d['what'], 70)}  [{src('DEADLINES.tsv', d['line'])}]")
    print()

def sec_blockers(B):
    if down("BLOCKERS", "OPERATOR_TODO.md"): return
    print(f"## BLOCKERS  ({len(B)} unchecked in OPERATOR_TODO.md)")
    for i, t in B: print(f"  [ ] {trunc(t, 100)}  [{src('OPERATOR_TODO.md', i)}]")
    print()

def sec_forgotten(S, A, D):
    if down("FORGOTTEN", "crss", "ASKS.md", "DEADLINES.tsv"): return
    print("## FORGOTTEN")
    byc = {s["name"]: s for s in S}
    n = 0
    for r in A:
        if is_open(r) and r["last"] and NOW - r["last"] > STALE_DAYS * 86400:
            n += 1; print(f"  stale ask #{r['id']} (last dated mention {age(NOW - r['last'])} ago) {trunc(r['words'], 45)}  [{src('ASKS.md', r['line'])}]")
    for r in A:
        if not is_open(r): continue
        for tok in set(re.findall(r"[a-z0-9]+(?:-[a-z0-9]+)*", r["owner"].lower())):
            s = byc.get(tok)
            if s and not working(s) and s["idle"] and s["idle"] > 86400:
                n += 1; print(f"  idle {age(s['idle'])} owner {tok} holds OPEN ask #{r['id']}  [{src('ASKS.md', r['line'])}]")
    for d in D:
        if d["t"].timestamp() < NOW:
            n += 1; print(f"  deadline past {age(NOW - d['t'].timestamp())} ago: {d['owner']} {trunc(d['what'], 55)}  [{src('DEADLINES.tsv', d['line'])}]")
    if not n: print("  none")
    print()

def main():
    arg = sys.argv[1] if len(sys.argv) > 1 else "all"
    if arg in ("-h", "--help") or arg not in ("fleet", "clusters", "timers", "timercost", "money", "prs", "branches", "asks", "blockers", "forgotten", "messages", "all"):
        print(__doc__); return 0 if arg in ("-h", "--help") else 2
    S, D = sessions(), deadlines()
    A = asks() if arg in ("clusters", "asks", "forgotten", "all") else []
    names = {s["name"] for s in S}
    print(f"ROOK REPORT {UTC:%Y-%m-%d %H:%MZ}\n")
    if arg in ("fleet", "all"): sec_fleet(S)
    if arg in ("clusters", "all"): sec_clusters(S, A)
    T = timers(names) if arg in ("timers", "timercost", "all") else []
    if arg in ("timers", "all"): sec_timers(T)
    if arg in ("timercost", "all"): sec_timercost(T)
    if arg in ("money", "all"): sec_money(todos())
    if arg in ("prs", "all"): sec_prs(prs())
    if arg in ("branches", "all"): sec_branches(S)
    if arg in ("asks", "all"): sec_asks(A, D)
    if arg in ("blockers", "all"): sec_blockers(todos())
    if arg in ("forgotten", "all"): sec_forgotten(S, A, D)
    if arg in ("messages", "all"): sec_messages()
    return 1 if SHOWN else 0

if __name__ == "__main__":
    sys.exit(main())
