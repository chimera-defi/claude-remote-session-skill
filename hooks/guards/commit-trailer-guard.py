#!/usr/bin/env python3
"""PreToolUse guard: reject Claude-Session trailers and claude.ai session links in commits/PR bodies."""
import os
import re
import shlex
import subprocess
from _hook import command, deny, payload, tool

BAD = re.compile(r"Claude-Session\s*:|claude\.ai/[^\s\"'<>)]+", re.I)
GIT = re.compile(r"\bgit\b")
COMMIT = re.compile(r"\bcommit\b")
MERGE = re.compile(r"\bmerge\b")
MERGE_MSG = re.compile(r"\s(?:-m\b|--message\b|-F|--file\b)")
GH_PR = re.compile(r"\bgh\s+pr\s+(?:create|edit)\b")
MSG = "blocked: no Claude-Session: trailer or claude.ai link in commits/PR bodies; allowed footer is the model Co-Authored-By line or PR footer"


def git_or_pr(cmd):
    """A git commit, a git merge with a message, or gh pr create/edit. Each search starts where the last ended, so time stays linear."""
    cmd = cmd.replace("\\\n", " ")  # a continued line is one command
    for part in re.split(r"[\n;|&]", cmd):
        git = GIT.search(part)
        if not git:
            continue
        if COMMIT.search(part, git.end()):
            return True
        merge = MERGE.search(part, git.end())
        if merge and MERGE_MSG.search(part, merge.end()):
            return True
    return bool(GH_PR.search(cmd))


def expand(path):
    return os.path.expanduser(os.path.expandvars(path))


def roots_of(base):
    """The folders a commit message file may live in: the command's cwd, its repository, $HOME and the temp folders."""
    roots = [os.path.realpath(base)]
    try:
        top = subprocess.run(["git", "-C", base, "rev-parse", "--show-toplevel"], capture_output=True, text=True, timeout=5)
        if top.returncode == 0 and top.stdout.strip():
            roots.append(os.path.realpath(top.stdout.strip()))
    except (OSError, subprocess.SubprocessError):
        pass
    roots.append(os.path.realpath(os.path.expanduser("~")))
    roots += [os.path.realpath(v) for v in ["/tmp"] + [os.environ.get(k) for k in ("TMPDIR", "TMP", "TEMP")] if v]
    return roots


def contained(path, base):
    """True when the file the command names is inside the cwd, its repo, or $HOME: a token like
    -F /etc/hostname must not feed the guard an outside file (its content drives the block)."""
    try:
        rp = os.path.realpath(path)
    except OSError:
        return False
    return any(rp == r or rp.startswith(r + os.sep) for r in roots_of(base))


def file_texts(cmd, cwd):
    """Contents of the message/body files the command names (-F, --file, --body-file)."""
    lex = shlex.shlex(cmd, posix=True, punctuation_chars=True)
    lex.whitespace_split, lex.commenters = True, ""  # "#" would drop the rest of e.g. fix#12
    try:
        toks = list(lex)
    except ValueError:
        toks = cmd.split()
    base, here, texts = cwd, cwd, []  # -C applies to its own git call only
    start = cwd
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
            if os.path.isfile(path) and contained(path, start):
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
