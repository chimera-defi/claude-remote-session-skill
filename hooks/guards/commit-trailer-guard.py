#!/usr/bin/env python3
"""PreToolUse guard: reject Claude-Session trailers and claude.ai session links in commits/PR bodies."""
import re
from _hook import command, deny, payload, tool

BAD = re.compile(r"Claude-Session\s*:|claude\.ai/[^\s\"'<>)]+", re.I)
GIT_OR_PR = re.compile(r"\bgit(?:\s+(?:-C|-c)\s+\S+)*\s+commit\b|\bgh\s+pr\s+(?:create|edit)\b")
MSG = "blocked: no Claude-Session: trailer or claude.ai link in commits/PR bodies; allowed footer is the model Co-Authored-By line or PR footer"


def main():
    p = payload()
    name, args = tool(p)
    texts = []
    if name in ("Bash", "bash", "Shell", ""):
        cmd = command(args)
        if GIT_OR_PR.search(cmd):
            texts.append(cmd)
    for key in ("message", "body", "commit_message", "pr_body"):
        v = args.get(key)
        if isinstance(v, str):
            texts.append(v)
    if any(BAD.search(t) for t in texts):
        deny(MSG)


main()
