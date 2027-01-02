#!/usr/bin/env python3
"""end-turn, the one Stop hook: at most one block per turn, listing every fix at once, so one retry satisfies it (stop_hook_active ends it). A failing part is skipped; any other error lets the turn end.
Cleanup: Chrome tabs left open (more tabs_create_mcp than tabs_close_mcp calls, or a tab touched after the last close); servers/render workers/Chrome this session still owns (env CLAUDE_CODE_SESSION_ID in /proc/PID/environ, root override CRSS_PROC_ROOT; excused by a "kept running" line; MCP servers and the hook's ancestors are skipped); a turn that did work must end with "cleaned up:" or "kept running:", and its untracked scratch files and tmp/wip branches are named. A block for these adds paste-ready footer lines from this session's own processes and the crss sessions it started.
Settings come from env or a JSON object at END_TURN_CONFIG (default ~/.config/crss/end-turn.json); a missing one skips its part. END_TURN_LINT: command fed the same stdin, printing a Stop block JSON (run with END_TURN_UNCHANGED=1 when the turn changed nothing and asked nothing). END_TURN_ROWS: command printing one open row per line, id first, that this session can move now; pushed once per distinct id set. END_TURN_STATE: state dir. END_TURN_SESSION: session name, else tmux. END_TURN_ASK_LIST: what waits for the user's yes, named in the ask text.
A closing question or choice to the user with no numbered options asks for them, even when it is the only finding."""
import atexit, hashlib, json, os, re, shlex, shutil, signal, stat, subprocess, sys
_codex_tmp = None
def _drop_codex_tmp():
    global _codex_tmp
    if _codex_tmp:
        try:
            os.unlink(_codex_tmp)
        except OSError:
            pass
        _codex_tmp = None
atexit.register(_drop_codex_tmp)
WAIT = re.compile(r"\bwaiting (on|for) you\b|\b(please|need you to)\b.{0,60}\b(sign[- ]?in|log[- ]?in|2fa|(verification|login|2fa) code)\b|\b(sign[- ]?in|log[- ]?in|2fa|verification code) (is )?(needed|required|pending)\b|\b(tell me|let me know) when you(?! (want|need)\b)[^.!?\n]{0,40}\b(sign(ed)?|log(ged)?)[- ]?in\b|\b(sign|log)[- ]?in\b[^.!?\n]{0,30}\b(tell me|let me know)\b(?! (if|what|whether|when you (need|want))\b)|\b(tell me|let me know)\W{0,3}(signed|logged) in\b", re.I)
KEEP = re.compile(r"\bkept running\b|\bkeep(s|ing)? (it |them )?running\b|\brunning in the background\b|\bwill be notified\b|\buntil it (finishes|exits|completes)\b", re.I)
KEEP_NEG = re.compile(r"\b(?:no|not|nothing|never)\b[^.!?;\n,:]{0,80}\b(?:kept running|keep(?:s|ing)? (?:it |them )?running|running in the background|will be notified|until it (?:finishes|exits|completes))\b", re.I)
DONE = re.compile(r"^[\s>*_-]*(cleaned up:|kept running:|waiting on (the )?(operator|user))", re.I)
OPWAIT = re.compile(r"^(?:[^\S\n]|[>*_-])*waiting on (the )?(operator|user)\b", re.I | re.M)  # a DONE-style wait line: a form or signature is half filled
QUOTED = re.compile(r'''\\.|'[^']*'|"(?:[^"\\]|\\.)*"''', re.S)
BGCMD = re.compile(r"\bcrss spawn\b|\bcodex exec\b|\bagy\b|\bnohup\b|\bsetsid\b|(?<![&<>|])&(?![&>])")
ARG = r"""(?:'[^']*'|"(?:[^"\\]|\\.)*"|\S+)"""
BRANCH = re.compile(r"\bgit(?:\s+-C\s+(" + ARG + r"))?\s+(?:switch\s+-c|checkout\s+-b|branch)\s+(" + ARG + r")")
TMPB = re.compile(r"(?<![a-z])(tmp|temp|scratch|wip|throwaway)(?![a-z])", re.I)
SCRATCH = re.compile(r"^(tmp|temp|scratch)[-_.]|\.(tmp|temp|bak|orig|rej|swp)$|~$", re.I)  # prefix or suffix only: review 12-14 found word matches on real notes
CHROME = {"chrome", "chromium", "chromium-browser", "headless_shell", "chrome-headless-shell"}
SCRIPT = re.compile(r"^(render|probe|live_check).*\.(js|mjs|cjs)$")
KEYS = ("END_TURN_LINT", "END_TURN_ROWS", "END_TURN_STATE", "END_TURN_SESSION", "END_TURN_ASK_LIST")
ASK_LIST = "spend, credentials, force-push, deleting others' work, posting in the user's name"  # what still waits for a yes
ENDQ = re.compile(r"""\?[\s*_"')\]]*$""", re.M)
NUMBERED = re.compile(r"^[^\S\n]*(?:[-*+>][^\S\n]+)?(?:\*\*)?\(?\d[.)](?:\*\*)?\s+(.*)")
# foreground commands that change something: the turn is not a "changed nothing" one for the lint
CHANGED = re.compile(r"\bgh\s+(?:pr|issue|release|repo)\s+(?:merge|create|close|reopen|edit|comment|ready|delete)\b|\bgh\s+api\b[^;&|\n]*(?:-X|--method)\s*(?:POST|PATCH|PUT|DELETE)\b"
                     r"|\bgit\b[^;&|\n]*?\s(?:commit|push|merge|rebase|reset|revert|cherry-pick|tag)(?![-\w])|\bswarm\s+(?:add|drop)\b|\bcrss\s+(?:send|kill|reap)\b"
                     r"|\bsystemctl\b[^;&|\n]*\s(?:start|stop|restart|enable|disable)\b|(?:^|[;&|\n]\s*)(?:rm|mv|cp|tee|sed\s+-i)\s|--apply\b")
