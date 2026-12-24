#!/usr/bin/env python3
"""PreToolUse guard: queue swarm work through `swarm add FILE`, not direct opencode run or hand-written queue files."""
import re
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


def writes_queue(cmd):
    if REDIR.search(cmd) or WRITE_OPEN.search(cmd) or re.search(r"\bsed\s+-i\b[^\n;]*queue", cmd):
        return True
    for m in COPY.finditer(REDIRECTION.sub(" ", cmd)):  # a trailing 2>&1 is not the destination
        toks = m.group(1).split()
        if toks and QUEUE.search(toks[-1]):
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
    if OPENCODE_RUN.search(cmd):
        deny(MSG)
    if QUEUE.search(cmd) and writes_queue(cmd):
        deny(MSG)


main()
