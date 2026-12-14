#!/usr/bin/env python3
"""Stop hook: block once if the session left Chrome tabs open (interactive and `claude -p --chrome`).
Open = tabs_create_mcp calls exceed tabs_close_mcp calls, or a tab-touching chrome call came after the last close.
Also blocks once while this session still owns servers/render workers/Chrome (env CLAUDE_CODE_SESSION_ID tag in /proc/PID/environ;
root override CRSS_PROC_ROOT). Excused by a "kept running" line in the last message; MCP servers and the hook's ancestors are skipped."""
import json, os, re, sys
WAIT = re.compile(r"\bwaiting (on|for) you\b|\b(please|need you to)\b.{0,60}\b(sign[- ]?in|log[- ]?in|2fa|(verification|login|2fa) code)\b|\b(sign[- ]?in|log[- ]?in|2fa|verification code) (is )?(needed|required|pending)\b|\b(tell me|let me know) when you(?! (want|need)\b)[^.!?\n]{0,40}\b(sign(ed)?|log(ged)?)[- ]?in\b"
                  r"|\b(sign|log)[- ]?in\b[^.!?\n]{0,30}\b(tell me|let me know)\b(?! (if|what|whether)\b)|\b(tell me|let me know)\W{0,3}(signed|logged) in\b", re.I)
KEEP = re.compile(r"\bkept running\b|\bkeep(s|ing)? (it |them )?running\b|\brunning in the background\b|\bwill be notified\b|\buntil it (finishes|exits|completes)\b", re.I)
CHROME = {"chrome", "chromium", "chromium-browser", "headless_shell"}
SCRIPT = re.compile(r"^(render|probe|live_check).*\.(js|mjs|cjs)$")
MSG = "close your Chrome tabs (tabs_context_mcp, tabs_close_mcp) before you finish"
P = "mcp__claude-in-chrome__"
TOUCH = {"tabs_create_mcp", "navigate", "computer", "form_input", "javascript_tool", "find",
         "get_page_text", "read_page", "gif_creator", "resize_window",
         "upload_image", "file_upload", "read_console_messages", "read_network_requests", "shortcuts_execute"}

def tabs(h):
    try:
        seq = []
        with open(h["transcript_path"], errors="ignore") as f:
            for line in f:
                if P not in line:
                    continue
                try:
                    c = (json.loads(line).get("message") or {}).get("content")
                except ValueError:
                    continue
                for b in c if isinstance(c, list) else []:
                    n = b.get("name", "")
                    if b.get("type") == "tool_use" and n.startswith(P):
                        n = n[len(P):]
                        if n == "browser_batch":  # actions arrive as a list or a JSON string
                            a = (b.get("input") or {}).get("actions")
                            try:
                                a = json.loads(a) if isinstance(a, str) else a
                            except ValueError:
                                a = []
                            seq += [x.get("name", "") for x in a or [] if isinstance(x, dict)]
                        else:
                            seq.append(n)
        creates, closes = seq.count("tabs_create_mcp"), seq.count("tabs_close_mcp")
        last_close = max((i for i, n in enumerate(seq) if n == "tabs_close_mcp"), default=-1)
        touched_after = any(n in TOUCH for n in seq[last_close + 1:])
        return creates > closes or touched_after
    except Exception:
        return False

def turn(h, tail=1 << 20):
    """True while a sign-in ask is open: assistant text matching WAIT with no tab-touching Chrome call after it, in the
    transcript's last 1 MB. Unrelated user turns do not end it (12-13: two later asks ended Rook's wait and it closed
    the operator's sign-in tabs on the third block); the session's next Chrome action does."""
    try:
        t = False
        with open(h["transcript_path"], "rb") as f:
            f.seek(0, 2)
            f.seek(max(0, f.tell() - tail))
            for line in f.read().decode(errors="ignore").splitlines():
                try:
                    row = json.loads(line)
                    c = (row.get("message") or {}).get("content")
                except (ValueError, AttributeError):
                    continue  # also the cut first line
                if row.get("type") != "assistant":
                    continue
                for b in c if isinstance(c, list) else []:
                    if isinstance(b, dict) and b.get("type") == "text" and WAIT.search(b.get("text") or ""):
                        t = True
                    elif isinstance(b, dict) and b.get("type") == "tool_use" and (b.get("name") or "").startswith(P) \
                            and b["name"][len(P):] in TOUCH | {"tabs_close_mcp", "browser_batch"}:
                        t = False
        return t
    except Exception:
        return False

def rd(root, pid, n):
    with open("%s/%s/%s" % (root, pid, n), "rb") as f:
        return f.read()

def procs(sid):
    try:
        return _procs(sid)
    except Exception:
        return []  # no /proc (macOS) or a race: never cost the tab check

def _procs(sid):
    root, pp, av, tag = os.environ.get("CRSS_PROC_ROOT", "/proc"), {}, {}, set()
    for d in os.listdir(root):
        if not d.isdigit():
            continue
        try:
            pp[d] = rd(root, d, "stat").decode(errors="ignore").rsplit(")", 1)[1].split()[1]
            av[d] = [x.decode(errors="ignore") for x in rd(root, d, "cmdline").split(b"\0") if x]
            if b"CLAUDE_CODE_SESSION_ID=" + sid.encode() + b"\0" in rd(root, d, "environ") + b"\0":
                tag.add(d)
        except Exception:
            pass  # gone, or another user's process
    def up(p):
        while p in pp and p != "1":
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
    for p in pp:  # direct children of claude that are not shells: MCP servers, with their subtrees
        if pp[p] == claude and comm(p) not in (b"bash", b"sh", b"zsh", b"dash"):
            skip.add(p)
    skipped = lambda p: p in anc or any(q in skip for q in up(p))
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
    hit = set()
    for p in pp:
        if p in tag and match(av.get(p, [])) and not skipped(p):
            hit.add(p)
        elif p not in tag and av.get(p) and os.path.basename(av[p][0]) in CHROME and match(av[p]):
            t = next((q for q in up(p) if q in tag), None)  # Chrome hides its tag: charge the tagged parent
            if t and not skipped(t):
                hit.add(t)
    roots = [p for p in sorted(hit, key=int) if not any(q in hit for q in list(up(p))[1:])]
    return [(p, " ".join(av.get(p, []))[:60]) for p in roots]

def main():
    try:
        h = json.load(sys.stdin)
        if h.get("stop_hook_active"):
            return
        msg = (h.get("last_assistant_message") or "")[-1500:]
        if WAIT.search(msg):
            return  # mid-task, waiting on the operator: keep the tabs open
        why = [MSG] if tabs(h) and not turn(h) else []  # a sign-in ask still open in the transcript keeps the tabs too
        ps = procs(h["session_id"]) if h.get("session_id") and not KEEP.search(msg) else []
        if ps:
            why.append("still running from this session: %s; kill by PID (kill %s) before you finish, or say \"kept running\" and why if they must stay"
                       % ("; ".join("%s %s" % x for x in ps[:8]), " ".join(p for p, _ in ps[:8])))
        if why:
            print(json.dumps({"decision": "block", "reason": "; and ".join(why)}))
    except Exception:
        pass  # never break a session's stop

main()
