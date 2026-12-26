#!/usr/bin/env python3
"""PreToolUse Bash guard: no pattern kills (pkill -f, killall, pgrep ... | xargs kill, pgrep ... | while read p; do kill)."""
import re
from _hook import deny, payload, shell_cmd

PKILL = re.compile(r"\bpkill\b")
KILLALL = re.compile(r"\bkillall\b")
PIPE = re.compile(r"\bpgrep\b[^\n;]*\|\s*[^\n;]*\bxargs\b[^\n;]*\bkill\b")
# the loop must be in pgrep's own pipeline, and the kill before its done; kill -0 and -l send no signal
PIPE_LOOP = re.compile(r"\bpgrep\b[^\n;]*(?<!\|)\|(?!\|)[^\n;|&]*\bwhile\b(?:(?!\bdone\b).)*\bkill\b(?!\s+-(?:0|l|s\s+0)\b)", re.S)
SUBST = re.compile(r"\bkill\b[^\n;]*(?:\$\(|`)\s*pgrep\b")
MSG = "pattern-kill blocked: record the PID at start and kill only that PID (no pkill -f, killall, or pgrep | xargs kill)"


def main():
    cmd = shell_cmd(payload())
    if cmd is None:
        return
    cmd = cmd.replace("\\\r\n", "").replace("\\\n", "")
    cmd = cmd.replace("\\", "").replace('"', "").replace("'", "")
    cmd = re.sub(r"\|\s*\n\s*", "| ", cmd)  # a pipeline goes on after a trailing |
    if any(r.search(cmd) for r in (PKILL, KILLALL, PIPE, PIPE_LOOP, SUBST)):
        deny(MSG)


main()
