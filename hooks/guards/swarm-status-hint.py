#!/usr/bin/env python3
"""PreToolUse hook: remind the model that `swarm status`/`swarm wait` replace hand-grepping STATUS.tsv.

It only adds context; it never blocks, never decides and never rewrites the command."""
import hashlib
import json
import os
import re
import sys

from _hook import payload, shell_cmd

TOOLS = re.compile(r"\b(?:grep|egrep|fgrep|rgrep|rg|tail|head|cat|awk|sed)\b")
NAME = re.compile(r"STATUS\.tsv")
QUOTED = re.compile(r"'[^']*'|\"[^\"]*\"")
SKIP = ("echo", "printf")
MSG = ("swarm status ID... prints a job's row and verdict; "
       "swarm wait ID... --timeout S waits for it.")
DIR = os.path.join(os.environ.get("XDG_STATE_HOME") or os.path.expanduser("~/.local/state"),
                   "crss", "swarm-status-hint")


def segments(cmd):
    out, cur = [], ""
    for ch in cmd:
        if ch in "\n;|&":
            if cur.strip():
                out.append(cur)
            cur = ""
        else:
            cur += ch
    if cur.strip():
        out.append(cur)
    return out


GIT_COMMIT = re.compile(r"\bgit\s+commit\b")


def reads_status(seg):
    masked = QUOTED.sub(" ", seg)
    first = masked.split(None, 1)
    if first and first[0].split("/")[-1] in SKIP:
        return False
    if GIT_COMMIT.search(masked):
        return False
    return bool(TOOLS.search(masked) and NAME.search(seg))


def main():
    try:
        p = payload()
        cmd = shell_cmd(p)
        if cmd is None:
            return
        sid = p.get("session_id")
        sid = sid if isinstance(sid, str) and sid else ""
        marker = os.path.join(DIR, hashlib.sha256(sid.encode("utf-8")).hexdigest())
        hit = any(reads_status(s) for s in segments(cmd))
        if not hit:
            return
        try:
            os.makedirs(DIR, mode=0o700, exist_ok=True)
            with open(marker, "x", encoding="utf-8") as fh:
                fh.write("1\n")
        except FileExistsError:
            return
        except OSError:
            pass
        sys.stdout.write(json.dumps({"hookSpecificOutput": {"hookEventName": "PreToolUse", "additionalContext": MSG}}) + "\n")
    except Exception:
        pass
    raise SystemExit(0)


main()
