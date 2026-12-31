#!/usr/bin/env python3
"""pr-watch: watch the operator's open PRs. Plain script for a systemd timer, no model tokens.

Lists open PRs by `@me` (`gh search prs`), reads each one's checks and review decision (`gh pr view`), compares with
the state file. Routine changes (new PR, checks red or green, review decision changed, merged or closed) go as ONE
digest per run to the digest command (default: bus post to claude-launcher), never to the operator's phone. The first run only writes the state file. A gh failure exits 1 and sends nothing, and the
state file keeps its old content. A failed state lookup for one PR gone from the search keeps that entry, still handles the
rest, and exits 1.
Completion loop: when a PR goes merged it (a) is tracked under state key `_deploy` if it merged into the default branch and the repo has a deploy/pages workflow, and
flagged once if the latest successful deploy run is not at or past the merge commit after one more run (dropped after 7 days);
(b) is checked against the ASKS table for rows still open that mention it.
Env: PR_WATCH_STATE (default $XDG_STATE_HOME/crss/pr-watch.json), PR_WATCH_NOTIFY (default ~/.local/bin/notify-op),
PR_WATCH_ASKS (markdown table of asks; unset or missing skips (b)), PR_WATCH_FLAG_CMD (shell-split command that gets the
(a)/(b) flag as its last argument; on failure or unset: PR_WATCH_NOTIFY --urgent; flags are the only pushes that reach the phone),
PR_WATCH_DIGEST_CMD (shell-split, digest text appended last; default `bus post claude-launcher` with BUS_SENDER=pr-watch,
kind report). Flags go first; a failed flag leaves state unwritten and resends next run. Once flags succeed state is
written; a failed digest, and lines cut off by DIGEST_MAX (line boundary, "+N more" appended), are carried in state key
`_pending` and sent first on the next run (over PENDING_MAX the oldest become one "+N older dropped" line). Send commands time out after 60 s.
"""
import fcntl, json, math, os, re, shlex, signal, stat, subprocess, sys, tempfile, time

signal.signal(signal.SIGPIPE, signal.SIG_DFL)

H = os.path.expanduser("~")
STATE = os.environ.get("PR_WATCH_STATE") or f"{os.environ.get('XDG_STATE_HOME') or H + '/.local/state'}/crss/pr-watch.json"
NOTIFY = os.environ.get("PR_WATCH_NOTIFY") or f"{H}/.local/bin/notify-op"
def env_cmd(name, default=""):
    try:
        return shlex.split(os.environ.get(name) or default)
    except ValueError as e:
        print(f"pr-watch: bad {name}: {e}", file=sys.stderr)
        raise SystemExit(2)
FLAG = env_cmd("PR_WATCH_FLAG_CMD")
DIGEST = env_cmd("PR_WATCH_DIGEST_CMD", f"{H}/.local/bin/bus post claude-launcher")
ASKS = os.environ.get("PR_WATCH_ASKS")
CLOSED = r"\W*(DONE|CLOSED|DROPPED|DEDUP|SUPERSEDED|ARCHIVED|FOLDED|MERGED)"
DIGEST_MAX = 3900  # the bus caps a summary at 4000
PENDING_MAX = 200  # carried digest lines kept while the bus is down
SEND_TIMEOUT = 60  # a hung digest or notify command must not block the oneshot unit
DROPPED = re.compile(r"\+(\d+) older dropped$")
CAP = 200  # a search that returns CAP rows may be truncated: that is an error, never a silent drop
_SEG = r"(?!-)(?!(?:\.{1,2})(?:/|#|$))[A-Za-z0-9_.-]+"
REPO_RE = re.compile(rf"^{_SEG}/{_SEG}$")
REF_RE = re.compile(rf"^{_SEG}/{_SEG}#[1-9][0-9]*$")

def clean(s):
    return re.sub(r"[\x00-\x1f\x7f-\x9f\u061c\u200e\u200f\u2028\u2029\u202a-\u202e\u2066-\u2069]", " ", s)

def valid_ref(ref):
    return isinstance(ref, str) and bool(REF_RE.fullmatch(ref))

def valid_repo(repo):
    return isinstance(repo, str) and bool(REPO_RE.fullmatch(repo))

