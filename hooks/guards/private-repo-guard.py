#!/usr/bin/env python3
"""PreToolUse Bash guard: `gh repo create` must pass --private; other gh commands pass through."""
import os
import shlex
from _hook import command, deny, payload, tool

MSG = "gh repo create needs --private; new GitHub repos start private (only the operator publicizes after leak scan and review)"
VALUE_FLAGS = {"-R", "--repo", "--hostname", "-h", "--org", "-o"}


def create_args(cmd):
    try:
        toks = shlex.split(cmd)
    except ValueError:
        toks = cmd.split()
    for i, tok in enumerate(toks):
        if os.path.basename(tok) != "gh":
            continue
        j = i + 1
        while j < len(toks) and toks[j].startswith("-"):
            j += 2 if toks[j] in VALUE_FLAGS else 1
        if j + 1 < len(toks) and toks[j] == "repo" and toks[j + 1] == "create":
            return toks[j + 2:]
    return None


def main():
    p = payload()
    name, args = tool(p)
    if name and name not in ("Bash", "bash", "Shell"):
        return
    cmd = command(args)
    rest = create_args(cmd)
    if rest is None:
        return
    if "--private" not in rest or "--public" in rest:
        deny(MSG)


main()
