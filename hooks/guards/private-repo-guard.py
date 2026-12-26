#!/usr/bin/env python3
"""PreToolUse Bash guard: `gh repo create` must pass --private; other gh commands pass through."""
import re
import shlex
from _hook import deny, payload, shell_cmd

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
    found, seg = [], []
    # single pass: split on separators, then read each command's arguments after repo create|new
    for tok in toks:
        if tok in SEPARATORS:
            for j, t in enumerate(seg):
                if t == "repo" and j + 1 < len(seg) and seg[j + 1] in ("create", "new"):
                    found.append(seg[j + 2:])
            seg = []
        else:
            seg.append(tok)
    for j, t in enumerate(seg):
        if t == "repo" and j + 1 < len(seg) and seg[j + 1] in ("create", "new"):
            found.append(seg[j + 2:])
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
    cmd = shell_cmd(payload())
    if cmd is None:
        return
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
