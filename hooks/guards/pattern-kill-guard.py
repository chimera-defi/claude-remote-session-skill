#!/usr/bin/env python3
"""PreToolUse Bash guard: no pattern kills (pkill -f, killall, pgrep ... | xargs kill)."""
import re
from _hook import command, deny, payload, tool

PKILL = re.compile(r"\bpkill\b")
KILLALL = re.compile(r"\bkillall\b")
PIPE = re.compile(r"\bpgrep\b[^\n;]*\|\s*[^\n;]*\bxargs\b[^\n;]*\bkill\b")
SUBST = re.compile(r"\bkill\b[^\n;]*(?:\$\(|`)\s*pgrep\b")
MSG = "pattern-kill blocked: record the PID at start and kill only that PID (no pkill -f, killall, or pgrep | xargs kill)"


def main():
    p = payload()
    name, args = tool(p)
    if name and name not in ("Bash", "bash", "Shell"):
        return
    cmd = command(args).replace("\\\r\n", "").replace("\\\n", "")
    cmd = cmd.replace("\\", "").replace('"', "").replace("'", "")
    if any(r.search(cmd) for r in (PKILL, KILLALL, PIPE, SUBST)):
        deny(MSG)


main()
