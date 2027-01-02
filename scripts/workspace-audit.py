#!/usr/bin/env python3
"""By default, the workspace audit writes WORKSPACE_AUDIT.md, posts to the bus when over threshold. Deletes nothing.
`--procs` runs only the process check (orphan headless Chrome, render workers, http servers older than 30 min and idle; hot pytest
fan-out), prints findings, writes no file; a plain run does both. For headless main/GPU processes older than CRSS_AUDIT_CHROME_MIN (20 minutes)
`--procs --reap` (or CRSS_AUDIT_REAP=1 with --procs) sends SIGTERM to each eligible chrome/chrome-gpu finding by recorded PID (a gpu child targets its unowned headless Chrome ancestor). Env: CRSS_AUDIT_PROC (proc root, default /proc),
CRSS_AUDIT_CGROUP (cgroup root, default /sys/fs/cgroup),
CRSS_AUDIT_SAMPLE_S (CPU sample, 2), CRSS_AUDIT_PROC_MIN_AGE (1800 s), CRSS_AUDIT_PYTEST_MAX (6), CRSS_AUDIT_PROC_TO (bus recipient
when no owner session; default CRSS_AUDIT_BUS_TO), CRSS_AUDIT_LANE_UNITS (unit=mailbox,... map of
the service cgroups Codex/agy lanes run in; unset = no lane-orphan check). Lane leftovers (service-cgroup orphans, tmp branches and PRs over 24 h) post once per owner per ISO week while unchanged. Bus post needs CRSS_AUDIT_BUS_DIR and no --no-post."""
import calendar, hashlib, json, math, os, re, shlex, signal, subprocess, sys, tempfile, time
from pathlib import Path

signal.signal(signal.SIGPIPE, signal.SIG_DFL)
H = Path.home()
WS = Path(os.environ.get("CRSS_AUDIT_WORKSPACE", H / "workspace")); SESS = Path(os.environ.get("CRSS_AUDIT_SESSIONS", H / ".sessions"))
OUT = Path(os.environ.get("CRSS_AUDIT_OUT", SESS / "launcher-ledger/WORKSPACE_AUDIT.md"))
BUS_DIR, BUS_TO = os.environ.get("CRSS_AUDIT_BUS_DIR"), os.environ.get("CRSS_AUDIT_BUS_TO", "claude-launcher")  # bus post only if BUS_DIR is set
DIRTY_MAX, OLD_DAYS, BIG = 10, 3, 50 * 2**20
SCRATCH = ("tmp", "scratch", "bak", "old", "backup", "wip")

GIT_SAFE = ("-c", "core.fsmonitor=false", "-c", "core.hooksPath=/dev/null", "-c", "log.showSignature=false")


def run(*a, cwd=None):
    if a and a[0] == "git":
        a = ("git", *GIT_SAFE, *a[1:])
    try:
        r = subprocess.run(a, cwd=cwd, capture_output=True, text=True, errors="replace")
    except OSError:
        return ""
    return r.stdout if r.returncode == 0 else ""

def load_live():
    try:
        r = subprocess.run(("crss", "ls", "--json"), capture_output=True, text=True, errors="replace")
    except OSError:
        return [], False
    if r.returncode != 0:
        return [], False
    try:
        data = json.loads(r.stdout)
    except (ValueError, RecursionError):
        return [], False
    if not isinstance(data, list) or not data:
        return [], False
    if not all(isinstance(s, dict) and isinstance(s.get("name"), str)
               and (s.get("dir") is None or isinstance(s.get("dir"), str)) for s in data):
        return [], False
    return data, True

live, live_ok = load_live()
dirs = {s["name"]: s.get("dir") or "" for s in live}

POST_FAILED = []
BUS_MAX = 4000  # the bus rejects a longer summary

def bus_post(key, to, summary):
    if len(summary) > BUS_MAX:
        full = "journalctl --user -u workspace-audit-procs" if "--procs" in sys.argv else OUT
        tail = f" ... (cut, {len(summary)} chars; full list: {full})"[:BUS_MAX]
        head = summary[:BUS_MAX - len(tail)]
        cut = max(head.rfind(" | "), head.rfind("; "))
        summary = (head[:cut] if cut > 0 else head) + tail
    try:
        r = subprocess.run(["python3", "bin/coordination_bus_cli.py", "post", "--idempotency-key", key, "--sender", "workspace-audit",
            "--recipient", to, "--kind", "report", "--summary", summary], cwd=BUS_DIR, capture_output=True, text=True, errors="replace")
    except OSError as e:
        # missing or unreadable bus dir, missing python3 on PATH: fail as a rejected post, never a traceback
        print(f"workspace-audit: bus post failed: {e}", file=sys.stderr, flush=True)
        POST_FAILED.append(key)
        return
    print(r.stdout, end="", flush=True)
    print(r.stderr, end="", file=sys.stderr, flush=True)
    # a key reused within the day is refused as a conflict: that post already went out
    if r.returncode != 0 and "IDEMPOTENCY_CONFLICT" not in r.stdout:
        POST_FAILED.append(key)

