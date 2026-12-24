#!/usr/bin/env python3
"""PreToolUse guard: lint swarm briefs written to brief paths or passed to `swarm add FILE`."""
import os
import re
import shlex
import stat
from _hook import command, deny, payload, tool

SEPARATORS = (";", "&&", "||", "|", "&", "(", ")")
STDIN_PATHS = ("/dev/stdin", "/dev/fd/0", "/proc/self/fd/0", "/proc/self/fd/stdin")
VALUE_OPTIONS = {"--repo", "--task", "--lane", "--where", "--run", "--model", "--id", "--by"}


def brief_path(fp):
    return "/swarm/queue/" in fp or "/briefs/" in fp or fp.endswith(".brief")


def edited(name, fp, args):
    if name == "Write":
        text = args.get("content")
        return text if isinstance(text, str) else None
    edits = [args] if name == "Edit" else args.get("edits")
    if not isinstance(edits, list):
        return None
    try:
        with open(fp, encoding="utf-8") as f:
            text = f.read()
    except OSError:
        return None
    for e in edits:
        if not isinstance(e, dict):
            return None
        old, new = e.get("old_string"), e.get("new_string")
        if not isinstance(old, str) or not isinstance(new, str):
            return None
        text = text.replace(old, new) if e.get("replace_all") else text.replace(old, new, 1)
    return text


def read_brief(name, args):
    if name in ("Write", "Edit", "MultiEdit"):
        fp = args.get("file_path") or args.get("path") or ""
        if isinstance(fp, str) and brief_path(fp):
            return edited(name, fp, args)
        return None
    if name in ("Bash", "bash", "Shell", ""):
        toks = []
        # '#' inside a word is part of the filename; the second pass is for a quote inside a real comment
        for commenters in ("", "#"):
            try:
                lex = shlex.shlex(command(args), posix=True, punctuation_chars=True)
                lex.whitespace_split = True
                lex.commenters = commenters
                toks = list(lex)
                break
            except ValueError:
                pass
        for i, tok in enumerate(toks):
            if os.path.basename(tok) != "swarm" or i + 1 >= len(toks) or toks[i + 1] != "add":
                continue
            skip_value = False
            for a in toks[i + 2:]:
                if a in SEPARATORS:
                    break
                if skip_value:
                    skip_value = False
                    continue
                if a in VALUE_OPTIONS:
                    skip_value = True
                    continue
                if a.startswith("-") or a in STDIN_PATHS:
                    continue
                try:
                    st = os.stat(os.path.expanduser(a))
                except OSError:
                    continue
                if not stat.S_ISREG(st.st_mode):
                    continue
                try:
                    with open(os.path.expanduser(a), encoding="utf-8") as f:
                        return f.read()
                except OSError:
                    continue
        return None
    return None


def lint(text):
    lines = text.splitlines()
    if len(lines) > 15:
        return "brief is %d lines; max 15" % len(lines)
    if len(lines) < 2:
        return "line 1 must be `cwd: /abs/path` and line 2 `lane: any`"
    m = re.match(r"^cwd:\s*(\S.*?)\s*$", lines[0])
    if not m or not m.group(1).startswith("/"):
        return "line 1 must be `cwd:` with an absolute path"
    if not re.match(r"^lane:\s*any\s*$", lines[1], re.I):
        return "line 2 must be `lane: any` (no pinned lane)"
    if not any(l.strip() for l in lines[2:]):
        return "brief needs a task body after line 2"
    if not any(re.match(r"^\s*Line budget\s*:", l, re.I) for l in lines[2:]):
        return "brief needs a `Line budget:` line"
    if not any(re.match(r"^\s*Test\s*:", l, re.I) for l in lines[2:]):
        return "brief needs a `Test:` line"
    return None


def main():
    p = payload()
    name, args = tool(p)
    text = read_brief(name, args)
    if text is None:
        return
    why = lint(text)
    if why:
        deny("brief format: " + why)


main()
