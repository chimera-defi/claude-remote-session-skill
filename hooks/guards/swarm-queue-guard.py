#!/usr/bin/env python3
"""PreToolUse guard: queue swarm work through `swarm add FILE`, not direct opencode run or hand-written queue files."""
import os
import re
import shlex
from _hook import command, deny, payload, tool

QUEUE = re.compile(
    r"(?:\.sessions/launcher-ledger/swarm/queue|(?:^|[\s'\"=:/])swarm/queue)(?:/|\b)"
)
OPENCODE_RUN = re.compile(r"(?:^|[;&|(\s\"'])(?:\S*/)?opencode\s+run\b")
REDIR = re.compile(r"(?:>>?|\btee(?:\s+-a)?)\s*['\"]?[^\s;&|]*queue")
WRITE_OPEN = re.compile(r"\bopen\s*\([^\n;]*queue[^\n;]*['\"](?:w|a|wb|ab)['\"]")
COPY = re.compile(r"\b(?:cp|mv|install|touch|truncate|ln)\b([^\n;&|]*)")
REDIRECTION = re.compile(r"\d*>&[\d-]|(?:&|\d*)(?:>>?|<)\s*[^\s;&|<>]+")
MSG = "queue swarm work with `swarm add FILE`; caps belong to the fleet's swarm queue (no direct opencode run or hand-written queue files)"


def runs_opencode(cmd, depth=0):
    """True when the command executes it; a quoted mention (grep, commit message) does not count."""
    lex = shlex.shlex(cmd, posix=True, punctuation_chars=True)
    lex.whitespace_split, lex.commenters = True, ""
    try:
        toks = list(lex)
    except ValueError:
        return bool(OPENCODE_RUN.search(cmd))
    runner = False  # inside a call that executes its string arguments
    for i, tok in enumerate(toks):
        base, prev = os.path.basename(tok), toks[i - 1] if i else ""
        if base == "opencode" and toks[i + 1:i + 2] == ["run"]:
            return True
        # a quoted string that something will execute is parsed again
        nested = "$(" in tok or prev in ("eval", "-S") or (runner and " " in tok)
        if nested and depth < 3 and tok != cmd and runs_opencode(tok, depth + 1):
            return True
        if not set(tok) - set(";|&()"):
            runner = False
        elif base in ("bash", "sh", "zsh", "dash", "su", "ssh", "tmux", "watch"):
            runner = True
    return False


def writes_queue(cmd):
    if REDIR.search(cmd) or WRITE_OPEN.search(cmd) or re.search(r"\bsed\s+-i\b[^\n;]*queue", cmd):
        return True
    for m in COPY.finditer(REDIRECTION.sub(" ", cmd)):  # a trailing 2>&1 is not the destination
        toks = m.group(1).split()
        if not toks:
            continue
        dests = [toks[-1]]  # the last operand, plus any -t/--target-directory directory
        for i, t in enumerate(toks[:-1]):
            nxt = toks[i + 1]
            if t in ("-t", "--target-directory"):
                dests.append(nxt)
            elif t.startswith("--target-directory="):
                dests.append(t.split("=", 1)[1])
            elif t.startswith("-t"):
                dests.append(t[2:].lstrip("="))
        if any(QUEUE.search(d) for d in dests):
            return True
    return False


def main():
    p = payload()
    name, args = tool(p)
    if name in ("Write", "Edit", "MultiEdit", "NotebookEdit"):
        fp = args.get("file_path") or args.get("path") or ""
        if isinstance(fp, str) and QUEUE.search(fp):
            deny(MSG)
        return
    if name and name not in ("Bash", "bash", "Shell"):
        return
    cmd = command(args)
    if runs_opencode(cmd):
        deny(MSG)
    if QUEUE.search(cmd) and writes_queue(cmd):
        deny(MSG)


main()
