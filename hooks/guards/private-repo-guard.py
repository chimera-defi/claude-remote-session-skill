#!/usr/bin/env python3
"""PreToolUse Bash guard on gh: `gh repo create` must pass --private, and a PR merge (gh pr merge, gh api
.../pulls/N/merge, coland, kland) honours the landing.hold entries the merge train already reads. The hold's owner
and its desk may merge. A plain git merge or push is not checked."""
import functools
import json
import os
import re
import shlex
import subprocess
import sys
import time
from _hook import deny, drop_heredocs, payload, resolve, scripts, shell_cmd

MSG = "gh repo create needs --private; new GitHub repos start private (only the operator publicizes after leak scan and review)"
CREATE_VALUE_FLAGS = {"-d", "--description", "-g", "--gitignore", "-h", "--homepage",
                      "-l", "--license", "-r", "--remote", "-s", "--source",
                      "-t", "--team", "-p", "--template"}
SEPARATORS = (";", "&&", "||", "|", "&", "(", ")")


WRAPPER_VALUE_FLAGS = {
    "sudo": {"-u", "-g", "-C", "-D", "-h", "-p", "-r", "-t", "-U", "-T", "-R", "--user", "--group", "--chdir",
             "--host", "--prompt", "--role", "--type", "--other-user", "--command-timeout"},
    "doas": {"-u", "-C"}, "env": {"-u", "-C", "-S", "--unset", "--chdir", "--split-string"},
    "nice": {"-n", "--adjustment"}, "ionice": {"-c", "-n", "-p", "-P", "-u", "--class", "--classdata"},
    "stdbuf": {"-i", "-o", "-e", "--input", "--output", "--error"},
    "timeout": {"-s", "-k", "--signal", "--kill-after"}, "exec": {"-a"}, "time": {"-f", "-o"},
    "watch": {"-n", "--interval"},
    "su": {"-c", "--command", "-g", "--group", "-G", "--supp-group", "-s", "--shell", "-w", "--whitelist-environment"},
}
WRAPPERS = frozenset(WRAPPER_VALUE_FLAGS) | {"builtin", "command", "nohup", "setsid", "rtk", "proxy"}


def env_split(words, i):
    """(split-string, index after it) for an env -S/--split-string option, including attached and clustered forms."""
    t = words[i]
    if t == "-S" or t == "--split-string":
        return (words[i + 1] if i + 1 < len(words) else None), i + 2
    if t.startswith("-S"):
        return t[2:], i + 1
    if t.startswith("--"):
        opt, eq, val = t.partition("=")
        if len(opt) >= 3 and "--split-string".startswith(opt):
            return (val if eq else (words[i + 1] if i + 1 < len(words) else None)), (i + 1 if eq else i + 2)
        return None
    if t.startswith("-") and len(t) > 1:
        for j, c in enumerate(t[1:], 1):
            if c == "S":
                if j + 1 < len(t):
                    return t[j + 1:], i + 1
                return (words[i + 1] if i + 1 < len(words) else None), i + 2
            if c in "uC":
                return None  # its value follows or is attached; either way no -S in this token
    return None


def command_index(words, found=None, depth=0):
    """Index of the command word after leading assignments and wrappers (with their options), or None."""
    i = 0
    while i < len(words):
        w = words[i]
        base = os.path.basename(w)
        if base == "command" and (re.match(r"(?:-p+ )*-p*[vV]", " ".join(words[i + 1:i + 9])) or words[i + 1:i + 2] in (["-v"], ["-V"])):
            return None  # a lookup, runs nothing
        if base in WRAPPERS:
            i += 1
            while i < len(words):
                t = words[i]
                if base == "env":
                    split = env_split(words, i)
                    if split is not None:
                        val, nxt = split
                        rest = ([val] if val is not None else []) + words[nxt:]
                        if rest and found is not None:
                            found.extend(create_arg_list(" ".join(rest), depth + 1, True))
                        return None  # env splits the rest into one string and runs it
                if os.path.basename(t) in WRAPPERS:
                    break
                if t.startswith("-"):
                    i += 2 if t in WRAPPER_VALUE_FLAGS.get(base, ()) else 1
                    continue
                if LEAD_WORD.fullmatch(t):
                    i += 1
                    continue
                break
            continue
        if LEAD_WORD.fullmatch(w):
            i += 1
            continue
        return i
    return None


