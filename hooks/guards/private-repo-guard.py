#!/usr/bin/env python3
"""PreToolUse Bash guard: `gh repo create` must pass --private; other gh commands pass through."""
import os
import shlex
from _hook import command, deny, payload, tool

MSG = "gh repo create needs --private; new GitHub repos start private (only the operator publicizes after leak scan and review)"
VALUE_FLAGS = {"-R", "--repo", "--hostname", "-h", "--org", "-o"}


def create_arg_list(cmd):
    try:
        lex = shlex.shlex(cmd, posix=True, punctuation_chars=True)
        lex.whitespace_split = True
        toks = list(lex)
    except ValueError:
        toks = cmd.split()
    found = []
    for i, tok in enumerate(toks):
        if os.path.basename(tok) != "gh":
            continue
        j = i + 1
        while j < len(toks) and toks[j].startswith("-"):
            j += 2 if toks[j] in VALUE_FLAGS else 1
        if j + 1 < len(toks) and toks[j] == "repo" and toks[j + 1] == "create":
            rest = []
            k = j + 2
            while k < len(toks) and toks[k] not in (";", "&&", "||", "|", "&"):
                rest.append(toks[k])
                k += 1
            found.append(rest)
    return found


def main():
    p = payload()
    name, args = tool(p)
    if name and name not in ("Bash", "bash", "Shell"):
        return
    cmd = command(args)
    for rest in create_arg_list(cmd):
        if "--private" not in rest or "--public" in rest:
            deny(MSG)


main()