FENCED = re.compile(r"(```|~~~).*?(\1|\Z)", re.S)
MSG = "close your Chrome tabs (tabs_context_mcp, tabs_close_mcp) before you finish"
P = "mcp__claude-in-chrome__"
TOUCH = {"tabs_create_mcp", "navigate", "computer", "form_input", "javascript_tool", "find", "get_page_text", "read_page", "gif_creator", "resize_window", "upload_image", "file_upload", "read_console_messages", "read_network_requests", "shortcuts_execute"}

def chrome_actions(block):
    name = block.get("name")
    if not isinstance(name, str) or not name.startswith(P):
        return
    name = name[len(P):]
    if name != "browser_batch":
        yield name
        return
    params = block.get("input")
    actions = params.get("actions") if isinstance(params, dict) else None
    if isinstance(actions, str):
        try:
            actions = json.loads(actions)
        except ValueError:
            return
    if isinstance(actions, list):
        for action in actions:
            if isinstance(action, dict) and isinstance(action.get("name"), str):
                yield action["name"]

GONE = re.compile(r"is not in Claude's tab group|tab group no longer exists")

def errors(lines):
    out = {}
    for line in lines:
        if b'"is_error"' not in line:
            continue
        try:
            content = (json.loads(line).get("message") or {}).get("content")
        except (ValueError, AttributeError):
            continue
        for b in content if isinstance(content, list) else []:
            if isinstance(b, dict) and b.get("is_error") is True and isinstance(b.get("tool_use_id"), str):
                c = b.get("content")
                if isinstance(c, list):
                    c = " ".join(str(x.get("text", "")) for x in c if isinstance(x, dict))
                out[b["tool_use_id"]] = str(c)
    return out

def no_effect(block, failed):
    """A failed call changed no tab. A batch may have run some actions; a lost reply may have run anything; closing a tab that is already gone still counts as closed."""
    err = failed.get(block.get("id"))
    name = str(block.get("name"))
    if err is None or name == P + "browser_batch":
        return False
    if name == P + "tabs_close_mcp":
        return not GONE.search(err)
    return "may have happened" not in err