PTO = os.environ.get("CRSS_AUDIT_PROC_TO", BUS_TO); LI = {}  # LI: owner -> lane-leftover lines
LANES = dict(kv.split("=", 1) for kv in os.environ.get("CRSS_AUDIT_LANE_UNITS", "").split(",") if "=" in kv)
TMPRE, PRRE = (re.compile(r"(?<![a-z0-9])(" + w + r")(?![a-z0-9])", re.I) for w in ("tmp|temp|scratch|wip|throwaway", "dnm|tmp|temp|scratch|wip|test-run"))
def add(o, s): LI.setdefault(o, []).append(s)
mains = {}
def main_pid(u):  # MainPID per unit, one systemctl call each; "" if unreadable
    if u not in mains: mains[u] = run("systemctl", "--user", "show", "-p", "MainPID", "--value", u).strip()
    return mains[u]

def env_num(name, default, cast, hi=None):
    raw = os.environ.get(name)
    if raw is None or raw == "":
        return default
    try:
        v = cast(raw)
    except ValueError:
        v = None
    if v is None or v < 0 or (isinstance(v, float) and not math.isfinite(v)) or (hi is not None and v > hi):
        print(f"workspace-audit: bad {name}: {raw}", file=sys.stderr)
        raise SystemExit(2)
    return v

CLK = os.sysconf("SC_CLK_TCK")
SHELLS = ("headless_shell", "chrome-headless-shell")
CHROME = ("chrome", "chromium", "chromium-browser", *SHELLS)
def rd(p):
    try: return open(p, "rb").read().decode(errors="replace")
    except OSError: return ""
def stat_fields(d):  # /proc/PID/stat after the parenthesized comm, which may hold spaces
    return rd(d / "stat").rpartition(")")[2].split()
def prog(argv):
    return os.path.basename(argv[0]) if argv else ""

def clean(s):
    return re.sub(r"[\x00-\x1f\x7f-\x9f\u061c\u200e\u200f\u2028\u2029\u202a-\u202e\u2066-\u2069]", " ", s)

def _mk_private(path):
    # The ledger dir holds session data: create every missing level 0700, and tighten
    # an existing ledger under the home tree instead of leaving it world-readable.
    path = Path(path)
    todo, cur = [], path
    while not cur.is_dir():
        todo.append(cur)
        nxt = cur.parent
        if nxt == cur:
            break
        cur = nxt
    for d in reversed(todo):
        try:
            d.mkdir(mode=0o700)
        except FileExistsError:
            pass
    if path.is_symlink():
        return
    if not todo and path.is_dir():
        home = Path.home()
        try:
            rp = os.path.realpath(path)
            inside = str(home) == rp or rp.startswith(str(home) + os.sep)
        except OSError:
            inside = False
        if inside:
            os.chmod(rp, 0o700)

def workspace_repo(path):
    if WS in path.parents:
        return WS / path.relative_to(WS).parts[0]

def tool_owners():
    config = Path(os.environ.get("XDG_CONFIG_HOME", H / ".config"))
    text = rd(Path(os.environ.get("CRSS_HOME", config / "crss")) / "tool-index.md")
    # The index preamble defines path abbreviations, e.g. R = ~/workspace/repo;
    aliases = dict(re.findall(r"\b([A-Z]) = ([~/][^;\s]+)", text.partition("\n|")[0]))
    result = {}
    for line in text.splitlines():
        if not line.lstrip().startswith("|"): continue
        # Consume backslash escapes inside each cell before matching the next delimiter.
        cells = re.findall(r"\|((?:\\.|[^\\|])*)", line)
        if len(cells) < 4: continue
        paths, owner = (c.strip(" `").replace(r"\|", "|") for c in cells[1:3])
        names = [s.strip() for s in owner.partition("(")[0].split("/")]
        names = [n for n in names if n not in ("", "?", "-")]
        if not names: continue
        for path in paths.split(", "):
            root, sep, rest = path.partition(" (")[0].partition("/")
            tool = Path(os.path.expanduser(aliases.get(root, root) + sep + rest))
            repo = workspace_repo(tool)
            if repo:
                result.setdefault(repo, {}).setdefault(tool, []).extend(names)
    return result

