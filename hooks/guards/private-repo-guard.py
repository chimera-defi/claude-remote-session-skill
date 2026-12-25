#!/usr/bin/env python3
"""PreToolUse Bash guard: `gh repo create` must pass --private; other gh commands pass through."""
import re
import shlex
from _hook import command, deny, payload, tool

MSG = "gh repo create needs --private; new GitHub repos start private (only the operator publicizes after leak scan and review)"
CREATE_VALUE_FLAGS = {"-d", "--description", "-g", "--gitignore", "-h", "--homepage",
                      "-l", "--license", "-r", "--remote", "-s", "--source",
                      "-t", "--team", "-p", "--template"}
SEPARATORS = (";", "&&", "||", "|", "&", "(", ")")


def create_arg_list(cmd):
    try:
        lex = shlex.shlex(cmd, posix=True, punctuation_chars=True)
        lex.whitespace_split = True
        toks = list(lex)
    except ValueError:
        toks = cmd.split()
    found = []
    # Find the subcommand even when "gh" is hidden in a variable or command substitution.
    for j, tok in enumerate(toks):
        if tok != "repo" or j + 1 >= len(toks) or toks[j + 1] not in ("create", "new"):
            continue
        rest = []
        k = j + 2
        while k < len(toks) and toks[k] not in SEPARATORS:
            rest.append(toks[k])
            k += 1
        found.append(rest)
    return found


def visibility_flags(tokens):
    seen, i = [], 0
    while i < len(tokens):
        t = tokens[i]
        if t == "--":
            break
        seen.append(t)
        i += 2 if t in CREATE_VALUE_FLAGS else 1
    return seen


def main():
    p = payload()
    name, args = tool(p)
    if name and name not in ("Bash", "bash", "Shell"):
        return
    cmd = command(args)
    for rest in create_arg_list(cmd):
        flags = visibility_flags(rest)
        if "--private" not in flags or "--public" in flags:
            deny(MSG)
    # gh api POSTs to a repo-creation endpoint make the same choice
    for m in re.finditer(r"\bgh\s+api\b([^\n;&|]*)", cmd):
        rest = m.group(1)
        post = re.search(r"(?:^|\s)(?:--method(?:=|\s+)|-X\s*=?)\s*POST\b", rest)
        create = re.search(r"(?:^|[\s/])(?:user/|orgs/[^/\s]+/)?repos/?(?:\?[^\s]*)?(?=\s|$)", rest)
        if not (post and create):
            continue
        if "--input" in rest or "private=true" not in rest.replace(" ", ""):
            deny(MSG)
        if re.search(r"private=false|visibility=public", rest):
            deny(MSG)


main()