def create_arg_list(cmd, depth=0, strict=False):
    """The words after each repo create|new; strict (a filled-in or nested text): only where gh itself is the command run."""
    try:
        lex = shlex.shlex(cmd, posix=True, punctuation_chars=True)
        lex.whitespace_split = True
        toks = list(lex)
    except ValueError:
        toks = cmd.split()
    found, seg, runner, lead = [], [], False, True
    def scan(words):
        first = command_index(words, found, depth)
        if strict and (first is None or os.path.basename(words[first]) != "gh"):
            return
        for j, t in enumerate(words):
            if t == "repo" and j + 1 < len(words) and words[j + 1] in ("create", "new") and (not strict or j == first + 1):
                found.append(words[j + 2:])
    # single pass: split on separators, then read each command's arguments after repo create|new
    for tok in toks:
        if tok in SEPARATORS:
            scan(seg); seg, runner, lead = [], False, True
            continue
        # a shell or eval runs its quoted string argument as a command of its own
        if runner and depth < 3 and re.search(r"\s", tok):
            found.extend(create_arg_list(tok, depth + 1, True)); runner = False
        elif lead and os.path.basename(tok) in RUNNERS - {"xargs", "batch"}:
            runner = True
        lead = lead and bool(LEAD_WORD.fullmatch(tok))
        seg.append(tok)
    scan(seg)
    return found


def visibility_flags(tokens):
    seen, i = [], 0
    while i < len(tokens):
        t = tokens[i]
        if t == "--":
            break
        if t.startswith("--") and "=" in t:
            name, val = t.split("=", 1)
            if val.lower() not in ("false", "0"):
                seen.append(name)
        else:
            seen.append(t)
        i += 2 if t in CREATE_VALUE_FLAGS else 1
    return seen


SWARM = os.environ.get("COLAND_SWARM") or os.path.expanduser("~/.sessions/launcher-ledger/swarm")
ROUTING = os.environ.get("COLAND_ROUTING") or os.path.expanduser("~/.config/crss/routing.json")
MERGE_WORD = re.compile(r"\bmerge\b|\b(?:co|k)land\b")
MERGE_API = re.compile(r"(?:https://api\.github\.com)?/?repos/([^/]+/[^/]+)/pulls/([^/]+)/merge")
PR_URL = re.compile(r"https?://[^/]+/([^/]+/[^/]+)/pull/(\d+)")
MERGE_VALUE_FLAGS = {"-t", "--subject", "-b", "--body", "-F", "--body-file", "-A", "--author-email", "--match-head-commit"}
LEAD_WORD = re.compile(r"-.*|[\d.]+[smh]?|\w+=.*|nice|timeout|env|time|batch|rtk|proxy|python3?|if|then|do|else|!|{")  # may stand before a command
COMMENT_LINE = re.compile(r"^[ \t]*#[^\n]*(?<!['\"])$", re.M)  # its apostrophes are not quotes; one ending in a quote may close a string
RUNNERS = {"bash", "sh", "zsh", "dash", "eval", "ssh", "xargs", "batch", "watch", "su"}


def out(args, cwd=None, timeout=1.0):
    """The command's trimmed stdout, or "" when it fails or is too slow: the hook itself has 5 s."""
    try:
        r = subprocess.run(args, cwd=cwd, stdin=subprocess.DEVNULL, capture_output=True, text=True, timeout=timeout)
    except (OSError, ValueError, subprocess.SubprocessError):
        return ""
    return r.stdout.strip() if r.returncode == 0 else ""