indexed = tool_owners()
linked = {}
def in_root(directory, root):
    return directory == root or directory.startswith(root + "/")

def owners(repo):
    roots = (str(repo), *linked.get(repo, ()))
    sessions = sorted(n for n, d in dirs.items() if d and any(in_root(d, root) for root in roots))
    if sessions: return sessions
    return sorted({n for names in indexed.get(repo, {}).values() for n in names})

def branch_owner(repo, branch, checkout):
    candidates = [n for n, d in dirs.items() if d and in_root(d, checkout)] if checkout else []
    candidates = candidates or [n for n in dirs if n in branch] or owners(repo)
    return candidates[0] if len(candidates) == 1 else PTO

def is_headless_argv(argv):
    b = prog(argv)
    return b in CHROME and (b in SHELLS or any(a.startswith("--headless") or a == "--ozone-platform=headless" for a in argv))

def kind(argv):
    b = prog(argv)
    if is_headless_argv(argv) and not any(a.startswith("--type=") for a in argv):
        return "chrome"
    if b == "node" and ("--serve" in argv or any(re.match(r"(render|probe|live_check)", os.path.basename(a)) for a in argv[1:])): return "node-render"
    if b.startswith("python") and "-m" in argv and "http.server" in argv: return "http.server"
    if b == "http-server" or (b == "node" and any(os.path.basename(a) == "http-server" for a in argv[1:])): return "http-server"

_HELD = None
def held_sids():
    # Live claude/ccd-cli carry the conversation id in env or --session-id/--resume. tmux-spawn scope uuids are a different id.
    global _HELD
    if _HELD is not None: return _HELD
    root, found = Path(os.environ.get("CRSS_AUDIT_PROC", "/proc")), set()
    try: entries = list(root.iterdir())
    except OSError: entries = []
    for d in entries:
        if not d.name.isdigit(): continue
        st, args = stat_fields(d), proc_args(d)
        if not st or st[0] == "Z" or not (rd(d / "comm").strip() == "claude" or (args and "/.claude/remote/ccd-cli/" in args[0])): continue
        vals = [v.split("=", 1)[1] for v in rd(d / "environ").split("\0") if v.startswith("CLAUDE_CODE_SESSION_ID=")]
        for i, a in enumerate(args):
            if a.startswith(("--session-id=", "--resume=")): vals.append(a.split("=", 1)[1])
            elif a in ("--session-id", "--resume") and i + 1 < len(args): vals.append(args[i + 1])
        found.update(v for v in vals if re.fullmatch(r"[0-9a-fA-F]{8}(?:-[0-9a-fA-F]{4}){3}-[0-9a-fA-F]{12}", v))
    _HELD = found
    return found

def sid_owner(d):
    env = dict(kv.partition("=")[::2] for kv in rd(d / "environ").split("\0") if "=" in kv)
    sid = env.get("CLAUDE_CODE_SESSION_ID")
    if not sid: return None
    for session in live:
        if session.get("sid") == sid: return session["name"]
    if sid in held_sids(): return sid

def proc_owner(p):
    if "unit" in p:
        return LANES[p["unit"]]
    owner = sid_owner(p["d"])
    if owner:
        return owner
    try:
        cwd = os.readlink(p["d"] / "cwd")
    except OSError:
        return None
    session = live_session_for(cwd)
    if session: return session
    path = Path(cwd)
    tools = indexed.get(workspace_repo(path))
    if tools:
        # Attribute the process only when the closest tools name one owner.
        best, found = -1, set()
        for tool, names in tools.items():
            score = len(os.path.commonpath((tool, path)))
            if score > best:
                best, found = score, set(names)
            elif score == best:
                found.update(names)
        return found.pop() if len(found) == 1 else None

def proc_sample(d):
    # After the parenthesized comm, fields 4, 22, 14 and 15 are PPID, starttime and CPU ticks.
    st = stat_fields(d)
    try:
        return st[1], int(st[19]), int(st[11]) + int(st[12])
    except (IndexError, ValueError):
        return None

OWNED = ("claude", "crss", "crss.sh", "codex", "agy", "devin", "tmux", "tmux: server")

def proc_args(d):
    args = rd(d / "cmdline").rstrip("\0").split("\0")
    return args[0].split() if len(args) == 1 else args