def gh(*a):
    p = subprocess.run(("gh",) + a, capture_output=True, text=True, timeout=60)
    if p.returncode:
        raise RuntimeError(f"gh {' '.join(a[:2])} exit {p.returncode}: {(p.stderr.strip().splitlines() or [''])[0]}")
    return json.loads(p.stdout or "null")

def checks(rollup):
    if rollup is None:
        rollup = []
    if not isinstance(rollup, list) or any(not isinstance(c, dict) for c in rollup):
        raise ValueError("statusCheckRollup is not a list of objects")
    st = set()
    for c in rollup:
        for k in ("conclusion", "state", "status"):
            if c.get(k) is not None and not isinstance(c.get(k), str):
                raise ValueError("statusCheckRollup state is not a string")
        v = (c.get("conclusion") or c.get("state") or c.get("status") or "").upper()
        st.add("red" if v in ("FAILURE", "ERROR", "CANCELLED", "TIMED_OUT", "STARTUP_FAILURE") else
               "green" if v in ("SUCCESS", "NEUTRAL", "SKIPPED") else "pending")
    return "red" if "red" in st else "pending" if "pending" in st else "green" if st else "none"

def snapshot():
    snap = {}
    found = gh("search", "prs", "--author", "@me", "--state", "open", "--limit", str(CAP),
                "--json", "repository,number,title")
    if not isinstance(found, list) or not all(
            isinstance(p, dict) and isinstance(p.get("repository"), dict)
            and isinstance(p["repository"].get("nameWithOwner"), str)
            and isinstance(p.get("number"), int) and not isinstance(p.get("number"), bool)
            and isinstance(p.get("title"), str) for p in found):
        raise ValueError("search response is not a list of PRs")
    if len(found) >= CAP:
        raise RuntimeError(f"gh search prs returned {len(found)} rows (cap {CAP}); list may be truncated")
    for p in found:
        repo = clean(p["repository"]["nameWithOwner"])
        if not valid_repo(repo):
            raise ValueError("search response has an invalid repository name")
        if p["number"] < 1:
            raise ValueError("search response has an invalid PR number")
        ref = f"{repo}#{p['number']}"
        if not valid_ref(ref):
            raise ValueError("search response has an invalid PR ref")
        v = gh("pr", "view", str(p["number"]), "-R", repo, "--json", "statusCheckRollup,reviewDecision")
        if not isinstance(v, dict):
            raise ValueError("pr view response is not an object")
        rev = v.get("reviewDecision")
        if rev is not None and not isinstance(rev, str):
            raise ValueError("reviewDecision is not a string")
        snap[ref] = dict(title=clean(p["title"]), checks=checks(v.get("statusCheckRollup")),
                         review=clean(rev) if rev else "none")
    return snap

def final_state(ref):
    """(state, merge sha, base branch) once merged/closed, else None. A gh or shape error raises, never 'still open'."""
    if not valid_ref(ref):
        raise ValueError("ref is not a valid repo#number")
    repo, _, n = ref.rpartition("#")
    v = gh("pr", "view", n, "-R", repo, "--json", "state,mergeCommit,baseRefName")
    if not isinstance(v, dict) or not isinstance(v.get("state"), str):
        raise ValueError("pr view state response is not an object with a state string")
    mc = v.get("mergeCommit")
    if mc is not None and not isinstance(mc, dict):
        raise ValueError("mergeCommit is not an object")
    oid = (mc or {}).get("oid") or ""
    if not isinstance(oid, str):
        raise ValueError("mergeCommit oid is not a string")
    if oid and not re.fullmatch(r"[0-9a-fA-F]+", oid):
        raise ValueError("mergeCommit oid is not a commit sha")
    st = v["state"].lower()
    base = v.get("baseRefName")
    if st == "merged" and not isinstance(base, str):
        raise ValueError("baseRefName is not a string")
    return (st, oid, base) if st in ("merged", "closed") else None

def default_branch(repo):
    if not valid_repo(repo):
        raise ValueError("repo is not a valid owner/name")
    v = gh("api", f"repos/{repo}")
    if not isinstance(v, dict) or not isinstance(v.get("default_branch"), str):
        raise ValueError("repo response has no default_branch string")
    return v["default_branch"]