def tabs(h):
    balance = 0
    touched = waiting = False
    prefix = P.encode()
    try:
        with open(h["transcript_path"], "rb", buffering=1 << 20) as f:
            lines = list(f)
        failed = errors(lines)
        for line in lines:
            if prefix not in line or b'"tool_use"' not in line:
                if waiting or (balance <= 0 and not touched):
                    continue
                if b'"assistant"' not in line or b'"text"' not in line:
                    continue
            try:
                row = json.loads(line)
                content = (row.get("message") or {}).get("content")
            except (ValueError, AttributeError):
                continue
            if not isinstance(content, list):
                continue
            for block in content:
                if not isinstance(block, dict):
                    continue
                if block.get("type") == "text" and row.get("type") == "assistant":
                    text = block.get("text")
                    if isinstance(text, str) and (WAIT.search(text) or OPWAIT.search(text)):
                        waiting = True
                if block.get("type") != "tool_use" or no_effect(block, failed):
                    continue
                for name in chrome_actions(block):
                    if name == "tabs_close_mcp":
                        balance -= 1
                        touched = waiting = False
                    elif name in TOUCH:
                        if name == "tabs_create_mcp":
                            balance += 1
                        touched = True
                        waiting = False
        return (balance > 0 or touched) and not waiting
    except Exception:
        return False

def read_tail(path, n):
    with open(path, "rb") as f:
        f.seek(0, 2)
        f.seek(max(0, f.tell() - n))
        return f.read()

def last_said(h, tail=1 << 20):
    try:
        t = ""
        for line in read_tail(h["transcript_path"], tail).decode(errors="ignore").splitlines():
                try:
                    row = json.loads(line)
                    c = (row.get("message") or {}).get("content")
                except (ValueError, AttributeError):
                    continue  # also the cut first line
                if row.get("type") == "user" and not row.get("isMeta"):
                    t = ""
                if row.get("type") != "assistant":
                    continue
                for b in c if isinstance(c, list) else []:
                    if isinstance(b, dict) and b.get("type") == "text":
                        t += (b.get("text") or "") + "\n"
                    elif isinstance(b, dict) and b.get("type") == "tool_use":
                        t = ""
        return t
    except Exception:
        return ""

def turn_uses(h, tail=4 << 20):
    lines = read_tail(h["transcript_path"], tail).splitlines()
    uses = []
    failed, created, whole = set(), set(), False
    for line in reversed(lines):
        try:
            e = json.loads(line)
        except ValueError:
            continue
        if e.get("type") == "user" and e.get("isMeta"):
            continue
        c = (e.get("message") or {}).get("content")
        if e.get("type") == "user":
            if not isinstance(c, list) or not c or not all(isinstance(b, dict) and b.get("type") == "tool_result" for b in c):
                whole = True  # a Codex rollout never gets here, so its turn counts as changed
                break
        for b in c if isinstance(c, list) else []:
            if not isinstance(b, dict):
                continue
            if b.get("type") == "tool_use":
                uses.append(b)
            elif b.get("type") == "tool_result" and b.get("tool_use_id"):
                if b.get("is_error"):
                    failed.add(b["tool_use_id"])
                r = e.get("toolUseResult")
                if isinstance(r, dict) and r.get("type") == "create":  # "update" means the file was there before this turn
                    created.add(b["tool_use_id"])
    return uses, failed, created, whole

def command(b):
    return (b.get("input") or {}).get("command") or ""

def word(raw):
    try:
        p = shlex.split(raw)
        return p[0] if len(p) == 1 else raw
    except ValueError:
        return raw

def worked(uses, failed):
    bg = lambda b: (b.get("input") or {}).get("run_in_background")
    return any(b.get("name") in ("Edit", "Write", "NotebookEdit") or (b.get("name") == "Bash" and (bg(b) or BGCMD.search(QUOTED.sub(" ", command(b))))) or (b.get("name") == "Agent" and bg(b)) for b in uses if b.get("id") not in failed)

def changed(uses, failed):
    return worked(uses, failed) or any(b.get("name") == "Bash" and CHANGED.search(QUOTED.sub(" ", command(b))) for b in uses if b.get("id") not in failed)

def git(d, *a):
    return subprocess.run(["git", "-c", "core.fsmonitor=false", "-c", "core.hooksPath=/dev/null", "-c", "log.showSignature=false", "-C", d] + list(a), capture_output=True, text=True, errors="replace", timeout=2).stdout.strip()