def scope_path(cg):
    lines = cg.splitlines()
    for prefix in ("0::", ""):
        for line in lines:
            if prefix and not line.startswith(prefix):
                continue
            parts = line.split(":", 2)
            if len(parts) == 3 and parts[2].rstrip("/").endswith(".scope"):
                return parts[2].strip("/")
    return ""

def live_session_for(cwd):
    return next((n for n, d in dirs.items() if d and in_root(cwd, d)), None)

def is_owner_proc(d):
    st = stat_fields(d)
    comm = rd(d / "comm").strip()
    if not st or st[0] == "Z" or not comm:
        return False
    args = proc_args(d)
    try: cwd = os.readlink(d / "cwd")
    except OSError: cwd = ""
    return bool(comm in OWNED
                or (args and re.search(r"/\.claude/remote/(?:ccd-cli|srv)(?:/|$)", args[0]))
                or any(os.path.basename(a) in OWNED for a in args[:2])
                or sid_owner(d) or (cwd and live_session_for(cwd)))

def scope_owned(cg, proc_root, self_pid):
    rel = scope_path(cg)
    if not rel or ".." in Path(rel).parts:
        return False
    cg_root = Path(os.environ.get("CRSS_AUDIT_CGROUP", "/sys/fs/cgroup"))
    for pid in rd(cg_root / rel / "cgroup.procs").split():
        if pid.isdigit() and pid != self_pid and is_owner_proc(proc_root / pid):
            return True
    return False

def unowned_headless(d):
    seen, headless = set(), False
    while d.name != "1" and d not in seen:
        seen.add(d)
        cg, comm, sample = rd(d / "cgroup"), rd(d / "comm").strip(), proc_sample(d)
        if not cg or not comm or not sample: return False
        # A user manager contains both service units and independent tmux scopes.
        if re.search(r"/(?!user@\d+\.service/)[^/\n]+\.service(?:/|$)", cg, re.M): return False
        if is_owner_proc(d) or scope_owned(cg, d.parent, d.name):
            return False
        args = proc_args(d)
        # GPU children can omit the headless switch carried by the browser.
        if args and os.path.basename(args[0]) in CHROME:
            headless |= is_headless_argv(args)
        if sample[0] == "1": return headless
        d = d.parent / sample[0]
    return False

def chrome_ancestor(p, ps):
    seen, top, cur = set(), p, p
    while cur and cur["pid"] not in seen:
        seen.add(cur["pid"])
        if prog(cur["argv"]) in CHROME:
            top = cur
        elif cur is not p:
            break
        cur = ps.get(cur["ppid"])
    return top

def env_ok(p):
    # Real Chrome wipes its environ, so a missing DISPLAY is "not evaluable": reject only a visible DISPLAY/WAYLAND_DISPLAY or an unreadable environ.
    try: env = (p["d"] / "environ").read_bytes().split(b"\0")
    except OSError: return False
    return not any(v.startswith((b"DISPLAY=", b"WAYLAND_DISPLAY=")) for v in env)

def proc_unchanged(p):
    d = p["d"]
    try:
        raw = (d / "cmdline").read_bytes()
    except OSError:
        return False
    return unowned_headless(d) and (proc_sample(d) or ())[:2] == (p["ppid"], p["start"]) and raw == p["raw"]

def terminate(p, signalled_pids=None):
    if not live_ok:
        p["skip_post"] = True
        return "skipped (crss ls unavailable)"
    t = p.get("target") or p
    if t["d"].parent != Path("/proc"):
        p["skip_post"] = True
        return "skipped fixture"
    if signalled_pids is not None and t["pid"] in signalled_pids:
        p["signalled"] = True
        return f"already signalled target={t['pid']}"
    try:
        fd = os.pidfd_open(int(t["pid"]))
        try:
            if (t is not p and not proc_unchanged(p)) or not proc_unchanged(t):
                p["skip_post"] = True
                return "skipped changed process"
            signal.pidfd_send_signal(fd, signal.SIGTERM)
            p["signalled"] = True
            if signalled_pids is not None:
                signalled_pids.add(t["pid"])
            return "sent SIGTERM" if t is p else f"sent SIGTERM target={t['pid']}"
        finally:
            os.close(fd)
    except (OSError, AttributeError) as e:
        p["skip_post"] = True
        return f"skipped ({e})"

