#!/usr/bin/env python3
"""Claude's own files, read for crss: session records (~/.claude/sessions/PID.json) and transcripts
(~/.claude/projects/*/SID.jsonl). A missing, half-written or odd file is skipped; it never hides the others.

  index STATE SID...       lines KEY US ID US VALUE: B id -> crss name (every env file); P transcript path, T title (given ids)
  live                     PID SID STATUS (tabs) of every running claude (Desktop- and SDK-started too)
  live-sid SID [WT]        pid of a running claude with this session id, or working inside WT (the recorded id can be old)
  others HOURS TMP SIDS    transcripts with none of SIDS, newest first: SID STATE AGE PID:STATUS ENTRYPOINT DIR TITLE (tabs)
  title FILE               latest custom title, else latest AI title
  ended FILE               exit 0 when the turn is over: the last real message is an assistant one with stop_reason end_turn
  last FILE                text of the answer that ended the turn; exit 1 while the turn is not over
  open FILE MINUTES        exit 0 when a prompt came from the Claude app in the last MINUTES, else 1
  usage FILE               TIME TOKENS TTL (tabs): last real message, context of the last answer, its cache life
  pane                     a captured pane (tmux -p -e, on stdin) as plain text, without the reply Claude suggests in its input box
  trust DIR                accept the folder-trust dialog for DIR in ~/.claude.json
"""
import calendar, json, os, re, signal, subprocess, sys, tempfile, time

signal.signal(signal.SIGPIPE, signal.SIG_DFL)
HOME = os.path.expanduser("~")
SESSIONS = f"{HOME}/.claude/sessions"
PROJECTS = f"{HOME}/.claude/projects"
UUID = re.compile(r"[0-9a-f]{8}(-[0-9a-f]{4}){3}-[0-9a-f]{12}")


def listdir(path):
    try:
        return sorted(os.listdir(path))
    except OSError:
        return []


CONTROLS = r"\u061c\u200e\u200f\u2028\u2029\u202a-\u202e\u2066-\u2069"


def text(v):
    """A field as one line of text; an absent one is empty."""
    if v is None:
        return ""
    if not isinstance(v, str):
        v = json.dumps(v, separators=(",", ":"))
    return re.sub(r"[\x00-\x1f\x7f-\x9f" + CONTROLS + r"]", " ", v)


def obj(raw):
    try:
        j = json.loads(raw)
    except (ValueError, RecursionError):
        return None
    return j if isinstance(j, dict) else None


def sub(j, key):
    """j[key] when it is an object, else an empty one."""
    v = j.get(key) if isinstance(j, dict) else None
    return v if isinstance(v, dict) else {}


# --- session records ---

def records():
    """(pid, record) of every session record whose process runs."""
    for name in listdir(SESSIONS):
        if not os.path.isfile(f"{SESSIONS}/{name}"):
            continue
        try:
            with open(f"{SESSIONS}/{name}", errors="replace") as fh:
                j = obj(fh.read())
        except OSError:
            continue
        pid = str(j.get("pid")) if j and name.endswith(".json") else ""
        if not re.fullmatch(r"[1-9][0-9]*", pid):
            continue
        try:
            os.kill(int(pid), 0)
        except (OSError, OverflowError):  # OverflowError: too large for a C long
            continue
        # a record left by an unclean stop may name a pid since reused: when it has procStart, it must match
        if j.get("procStart") not in (None, "") and str(j["procStart"]) != started(pid):
            continue
        yield pid, j


def cmd_live():
    for pid, j in records():
        print(pid, text(j.get("sessionId")), "?" if j.get("status") is None else text(j["status"]), sep="\t")


def started(pid):
    try:
        with open(f"/proc/{pid}/stat", errors="replace") as fh:
            return fh.read().rpartition(")")[2].split()[19]
    except (OSError, IndexError):
        return ""


def cmd_live_sid(sid, wt=""):
    wt = os.path.realpath(wt) + "/" if wt else ""
    for pid, j in records():
        cwd = j.get("cwd")
        same = bool(sid) and j.get("sessionId") == sid
        inside = bool(wt) and isinstance(cwd, str) and (os.path.realpath(cwd) + "/").startswith(wt)
        if not same and not inside:
            continue
        print(pid)
        return


# --- transcripts ---