def segments(cmd, depth=0):
    """Each simple command as its words, and "(" or ")" around a subshell or $( ); redirections and comments are left
    out, and quoted text that a shell or a $( ) will run is parsed too."""
    cmd = re.sub(r"(?<=\s)\d+(?=[<>])", "", COMMENT_LINE.sub("", cmd.replace("\\\n", " ")))
    lex = shlex.shlex(cmd, posix=True, punctuation_chars="();&|<>\n")
    lex.whitespace, lex.whitespace_split, lex.commenters = " \t\r", True, ""
    try:
        toks = list(lex)
    except ValueError:
        toks = re.split(r"[ \t\r]+", re.sub(r"([;&|()<>\n]+)", r" \1 ", cmd))
    seg, open_segs, runner, comment, redirect = [], [], False, False, False
    for tok in [*toks, "\n"]:
        mark = tok and not set(tok) - set("();&|<>\n")
        if comment and not (mark and "\n" in tok):
            continue
        comment = False
        if mark and set(tok) & set("<>") and "(" not in tok:
            redirect = True
        elif mark:
            for c in tok:
                if c == "(":  # a command goes on after its $( )
                    goes_on = bool(seg) and seg[-1].endswith("$")
                    open_segs.append(seg if goes_on else [])
                    if seg and not goes_on:
                        yield seg
                    yield ["("]
                    seg = []
                else:
                    if seg:
                        yield seg
                    seg = open_segs.pop() if c == ")" and open_segs else []
                    if c == ")":
                        yield [")"]
            runner = redirect = False
        elif redirect:
            redirect = False
        elif re.fullmatch(r"#\S*", tok) and not (seg and seg[-1] in MERGE_VALUE_FLAGS):
            comment = True
        else:
            if (runner or "$(" in tok or "`" in tok) and depth < 3 and MERGE_WORD.search(tok) and re.search(r"\s", tok):
                yield from segments(tok.replace("`", "\n"), depth + 1)
            runner = runner or os.path.basename(tok) in RUNNERS
            seg.append(tok)
    yield from filter(None, open_segs)


def merges(cmd, cwd):
    """(slug, dir, target) of every merge: slug or dir names the repo, target is a PR number or a branch ("" = dir's own)."""
    outer, exported = [], ""
    for seg in segments(cmd):
        names = [os.path.basename(t) for t in seg]
        gh_repo = next((t[8:] for t in seg if t.startswith("GH_REPO=")), exported)
        if names[0] in ("export", "unset"):
            exported = "" if "GH_REPO" in seg and names[0] == "unset" else gh_repo
        elif seg == ["("]:
            outer.append((cwd, exported))
        elif seg == [")"]:
            cwd, exported = outer.pop() if outer else (cwd, exported)
        elif names[0] == "cd":
            to = next((t for t in seg[1:] if not re.match(r"-.", t)), "~")
            cwd = os.path.join(cwd, os.path.expanduser(os.path.expandvars(to))) if to != "-" and "$(" not in to and to[-1:] != "$" else cwd
        elif "gh" in names:
            args = seg[names.index("gh") + 1:]
            api = next((m for m in map(MERGE_API.fullmatch, args) if m), None)
            if "api" in args and api:
                if re.search(r"(?:^| )(?:-X|--method)[ =]?PUT(?: |$)", " ".join(args), re.I):
                    yield (gh_repo if "{" in api[1] and "$" not in api[1] else api[1]), cwd, api[2]
            elif not {"--help", "-h", "--disable-auto"} & set(args):
                slug, words, i = gh_repo, [], 0
                while i < len(args):
                    t = args[i]
                    if t in ("-R", "--repo"):
                        slug, i = "".join(args[i + 1:i + 2]), i + 1
                    elif t.startswith("--repo=") or re.match(r"-R.", t):
                        slug = t.removeprefix("--repo=").removeprefix("-R").removeprefix("=")
                    elif t in MERGE_VALUE_FLAGS:
                        i += 1
                    elif not t.startswith("-"):
                        words.append(t)
                    i += 1
                if words[:2] != ["pr", "merge"]:
                    continue
                target = "".join(words[2:3])
                if url := PR_URL.match(target):
                    slug, target = url[1], url[2]
                yield "/".join(slug.split("/")[-2:]), cwd, target
        else:
            tool = next((n for n, t in zip(names, seg) if not LEAD_WORD.fullmatch(t)), "")
            tool = tool if tool in ("coland", "kland") else ""
            args = [t for i, t in enumerate(seg) if i > names.index(tool) and not t.startswith("-") and seg[i - 1] != "--test"] if tool else []
            for branch in args[3:] if tool == "coland" else args[1:2]:
                roots = (cwd, *map(os.path.expanduser, ("~/workspace", "~/.sessions")))
                paths = (os.path.join(r, os.path.expanduser(os.path.expandvars(args[0]))) for r in roots)
                yield "", next(filter(os.path.isdir, paths), cwd), branch