def proc_table(root):
    ps = {}
    try:
        entries = list(root.iterdir())
    except OSError:
        entries = []
    for d in entries:
        if not d.name.isdigit(): continue
        sample = proc_sample(d)
        if sample is None:
            continue
        ppid, start, ticks = sample
        try: raw = (d / "cmdline").read_bytes()
        except OSError: continue
        ps[d.name] = dict(raw=raw, pid=d.name, ppid=ppid, start=start, ticks=ticks, d=d,
                          argv=[a for a in raw.decode(errors="replace").split("\0") if a])
        if len(ps[d.name]["argv"]) == 1: ps[d.name]["argv"] = ps[d.name]["argv"][0].split()  # Chrome rewrites argv into one string
    return ps

def proc_audit():
    root = Path(os.environ.get("CRSS_AUDIT_PROC", "/proc"))
    if not root.is_dir():
        print(f"workspace-audit: bad CRSS_AUDIT_PROC: {root}", file=sys.stderr)
        raise SystemExit(2)
    min_age, pmax = env_num("CRSS_AUDIT_PROC_MIN_AGE", 1800, int), env_num("CRSS_AUDIT_PYTEST_MAX", 6, int)
    chrome_age = 60 * env_num("CRSS_AUDIT_CHROME_MIN", 20.0, float)
    try:
        up = float((rd(root / "uptime").split() or ["0"])[0] or 0)
    except ValueError:
        up = 0.0
    if not math.isfinite(up) or up < 0:
        up = 0.0
    ps = proc_table(root)
    cand, runs, above = [], set(), set()
    for p in ps.values():
        a0 = prog(p["argv"])
        if a0 == "pytest" or any(a == "pytest" or a.endswith("/pytest") for a in p["argv"][:3]):
            runs.add(p["pid"])
        k = kind(p["argv"])
        par = rd(root / p["ppid"] / "comm").strip()
        p["age"] = up - p["start"] / CLK
        cg = rd(p["d"] / "cgroup").strip(); leaf = cg.rpartition("/")[2]; u = leaf if leaf in LANES else ""  # only mapped Codex/agy units; other services own their children
        gpu = a0 in CHROME and "--type=gpu-process" in p["argv"]
        if (gpu or k == "chrome") and p["age"] > chrome_age and unowned_headless(p["d"]):
            tgt = chrome_ancestor(p, ps)
            if env_ok(p) and env_ok(tgt):
                p["eligible"] = True
                p["target"] = tgt
        if k and (k != "chrome" or unowned_headless(p["d"])) and (p["ppid"] == "1" or par == "systemd") and not leaf.endswith(".service") and p["age"] > min_age:
            p["idle_check"] = True
        elif k and u and (par == "systemd" or p["ppid"] == "1") and p["age"] > min_age and main_pid(u) not in ("", "0", p["pid"]):
            p["idle_check"], p["unit"] = True, u
        if p.get("idle_check") or p.get("eligible"):
            p["kind"] = "chrome-gpu" if gpu else k
            cand.append(p)
    # a wrapper (timeout, uv run) matches too: count only matches with no matching descendant
    for pid in runs:
        seen = set()
        while pid in ps and pid not in seen:
            seen.add(pid)
            pid = ps[pid]["ppid"]
            above.add(pid)
    pytest = len(runs - above)
    smp = env_num("CRSS_AUDIT_SAMPLE_S", 2.0, float, 3600)
    hot = [p for p in cand if p.get("eligible")]
    if hot and smp:
        # Exclude the /proc walk from the first CPU interval.
        for p in hot: p["baseline"] = proc_sample(p["d"])
        time.sleep(smp / 2)
        for p in hot: p["mid"] = proc_sample(p["d"])
    time.sleep(smp / 2 if hot else smp)
    found = []
    for p in cand:
        sample = proc_sample(p["d"])
        if sample is None:
            continue
        _, start, ticks = sample
        if start != p["start"]:
            continue
        if p.get("baseline"): p["ticks"] = p["baseline"][2]
        p["cpu"] = (ticks - p["ticks"]) / CLK / smp * 100 if smp else 0.0
        mid = p.get("mid")
        if mid and p["baseline"] and min(mid[2] - p["ticks"], ticks - mid[2]) >= CLK * smp / 4:
            p["hot"] = True
        elif not p.get("eligible") and (p["cpu"] >= 1 or not p.get("idle_check")):
            continue
        p["owner"] = proc_owner(p)
        found.append(p)
    lines = []
    for p in found:
        age = f"{p['age']/60:.0f}m" if p.get("hot") or p["age"] < 3600 else f"{p['age']/3600:.0f}h"
        lines.append(f"proc: orphan {p['kind']} pid={p['pid']} age={age} cpu={p['cpu']:.1f}% owner={p['owner'] or '-'} cmd={clean(prog(p['argv']))}")
    reap = "--procs" in sys.argv and ("--reap" in sys.argv or os.environ.get("CRSS_AUDIT_REAP") == "1")
    if reap and not live_ok:
        lines.append("proc: skipped reap (crss ls failed or returned no sessions)")
    elif reap:
        signalled_pids = set()
        for p in found:
            if p.get("kind") not in ("chrome", "chrome-gpu") or not p.get("eligible") or p.get("owner"):
                continue  # idle_check-only or attributed and owned processes are not reaped
            age = f"{p['age']/60:.0f}m" if p["age"] < 3600 else f"{p['age']/3600:.0f}h"
            lines.append(f"proc: {terminate(p, signalled_pids)} pid={p['pid']} age={age} kind={p['kind']}")
    lines.append(f"procs: {len(found)} orphans, pytest={pytest} (max {pmax})")
    return lines, found, pytest, pmax