def tail(path, n=400):
    """The last n lines as bytes; a last line still being written counts as one."""
    parts, seen = [], 0
    try:
        if not os.path.isfile(path):
            return []
        with open(path, "rb") as fh:
            pos = fh.seek(0, 2)
            while pos > 0 and seen <= n:
                step = min(262144, pos)
                pos -= step
                fh.seek(pos)
                parts.append(fh.read(step))
                seen += parts[-1].count(b"\n")
    except OSError:
        return []
    lines = b"".join(reversed(parts)).split(b"\n")
    if not lines[-1]:
        lines.pop()
    return lines[-n:]


TITLE_LINES = (b'{"type":"custom-title"', b'{"type":"ai-title"')


def title(path):
    """Latest custom title in a transcript, else its latest AI title; read back from the end."""
    ai = ""
    try:
        if not os.path.isfile(path):
            return ""
        with open(path, "rb") as fh:
            pos, carry = fh.seek(0, 2), b""
            while pos > 0:
                step = min(262144, pos)
                pos -= step
                fh.seek(pos)
                parts = (fh.read(step) + carry).split(b"\n")
                carry = parts.pop(0) if pos > 0 else b""
                for raw in reversed(parts):
                    if raw.startswith(TITLE_LINES):
                        j = obj(raw.decode(errors="replace")) or {}
                        if j.get("customTitle"):
                            return text(j["customTitle"])
                        ai = ai or text(j.get("aiTitle") or None)
    except OSError:
        return ""
    return ai


def real(j):
    """A message of the conversation: not metadata, a sub-agent's (sidechain) one or a local command's lines."""
    if not j or j.get("isSidechain") is True:
        return False
    if j.get("type") != "assistant" and (j.get("type") != "user" or j.get("isMeta") is True):
        return False
    c = sub(j, "message").get("content")
    return not (isinstance(c, str) and c.startswith(("<command-name>", "<local-command-stdout>")))


def last_real(lines):
    return next((j for raw in reversed(lines[-200:]) if real(j := obj(raw.decode(errors="replace")))), None)


def over(j):
    return bool(j) and j.get("type") == "assistant" and sub(j, "message").get("stop_reason") == "end_turn"


def when(j):
    """Epoch seconds of a message, 0 when it has no usable timestamp."""
    try:
        return calendar.timegm(time.strptime(re.sub(r"\.[0-9]+Z$", "Z", text(j.get("timestamp"))), "%Y-%m-%dT%H:%M:%SZ"))
    except ValueError:
        return 0


def cmd_title(path):
    print(title(path))


def cmd_ended(path):
    lines = tail(path, 200)
    # a half-written last line would be skipped and an older message read: not known to be over
    if not os.path.isfile(path):
        return 1
    with open(path, "rb") as fh:
        if fh.seek(0, 2):
            fh.seek(-1, 2)
            if fh.read(1) != b"\n":
                return 1
    return 0 if over(last_real(lines)) else 1


def cmd_last(path):
    if cmd_ended(path):
        return 1
    msgs = [j for raw in tail(path) if real(j := obj(raw.decode(errors="replace")))]
    if not msgs or not over(msgs[-1]):  # a new message came in since that check
        return 1
    mid, out = sub(msgs[-1], "message").get("id"), []
    for j in reversed(msgs):  # one record per content block, all with the message's id
        m = sub(j, "message")
        if j is not msgs[-1] and (mid is None or m.get("id") != mid
                                 or m.get("stop_reason") == "end_turn" and isinstance(m.get("content"), str)):
            break  # a second message sharing the id is another message, not this answer's blocks
        c = m.get("content")
        blocks = [{"type": "text", "text": c}] if isinstance(c, str) else c if isinstance(c, list) else []
        out[:0] = [b["text"] for b in blocks if isinstance(b, dict) and b.get("type") == "text" and isinstance(b.get("text"), str)]
    if out:
        print("\n".join(out))


def cmd_open(path, minutes):
    for raw in reversed(tail(path, 4000)):
        if b'"promptSource"' not in raw:
            continue
        j = obj(raw.decode(errors="replace")) or {}
        if j.get("type") != "user" or sub(j, "origin").get("kind") != "human":
            continue
        if time.time() - when(j) > int(minutes) * 60:
            break
        if "queueSkipSlashCommands" in j:  # CLI 2.1.354 writes this key on prompts sent from the app only
            return 0
    return 1


