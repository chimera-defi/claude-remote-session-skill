#!/usr/bin/env python3
"""PreToolUse guard: no recursive grep, find or all-history git grep that walks a folder listed as heavy.

Heavy folders (job worktrees, logs, transcripts) are one path per line in $CRSS_HOME/heavy-dirs.txt
("grep PATH" when only grep is slow there, because the files are big but few); no file, no blocks.
A search below a heavy folder (one job, one project) is allowed, and so is rg, which honors ignore files."""
import os
import re
import shlex
from fnmatch import fnmatch
from _hook import HEREDOC, command, deny, payload, tool

GREPS = {"grep", "egrep", "fgrep", "rgrep"}
QUICK = re.compile(r"grep|\bfind\b")
COMMENT = re.compile(r"^((?:[^'\"\n]*?[\s;])?)#.*$", re.M)  # only when no quote comes before it on the line
ALL_COMMITS = re.compile(r"(?:\$\(|`)\s*git\b[^`)]{0,200}\brev-list\b([^`)]{0,200})")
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
                # bash expands {a,b} only when it is attached with "="
                m = eq and re.fullmatch(r"([^{}]*)\{([^{}]*,[^{}]*)\}([^{}]*)", value)
                globs = [m[1] + x + m[3] for x in m[2].split(",")] if m else [value]
                skip.extend(g.rstrip("/") for g in globs)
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
            if rest is None or (depth.isdecimal() and int(depth) <= len(rest) + SHALLOW):
                continue
            # pruning the heavy folder or any folder above it is enough
            chain = [os.path.join("/", *parts(h)[:len(parts(h)) - n]) for n in range(len(rest))]
            if not any(fnmatch(part, g) for part in rest for g in pruned) and \
                    not any(fnmatch(c, g) or fnmatch(c, resolve(g, cwd) or g) for g in pruned for c in chain):
                hits.append(h)
    return hits


def plain(cmd):
    """The command without heredoc bodies and comments."""
    lines = cmd.split("\n")
    last = {line.strip(): n for n, line in enumerate(lines)}
    out, n = [], 0
    while n < len(lines):
        line, n = lines[n], n + 1
        for _, word in HEREDOC.findall(line):
            if last.get(word, -1) >= n:
                n = next(i for i in range(n, len(lines)) if lines[i].strip() == word) + 1
        out.append(HEREDOC.sub("", line))
    return COMMENT.sub(r"\1", "\n".join(out))


def every_commit(words):
    """Whether these git rev-list words name whole ref sets, with no count limit and no excluded side."""
    if "--" in words:
        words = words[:words.index("--")]
    flat = [w.strip("'\"") for w in words]
    whole = any(re.match(r"--(all|branches|tags|remotes)(=|$)", w) for w in flat)
    i = 0
    while i < len(flat):
        w = flat[i]
        i += 1
        if w == "--glob":
            pat = flat[i] if i < len(flat) else ""
            i += 1
        elif w.startswith("--glob="):
            pat = w[len("--glob="):]
        else:
            continue
        whole = whole or bool(re.search(r"[*?[]", pat))
    whole = whole or any(re.match(r"--(reflog|walk-reflogs)(=|$)", w) for w in flat)
    return (whole
            and "--not" not in words[:-1]
            and not any(re.match(r"-\d|-n|--max-count|\^", w) or ".." in w for w in words))


def git_grep(name, args):
    while name == "git" and args and args[0].startswith("-"):
        args = args[2 if args[0] in ("-C", "-c") else 1:]
    return name == "git" and args[:1] == ["grep"]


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
    # find's \( \) \; are arguments, not shell syntax
    cmd = re.sub(r"\\\n", " ", cmd)
    cmd = re.sub(r"\\[();]", " \x01 ", cmd)
    saved, in_git_grep = [], False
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
            if in_git_grep and "rev-list" in args and every_commit(args[args.index("rev-list") + 1:]):
                return ["history"]
            in_git_grep = git_grep(name, args) and seg[-1].endswith("$") and sep.startswith("(")
            if git_grep(name, args) and any(every_commit(m.split()) for m in ALL_COMMITS.findall(" ".join(args))):
                return ["history"]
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
    hit = search(plain(cmd), cwd if isinstance(cwd, str) and cwd else None, heavy)
    if hit == ["history"]:
        deny("git grep over every commit runs for hours: use `git log -S TEXT` or `git log -G REGEX -- PATH`, or grep one commit")
    if hit:
        names = sorted({os.path.basename(h) for h in hit})
        deny(f"this search walks {', '.join(dict.fromkeys(hit))} (job copies, logs or transcripts, many GB): name the folder "
             f"you need, use `rg`, or add {' '.join('--exclude-dir=' + n for n in names)} "
             f"(find: -maxdepth N, or -name {names[0]} -prune -o ...)")


main()