def contract(h, msg, turn):
    try:
        uses, failed, created, _ = turn
        why, left = [], []
        work = worked(uses, failed)
        last_line = msg.rstrip().rsplit("\n", 1)[-1]
        if work and not DONE.match(last_line):
            why.append("end the turn with a 'cleaned up: <what you removed>' line (or 'kept running: <pid, reason>')")
        for b in uses:
            fp = (b.get("input") or {}).get("file_path") or ""
            try:
                if b.get("id") in failed:
                    continue
                if (b.get("name") == "Write" and b.get("id") in created and fp.startswith("/") and not fp.startswith("/tmp/claude-") and SCRATCH.search(os.path.basename(fp)) and os.path.exists(fp) and git(os.path.dirname(fp), "ls-files", "--others", "--exclude-standard", "--", fp)):
                    left.append("rm " + shlex.quote(fp))
                if b.get("name") != "Bash":
                    continue
                cmd = command(b)
                quoted = [(m.start(), m.end()) for m in QUOTED.finditer(cmd)]
                for m in BRANCH.finditer(cmd):
                    if any(a <= m.start() < z for a, z in quoted):
                        continue
                    d = word(m.group(1)) if m.group(1) else ""
                    n = word(m.group(2))
                    if n.startswith("-"):
                        continue
                    d = os.path.abspath(os.path.join(h.get("cwd") or "/", d))
                    if TMPB.search(n) and git(d, "rev-parse", "--verify", "-q", "refs/heads/" + n):
                        k = git(d, "rev-list", "--count", n, "--not", "--remotes")
                        suggestion = f"git -C {shlex.quote(d)} branch -d {shlex.quote(n)}"
                        if k not in ("", "0"):
                            suggestion += f" ({k} commits on no remote: keep it if they matter)"
                        left.append(suggestion)
            except Exception:
                pass
        if left:
            why.append("new untracked files or branches from this turn that look like scratch; check each and remove it if it is: " + "; ".join(dict.fromkeys(left)))
        return why
    except Exception:
        return []

def rd(root, pid, n):
    return open("%s/%s/%s" % (root, pid, n), "rb").read()

def proc_root():
    """/proc to scan, or a test fake under /tmp: anything else (an env-named path walked with ../) must not reach other files."""
    root = os.environ.get("CRSS_PROC_ROOT", "/proc")
    try:
        rp = os.path.realpath(root)
    except OSError:
        return "/proc"
    allow = [os.path.realpath(k) for k in (os.environ.get(x) for x in ("TMPDIR", "TMP", "TEMP")) if k]
    if rp == "/proc" or rp.startswith("/tmp") or any(rp == a or rp.startswith(a + os.sep) for a in allow):
        return root
    return "/proc"


def procs(sid):
    try:
        root, pp, av, tag, foreign = proc_root(), {}, {}, set(), set()
        for d in os.listdir(root):
            if not d.isdigit():
                continue
            try:
                pp[d] = rd(root, d, "stat").decode(errors="ignore").rsplit(")", 1)[1].split()[1]
                av[d] = [x.decode(errors="ignore") for x in rd(root, d, "cmdline").split(b"\0") if x]
                if len(av[d]) == 1 and " " in av[d][0]:
                    av[d] = av[d][0].split()  # Chrome rewrites its argv into one space-joined string
                ids = [v for v in rd(root, d, "environ").split(b"\0") if v.startswith(b"CLAUDE_CODE_SESSION_ID=")]
                if b"CLAUDE_CODE_SESSION_ID=" + sid.encode() in ids:
                    tag.add(d)
                elif ids:
                    foreign.add(d)
            except Exception:
                pass  # gone, or another user's process
        def up(p):
            seen = set()
            while p in pp and p != "1" and p not in seen:
                seen.add(p)
                yield p
                p = pp[p]
        def comm(p):
            try:
                return rd(root, p, "comm").strip()
            except OSError:
                return b""
        me, claude = str(os.getpid()), os.environ.get("CLAUDE_PID")
        anc = set(up(me))
        skip = set()
        for p in up(me):
            if claude is None and comm(p) == b"claude":
                claude = p
        def match(a):
            b = [os.path.basename(x) for x in a[:3]]
            if not b:
                return False
            if b[0] in CHROME:
                return not any(x.startswith("--type=") for x in a)
            if b[0].startswith("python") and a[1:3] == ["-m", "http.server"] or "http-server" in b[:2] or "vite" in b[:2]:
                return True
            if b[0] in ("node", "nodejs"):
                sc = next((x for x in b[1:] if not x.startswith("-")), "")
                return bool(SCRIPT.match(sc)) or "--serve" in a
            return False
        for p in pp:  # direct non-shell children are MCP servers, but not a server exec'd by a Bash tool
            if pp[p] == claude and comm(p) not in (b"bash", b"sh", b"zsh", b"dash") and not match(av.get(p, [])):
                skip.add(p)
        skipped = lambda p: p in anc or any(q in skip for q in up(p))
        kids = {}
        for p in pp:
            kids.setdefault(pp[p], []).append(p)
        hit = set()
        for p in pp:
            if p in tag and match(av.get(p, [])) and not skipped(p):
                hit.add(p)
            elif p not in tag and p not in foreign and av.get(p) and os.path.basename(av[p][0]) in CHROME and match(av[p]):
                # Chrome hides its tag: charge the tagged parent, but never past another session's process (a nested claude is tagged ours)
                t = next((q for q in up(p) if q in tag or q in foreign), None)
                if t in foreign:
                    t = None
                if t is None and any(c in tag for c in kids.get(p, ())):
                    t = p  # `google-chrome ... &`: the shell is gone, but Chrome's helper children keep the tag
                if t and not skipped(t):
                    hit.add(t)
        roots = [p for p in sorted(hit, key=int) if not any(q in hit for q in list(up(p))[1:])]
        return [(p, " ".join(av.get(p, []))[:60]) for p in roots]
    except Exception:
        return []  # no /proc (macOS) or a race: never cost the tab check