def post_procs(found, pytest, pmax):
    by = {}
    for p in found:
        if not live_ok:
            p["skip_post"] = True
        if not p.get("unit") and not p.get("signalled") and not p.get("skip_post"): by.setdefault(p["owner"], []).append(p)
    for o, ps in by.items():
        key = hashlib.sha1(" ".join(sorted(f"{p['pid']}:{p['start']}" for p in ps)).encode()).hexdigest()[:12]
        bus_post(f"procs-{o or 'none'}-{key}", o or PTO,
            "Orphan processes: " + "; ".join(f"{p['pid']} {p['kind']} {clean(prog(p['argv']))}" for p in ps) + f". kill by PID after checking it is yours: kill {' '.join(p['pid'] for p in ps)}")
    if pytest > pmax:
        bus_post(f"procs-pytest-{time.strftime('%Y%m%d%H')}-{pytest}", PTO, f"{pytest} concurrent pytest runs (max {pmax})")

def post_lanes(sfx=""):  # one post per owner per ISO week while the list is unchanged (ages ignored); the fast path uses its own key
    for o, ls in LI.items():
        same = "\n".join(sorted(re.sub(r" \d+h (?=old,|in )", " ", s) for s in ls))
        key = hashlib.sha1(same.encode()).hexdigest()[:12]
        bus_post(f"lanes-{o}-{time.strftime('%G-W%V')}-{key}{sfx}", o, f"Lane leftovers ({len(ls)}), report only: " + " | ".join(ls))

lines, found, pytest, pmax = proc_audit()
for p in found:
    if p.get("unit"): add(p["owner"] or PTO, f"orphan {p['kind']} pid={p['pid']} {p['age'] / 3600:.0f}h in {p['unit']}: kill {p['pid']}")
if "--procs" in sys.argv:  # fast path for the 15-min timer: no git walk, no file
    print("\n".join(lines))
    if BUS_DIR and "--no-post" not in sys.argv and (found or pytest > pmax): post_procs(found, pytest, pmax)
    if BUS_DIR and "--no-post" not in sys.argv and LI: post_lanes("-p")
    sys.exit(1 if POST_FAILED else 0)

GIT_STATUS_CACHE, WT_SAFE, REPO_META, REFLOG_CACHE = {}, {}, {}, {}

def git_output(*a, cwd, errors="replace"):
    try:
        r = subprocess.run(("git", *GIT_SAFE, *a), cwd=cwd, capture_output=True, text=True, errors=errors)
    except OSError:
        return None
    return r.stdout if r.returncode == 0 else None

def git_status(path):
    key = str(Path(path).resolve())
    if key not in GIT_STATUS_CACHE:
        # Pathnames must round-trip to the on-disk bytes: errors="replace" would mangle a
        # non-UTF-8 name into a path that does not exist, silently dropping it from old/big.
        out = git_output("--no-optional-locks", "status", "--porcelain", "-z", cwd=path, errors="surrogateescape")
        entries = []
        if out is not None:
            fields = out.split("\0") if out else []
            i = 0
            while i < len(fields):
                e = fields[i]; i += 1
                if not e: continue
                xy, pathname = e[:2], e[3:]
                if "R" in xy or "C" in xy: i += 1
                entries.append((xy, pathname))
        GIT_STATUS_CACHE[key] = None if out is None else entries
    return GIT_STATUS_CACHE[key]