def deploy_wf(repo, cache):
    if not valid_repo(repo):
        raise ValueError("repo is not a valid owner/name")
    if repo not in cache:
        root = gh("api", f"repos/{repo}/actions/workflows")
        if not isinstance(root, dict):
            raise ValueError("workflows response is not an object")
        ws = root.get("workflows")
        if not isinstance(ws, list):
            raise ValueError("workflows is not a list")
        for w in ws:
            if (not isinstance(w, dict) or not isinstance(w.get("id"), (int, str)) or isinstance(w.get("id"), bool)
                    or w.get("id") == ""):
                raise ValueError("workflow entry is not an object")
        cache[repo] = deploy_wf_id(repo, ws)
    return cache[repo]

def deploy_wf_id(repo, ws):
    matches = [w for w in ws if re.search(r"deploy|pages", f"{w.get('name')} {w.get('path')}", re.I)]
    if not matches:
        return None
    alive = [w for w in matches if not standby(w)]
    for w in alive:
        runs = gh("run", "list", "-R", repo, "--workflow", str(w["id"]), "--status", "success",
                  "--limit", "1", "--json", "headSha")
        if not isinstance(runs, list) or (runs and (not isinstance(runs[0], dict)
                or not isinstance(runs[0].get("headSha"), str))):
            raise ValueError("deploy run list is malformed")
        if runs and runs[0]["headSha"]:
            return w["id"]
    return alive[0]["id"] if alive else None  # all standby/disabled: no deploy workflow, never a standby success

def standby(w):
    st = str(w.get("state") or "").lower()
    return st.startswith("disabled") or "standby" in f"{w.get('name')} {w.get('path')}".lower()

def deploy_check(dep, flags, cache):
    """Drop deployed or old entries; require a valid ancestry verdict before flagging."""
    unavailable = 0
    for ref, e in list(dep.items()):
        if not valid_ref(ref):
            raise ValueError(f"state _deploy entry {ref} is malformed")
        repo = ref.rpartition("#")[0]
        if time.time() - e.get("t", 0) > 7 * 86400: del dep[ref]; continue
        try:
            wf = deploy_wf(repo, cache)
        except (RuntimeError, ValueError, TypeError, subprocess.SubprocessError) as err:
            unavailable += 1
            print(f"pr-watch: UNAVAILABLE: deploy workflow lookup for {ref}: {err}", file=sys.stderr)
            continue
        if wf is None:  # no live deploy workflow now: keep the entry unflagged (7-day expiry) until one returns
            continue
        if e.get("wf") != wf:
            e["wf"] = wf; e["seen"] = 0
        try:
            runs = gh("run", "list", "-R", repo, "--workflow", str(e["wf"]), "--status", "success", "--limit", "1", "--json", "headSha")
            if not isinstance(runs, list) or (runs and (not isinstance(runs[0], dict) or not isinstance(runs[0].get("headSha"), str))):
                raise ValueError("run list is malformed")
            head = runs[0]["headSha"] if runs else ""
            if head and not re.fullmatch(r"[0-9a-fA-F]{7,40}", head):
                raise ValueError("run headSha is not a commit sha")
        except (RuntimeError, ValueError, TypeError, subprocess.SubprocessError) as err:
            unavailable += 1
            print(f"pr-watch: UNAVAILABLE: deploy run lookup for {ref}: {err}", file=sys.stderr)
            continue
        try:
            if head:
                comparison = gh("api", f"repos/{repo}/compare/{e['sha']}...{head}")
                status = comparison.get("status") if isinstance(comparison, dict) else None
                if status not in ("identical", "ahead", "behind", "diverged"):
                    raise ValueError(f"deploy comparison for {ref} has no recognized ancestry status")
                if status in ("identical", "ahead"):
                    del dep[ref]; continue
        except (RuntimeError, ValueError, TypeError, subprocess.SubprocessError) as err:
            unavailable += 1
            print(f"pr-watch: UNAVAILABLE: deploy comparison for {ref}: {err}", file=sys.stderr)
            continue
        if e["seen"] >= 1:
            flags.append(f"{ref} merged {e['sha'][:7]} but not deployed (last deploy {head[:7] or 'none'}): {e['title']}"); del dep[ref]
        else: e["seen"] += 1
    return unavailable