def part(f, default=None):
    try:
        return f()
    except Exception:
        return default

def config():
    path = os.environ.get("END_TURN_CONFIG") or os.path.expanduser("~/.config/crss/end-turn.json")
    def load():
        with open(path) as f:
            return {k: v for k, v in json.load(f).items() if k in KEYS and isinstance(v, str)}
    cfg = part(load, {})
    cfg.update((k, os.environ[k]) for k in KEYS if k in os.environ)
    return cfg

def run(cmd, timeout, data="", **env):
    """stdout of a command, "" unless it exits 0; a str runs in a shell, in its own group so a timeout kills all of it."""
    p = subprocess.Popen(cmd, shell=isinstance(cmd, str), stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL,
                         text=True, errors="replace", start_new_session=True, env={**os.environ, **env})
    try:
        out = p.communicate(data, timeout=timeout)[0]
    except BaseException:
        part(lambda: os.killpg(p.pid, signal.SIGKILL))
        raise
    return out if p.returncode == 0 else ""

def claudes():
    """(headless, nested): is the agent running this hook a claude -p or codex exec one, and does another claude sit above it."""
    root = proc_root()
    def chain(p):
        seen = set()
        while p and p not in ("0", "1") and p not in seen:
            seen.add(p)
            yield p
            p = part(lambda: rd(root, p, "stat").decode(errors="ignore").rsplit(")", 1)[1].split()[1])
    def cmdline(p):
        return part(lambda: rd(root, p, "cmdline").split(b"\0"), [])
    up = [(p, part(lambda: rd(root, p, "comm").strip())) for p in chain(str(os.getpid()))]
    agent = next(((p, c) for p, c in up if c in (b"claude", b"codex")), None)  # the nearest one runs this hook
    codex_exec = bool(agent) and agent[1] == b"codex" and b"exec" in cmdline(agent[0])
    found = [p for p, c in up if c == b"claude"]
    if not found and os.environ.get("CLAUDE_PID", "").isdigit():
        first = os.environ["CLAUDE_PID"]
        found = [first] + [p for p in list(chain(first))[1:] if part(lambda: rd(root, p, "comm").strip()) == b"claude"]
    args = cmdline(found[0]) if found else []
    return codex_exec or b"-p" in args or b"--print" in args, len(found) > 1

def session(cfg):
    if "END_TURN_SESSION" not in cfg and claudes()[1]:
        return ""  # a claude started from a session inherits its AH_SESSION and tmux pane: that name is not ours
    name = cfg.get("END_TURN_SESSION", os.environ.get("AH_SESSION"))
    if name is None and os.environ.get("TMUX"):
        pane = os.environ.get("TMUX_PANE")
        name = run(["tmux", "display-message", "-p"] + (["-t", pane] if pane else []) + ["#S"], 1).strip()
    name = name or ""
    return name[3:] if name.startswith("ah_") else name