def cmd_usage(path):
    msgs = [j for raw in tail(path) if (j := obj(raw.decode(errors="replace")))]
    t = next((w for j in reversed(msgs) if real(j) and (w := when(j))), 0) or int(os.path.getmtime(path))
    use = {}
    for j in reversed(msgs):  # the last answer since the last compact
        if j.get("subtype") == "compact_boundary":
            break
        if j.get("type") == "assistant" and j.get("isSidechain") is not True and isinstance(sub(j, "message").get("usage"), dict):
            use = j["message"]["usage"]
            break

    def num(d, key):
        v = d.get(key)
        return int(v) if isinstance(v, (int, float)) and not isinstance(v, bool) else 0

    tokens = sum(num(use, k) for k in ("input_tokens", "cache_read_input_tokens", "cache_creation_input_tokens"))
    made = sub(use, "cache_creation")
    five = num(made, "ephemeral_5m_input_tokens") > 0 and num(made, "ephemeral_1h_input_tokens") == 0
    print(t, tokens, "5m" if five else "1h", sep="\t")


def cmd_index(state, *sids):
    names = {}
    for name in listdir(state):
        path = f"{state}/{name}"
        if not name.endswith(".env") or os.path.islink(path) or not os.path.isfile(path):
            continue
        try:
            with open(path, errors="replace") as fh:
                for sid in re.findall(r"^SID=(.+)$", fh.read(), re.M):
                    names.setdefault(sid, name[:-4])
        except OSError:
            continue
    for sid, name in names.items():
        print("B", sid, name, sep="\x1f")
    want = {f"{s}.jsonl": s for s in sids if s}
    for folder in listdir(PROJECTS) if want else ():
        for f in want.keys() & set(listdir(f"{PROJECTS}/{folder}")):
            sid, path = want.pop(f), f"{PROJECTS}/{folder}/{f}"
            print("P", sid, path, sep="\x1f")
            if t := title(path):
                print("T", sid, t, sep="\x1f")


# STATE is live (a running claude has the id, or the last message is under 2 minutes old), ended (over()) or
# cut (a prompt or a tool call left unanswered). AGE is the last message's: the app appends metadata to old files.
def cmd_others(hours, tmp, known):
    now, span = int(time.time()), int(hours) * 3600
    running = {text(j.get("sessionId")): f"{pid}:{'?' if j.get('status') is None else text(j['status'])}" for pid, j in records()}
    skip, rows = set(known.split()), []
    for folder in listdir(PROJECTS):
        if os.path.islink(f"{PROJECTS}/{folder}"):
            continue
        for name in listdir(f"{PROJECTS}/{folder}"):  # not SID/subagents/*.jsonl
            sid, path = name[:-6], f"{PROJECTS}/{folder}/{name}"
            if not name.endswith(".jsonl") or not UUID.fullmatch(sid) or sid in skip or os.path.islink(path):
                continue
            try:
                mtime = int(os.path.getmtime(path))
            except OSError:
                continue
            if now - mtime >= span:
                continue
            lines = tail(path)
            j = last_real(lines)
            age = now - (when(j) or mtime) if j else span + 1
            if age > span:
                continue
            entry, cwd = text(j.get("entrypoint")) or "-", text(j.get("cwd")) or "-"
            # headless runs and temp folders are noise unless asked for
            if not tmp and (entry == "sdk-cli" or re.match(r"(/private|/var)?/tmp(/|$)", cwd) or re.search(r"/scratchpad(/|$)", cwd)):
                continue
            st = "live" if sid in running or age < 120 else "ended" if over(j) else "cut"
            rows.append((age, sid, st, running.get(sid, "-"), entry, cwd, title(path)))
    for age, sid, st, *rest in sorted(rows):
        print(sid, st, age, *rest, sep="\t")


# --- folder trust ---

