#!/usr/bin/env python3
"""Mirror crss sends and SendMessage PostToolUse events to the coordination bus.

A registered mailbox gets its own row, acked only when the send was delivered or queued. Everything else
goes to the "audit" mailbox and is acked at once.
"""
import json
import os
import re
import subprocess
import signal
import sys

# Same patterns as self-improve/redact.py, kept standalone for public installs.
PREFIXED = r"(?:sk-|gsk_|xai-|ghp_|gho_|github_pat_|AIza|AKIA|hf_|csk-|nvapi-|vck_|fw_|(?:sk|rk)_(?:live|test)_|xox[abcdeoprs]-|glpat-|npm_(?=[A-Za-z0-9]{30})|pypi-Ag|SG\.)[A-Za-z0-9_.-]{16,}(?<!\.)"
KEY = (
    r"(?<![A-Za-z0-9_-])(?:" + PREFIXED +
    # AWS secret access key: exactly 40 characters, mixed case and digits, with a / or +.
    # A leading slash or three slashes reads as a file path and stays.
    r"|(?<![A-Za-z0-9/+])(?!/)(?!(?:[A-Za-z0-9+]*/){3})(?=[A-Za-z0-9]{0,39}[/+])(?=[A-Za-z/+]{0,39}[0-9])(?=[0-9A-Z/+]{0,39}[a-z])(?=[0-9a-z/+]{0,39}[A-Z])[A-Za-z0-9/+]{40}(?![A-Za-z0-9/+=])"
    r"|eyJ[A-Za-z0-9_-]{10,}\.[A-Za-z0-9_-]{10,}\.[A-Za-z0-9_-]{10,}|(?:0x)?[0-9a-fA-F]{64,}"
    r"|(?=[A-Za-z0-9_-]*[0-9])(?=[A-Za-z0-9_-]*[a-z])(?=[A-Za-z0-9_-]*[A-Z])[A-Za-z0-9_-]{32,}"
    # one-case letters/digits with optional underscores, not pure hex (git shas and uuids stay)
    r"|(?=[A-Za-z0-9_]*[0-9])(?=[A-Za-z0-9_]*[g-zG-Z])[A-Za-z0-9_]{32,})(?![A-Za-z0-9_-])"
    r"|(?i:(?<=Bearer )[A-Za-z0-9._~+/=_-]{16,})"
    r"""|(?i:(?<![A-Za-z0-9_-])(?:password|passwd|pwd|api[_-]?key|apikey|secret|token|key)\s*[:=]\s*["']?[^\s"',;]+)"""
    # prefixed or quoted names (ACME_TOKEN=, "api_key": "..", X-Api-Key:, client_secret=) and Authorization schemes;
    # the value needs 8+ characters so counters such as max_token=5 stay.
    r"""|(?i:(?<![A-Za-z0-9])(?:(?:api|access|private|secret)[_-]?key|apikey|secret|token|passw(?:or)?d)["']?\s*[:=]\s*["']?[^\s"',;&]{8,})"""
    r"""|(?i:(?<![A-Za-z0-9])authorization["']?\s*[:=]\s*["']?(?:token|basic)\s+[A-Za-z0-9._~+/=-]{8,})"""
    r"""|(?<=://)[^\s:/@"']+:[^\s/@"']{8,}(?=@)"""
)
# Session names and ids are long words of letters and digits themselves, so in a name only a known key prefix counts.
NAME_SECRET = re.compile(r"(?<![A-Za-z0-9_-])" + PREFIXED)
SECRET = re.compile(KEY + r"|^[ \t]*(?=\S*[0-9])(?=\S*[A-Za-z])[A-Za-z0-9_+=-]{20,}[ \t]*$", re.M)


def summaries(header, body):
    if len(header) + len(body) <= 4000:
        yield header + body
        return
    # Reserve both counters at their widest, including across powers of ten.
    width = 4000 - len(header) - len("part / ") - 2 * len(str(len(body)))
    if width <= 0:
        raise ValueError("oversized header")
    count = (len(body) + width - 1) // width
    for i in range(count):
        yield f"{header}part {i+1}/{count} " + body[i*width:(i+1)*width]