def open_asks(ref):
    if not valid_ref(ref):
        raise ValueError("ref is not a valid repo#number")
    repo, _, n = ref.rpartition("#")
    if not ASKS or not os.path.exists(ASKS): return []
    try:
        afd = os.open(ASKS, os.O_RDONLY | getattr(os, "O_NONBLOCK", 0))
    except OSError as e:
        raise ValueError(f"asks table cannot be read: {e.strerror or e}")
    try:
        ast = os.fstat(afd)
    except OSError as e:
        os.close(afd); raise ValueError(f"asks table cannot be read: {e.strerror or e}")
    if not stat.S_ISREG(ast.st_mode):
        os.close(afd); raise ValueError("asks table is not a regular file")
    short = repo.rpartition("/")[2]
    pat = re.compile(rf"\bPR ?#?{re.escape(n)}\b|(?<![\w/])#{re.escape(n)}\b|/pull/{re.escape(n)}\b")
    unnamed_pat = re.compile(rf"\bPR ?#?{re.escape(n)}\b|/pull/{re.escape(n)}\b")
    repo_pat = re.compile(rf"(?<![\w-])(?:{re.escape(repo)}|{re.escape(short)})(?![\w-])", re.I)
    pr_url = re.compile(rf"(?:https?://(?:www\.)?github\.com/)?([\w.-]+/[\w.-]+)/(?:pull|issues)/{re.escape(n)}\b", re.I)
    def tok_before(row, m):
        before = row[:m.start()].rstrip()
        return before.rsplit(None, 1)[-1].strip("`'\"()[]<>.,:;|") if before else ""
    def is_target(tok):
        t = tok.strip("`'\"()[]<>.,:;|")
        t = re.sub(r"'s$", "", t, flags=re.I)
        t = re.sub(r"^(?:https?://)?(?:www\.)?github\.com/", "", t, flags=re.I)
        t = re.sub(r"/(?:pull|issues)/\d+.*$", "", t)
        t = t.strip("/").lower()
        if t.endswith(".git"): t = t[:-4]
        return t in (repo.lower(), short.lower())
    out, state_idx = [], None
    asks = os.fdopen(afd, encoding="utf-8", errors="replace")
    for l in asks:
        if not l.lstrip().startswith("|"):
            continue
        c = [x.strip() for x in l.strip().strip("|").split("|")]
        if not c:
            continue
        if c[0].lower() == "id":
            state_idx = next((i for i, x in enumerate(c) if x.lower() in ("state", "status")), None)
            continue
        names_repo = bool(repo_pat.search(l))
        other_url = any(m[1].lower() not in (repo.lower(), short.lower()) for m in pr_url.finditer(l))
        matched = False
        for m in pat.finditer(l):
            tok = tok_before(l, m)
            if is_target(tok):
                matched = True; break
            if other_url and not names_repo:
                continue
            if re.search(r"[-/_]", tok):
                continue
            if names_repo or unnamed_pat.fullmatch(m.group(0)):
                matched = True; break
        if not matched:
            continue
        cells = c[state_idx:state_idx + 1] if state_idx is not None else c
        if any(re.match(CLOSED, x, re.I) for x in cells):
            continue
        out.append(f"ASKS {c[0]} still open after {ref} merged" if names_repo else
                   f"possible: ASKS {c[0]} still open after {ref} merged (row names no repo)")
    return out[:3]