@functools.lru_cache(None)
def origin(path):
    m = re.search(r"([^/:]+/[^/]+?)(?:\.git)?/?$", out(["git", "-C", path, "remote", "get-url", "origin"]))
    return m[1].lower() if m else ""


@functools.lru_cache(None)
def common_dir(path):
    return os.path.realpath(os.path.join(path, out(["git", "-C", path, "rev-parse", "--git-common-dir"]) or "?"))


def held_repo(paths, slug, cwd, cmd):
    """The held checkout this merge goes to: same GitHub repo, or for a directory the same git repo."""
    name = slug.split("/")[-1].lower()
    for p in paths:
        base = os.path.basename(p).lower()
        if "$" in slug:  # only the shell knows the value: go by a held name written in the command
            if re.search(rf"(?<![\w-]){re.escape(base)}(?![\w-])", cmd.lower()):
                return p
        elif slug:
            if slug.lower() == (origin(p) or f"{slug.lower()[:-len(name)]}{base}"):
                return p
        elif common_dir(cwd) == common_dir(p) or (origin(p) and origin(cwd) == origin(p)):
            return p
    return None


def owns(session, owner):
    """The hold's owner under any dated name (NAME-1221), or its desk: NAME-desk for NAME or NAME-owner."""
    me, boss = (re.sub(r"-\d+$", "", n.removeprefix("ah_")) for n in (session, owner))
    return bool(me) and me in (boss, boss.removesuffix("-owner") + "-desk")


def check_holds(cmd, cwd):
    if not (MERGE_WORD.search(cmd) and re.search(r"\bgh\b|land\b", cmd)):
        return
    cmd, cwd = (s.replace("\0", "").encode("utf-8", "replace").decode() for s in (cmd, cwd))
    todo = list(dict.fromkeys(merges(drop_heredocs(cmd), cwd)))
    if not todo:
        return
    try:
        with open(ROUTING, encoding="utf-8") as f:
            entries = json.load(f)["landing"]["hold"]
        sys.path.insert(0, os.path.join(SWARM, "current/src"))
        from swarm.core.landing.restack import _active_holds, _hold_for
        holds = _active_holds(entries, time.time())
    except Exception:  # no swarm on this host, or no holds
        return
    pane = os.environ.get("TMUX_PANE")
    me = (pane and out([os.environ.get("CRSS_TMUX") or "tmux", "display-message", "-p", "-t", pane, "#S"])) or os.environ.get("CRSS_NAME", "")
    holds = {k: h for k, h in holds.items() if not owns(me, h["owner"])}
    paths = list(dict.fromkeys(k if isinstance(k, str) else k[0] for k in holds))
    slow = time.time() + 1  # no PR lookup starts later than this, so the hook ends inside its 5 s
    for slug, where, target in todo:
        repo = held_repo(paths, slug, where, cmd)
        if not repo:
            continue
        hold, branch = holds.get(repo), target
        if not hold:
            if target.isdigit() or "$" in target:
                at = ["-R", slug] if slug and "$" not in slug else []
                branch = out(["gh", "pr", "view", target, *at, "--json", "headRefName", "-q", ".headRefName"], where, 2.5) if time.time() < slow else ""
                if not branch:
                    deny(f"held: {os.path.basename(repo)} has held branches and the branch of PR {target} could not be read in time; merge one PR per command, by number")
            hold = _hold_for(holds, repo, branch or out(["git", "-C", where, "branch", "--show-current"]))
        if hold:
            until = time.strftime(" until %Y-%m-%d %H:%MZ", time.gmtime(hold["until"])) if hold["until"] else ""
            what = " ".join([os.path.basename(repo), *([hold["branch"]] if hold.get("branch") else [])])
            deny(f"held: {what}, by {hold['owner']}{until}: {' '.join(hold['why'].split())} (landing.hold; its owner merges it or lifts the hold)")