def lint(cfg, raw, unchanged):
    if not cfg.get("END_TURN_LINT"):
        return []
    out = run(cfg["END_TURN_LINT"], 2, raw, END_TURN_UNCHANGED="1" if unchanged else "")
    d = json.loads(out) if out.strip() else {}
    r = d.get("reason")
    return [r] if d.get("decision") == "block" and isinstance(r, str) and r else []

def keep_going(cfg, sess, sid):
    if not cfg.get("END_TURN_ROWS") or not sess:
        return []
    rows = [r.strip() for r in run(cfg["END_TURN_ROWS"], 2, END_TURN_SESSION=sess).splitlines() if r.strip()]
    if not rows:
        return []
    state = cfg.get("END_TURN_STATE") or os.path.join(os.environ.get("XDG_STATE_HOME") or os.path.expanduser("~/.local/state"), "end-turn")
    mark = hashlib.sha1("\n".join(sorted({r.split()[0] for r in rows})).encode()).hexdigest()[:16]
    name = "rows-" + re.sub(r"[^\w.-]", "_", sid or sess)[:120]
    try:
        os.makedirs(state, mode=0o700, exist_ok=True)
        dfd = os.open(state, os.O_RDONLY | getattr(os, "O_DIRECTORY", 0) | getattr(os, "O_NOFOLLOW", 0))
    except OSError:
        return []
    try:
        try:
            fd = os.open(name, os.O_RDONLY | getattr(os, "O_NOFOLLOW", 0) | getattr(os, "O_NONBLOCK", 0), dir_fd=dfd)
        except FileNotFoundError:
            fd = None
        except OSError:
            return []
        if fd is not None:
            try:
                if not stat.S_ISREG(os.fstat(fd).st_mode):
                    return []
                with os.fdopen(fd, "r", errors="replace") as f:
                    fd = None
                    if mark in f.read().split():
                        return []
            finally:
                if fd is not None:
                    os.close(fd)
        try:
            fd = os.open(name, os.O_WRONLY | os.O_CREAT | os.O_APPEND | getattr(os, "O_NOFOLLOW", 0) | getattr(os, "O_NONBLOCK", 0), 0o600, dir_fd=dfd)
        except OSError:
            return []
        with os.fdopen(fd, "a") as f:
            if stat.S_ISREG(os.fstat(f.fileno()).st_mode):
                f.write(mark + "\n")
    finally:
        os.close(dfd)
    more = " (and %d more)" % (len(rows) - 8) if len(rows) > 8 else ""
    return ["keep going: these open rows can move now, take the next step on each before you end: " + " | ".join(r[:140] for r in rows[:8]) + more]

def children(sess):
    crss = shutil.which("crss") or os.path.expanduser("~/.local/bin/crss")
    rows = json.loads(run([crss, "ls", "--json"], 3) or "[]")
    return [(r["name"], r.get("status")) for r in rows if r.get("by") == sess and r.get("status") != "down"]

def paste_ready(sess, ps):
    kids = part(lambda: children(sess), []) if sess else []
    keep = ["%s <why %s stays>" % x for x in ps[:8]] + ["%s <%s: why it stays>" % k for k in kids[:8]]
    out = "\npaste-ready last line once the above is done:\ncleaned up: <what you removed%s>" % ("" if keep else ", or nothing left behind")
    return out + ("\nor: kept running: " + "; ".join(keep) if keep else "")

def asks(msg):
    text = FENCED.sub(" ", msg)
    return bool(ENDQ.search(text) or WAIT.search(text) or OPWAIT.search(text))

CHOICE = re.compile(r"\b(?:tell me|let me know) (?:which|whether (?:i\b|we\b|to\b|you(?:'d)? (?:want|would like|prefer))|if you(?:'d)? (?:want|would like|prefer) (?:me|us) to(?! \w+ any))\b|(?<!was )\byour call[.!?:]*$", re.I)
# only a question that plainly asks the user to decide; "make sense?" or a question they asked, repeated, needs nothing
DECIDE = re.compile(r"\b(?:should (?:i|we)|shall (?:i|we)|may i|can i|do you|would you|will you|want me|you want|you(?:'d)? (?:like|prefer)|which|prefer|ok(?:ay)? (?:to|if)|or (?:should|leave|keep|hold|wait|not))\b"
                    r"|(?:^|[.!:;]\s+)(?:merge|deploy|ship|delete|push|run|proceed|go ahead|continue|apply|keep|drop|send|publish|land|restart)\b[^.!?]*\?|\bok(?:ay)?\?", re.I)