def mirror(name, outcome, body, sender, registered=False, path="", via="crss send"):
    held = outcome == "held"
    if via == "crss send" and outcome == "queued":
        outcome_note = "delivered"  # history counts delivered mirrors by this note
    else:
        outcome_note = outcome
    if isinstance(name, str) and NAME_SECRET.search(name):
        name, registered, body = "withheld", False, "body withheld"
    if sender and NAME_SECRET.search(str(sender)):
        sender = "withheld"
    os.environ["BUS_SENDER"] = re.sub(r"[^A-Za-z0-9._-]", "-", sender or "crss")[:64]

    def bus(*args, data=b""):
        return subprocess.run(["bus", *args], input=data, stdout=subprocess.PIPE,
                              stderr=subprocess.DEVNULL, check=True).stdout

    recipient = name if registered else "audit"
    # "direct: " tells the watcher to hand a held row to the session of the mailbox's name, not to its desk
    header = ("direct: " if held else "") if registered else f"to={name} outcome={outcome} "
    if path:
        path = os.path.realpath(path)
    if SECRET.search(body) or SECRET.search(path):
        body = "body withheld"
        if held:
            return None  # nothing to hold: the caller pastes the text itself
    elif path:
        if len(header) + len(path) < 3900:
            header += path + ": "
        else:
            body = path + ": " + body
    kind = "question" if body.rstrip().endswith("?") else "note"
    unacked = ""
    for text in summaries(header, body):
        row = json.loads(bus("post", recipient, text, kind, data=b"-" if text == "-" else b""))
        receipt = f"bus #{row.get('sequence', '?')}"
        actual = row.get("recipient") or recipient
        if not registered or outcome in ("delivered", "queued"):
            try:
                if not row.get("message_id"):
                    raise ValueError
                bus("ack", actual, row["message_id"], f"{via} {outcome_note}")
            except (ValueError, OSError, subprocess.SubprocessError):
                unacked = ": bus row not acked"  # the remaining parts are still posted
    if not registered and not unacked:
        return None  # an audit copy says nothing: callers read stderr
    if registered and outcome not in ("delivered", "queued") and body != "body withheld":
        return f"{receipt}: left unread in {name}'s mailbox; no need to send again"
    return receipt + unacked


def pane_session():
    pane = os.getenv("TMUX_PANE")
    if not pane:
        return None
    try:
        name = subprocess.run(["tmux", "display-message", "-p", "-t", pane, "#S"],
                              stdout=subprocess.PIPE, stderr=subprocess.DEVNULL,
                              timeout=3, check=True).stdout.decode(errors="replace").strip()
    except Exception:
        return None
    if name.startswith("ah_"):
        name = name[3:]
    return name or None


def hook(event):
    if event.get("tool_name") != "SendMessage":
        return
    args = event["tool_input"]
    response = event.get("tool_response")
    result = response if isinstance(response, dict) else {}
    outcome = "unverified"
    status = result.get("status")
    if (status in ("failed", "error", "refused") or result.get("error")
            or result.get("success") is False or response is False):
        outcome = "refused"
    elif result.get("queued") or status == "queued":
        outcome = "queued"
    elif response and status != "unverified":
        outcome = "delivered"
    body = args.get("message") or args.get("summary") or ""
    if not isinstance(body, str):
        body = json.dumps(body, ensure_ascii=False)
    if SECRET.search(args.get("summary") or ""):
        body = "body withheld"
    seat = resolve(args["to"])
    mirror(seat or args["to"], outcome, body, os.getenv("CRSS_NAME") or pane_session() or event.get("session_id"), via="SendMessage")
    if outcome == "refused" and seat:
        print(json.dumps({"hookSpecificOutput": {"hookEventName": "PostToolUse", "additionalContext":
              f"SendMessage did not reach {args['to']}; `crss send {seat}` does."}}))


def resolve(name):
    """The live crss session a title, old name or seat name means, else None."""
    try:
        return subprocess.run(["crss", "resolve", name], stdout=subprocess.PIPE, stderr=subprocess.DEVNULL,
                              timeout=5, check=True).stdout.decode(errors="replace").strip() or None
    except Exception:
        return None


def expired(*_):
    raise TimeoutError


if __name__ == "__main__":
    try:
        # One budget for the entire operation, including every post and ack.
        signal.signal(signal.SIGALRM, expired)
        signal.alarm(15)
        if sys.argv[1:] == ["--hook"]:
            hook(json.load(sys.stdin))
        else:
            route, target, status, filename = sys.argv[1:]
            body = sys.stdin.buffer.read().decode(errors="replace")
            receipt = mirror(target, status, body, os.getenv("BUS_SENDER"), route == "registered", filename)
            if receipt:
                print(receipt, file=sys.stderr)
    except Exception:  # Never expose message text in diagnostics or fail the caller.
        print("bus audit: no bus row for this send", file=sys.stderr)