def changes(old, new):
    """(messages, entries kept from old, merged [(ref, title, sha, base)], failed lookups): a PR gone from the search is reported only when a lookup says merged/closed."""
    out, keep, merged, unavailable = [], {}, [], 0
    for ref, n in new.items():
        o = old.get(ref)
        if o is None:
            seen = ["checks red"] if n["checks"] == "red" else []
            if n["review"] in ("APPROVED", "CHANGES_REQUESTED"):
                seen.append(f"review {n['review'].lower()}")
            out.append(f"New PR {ref}: {n['title']}" + (f" ({', '.join(seen)})" if seen else "")); continue
        if n["checks"] != o["checks"] and n["checks"] in ("red", "green"):
            out.append(f"{ref} checks went {n['checks']}: {n['title']}")
        if n["review"] != o["review"]:
            out.append(f"{ref} review {o['review'].lower()} -> {n['review'].lower()}: {n['title']}")
    for ref, o in old.items():
        if ref not in new and not ref.startswith("_"):
            try:
                st = final_state(ref)
            except (RuntimeError, ValueError, TypeError, subprocess.SubprocessError) as err:
                unavailable += 1  # one unreachable PR (repo deleted, access lost) must not mute the others
                print(f"pr-watch: UNAVAILABLE: state lookup for {ref}: {err}", file=sys.stderr)
                keep[ref] = o
                continue
            if st:
                out.append(f"{ref} {st[0]}: {o['title']}")
                if st[0] == "merged": merged.append((ref, o["title"], st[1], st[2]))
            else: keep[ref] = o
    return out, keep, merged, unavailable

def digest_text(lines):
    """(text, lines used, cut-inside remainder): join lines, cut on a line boundary under DIGEST_MAX, append '+N more' for the unsent rest."""
    if len("\n".join(lines)) <= DIGEST_MAX: return "\n".join(lines), len(lines), ""
    out, used = [], 0
    for i, l in enumerate(lines):
        tail = f"\n+{len(lines) - i} more"
        if used + len(l) + 1 + len(tail) > DIGEST_MAX: break
        out.append(l); used += len(l) + 1
    n = len(lines) - len(out)
    extra = ""
    if not out:  # one line alone is too long: cut inside it, carry the rest
        cut = lines[0][:DIGEST_MAX - 20]
        out = [cut]; n -= 1; extra = lines[0][DIGEST_MAX - 20:]
    return "\n".join(out) + (f"\n+{n} more" if n else ""), len(lines) - n, extra