def safe_worktree(w):
    key = str(Path(w).resolve())
    if key not in WT_SAFE:
        ok = False
        if git_status(w) == [] and Path(w).is_dir():
            up = git_output("rev-list", "-1", "HEAD", "--not", "--remotes", cwd=w)
            ok = up is not None and not up.strip()
        WT_SAFE[key] = ok
    return WT_SAFE[key]

def repo_meta(repo):
    key = str(Path(repo).resolve())
    if key in REPO_META: return REPO_META[key]
    records = run("git", "worktree", "list", "--porcelain", "-z", cwd=repo)
    roots, wtb = [], {}
    for field in records.split("\0"):
        if field.startswith("worktree "): roots.append(field[len("worktree "):])
        elif field.startswith("branch refs/heads/"): wtb[field[len("branch refs/heads/"):]] = roots[-1]
    primary = Path(roots[0]) if roots else repo
    common = run("git", "rev-parse", "--git-common-dir", cwd=repo).rstrip("\n")
    common_dir = (repo / common).resolve()
    branches = run("git", "for-each-ref", "--format=%(refname:lstrip=2) %(committerdate:unix)", "refs/heads", cwd=repo)
    info = primary, roots, wtb, common_dir, branches
    REPO_META[key] = info
    for r in roots:
        REPO_META[str(Path(r).resolve())] = info
    return info

def branch_reflogs(repo, common_dir):
    if common_dir not in REFLOG_CACHE:
        log = run("git", "reflog", "show", "--date=unix", "--format=%gD", "--all", cwd=repo)
        ages = {}
        for line in log.splitlines():
            m = re.fullmatch(r"refs/heads/(.+)@\{(\d+)\}", line)
            if m:
                b, t = m[1], int(m[2])
                if b not in ages or t < ages[b]: ages[b] = t
        REFLOG_CACHE[common_dir] = ages
    return REFLOG_CACHE[common_dir]

rows, now = [], time.time()
seen_branches = set()
try:
    ws_repos = sorted(p for p in WS.iterdir() if (p / ".git").exists()) if WS.is_dir() else []
except OSError:
    ws_repos = []
for repo in ws_repos:
    st = git_status(repo) or []
    untracked = [p.rstrip("/") for xy, p in st if xy == "??"]
    old = big = 0
    def untracked_files(p):
        if p.is_symlink() or not p.exists():
            return
        if p.is_file():
            yield p
            return
        if not p.is_dir():
            return
        n = 0
        for dp, dn, fn in os.walk(p, followlinks=False):
            dn[:] = [x for x in dn if not Path(dp, x).is_symlink()]
            for name in fn:
                f = Path(dp, name)
                if f.is_symlink():
                    continue
                yield f
                n += 1
                if n >= 5000:
                    return
    for u in untracked:
        for f in untracked_files(Path(repo, u)):
            try:
                s = f.stat()
            except OSError:
                continue
            if f.is_file():
                old += now - s.st_mtime > OLD_DAYS * 86400
                big += s.st_size > BIG
    primary, roots, wtb, common_dir, branches = repo_meta(repo)
    wts = linked[primary] = set(roots[1:])
    stray = [w for w in wts if not any(in_root(d, w) for d in dirs.values() if d) and safe_worktree(w)]
    try:
        scr = [clean(c.name) for c in repo.iterdir() if c.is_dir() and any(k in c.name.lower() for k in SCRATCH)]
    except FileNotFoundError:  # Worktree reaped during the audit.
        continue
    for line in branches.splitlines():
        b, _, ct = line.rpartition(" ")
        key = (common_dir, b)
        if not TMPRE.search(b) or key in seen_branches:
            continue
        seen_branches.add(key)
        age = now - branch_reflogs(repo, common_dir).get(b, int(ct))
        if age > 86400:
            owner = branch_owner(primary, b, wtb.get(b))
            count = run("git", "rev-list", "--count", f"refs/heads/{b}", "--not", "--remotes", cwd=repo).strip() or "?"
            end = " -- " if b.startswith("-") else " "
            command = f"git -C {shlex.quote(clean(str(repo)))} branch -d{end}{shlex.quote(b)}"
            add(owner, f"branch {b} in {clean(repo.name)} {age / 3600:.0f}h old, "
                       f"{count} commits on no remote: {command}")
    rows.append(dict(repo=clean(repo.name), dirty=len(st), old=old, big=big, stray=len(stray), scratch=scr, owner=owners(repo)))