def cmd_trust(folder):
    """A worktree's trust is keyed by its main repo root, and running claudes rewrite the file: re-read until it holds."""
    path = f"{HOME}/.claude.json"
    keys = {folder}
    def git(*args):
        return subprocess.run(["git", "-c", "core.fsmonitor=false", "-c", "core.hooksPath=/dev/null", "-c", "log.showSignature=false",
                               "-C", folder, *args], capture_output=True, text=True, errors="replace").stdout.removesuffix("\n")
    common = git("rev-parse", "--path-format=absolute", "--git-common-dir")
    if common.endswith("/.git"):
        root, top = os.path.dirname(common), git("rev-parse", "--show-toplevel")
        # a .git file can name any repo: trust its root only if folder is in that repo or in a worktree it lists
        known = [root] + [x[9:] for x in git("worktree", "list", "--porcelain").split("\n") if x.startswith("worktree ")]
        if top and os.path.realpath(top) in map(os.path.realpath, known):
            keys.add(root)
    for _ in range(6):
        try:
            if os.path.exists(path) and not os.path.isfile(path):
                time.sleep(0.5)
                continue
            with open(path) as fh:
                j = json.load(fh)
            projs = j.setdefault("projects", {})
            todo = [k for k in keys if not projs.setdefault(k, {}).get("hasTrustDialogAccepted")]
            if not todo:
                return 0
            for k in todo:
                projs[k]["hasTrustDialogAccepted"] = True
        except (OSError, ValueError, AttributeError, TypeError):  # missing, odd or caught mid-write: never overwrite what we can't read
            time.sleep(0.5)
            continue
        mode = os.stat(path).st_mode & 0o777 if os.path.exists(path) else 0o600
        fd, new = tempfile.mkstemp(prefix=".claude.json.crss.", dir=HOME)
        try:
            with os.fdopen(fd, "w") as fh:
                json.dump(j, fh, indent=2)
            os.chmod(new, mode)
            os.replace(new, path)
        except BaseException:
            os.unlink(new)
            raise
        time.sleep(0.5)
    return 1


# --- pane ---

CODE = re.compile(
    r"(?:\x1b\[|\x9b)([0-9;:?<=>]*[ -/]*)([@-~])"
    r"|(?:\x1b[\]P^_X]|[\x90\x98\x9d\x9e\x9f])[\s\S]*?(?:\x07|\x1b\\|\x9c|(?=\x1b)|$)"
    r"|\x1b[ -/]*[0-~]"
    r"|([^\x1b\x80-\x9f]+)"
)


def undim(line, dim):
    """(the line without colour codes, the same without its dim text, whether dim is still on at its end)."""
    whole = kept = ""
    for codes, end, chars in CODE.findall(line):
        chars = re.sub("[" + CONTROLS + "]", " ", chars)
        whole += chars
        kept += "" if dim else chars
        if end == "m":
            for c in re.sub(r"[345]8[;:](5[;:]\d+|2([;:]\d*){3,4})", "38", codes).split(";"):
                dim = c == "2" or dim and c not in ("", "0", "22")
    return whole, kept, dim


def cmd_pane():
    """The suggested reply is dim text in the input box: the last line that starts with ❯, down to the box's rule when it wraps."""
    raw = sys.stdin.buffer.read().decode(errors="replace")
    raw = re.sub(r"\x1b\[7m([^\x1b\n])\x1b\[(0;|27;)?2m", "\x1b[2m\\1", raw)  # the cursor sits on its first letter
    lines, dim = [], False
    for line in raw.split("\n"):
        whole, kept, dim = undim(line, dim)
        lines.append((whole, kept))
    out = [whole for whole, _ in lines]
    at = next((i for i in reversed(range(len(out))) if out[i].startswith("❯")), None)
    if at is not None and lines[at][1].startswith("❯"):  # a prompt that is dim itself: a dimmed line, not a suggestion
        end = next((i for i in range(at + 1, len(out)) if out[i].startswith("─")), at + 1)
        out[at:end] = [kept for _, kept in lines[at:end]]
    print("\n".join(out), end="")


COMMANDS = {"index": cmd_index, "live": cmd_live, "live-sid": cmd_live_sid, "others": cmd_others, "title": cmd_title,
            "ended": cmd_ended, "last": cmd_last, "open": cmd_open, "usage": cmd_usage, "pane": cmd_pane, "trust": cmd_trust}

if __name__ == "__main__":
    if len(sys.argv) < 2 or sys.argv[1] not in COMMANDS:
        sys.exit(__doc__)
    sys.exit(COMMANDS[sys.argv[1]](*sys.argv[2:]))
