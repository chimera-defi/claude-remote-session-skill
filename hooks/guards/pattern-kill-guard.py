#!/usr/bin/env python3
"""PreToolUse Bash guard: no pattern kills (pkill -f, killall, pgrep ... | xargs kill, pgrep ... | while read p; do kill)."""
import re
from _hook import deny, payload, shell_cmd

PKILL = re.compile(r"\bpkill\b")
KILLALL = re.compile(r"\bkillall\b")
PIPE = re.compile(r"\bpgrep\b[^\n;]*\|\s*[^\n;]*\bxargs\b[^\n;]*\bkill\b")
SUBST = re.compile(r"\bkill\b[^\n;]*(?:\$\(|`)\s*pgrep\b")
MSG = "pattern-kill blocked: record the PID at start and kill only that PID (no pkill -f, killall, or pgrep | xargs kill)"


TOKEN = re.compile(r"\d*[<>]&\d*|&>|\|\||&&|\|&?|[;&\n(){}]|[^\s|;&(){}<>]+|[<>]")
ENDS = {";", "&", "&&", "||", "\n"}
OPENS = ENDS | {"|", "|&", "(", "{", "!", "if", "then", "else", "elif", "do", "while", "until", "sudo", "command"}
LOOPS = {"while", "until", "for", "select"}


def loop_kill(cmd):
    """True when pgrep is piped into a `while read` loop that runs kill. One pass, so a long command stays fast."""
    toks = TOKEN.findall(cmd)
    seen = piped = comment = False  # pgrep in this pipeline; a pipe after it
    depth, start = 0, True  # loops open since that pipe; is this word in command position
    for i, t in enumerate(toks):
        if comment and t != "\n":
            continue
        comment = start and t.startswith("#")
        if comment or (t == "\n" and start):  # a pipeline goes on after a trailing |
            continue
        word = t.rsplit("/", 1)[-1]
        if depth:
            if start and t in LOOPS:
                depth += 1
            elif start and t == "done":
                depth -= 1
                piped = False
            elif start and word == "kill" and not probe(toks[i + 1:i + 3]):
                return True
        elif t in ("|", "|&"):
            piped = seen
        elif t in ENDS:
            seen = piped = False
        elif word == "pgrep":
            seen = True
        elif piped and start and t == "while" and "read" in toks[i + 1:i + 3]:
            depth = 1
        start = t in OPENS
    return False


def probe(args):
    """kill -0 and kill -l send no signal."""
    return args[:1] in (["-0"], ["-l"], ["-L"]) or args == ["-s", "0"]


def main():
    cmd = shell_cmd(payload())
    if cmd is None:
        return
    cmd = cmd.replace("\\\r\n", "").replace("\\\n", "")
    cmd = cmd.replace("\\", "").replace('"', "").replace("'", "")
    cmd = re.sub(r"\|\s*\n\s*", "| ", cmd)  # a pipeline goes on after a trailing |
    if any(r.search(cmd) for r in (PKILL, KILLALL, PIPE, SUBST)) or loop_kill(cmd):
        deny(MSG)


main()
