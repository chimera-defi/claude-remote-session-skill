#!/usr/bin/env python3
"""PreToolUse guard: no recursive grep, find or all-history git grep that walks a folder listed as heavy.

Heavy folders (job worktrees, logs, transcripts) are one path per line in $CRSS_HOME/heavy-dirs.txt
("grep PATH" when only grep is slow there, because the files are big but few); no file, no blocks.
A search below a heavy folder (one job, one project) is allowed, and so is rg, which honors ignore files."""
import os
import re
import shlex
from fnmatch import fnmatch
from _hook import command, deny, payload, tool

GREPS = {"grep", "egrep", "fgrep", "rgrep"}
QUICK = re.compile(r"grep|\bfind\b")
HEREDOC = re.compile(r"<<-?\s*(['\"]?)(\w+)\1([^\n]*)\n.*?\n\s*\2[ \t]*(?=\n|$)", re.S)
SHALLOW = 3  # find -maxdepth may look this many levels into a heavy folder
SHELLS = {"bash", "sh", "zsh", "dash"}
PREFIX = {"sudo", "nice", "ionice", "nohup", "time", "timeout", "env", "command", "rtk", "proxy", "exec",
          "do", "then", "else", "if", "while", "!", "{"}
TAKES_VALUE = "efmABCdD"  # grep short options followed by a value
LONG_VALUE = {"--regexp", "--file", "--max-count", "--include", "--exclude", "--exclude-from", "--exclude-dir",
              "--after-context", "--before-context", "--context", "--directories", "--devices", "--label"}


def parts(path):
    return [p for p in path.split("/") if p]


class Heavy(str):
    """A heavy folder; find is false when only its contents are big, so listing it is fine."""

    def __new__(cls, path, find=True):
        self = super().__new__(cls, path)
        self.find = find
        return self


def heavy_dirs():
    home = os.environ.get("CRSS_HOME") or os.path.join(
        os.environ.get("XDG_CONFIG_HOME") or os.path.expanduser("~/.config"), "crss")
    try:
        with open(os.path.join(home, "heavy-dirs.txt"), encoding="utf-8") as fh:
            lines = [line.strip() for line in fh]
    except (OSError, ValueError):
        return []
    rows = [x.split(None, 1) if x.startswith("grep ") else ("", x) for x in lines if x and not x.startswith("#")]
    return [Heavy(os.path.normpath(os.path.expanduser(path)), kind != "grep") for kind, path in rows]


def resolve(path, cwd):
    """Absolute path, or None when it depends on something only the shell knows."""
    path = re.sub(r"^(?:\$HOME|\$\{HOME\})(?=/|$)", "~", path)
    path = os.path.expanduser(path)
    if "$" in path or "`" in path or (cwd is None and not path.startswith("/")):
        return None
    return os.path.normpath(os.path.join(cwd or "/", path))


def below(root, heavy):
    """Path components from root down to heavy, or None when searching root does not reach it."""
    r, h = parts(root), parts(heavy)
    if len(r) > len(h) or not all(fnmatch(b, a) for a, b in zip(r, h)):
        return None
    return h[len(r):]


def grep_roots(name, args):
    """(paths, excluded dir globs) of a recursive grep, else None."""
    recursive, pattern, paths, skip = name == "rgrep", False, [], []
    i, only_paths = 0, False
    while i < len(args):
        a = args[i]
        i += 1
        if only_paths or a == "-" or not a.startswith("-"):
            paths.append(a)
        elif a == "--":
            only_paths = True
        elif a.startswith("--"):
            key, eq, value = a.partition("=")
            if not eq and key in LONG_VALUE:
                value = args[i] if i < len(args) else ""
                i += 1
            recursive |= key in ("--recursive", "--dereference-recursive") or (key, value) == ("--directories", "recurse")
            pattern |= key in ("--regexp", "--file")
            if key == "--exclude-dir":
                skip.append(value.rstrip("/"))
        else:
            for n, c in enumerate(a[1:], 1):
                recursive |= c in "rR"
                if c in TAKES_VALUE:
                    pattern |= c in "ef"
                    value = a[n + 1:]
                    if not value:
                        value = args[i] if i < len(args) else ""
                        i += 1
                    recursive |= c == "d" and value == "recurse"
                    break
    if not recursive:
        return None
    return (paths if pattern else paths[1:]) or ["."], skip


def hits_grep(name, args, cwd, heavy):
    """Heavy folders the grep would walk."""
    roots, skip = grep_roots(name, args) or ([], [])
    hits = []
    for root in filter(None, (resolve(p, cwd) for p in roots)):
        for h in heavy:
            rest = below(root, h)
            if rest is not None and not any(fnmatch(part, s) for part in rest for s in skip):
                hits.append(h)
    return hits