ANSI_SIMPLE = {"a": "\a", "b": "\b", "e": "\x1b", "E": "\x1b", "f": "\f", "n": "\n", "r": "\r",
               "t": "\t", "v": "\v", "\\": "\\", "'": "'", '"': '"', "?": "?"}
HEX_WORD = set("0123456789abcdefABCDEF")

def ansi_decode(s):
    """The text of bash's $'...': ANSI-C escapes resolved, as shlex does not."""
    out, i = [], 0
    while i < len(s):
        if s[i] != "\\":
            if s[i] == "\x00":
                break
            out.append(s[i]); i += 1; continue
        i += 1
        if i >= len(s):
            break
        c, i = s[i], i + 1
        if c in ANSI_SIMPLE:
            out.append(ANSI_SIMPLE[c])
        elif c in "xX":
            j = i
            while j < len(s) and j < i + 2 and s[j] in HEX_WORD:
                j += 1
            out.append(chr(int(s[i:j], 16)) if j > i else "\\" + c); i = j
        elif c in "01234567":
            j = i
            while j < len(s) and j < i + 2 and s[j] in "01234567":
                j += 1
            out.append(chr(int(c + s[i:j], 8) & 0xff)); i = j
        elif c in "uU":
            n, j = (4 if c == "u" else 8), i
            while j < len(s) and j < i + n and s[j] in HEX_WORD:
                j += 1
            try:
                out.append(chr(int(s[i:j], 16)) if j > i else "\\" + c)
            except (ValueError, OverflowError):
                out.append("\\" + c)
            i = j
        elif c == "c" and i < len(s):
            ch, i = s[i], i + 1
            out.append("\x7f" if ch == "?" else chr(ord(ch.upper()) ^ 0x40 if ch.isascii() and ch.isalpha() else ord(ch) & 0x1f))
        else:
            out.append(c)
        if out and out[-1] == "\x00":
            out.pop()
            break
    return "".join(out)

def ansi_quotes(cmd):
    """Bash's $'...' and $"..." as plain shell quotes, so shlex sees the command they build."""
    cmd = re.sub(r"\$'((?:\\.|[^'\\])*)'",
                 lambda m: "'" + ansi_decode(m.group(1)).replace("'", "'\\''") + "'", cmd)
    return re.sub(r'\$"((?:\\.|[^"\\])*)"', lambda m: '"' + m[1] + '"', cmd)


def filled_cmds(cmd):
    """cmd with uses of a variable holding a quoted command line (c='gh repo create x --public'; $c) filled in."""
    vals = {}
    for m in re.finditer(r"""(?<![\w$])([A-Za-z_]\w*)=(['"])((?:\\.|(?!\2).)*)\2""", cmd, re.S):
        if re.search(r"\s", m[3]):
            vals[m[1]] = re.sub(r"\\([\\$`\"])", r"\1", m[3])
    if not vals:
        return cmd
    return re.sub(r"\$(?:\{([A-Za-z_]\w*)\}|([A-Za-z_]\w*))", lambda m: vals.get(m[1] or m[2], m[0]), cmd)


def main():
    p = payload()
    cmd = shell_cmd(p)
    if cmd is None:
        return
    cmd = filled_cmds(ansi_quotes(cmd))
    # also with gh repo $(echo create) or R=repo; gh $R filled in
    for rest in [r for c in dict.fromkeys((cmd, *(resolve(s, "gh|repo|create|new") for s in (cmd, *scripts(cmd))))) for r in create_arg_list(c, strict=c != cmd)]:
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
    check_holds(cmd, str(p.get("cwd") or os.getcwd()))  # last: a crash or a timeout in it must not skip the checks above


main()