COURTESY = re.compile(r"\b(?:anything else|any (?:other |more )?questions)\b", re.I)
INLINE = re.compile(r"(?<![\w.%#])\(?1\)?(?![\w%]|\.\d).*(?<![\w.%#])\(?2\)?(?![\w%]|\.\d)")  # "reply 1 to merge or 2 to hold"
DID = re.compile(r"[*_`]*(?:\w+ed|built|ran|wrote|made|sent|found|done|got|took|kept|left)\b", re.I)  # a list of work done, not of options

def wants_options(msg):
    """True when the closing line puts a decision to the user and no numbered options are offered for it. Conservative: when unsure, False."""
    lines = [re.sub(r'`[^`\n]*`|"[^"\n]*"|https?://\S+', " ", l).strip() for l in FENCED.sub(" ", msg)[-1500:].split("\n")]
    lines = [l for l in lines if l and not l.startswith(">") and not re.match(r"^[\s>*_-]*(?:cleaned up:|kept running:)", l, re.I)]
    if not lines:
        return False
    last = lines[-1]
    if NUMBERED.match(last) or COURTESY.search(last) or INLINE.search(last) or not (CHOICE.search(last) or (ENDQ.search(last) and DECIDE.search(last))):
        return False
    # options may be wrapped, bulleted or fenced, so look at every numbered line of the closing block
    items = [m.group(1) for m in map(NUMBERED.match, msg[-2500:].split("\n")) if m]
    return len(items) < 2 or all(DID.match(i) for i in items)

def norm_text(b):
    t = b.get("text") if isinstance(b, dict) else None
    return t if isinstance(t, str) else ""

def norm_blocks(content):
    out = []
    for b in content if isinstance(content, list) else []:
        if not isinstance(b, dict):
            continue
        k = b.get("type")
        if k in ("input_text", "output_text"):
            out.append({"type": "text", "text": norm_text(b)})
        elif k == "input_image":
            out.append({"type": "image"})
        else:
            out.append({"type": k})
    return out

def norm(path):
    """A Codex rollout JSONL (envelope records) read as a Claude transcript: same checks, Claude files untouched."""
    if not path:
        return None
    try:
        with open(path, "rb") as f:
            head = f.read(65536)
        first = head.split(b"\n", 1)[0]
        try:
            probe = json.loads(first)
        except ValueError:
            return None
        if not isinstance(probe, dict) or not isinstance(probe.get("payload"), dict):
            return None
    except OSError:
        return None
    import tempfile
    fd, tmp = tempfile.mkstemp(prefix="end-turn-codex-", suffix=".jsonl")
    status = {}
    def emit(row):
        os.write(fd, (json.dumps(row) + "\n").encode())
    try:
        with open(path, "rb") as f:
            for raw in f:
                try:
                    r = json.loads(raw)
                except ValueError:
                    continue
                py = r.get("payload") if isinstance(r, dict) else None
                if not isinstance(py, dict):
                    continue
                k = py.get("type")
                if k == "message":
                    role = py.get("role")
                    if role in ("assistant", "user", "developer"):
                        emit({"type": role, "message": {"content": norm_blocks(py.get("content"))}})
                elif k in ("custom_tool_call", "function_call"):
                    cid = py.get("call_id") or py.get("id")
                    status[cid] = py.get("status")
                    inp = py.get("input")
                    if k == "function_call":
                        try:
                            inp = json.loads(py.get("arguments")) if isinstance(py.get("arguments"), str) else py.get("arguments")
                        except ValueError:
                            inp = {}
                    if not isinstance(inp, dict):
                        inp = {}
                    emit({"type": "assistant", "message": {"content": [{"type": "tool_use", "id": cid or py.get("id"), "name": py.get("name"), "input": inp}]}})
                elif k in ("custom_tool_call_output", "function_call_output"):
                    op = py.get("output")
                    if isinstance(op, list):
                        text = "\n".join(norm_text(b) for b in op if isinstance(b, dict))[:20000]
                    elif isinstance(op, str):
                        text = op[:20000]
                    else:
                        text = ""
                    err = status.get(py.get("call_id")) not in (None, "completed", "success")
                    emit({"type": "user", "message": {"content": [{"type": "tool_result", "tool_use_id": py.get("call_id"), "content": text, "is_error": err}]}})
                elif k == "task_complete" and r.get("type") == "event_msg":
                    last = py.get("last_agent_message")
                    if isinstance(last, str) and last:
                        emit({"type": "assistant", "message": {"content": [{"type": "text", "text": last}]}})
        os.close(fd)
        global _codex_tmp
        _codex_tmp = tmp
        return tmp
    except Exception:
        part(lambda: os.close(fd))
        part(lambda: os.unlink(tmp))
        return None

