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
_state = os.environ.get("XDG_STATE_HOME") or ""
if not os.path.isabs(_state):
    _state = os.path.expanduser("~/.local/state")
if not os.path.isabs(_state):
    _state = "/tmp"
DIR = os.path.join(_state, "crss", "swarm-status-hint")


def segments(cmd):
    out, cur = [], ""
    q = None
    i = 0
    n = len(cmd)
    while i < n:
        ch = cmd[i]
        i += 1
        if q:
            cur += ch
            if ch == "\\" and q == '"':
                if i < n:
                    cur += cmd[i]
                    i += 1
            elif ch == q:
                q = None
            continue
        if ch == "\\":
            cur += ch
            if i < n:
                cur += cmd[i]
                i += 1
            continue
        if ch in "'\"":
            q = ch
            cur += ch
            continue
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


def claim_marker(sid):
    """Create this session's marker; True if new, False if it existed, None if the dir is unusable."""
    name = hashlib.sha256(sid.encode("utf-8")).hexdigest()
    try:
        os.makedirs(DIR, mode=0o700, exist_ok=True)
        dfd = os.open(DIR, os.O_RDONLY | getattr(os, "O_DIRECTORY", 0) | getattr(os, "O_NOFOLLOW", 0))
    except OSError:
        return None
    try:
        os.fchmod(dfd, 0o700)  # mode= is ignored on a dir that already exists
        fd = os.open(name, os.O_WRONLY | os.O_CREAT | os.O_EXCL | getattr(os, "O_NOFOLLOW", 0),
                     0o600, dir_fd=dfd)
    except FileExistsError:
        try:
            efd = os.open(name, os.O_RDONLY | getattr(os, "O_NOFOLLOW", 0) | getattr(os, "O_NONBLOCK", 0),
                          dir_fd=dfd)
            try:
                if os.fstat(efd).st_mode & 0o170000 == 0o100000:  # regular file
                    os.fchmod(efd, 0o600)
            finally:
                os.close(efd)
        except OSError:
            pass
        return False
    except OSError:
        return None
    finally:
        os.close(dfd)
    with os.fdopen(fd, "w", encoding="utf-8") as fh:
        fh.write("1\n")
    return True


def main():
    try:
        p = payload()
        cmd = shell_cmd(p)
        if cmd is None:
            return
        sid = p.get("session_id")
        sid = sid if isinstance(sid, str) and sid else ""
        hit = any(reads_status(s) for s in segments(cmd))
        if not hit:
            return
        if claim_marker(sid) is False:
            return
        sys.stdout.write(json.dumps({"hookSpecificOutput": {"hookEventName": "PreToolUse", "additionalContext": MSG}}) + "\n")
    except Exception:
        pass
    raise SystemExit(0)


main()