def hits_find(args, cwd, heavy):
    """Heavy folders the find would walk."""
    while args and args[0] in ("-H", "-L", "-P"):
        args = args[1:]
    n = next((i for i, a in enumerate(args) if a[:1] in ("-", "!", "\x01")), len(args))
    roots, tests = args[:n] or ["."], args[n:]
    pairs = list(zip(tests, tests[1:]))
    depth = dict(pairs).get("-maxdepth", "")
    pruned = [b for a, b in pairs if a in ("-name", "-path", "-wholename")] if "-prune" in tests else []
    hits = []
    for root in filter(None, (resolve(p, cwd) for p in roots)):
        for h in (h for h in heavy if h.find):
            rest = below(root, h)
            if rest is None or (depth.isdigit() and int(depth) <= len(rest) + SHALLOW):
                continue
            if not any(fnmatch(part, g) for part in rest for g in pruned) and \
                    not any(fnmatch(h, g) or fnmatch(h, resolve(g, cwd) or g) for g in pruned):
                hits.append(h)
    return hits


def segments(cmd):
    """Simple commands as word lists, with redirections removed and quotes resolved."""
    lex = shlex.shlex(cmd, posix=True, punctuation_chars="();<>|&\n")
    lex.whitespace, lex.whitespace_split, lex.commenters = " \t\r", True, ""
    seg, skip = [], False
    for tok in lex:
        if tok and not set(tok) - set("();<>|&\n"):
            if "<" in tok or ">" in tok:
                if seg and seg[-1].isdigit():
                    seg.pop()
                skip = True
                continue
            yield seg, tok
            seg, skip = [], False
        elif skip:
            skip = False
        else:
            seg.append(tok)
    yield seg, ""


def search(cmd, cwd, heavy, depth=0):
    """The heavy folders the command would walk, ["history"] for an all-history git grep, or []."""
    if re.search(r"\bgit\b[^\n;|&]*\bgrep\b[^\n;|&]*(?:\$\(|`)\s*git\b[^\n;|&]*\brev-list\b", cmd):
        return ["history"]
    # find's \( \) \; are arguments, not shell syntax
    cmd = re.sub(r"\\\n", " ", cmd)
    cmd = re.sub(r"\\[();]", " \x01 ", cmd)
    saved = []
    try:
        segs = list(segments(cmd))
    except ValueError:
        return []
    for seg, sep in segs:
        while seg and (seg[0] in PREFIX or re.match(r"\w+=", seg[0])
                       or (len(seg) > 1 and re.fullmatch(r"-\w*|\d+[smh]?", seg[0]))):
            seg = seg[1:]
        if seg:
            name, args = os.path.basename(seg[0]), seg[1:]
            hit = []
            if name in ("cd", "pushd"):
                target = [a for a in args if a != "--"]
                cwd = resolve(target[0], cwd) if target else os.path.expanduser("~")
            elif name in GREPS:
                hit = hits_grep(name, args, cwd, heavy)
            elif name == "find":
                hit = hits_find(args, cwd, heavy)
            if not hit and depth < 3:
                for i, a in enumerate(seg):
                    run = i and seg[i - 1].startswith("-") and seg[i - 1].endswith("c") and name in SHELLS
                    if run or ("$(" in a and " " in a):
                        inner = a if run else a[a.index("$(") + 2:].rsplit(")", 1)[0]
                        hit = hit or search(inner, cwd, heavy, depth + 1)
            if hit:
                return hit
        if "(" in sep:
            saved.append(cwd)
        elif ")" in sep and saved:
            cwd = saved.pop()
    return []


def main():
    p = payload()
    name, args = tool(p)
    if name and name not in ("Bash", "bash", "Shell"):
        return
    cmd = command(args)
    if not QUICK.search(cmd):
        return
    heavy = heavy_dirs()
    if not heavy:
        return
    cwd = p.get("cwd")
    hit = search(HEREDOC.sub(r"\3", cmd), cwd if isinstance(cwd, str) and cwd else None, heavy)
    if hit == ["history"]:
        deny("git grep over every commit runs for hours: use `git log -S TEXT` or `git log -G REGEX -- PATH`, or grep one commit")
    if hit:
        names = sorted({os.path.basename(h) for h in hit})
        deny(f"this search walks {', '.join(dict.fromkeys(hit))} (job copies, logs or transcripts, many GB): name the folder "
             f"you need, use `rg`, or add {' '.join('--exclude-dir=' + n for n in names)} "
             f"(find: -maxdepth N, or -name {names[0]} -prune -o ...)")


main()