def transcript_contained(path):
    """The hook's transcript_path comes from its stdin JSON: keep reads inside $HOME, the cwd, /tmp."""
    try:
        rp = os.path.realpath(path)
    except OSError:
        return False
    roots = [os.path.realpath(os.path.expanduser("~")), os.path.realpath(os.getcwd()), os.path.realpath("/tmp")]
    for k in ("TMPDIR", "TMP", "TEMP"):
        v = os.environ.get(k)
        if v:
            roots.append(os.path.realpath(v))
    return any(rp == r or rp.startswith(r + os.sep) for r in roots)


def main():
    why, headless = [], False
    def block(ps=(), sess="", footer=False):
        if why:
            reason = "; and ".join(why)
            if footer or ps:
                reason += part(lambda: paste_ready(sess, ps), "")
            if headless:  # only the last message is read: a short retry would replace the answer
                reason += "; only your last message is read in this run, so end by giving your full final answer again, with the fix"
            print(json.dumps({"decision": "block", "reason": reason}), flush=True)
    def late(*_):  # out of time: hand over what was found so far
        part(block)
        _drop_codex_tmp()
        os._exit(0)
    try:
        signal.signal(signal.SIGALRM, late)
        signal.alarm(12)
        raw = sys.stdin.read()
        h = json.loads(raw)
        tp = h.get("transcript_path")
        if not isinstance(tp, str) or not transcript_contained(tp):
            tp = None
            h["transcript_path"] = None
        tp = part(lambda: norm(tp))
        if tp:
            h["transcript_path"] = tp
        if h.get("stop_hook_active"):
            return
        full = h.get("last_assistant_message") or last_said(h)  # before any check reads the closing lines
        msg = full[-1500:]
        turn = part(lambda: turn_uses(h))
        cfg = part(config, {})
        headless = part(lambda: claudes()[0], False)  # -p output is read by a program: no rows, children or options
        sess = "" if headless else part(lambda: session(cfg), "")
        ps, footer = [], False
        waiting = WAIT.search(msg) or WAIT.search(last_said(h)[-1500:])  # also across split text blocks
        unchanged = bool(turn and turn[3] and not changed(turn[0], turn[1]) and full and not asks(full))
        why += part(lambda: lint(cfg, raw, unchanged), [])  # first: the slow parts below must not cost its findings
        if not waiting:  # mid-task, waiting on the operator: keep the tabs and processes
            opwait_close = OPWAIT.search(msg.rstrip().rsplit("\n", 1)[-1])
            if tabs(h) and not opwait_close:
                why.append(MSG)
            left = contract(h, full, turn) if turn else []
            why += left
            footer = bool(left)
            ps = procs(h["session_id"]) if h.get("session_id") and not (KEEP.search(msg) and not KEEP_NEG.search(msg)) else []
            if ps:
                why.append("still running from this session: %s; kill by PID (kill %s) before you finish, or say \"kept running\" and why if they must stay" % ("; ".join("%s %s" % x for x in ps[:8]), " ".join(p for p, _ in ps[:8])))
        why += part(lambda: keep_going(cfg, sess, h.get("session_id")), [])
        if not (headless or waiting or OPWAIT.search(msg)) and part(lambda: wants_options(full), False):
            why.append("your message leaves something open: unless it is on the ask list (%s), a new gate, a held message or a choice the user asked to make, start or queue it now and say what you decided; if it is, give numbered reply options, recommended first" % (cfg.get("END_TURN_ASK_LIST") or ASK_LIST))
        block(ps, sess, footer)
    except Exception:
        pass  # never break a session's stop

main()