def main():
    try:
        parent = os.path.dirname(STATE)
        if parent: os.makedirs(parent, exist_ok=True)
        fd = os.open(f"{STATE}.lock", os.O_WRONLY | os.O_CREAT | os.O_NOFOLLOW | getattr(os, "O_NONBLOCK", 0), 0o600)
        lock = os.fdopen(fd, "w")
        for _ in range(60):
            try:
                fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
                break
            except BlockingIOError:
                time.sleep(1)
        else:
            raise OSError("state lock is busy")
    except OSError as e:
        print(f"pr-watch: UNAVAILABLE: cannot lock state: {e}", file=sys.stderr); return 1
    try:
        new = snapshot()
        old = None
        if os.path.islink(STATE):
            raise ValueError("state is a symlink")
        if os.path.exists(STATE):
            sfd = os.open(STATE, os.O_RDONLY | getattr(os, "O_NOFOLLOW", 0) | getattr(os, "O_NONBLOCK", 0))
            try:
                if not stat.S_ISREG(os.fstat(sfd).st_mode):
                    raise ValueError("state is not a regular file")
                with os.fdopen(sfd) as f:
                    sfd = None
                    old = json.load(f)
            finally:
                if sfd is not None:
                    os.close(sfd)
            if not isinstance(old, dict):
                raise ValueError("state is not an object")
            if not isinstance(old.get("_deploy", {}), dict) or not isinstance(old.get("_pending", []), list):
                raise ValueError("state _deploy or _pending has the wrong type")
            for ref, ent in old.items():
                if ref.startswith("_"):
                    continue
                if not valid_ref(ref) or not isinstance(ent, dict) or not all(
                        isinstance(ent.get(k), str) for k in ("title", "checks", "review")):
                    raise ValueError(f"state entry {ref} is malformed")
                ent["title"] = clean(ent["title"])
            for ref, e in old.get("_deploy", {}).items():
                if not (valid_ref(ref) and isinstance(e, dict)
                        and isinstance(e.get("sha"), str) and re.fullmatch(r"[0-9A-Za-z_-]+", e["sha"])
                        and isinstance(e.get("title"), str)
                        and isinstance(e.get("wf"), (int, str)) and not isinstance(e.get("wf"), bool)
                        and isinstance(e.get("seen"), int) and not isinstance(e.get("seen"), bool)
                        and isinstance(e.get("t"), (int, float)) and not isinstance(e.get("t"), bool)):
                    raise ValueError(f"state _deploy entry {ref} is malformed")
                try:
                    if not math.isfinite(float(e["t"])):
                        raise ValueError
                except (OverflowError, ValueError):
                    raise ValueError(f"state _deploy entry {ref} is malformed")
                e["title"] = clean(e["title"])
            if any(not isinstance(x, str) for x in old.get("_pending", [])):
                raise ValueError("state _pending entry is malformed")
            if "_pending" in old:
                old["_pending"] = [clean(x) for x in old["_pending"]]
        dep = (old or {}).pop("_deploy", {}) if old is not None else {}
        pending = (old or {}).pop("_pending", []) if old is not None else []
        msgs, keep, merged, lookups_failed = changes(old, new) if old is not None else ([], {}, [], 0)
        new.update(keep)
        flags, cache = [], {}
        for ref, title, sha, base in merged:
            flags += open_asks(ref)
            repo = ref.rpartition("#")[0]
            wf = deploy_wf(repo, cache) if sha else None
            if wf and base == default_branch(repo):  # a merge into another branch is not expected to deploy
                dep[ref] = dict(sha=sha, title=title, seen=0, wf=wf, t=time.time())
        unavailable = lookups_failed + deploy_check(dep, flags, cache)
        new["_deploy"] = dep
    except (RuntimeError, ValueError, KeyError, TypeError, AttributeError, OSError, re.error, subprocess.SubprocessError) as e:
        print(f"pr-watch: UNAVAILABLE: {type(e).__name__}: {e}", file=sys.stderr); return 1
    def send(cmd, m):
        try: return subprocess.run(cmd + [m], check=False, timeout=SEND_TIMEOUT).returncode == 0
        except (OSError, ValueError, subprocess.TimeoutExpired) as e: print(f"pr-watch: notify failed: {e}", file=sys.stderr); return False
    # flags first: FLAG_CMD, falling back to NOTIFY --urgent; a flag that fails both routes leaves state unwritten, so it is retried
    bad = sum(not ((FLAG and send(FLAG, m)) or send([NOTIFY, "--urgent"], m)) for m in flags)
    if bad:
        print(f"pr-watch: {bad} flag(s) failed; state not written, changes resend next run", file=sys.stderr); return 1
    # flags are out: state is written from here on. Digest lines that fail to send ride along in `_pending`.
    lines = pending + msgs
    os.environ.setdefault("BUS_SENDER", "pr-watch")
    rest, digest_failed = lines, False
    if lines:
        text, used, extra = digest_text(lines)
        digest_failed = not send(DIGEST, text)
        if not digest_failed: rest = ([extra] if extra else []) + lines[used:]  # lines cut at the boundary wait for the next run
    if len(rest) > PENDING_MAX:
        def dropped(line):
            m = DROPPED.match(line)
            if not m:
                return 1
            try:
                return int(m.group(1))
            except ValueError:
                return 1
        n = sum(dropped(l) for l in rest[:-PENDING_MAX + 1])
        rest = [f"+{n} older dropped"] + rest[-PENDING_MAX + 1:]
    if rest: new["_pending"] = rest
    if digest_failed:
        print("pr-watch: digest failed; lines carried in state, sent first next run", file=sys.stderr)
    tmp = None
    try:
        if parent: os.makedirs(parent, exist_ok=True)
        fd, tmp = tempfile.mkstemp(prefix=os.path.basename(STATE) + ".", suffix=".tmp", dir=parent or ".")
        with os.fdopen(fd, "w") as f: json.dump(new, f)
        os.replace(tmp, STATE)
    except BaseException as e:
        if tmp:
            try: os.unlink(tmp)
            except OSError: pass
        if isinstance(e, OSError):
            print(f"pr-watch: UNAVAILABLE: cannot write state: {e}", file=sys.stderr); return 1
        raise
    print(f"pr-watch: {sum(not k.startswith('_') for k in new)} open PRs, {len(msgs) + len(flags)} changes" + (" (first run, state written)" if old is None else ""))
    return 1 if digest_failed or unavailable else 0

if __name__ == "__main__":
    sys.exit(main())
