#!/usr/bin/env python3
"""PreToolUse guard: reject Claude-Session trailers and claude.ai session links in commits/PR bodies."""
import bisect
import os
import re
import shlex
from _hook import command, deny, payload, tool

BAD = re.compile(r"Claude-Session\s*:|claude\.ai/[^\s\"'<>)]+", re.I)
GIT = re.compile(r"\bgit\b")
MERGE = re.compile(r"\bmerge\b")
COMMIT = re.compile(r"\bcommit\b")
SEP = re.compile(r"[;\n|&]")
FLAG = re.compile(r"(?<=\s)(?:-m\b|--message\b|-F|--file\b)")
GH_PR = re.compile(r"\bgh\s+pr\s+(?:create|edit)\b")
MSG = "blocked: no Claude-Session: trailer or claude.ai link in commits/PR bodies; allowed footer is the model Co-Authored-By line or PR footer"


def _spans(pat, cmd):
    return [m.start() for m in pat.finditer(cmd)]


def git_or_pr(cmd):
    """One pass: a git commit/merge-flag or gh pr create/edit anywhere in the command."""
    if GH_PR.search(cmd):
        return True
    gits = _spans(GIT, cmd)
    if not gits:
        return False
    commits = _spans(COMMIT, cmd)
    merges = _spans(MERGE, cmd)
    flags = _spans(FLAG, cmd)
    seps = _spans(SEP, cmd)
    if commits:
        # git ... commit with no ; | & newline between them: same segment, git before commit
        for c in commits:
            lo = bisect.bisect_left(seps, c)
            start = (seps[lo - 1] + 1) if lo else 0
            i = bisect.bisect_left(gits, start)
            if i < len(gits) and gits[i] < c:
                return True
    for m in merges:
        lo = bisect.bisect_left(seps, m)
        start = (seps[lo - 1] + 1) if lo else 0
        i = bisect.bisect_left(gits, start)
        if i >= len(gits) or gits[i] > m:
            continue
        hi = bisect.bisect_right(seps, m)  # first sep strictly after m
        limit = seps[hi] if hi < len(seps) else len(cmd)
        j = bisect.bisect_left(flags, m + 2)
        if j < len(flags) and flags[j] <= limit + 1:
            return True
    return False


def expand(path):
    return os.path.expanduser(os.path.expandvars(path))


def file_texts(cmd, cwd):
    """Contents of the message/body files the command names (-F, --file, --body-file)."""
    lex = shlex.shlex(cmd, posix=True, punctuation_chars=True)
    lex.whitespace_split, lex.commenters = True, ""  # "#" would drop the rest of e.g. fix#12
    try:
        toks = list(lex)
    except ValueError:
        toks = cmd.split()
    base, here, texts = cwd, cwd, []  # -C applies to its own git call only
    for i, tok in enumerate(toks):
        nxt = toks[i + 1] if i + 1 < len(toks) else ""
        if tok in ("git", "gh"):
            here = base
        elif tok == "cd":
            base = here = os.path.join(base, expand(nxt))
        elif tok == "-C":
            here = os.path.join(here, expand(nxt))
        m = re.fullmatch(r"(?:--(?:body-)?file(?:=(.*))?|-[a-zA-Z]*?F(.*))", tok)
        if not m:
            continue
        path = os.path.join(here, expand(m[1] or m[2] or nxt))
        try:
            if os.path.isfile(path):
                with open(path, errors="replace") as f:
                    texts.append(f.read(2**20))
        except (OSError, ValueError):
            pass
    return texts


def main():
    p = payload()
    name, args = tool(p)
    texts = []
    if name in ("Bash", "bash", "Shell", ""):
        cmd = command(args)
        if git_or_pr(cmd):
            texts.append(cmd)
            texts += file_texts(cmd, str(p.get("cwd") or "."))
    for key in ("message", "body", "commit_message", "pr_body"):
        v = args.get(key)
        if isinstance(v, str):
            texts.append(v)
    fp = args.get("file_path")
    if not isinstance(fp, str):
        fp = args.get("path") or args.get("filePath")
    if isinstance(fp, str) and os.path.basename(fp) in ("COMMIT_EDITMSG", "MERGE_MSG", "SQUASH_MSG"):
        if name.lower() == "write":
            v = args.get("content")
            if isinstance(v, str):
                texts.append(v)
        elif name.lower() == "edit":
            for key in ("new_string", "newString"):
                v = args.get(key)
                if isinstance(v, str):
                    texts.append(v)
        elif name.lower() == "multiedit":
            for e in args.get("edits") or []:
                if isinstance(e, dict):
                    for key in ("new_string", "newString"):
                        v = e.get(key)
                        if isinstance(v, str):
                            texts.append(v)
    if any(BAD.search(t) for t in texts):
        deny(MSG)


main()
