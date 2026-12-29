#!/usr/bin/env python3
"""PreToolUse guard: lint swarm briefs written to brief paths or passed to `swarm add FILE`."""
import os
import re
import shlex
import stat
from _hook import command, deny, payload, tool

SEPARATORS = (";", "&&", "||", "|", "&", "(", ")", "\n")
STDIN_PATHS = ("/dev/stdin", "/dev/fd/0", "/proc/self/fd/0", "/proc/self/fd/stdin")
VALUE_OPTIONS = {"--repo", "--task", "--lane", "--where", "--run", "--model", "--id", "--by"}


def brief_path(fp):
    p = fp if fp.startswith("/") else "/" + fp
    return "/swarm/queue/" in p or "/briefs/" in p or p.endswith(".brief")


def gated(fp, cwd):
    """True when the file is a brief by its own name or its resolved path, symlinks resolved: a
    /swarm/queue/../.. walk or a link out of the queue must not reach another file."""
    r = resolve(fp, cwd) if fp else fp
    try:
        rp = os.path.realpath(r) if r else ""
    except OSError:
        rp = ""
    brief = brief_path(fp) or brief_path(r) or (bool(rp) and brief_path(rp))
    return bool(r) and brief and readable_root(r, cwd)


def readable_root(p, base):
    """`swarm add FILE` reads the file to lint it: keep the read inside $HOME, /tmp or the folder."""
    try:
        rp = os.path.realpath(p)
    except OSError:
        return False
    roots = [os.path.realpath(os.path.expanduser("~")), os.path.realpath("/tmp"), os.path.realpath(base)]
    for k in ("TMPDIR", "TMP", "TEMP"):
        v = os.environ.get(k)
        if v:
            roots.append(os.path.realpath(v))
    return any(rp == r or rp.startswith(r + os.sep) for r in roots)


def resolve(path, cwd):
    """Brief file paths resolve against the tool call's cwd (and `cd`), not this process's."""
    p = os.path.expanduser(os.path.expandvars(path))
    if not p.startswith("/"):
        p = os.path.join(cwd or ".", p)
    return os.path.normpath(p)


def edited(name, fp, args, cwd):
    if name == "Write":
        text = args.get("content")
        return text if isinstance(text, str) else None
    edits = [args] if name == "Edit" else args.get("edits")
    if not isinstance(edits, list):
        return None
    try:
        with open(resolve(fp, cwd), encoding="utf-8") as f:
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


def read_brief(name, args, cwd):
    if name in ("Write", "Edit", "MultiEdit"):
        fp = args.get("file_path") or args.get("path") or ""
        if isinstance(fp, str) and gated(fp, cwd):
            return edited(name, fp, args, cwd)
        return None
    if name in ("Bash", "bash", "Shell", ""):
        toks = []
        # '#' inside a word is part of the filename; the second pass is for a quote inside a real comment
        for commenters in ("", "#"):
            try:
                lex = shlex.shlex(command(args), posix=True, punctuation_chars="();<>|&\n")
                lex.whitespace_split = True
                lex.whitespace = " \t\r"
                lex.commenters = commenters
                toks = list(lex)
                break
            except ValueError:
                pass
        here, skip_value = cwd, False
        i = 0
        while i < len(toks):
            tok = toks[i]
            if skip_value:
                skip_value = False
            elif tok in VALUE_OPTIONS:
                skip_value = True
            elif tok in SEPARATORS:
                skip_value = False
            elif (tok == "cd" and i + 1 < len(toks) and (i == 0 or toks[i - 1] in SEPARATORS)
                  and toks[i + 1] not in SEPARATORS and not toks[i + 1].startswith("-")):
                here = resolve(toks[i + 1], here)
                i += 2
                continue
            elif os.path.basename(tok) == "swarm" and i + 1 < len(toks) and toks[i + 1] == "add":
                skip_files = False
                for j, a in enumerate(toks[i + 2:], i + 2):
                    if a in SEPARATORS:
                        break
                    if a == "swarm" and j + 1 < len(toks) and toks[j + 1] == "add" and not (
                            j and toks[j - 1] in VALUE_OPTIONS):
                        break  # a later `swarm add` owns its own arguments
                    if skip_files:
                        skip_files = False
                        continue
                    if a in VALUE_OPTIONS:
                        skip_files = True
                        continue
                    if a.startswith("-") or a in STDIN_PATHS:
                        continue
                    p = resolve(a, here)
                    if not readable_root(p, cwd):
                        continue
                    try:
                        st = os.stat(p)
                    except OSError:
                        continue
                    if not stat.S_ISREG(st.st_mode):
                        continue
                    try:
                        with open(p, encoding="utf-8") as f:
                            return f.read()
                    except OSError:
                        continue
            i += 1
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
    cwd = p.get("cwd")
    text = read_brief(name, args, cwd if isinstance(cwd, str) and cwd else ".")
    if text is None:
        return
    why = lint(text)
    if why:
        deny("brief format: " + why)


main()