# gh search prs does not expose headRefName.
query = """
query {
  viewer {
    pullRequests(first: 100, states: [OPEN], orderBy: {field: CREATED_AT, direction: DESC}) {
      nodes { repository { nameWithOwner } headRefName title url createdAt }
    }
  }
}
"""
try:
    result = run("gh", "api", "graphql", "-f", f"query={query}", "--jq", ".data.viewer.pullRequests.nodes")
    prs = json.loads(result)
    if not isinstance(prs, list) or not all(
            isinstance(pr, dict)
            and isinstance(pr.get("createdAt"), str) and isinstance(pr.get("headRefName"), str)
            and isinstance(pr.get("title"), str) and isinstance(pr.get("url"), str)
            and isinstance(pr.get("repository"), dict)
            and isinstance(pr["repository"].get("nameWithOwner"), str)
            for pr in prs):
        prs = None
except (OSError, ValueError, RecursionError):
    prs = None

for pr in prs or []:
    try:
        created = calendar.timegm(time.strptime(pr["createdAt"], "%Y-%m-%dT%H:%M:%SZ"))
        if now - created > 86400 and PRRE.search(pr["headRefName"]):
            nm = pr["repository"]["nameWithOwner"]
            owner = (owners(WS / nm.split("/")[1]) or [PTO])[0]
            add(owner, f'PR {clean(pr["url"])} "{clean(pr["title"])[:50]}" open over 24h with a scratch marker; its owner decides')
    except (KeyError, TypeError, ValueError, IndexError, OverflowError):
        continue

stale = []
try:
    sess_dirs = list(SESS.iterdir()) if SESS.is_dir() else []
except OSError:
    sess_dirs = []
for d in sess_dirs:
    try:
        if d.is_dir() and d.name not in dirs and now - d.stat().st_mtime > 7 * 86400 and d.name != "launcher-ledger":
            stale.append(clean(d.name))
    except OSError:
        continue

over = [r for r in rows if r["dirty"] > DIRTY_MAX or r["big"] or r["stray"] or r["scratch"]]
rows.sort(key=lambda r: -r["dirty"])
md = [f"# Workspace audit {time.strftime('%Y-%m-%d %H:%MZ', time.gmtime())}", "",
      "Report only. Nothing is deleted or reset. Owner = live crss session, then tool-index.md.", "",
      "| repo | dirty | untracked >3d | >50MB | stray worktrees | scratch dirs | owner |", "|---|---|---|---|---|---|---|"]
md += [f"| {r['repo']} | {r['dirty']} | {r['old']} | {r['big']} | {r['stray']} | {', '.join(r['scratch']) or '-'} | {', '.join(r['owner']) or 'unknown'} |"
       for r in rows if r["dirty"] or r["stray"] or r["scratch"] or r["big"]]
if not live_ok:
    md += ["", "WARNING: crss ls failed or returned no sessions: stale dirs, stray worktrees and owners below are unchecked against live sessions."]
md += ["", f"Stale ~/.sessions dirs (not live, untouched 7d+): {len(stale)}", ", ".join(sorted(stale)[:60]),
       "", "Session-scoped crons live in process memory and cannot be audited here."]
md += ["", "## Processes", ""] + lines
md += ["", "## Lane leftovers", ""] + [f"- {o}: {x}" for o, ls in LI.items() for x in ls] + ([] if LI else ["none"])
if prs is None:
    md.append("PR check skipped: gh unavailable or search failed.")
tmp = None
try:
    _mk_private(OUT.parent)
    fd, tmp = tempfile.mkstemp(prefix=OUT.name + ".", suffix=".tmp", dir=str(OUT.parent))
    with os.fdopen(fd, "w") as f:
        os.fchmod(f.fileno(), 0o600)
        f.write("\n".join(md) + "\n")
    os.replace(tmp, OUT)
except BaseException as e:
    if tmp:
        try: os.unlink(tmp)
        except OSError: pass
    if isinstance(e, OSError):
        print(f"workspace-audit: cannot write report {OUT}: {e}", file=sys.stderr)
        raise SystemExit(1)
    raise
print("\n".join(md))
post = BUS_DIR and "--no-post" not in sys.argv
if post and over:
    top = "; ".join(f"{r['repo']} dirty={r['dirty']} owner={','.join(r['owner']) or '?'}" for r in rows[:8])
    bus_post(f"workspace-audit-{time.strftime('%Y%m%d')}", BUS_TO, f"Workspace audit: {len(over)} repos over threshold; top: {top}. Table: {OUT}")
if post and (found or pytest > pmax): post_procs(found, pytest, pmax)
if post and LI: post_lanes()
if POST_FAILED: sys.exit(1)
