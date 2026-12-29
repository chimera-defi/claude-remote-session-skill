#!/usr/bin/env python3
"""PreToolUse Bash guard: no pattern kills (pkill, killall, pgrep piped into kill or into a while-read loop that kills,
kill $(pgrep ...)). Only words the shell would run count, also inside $(...), bash -c, eval, ssh and a heredoc fed to
a shell; a mention in a search, an echo, a message or a brief passes."""
import re
import shlex
from _hook import deny, payload, resolve, scripts, shell_cmd

MSG = "pattern-kill blocked: record the PID at start and kill only that PID (no pkill -f, killall, or pgrep | xargs kill)"
LEX = re.compile(r"""(?P<sp>[ \t\r]+)|(?P<arith>\$?\(\((?:[^()\n;]|\([^()\n;]*\))*\)\))|(?P<op>\d*[<>]&[\d-]*|&>>?|<<<|<<-?|\d*>>|\|\||&&|\|&|;;|\d*[<>]|[;&|\n()])"""
                 r"""|\$'(?P<ansic>(?:\\.|[^'\\])*)'?|'(?P<sq>[^']*)'?|\$?"(?P<dq>(?:\\.|\$\((?:[^()]|\([^()]*\))*\)|[^"\\])*)"?|`(?P<bq>[^`]*)`?|\\(?P<esc>.)"""
                 r"""|(?P<w>(?:\$\{[^}\n]{0,200}\}|\$\w+|\$[@*#?!$-]|\$(?!['"])|\{\}|[^\s'"`\\;&|(){}<>\d$]|\d+(?![\d<>]))+|\d+)|(?P<brace>[{}])|.""", re.S)
ENDS = {";", ";;", "&", "&&", "||", "\n"}
PIPES = {"|", "|&"}
KEYWORDS = {"!", "if", "then", "else", "elif", "do", "while", "until", "{", "}"}
OPENS = ENDS | PIPES | KEYWORDS | {"(", "sudo", "command"}
LOOPS = {"while", "until", "for", "select"}
WRAPPERS = {"sudo", "doas", "command", "builtin", "exec", "env", "nohup", "setsid", "time", "timeout", "nice", "ionice",
            "stdbuf", "xargs", "watch", "rtk", "proxy"}
SHELLS = {"bash", "sh", "zsh", "dash", "ksh"}
ASSIGN = re.compile(r"\w+\+?=")
TAKES_VALUE = re.compile(r"-[ugsICda]|--(user|group|signal)")  # wrapper options followed by a value
NUMBER = re.compile(r"[\d.]+[smhd]?$")
LISTING = {"ss", "netstat", "lsof"}
PORT_PID = re.compile(r"(?::\d+|(?:sport|dport)\s*[=<>]=?\s*:?\d+|-p\s*\d+|-p\d+|--pid[= ]\d+|pid=\d+)")


def substitutions(s):
    """The command texts inside $(...) and backquotes of a double-quoted string or a heredoc."""
    out, i = [], 0
    while (m := re.compile(r"\\.|\$\(|`[^`]*", re.S).search(s, i)):
        i = m.end()
        if m[0][0] == "`":
            out.append(m[0][1:])
            i += 1
        elif m[0] == "$(":
            depth = 1
            for p in re.compile(r"[()]").finditer(s, i):
                depth += 1 if p[0] == "(" else -1
                if not depth:
                    break
            end = p.start() if not depth else len(s)
            out.append(s[i:end])
            i = end
    return out


SIMPLE = {"a": "\a", "b": "\b", "e": "\x1b", "E": "\x1b", "f": "\f", "n": "\n", "r": "\r",
          "t": "\t", "v": "\v", "\\": "\\", "'": "'", '"': '"', "?": "?"}
HEX = set("0123456789abcdefABCDEF")


def ansi_decode(s):
    """The text bash's $'...' gives: escapes are resolved, so $'\\x70kill' is pkill."""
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
        if c in SIMPLE:
            out.append(SIMPLE[c])
        elif c in "xX":
            j = i
            while j < len(s) and j < i + 2 and s[j] in HEX:
                j += 1
            out.append(chr(int(s[i:j], 16)) if j > i else "\\" + c); i = j
        elif c in "01234567":
            j = i
            while j < len(s) and j < i + 2 and s[j] in "01234567":
                j += 1
            out.append(chr(int(c + s[i:j], 8) & 0xff)); i = j
        elif c in "uU":
            n, j = (4 if c == "u" else 8), i
            while j < len(s) and j < i + n and s[j] in HEX:
                j += 1
            if j > i:
                try:
                    out.append(chr(int(s[i:j], 16)))
                except (ValueError, OverflowError):
                    pass
            else:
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


def lex(cmd):
    """[(kind, text, inner)]: kind "op" or "word" (quotes removed). inner: command texts inside the word; for a heredoc
    delimiter, (body, whether it is quoted)."""
    toks, late, i = [], [], 0  # late: heredocs whose body starts on the next line
    word, quoted, inner = None, False, []

    def flush():
        nonlocal word, quoted, inner
        if word is None:
            return
        if toks and toks[-1][:2] in (("op", "<<"), ("op", "<<-")):
            late.append((len(toks), word, quoted, "\t*" if toks[-1][1] == "<<-" else ""))
        # a quoted ";" or "do" is no operator or keyword
        toks.append(("word", word + "\0" if quoted and word in OPENS | LOOPS | {"done"} else word, inner))
        word, quoted, inner = None, False, []

    while i < len(cmd):
        if word is None and cmd[i] == "#":
            i = cmd.find("\n", i)
            if i < 0:
                break
        m = LEX.match(cmd, i)
        i, kind, text = m.end(), m.lastgroup, m[m.lastgroup] if m.lastgroup else ""
        if kind == "brace" and word is None:
            kind = "op"
        if kind in ("sp", "op"):
            flush()
            if kind == "op":
                toks.append(("op", text, []))
            if text == "\n":
                for at, delim, plain, tabs in late:
                    end = re.compile(r"^%s%s$" % (tabs, re.escape(delim)), re.M).search(cmd, i)
                    toks[at] = ("word", delim, (cmd[i:end.start() if end else len(cmd)], plain))
                    i = end.end() if end else len(cmd)
                late = []
            continue
        if kind == "ansic":
            text = ansi_decode(text)
        word = (word or "") + text
        quoted = quoted or kind in ("sq", "dq", "esc", "ansic")
        if kind == "dq":
            inner += substitutions(text)
        elif kind == "bq":
            inner.append(text)
    flush()
    return toks


def command_at(words):
    """(index of the word that is run, whether xargs runs it); (None, ...) when there is none."""
    i, xargs = 0, False
    while i < len(words):
        name = words[i].rsplit("/", 1)[-1]
        if name in WRAPPERS:
            i, xargs = i + 1, xargs or name == "xargs"
            while i < len(words) and (words[i][:1] == "-" or NUMBER.match(words[i])):
                if name == "command" and words[i] == "--":
                    i += 1
                    break
                if name == "command" and re.fullmatch(r"-[pvV]+", words[i]) and ("v" in words[i] or "V" in words[i]):
                    return None, xargs
                i += 2 if TAKES_VALUE.fullmatch(words[i]) and not (name in ("sudo", "doas") and words[i] == "-s") else 1
        elif name in KEYWORDS or ASSIGN.match(words[i]):
            i += 1
        else:
            return i, xargs
    return None, xargs


def name_of(words):
    """The command run, "" for none and for a kill that sends no signal."""
    i, _ = command_at(words)
    name = "" if i is None else words[i].rsplit("/", 1)[-1]
    return "" if name == "kill" and probe(words[i + 1:]) else name


def probe(args):
    """kill -0 and kill -l send no signal."""
    return args[:1] in (["-0"], ["-l"], ["-L"]) or args[:2] == ["-s", "0"]


def no_pattern(args):
    """pkill -P PID (the children of a recorded PID) or a version or help call: nothing is matched by name."""
    return args[:1] in (["-V"], ["--version"], ["--help"]) or bool(re.fullmatch(r"(-(\d+|[A-Z]{3,}) )?-P [\d,]+( -(\d+|[A-Z]{3,}))?", " ".join(args)))


def script_of(name, args):
    """The command text a shell, eval or ssh is given as arguments."""
    if name in SHELLS:
        at = next((k for k, a in enumerate(args) if re.fullmatch(r"-[a-z]*c[a-z]*", a)), None)
        return "" if at is None else " ".join(args[at + 1:at + 2])
    if name == "eval":
        return " ".join(args)
    if name == "trap":
        return " ".join([a for a in args if a != "--"][:1])
    if name == "su":
        i = 0
        while i < len(args):
            a = args[i]
            head, eq, val = a.partition("=")
            if head in ("-c", "--command", "--session-command") and not eq:
                return args[i + 1] if i + 1 < len(args) else ""
            if eq and head[2:] in ("command", "session-command"):
                return val
            if head.startswith("--"):
                hits = [o for o in ("command", "session-command", "whitelist-environment", "group", "supp-group", "shell")
                        if o.startswith(head[2:])]
                if len(hits) == 1:
                    if hits[0] in ("command", "session-command"):
                        return val if eq else (args[i + 1] if i + 1 < len(args) else "")
                    if not eq:
                        i += 2
                        continue
                i += 1
                continue
            if head.startswith("-") and not head.startswith("--"):
                if "c" in head[1:]:
                    j = a.index("c", 1)
                    return a[j + 1:] or (args[i + 1] if i + 1 < len(args) else "")
                i += 2 if a[-1] in "sgGwu" else 1
                continue
            i += 1
        return ""
    if name == "ssh":
        i = 0
        while i < len(args) and args[i][:1] == "-":
            i += 2 if re.fullmatch(r"-[bcDEeFIiJLlmOopQRSWw]", args[i]) else 1
        return " ".join(args[i + 1:])
    return ""


def env_split(words):
    """The split-string of an env -S/--split-string option in wrapper position, else ""."""
    i = 0
    while i < len(words):
        name = words[i].rsplit("/", 1)[-1]
        if name in KEYWORDS or ASSIGN.match(words[i]):
            i += 1
            continue
        if name not in WRAPPERS:
            return ""
        i += 1
        while i < len(words) and (words[i][:1] == "-" or NUMBER.match(words[i])):
            t = words[i]
            if t != "--" and t.startswith("--") and "=" not in t and any(o.startswith(t[2:]) for o in ("chdir", "unset")) \
                    and not "--split-string".startswith(t):
                i += 2
                continue
            if name == "env":
                if t in ("-S", "--split-string"):
                    return words[i + 1] if i + 1 < len(words) else ""
                if t.startswith("--split-string="):
                    return t.split("=", 1)[1]
                if t.startswith("--") and "--split-string".startswith(t.split("=", 1)[0]):
                    return t.split("=", 1)[1] if "=" in t else (words[i + 1] if i + 1 < len(words) else "")
                if t.startswith("-S"):
                    return t[2:] or (words[i + 1] if i + 1 < len(words) else "")
                if t.startswith("-") and not t.startswith("--"):
                    for j, ch in enumerate(t[1:], 1):
                        if ch == "S":
                            return t[j + 1:] or (words[i + 1] if i + 1 < len(words) else "")
                        if ch in "uC":
                            break
            i += 2 if TAKES_VALUE.fullmatch(t) and not (name in ("sudo", "doas") and t == "-s") else 1
    return ""


def commands(script):
    """The words of each simple command in a script."""
    out = [[]]
    for kind, t, _ in lex(script):
        if kind == "op" and (t in ENDS or t in PIPES):
            out.append([])
        else:
            out[-1].append(t)
    return out


def reads_script(words, level=0):
    """True for a shell that runs its standard input: bash, bash -s x, ssh host, ssh host sudo bash; not bash f, ssh host 'cat >f'."""
    i, _ = command_at(words)
    name, args = ("", []) if i is None else (words[i].rsplit("/", 1)[-1], words[i + 1:])
    if name == "ssh":
        script = script_of(name, args)
        return not script or level < 6 and any(reads_script(c, level + 1) for c in commands(script))
    plain = next((k for k, a in enumerate(args) if a == "--" or a[:1] != "-" and not re.fullmatch(r"-[a-z]*o", args[k - 1] if k else "")), None)
    opts = args[:plain]  # what follows belongs to the script
    return name in SHELLS and "-n" not in opts and (plain is None or any(re.match(r"-[a-z]*s", a) for a in opts))


def receiver(words):
    """The command an unquoted substitution after these words lands in: kill for sh -c "kill "$(...)"" too."""
    if len(words) > 200:  # stay fast
        return name_of(words)
    i, _ = command_at(words)
    script = "" if i is None else script_of(words[i].rsplit("/", 1)[-1], words[i + 1:])
    if not script or not script.endswith(words[-1]):  # sh -c "kill $PID" $(...): only an argument of the script
        return name_of(words)
    return name_of(commands(script)[-1])


def stdin_cat(toks, i):
    """True when this for loop's word list reads standard input: for p in $(cat)."""
    for j in range(i, min(i + 10, len(toks) - 1)):
        if toks[j][0] in ("do", "done") and j > i + 2:
            break
        if toks[j][0] != "cat":
            continue
        nxt = toks[j + 1][0]
        if nxt in (")", ";", "do") or nxt == "-" and toks[j + 2][0] in (")", ";", "do"):
            return True
    return False


def killword(i, toks):
    """True when token i runs kill: kill in command position, or a shell or eval whose script argument starts with kill."""
    t = toks[i][0]
    if t.rsplit("/", 1)[-1] == "kill":
        stop = ENDS | PIPES | KEYWORDS | {"(", ")", "<<", "<<<"}
        start = i
        while start > 0 and toks[start - 1][0] not in stop:
            start -= 1
        words = [w for w, _ in toks[start:i + 1]]
        return command_at(words)[0] == len(words) - 1
    head = t.split()
    if not head or head[0].rsplit("/", 1)[-1] not in ("kill", "killall", "pkill"):
        return False
    name = head[0].rsplit("/", 1)[-1]
    if name == "kill":
        if probe(head[1:]):
            return False
    elif no_pattern(head[1:]):
        return False
    prev = toks[i - 1][0].rsplit("/", 1)[-1] if i else ""
    prev2 = toks[i - 2][0].rsplit("/", 1)[-1] if i > 1 else ""
    return prev in SHELLS or prev == "eval" or prev == "<<<" and prev2 in SHELLS or re.fullmatch(r"-[a-z]*c[a-z]*", prev) and prev2 in SHELLS


def select_fed(toks, i):
    """True when this select loop's word list comes from pgrep or standard input: select p, select p in $(pgrep x)."""
    j, words = i + 1, []
    while j < len(toks) and toks[j][0] not in ("do", "done", ";"):
        words.append(toks[j][0])
        j += 1
    if "in" not in words:
        return True  # select p: the words are standard input
    rest = words[words.index("in") + 1:]
    joined = "".join(rest)
    return not rest or bool(re.search(r"pgrep|\$\(", joined))


def stdin_kill(i, toks):
    """True when the kill at i reads standard input: an xargs runs it."""
    j = i - 1
    while j >= 0:
        if toks[j][0].rsplit("/", 1)[-1] == "xargs":
            return True
        if not (toks[j][0].rsplit("/", 1)[-1] in WRAPPERS or toks[j][0].rsplit("/", 1)[-1] in SHELLS or toks[j][0] == "eval" or ASSIGN.match(toks[j][0]) or toks[j][0][:1] == "-" or NUMBER.match(toks[j][0])):
            break
        j -= 1
    return False


def heredoc_runs(toks, i):
    """True when the heredoc whose delimiter is token i feeds a shell: a shell reader, or a pipe from it into a shell."""
    j = i - 1
    while j >= 0 and (toks[j][0] in ("<<", "<<-", "\n") or toks[j][0].rsplit("/", 1)[-1] in WRAPPERS or ASSIGN.match(toks[j][0]) or toks[j][0][:1] == "-" or NUMBER.match(toks[j][0])):
        j -= 1
    reader = ""
    if j >= 0 and toks[j][0] not in ENDS and toks[j][0] not in PIPES and toks[j][0] not in OPENS:
        reader = toks[j][0].rsplit("/", 1)[-1]
    sourced = reader == "stdin" and j > 0 and toks[j - 1][0] in (".", "source")
    skipped = {t[0].rsplit("/", 1)[-1] for t in toks[j + 1:i]}
    if reader in SHELLS or sourced or ("sudo" in skipped and {"-s", "-i"} & skipped):
        return True
    k = i + 1
    while k < len(toks) and (toks[k][0] == "\n" or toks[k][0] not in ENDS) and toks[k][0] not in {"done", "do"}:
        if toks[k][0] == "\n":
            k += 1
            continue
        if toks[k][0] in PIPES:
            m = k + 1
            while m < len(toks) and toks[m][0] not in ENDS and toks[m][0] not in PIPES:
                w = toks[m][0]
                if w[:1] != "-" and not ASSIGN.match(w) and not NUMBER.match(w) and w.rsplit("/", 1)[-1] not in WRAPPERS:
                    return w.rsplit("/", 1)[-1] in SHELLS
                m += 1
        k += 1
    return False


def listing_cmd(words):
    i, _ = command_at(words)
    return i is not None and words[i].rsplit("/", 1)[-1] in LISTING


def listing_filt(words):
    stages, cur = [], []
    for w in words:
        if w in PIPES:
            stages.append(cur)
            cur = []
        else:
            cur.append(w)
    stages.append(cur)
    kept = []
    for st in stages:
        for i, w in enumerate(st):
            if w.rsplit("/", 1)[-1] in ("grep", "egrep", "fgrep"):
                opts = [a for a in st[i + 1:] if a.startswith("-")]
                if any(a == "--invert-match" or not a.startswith("--") and "v" in a[1:] for a in opts):
                    st = st[:i]
                break
        kept.extend(st)
    return bool(PORT_PID.search(" ".join(kept)))


def listing_source(toks, i):
    """True when token i starts an ss/netstat/lsof listing whose pipeline has no port or PID filter."""
    a = i
    while a > 0 and toks[a - 1][0] not in ENDS and toks[a - 1][0] not in ("(", ")"):
        a -= 1
    b = i + 1
    while b < len(toks) and toks[b][0] not in ENDS and toks[b][0] not in ("(", ")"):
        b += 1
    words = [w for w, _ in toks[a:b]]
    return not listing_filt(words)


def listing_text(s):
    """True when shell text s has a pipeline stage running an unfiltered listing."""
    segs, cur = [], []
    for _, t, inner in lex(s):
        if t in ENDS or t in ("(", ")"):
            if cur:
                segs.append(cur)
            cur = []
        else:
            cur.append((t, inner))
    if cur:
        segs.append(cur)
    for seg in segs:
        if listing_filt([t for t, _ in seg]):
            continue
        stage = []
        for t, inner in seg:
            if t in PIPES:
                if listing_cmd([w for w, _ in stage]):
                    return True
                stage = []
            else:
                stage.append((t, inner))
        if listing_cmd([w for w, _ in stage]):
            return True
    return False


def loop_kill(toks):
    """True when pgrep feeds a `while read` or `for` loop that runs kill. One pass, so a long command stays fast."""
    loops, kills, after = 0, False, False  # open loops; kill in one; just after its done, where < <(pgrep x) feeds it
    seen = piped = False  # pgrep in this pipeline; a pipe after it
    armed = False  # a pipe right after a pgrep-fed loop's done: its output still feeds what follows
    fed = False  # the loop that just opened is pgrep-fed
    names = False  # in the word list of a for loop
    depth, start = 0, True  # loops open since that pipe; is this word in command position
    for i, (t, inner) in enumerate(toks):
        if t == "\n" and start:  # a pipeline goes on after a trailing |
            continue
        if t == "(" and seen:  # >(pgrep-fed loop): the substitution reads this pipeline's output
            piped = True
        if isinstance(inner, tuple) and inner[0] and (loops or depth):  # a heredoc body inside a loop
            if heredoc_runs(toks, i):
                btoks = [(w, []) for _, w, _ in lex(inner[0])]
                for j, (wt, _) in enumerate(btoks):
                    if killword(j, btoks) and not probe([w for w, _ in btoks[j + 1:j + 3]]):
                        kills = True
                        if seen or piped:
                            return True
        word = t.rsplit("/", 1)[-1]
        pgrep = start and word == "pgrep" or any(isinstance(s, str) and re.match(r"\s*(sudo\s+(-\S+\s+)*)?pgrep\b", s) for s in inner)
        source = (pgrep or any(isinstance(x, str) and listing_text(x) for x in inner)
                  or start and word in LISTING and listing_source(toks, i))
        if start and t in LOOPS and depth == 0:
            fed = False
        if after == "<" and source:
            return True
        if after and t in ("<", "<<<", ">", ">>"):
            after = "<" if t[0] == "<" else True
        if start and t in LOOPS:
            loops += 1
        elif start and t == "done":
            loops, after, kills = max(loops - 1, 0), kills, kills and loops > 1
        elif t in ENDS or t in PIPES:
            after = False
        elif loops and start and word == "kill" and not probe([w for w, _ in toks[i + 1:i + 3]]):
            kills = True
        if depth:
            if start and t in LOOPS:
                depth += 1
            elif start and t == "done":
                depth -= 1
                piped = False
                if depth == 0:
                    j = i + 1
                    while j < len(toks) and toks[j][0] == "\n":
                        j += 1
                    if j < len(toks) and toks[j][0] in PIPES:
                        armed = fed  # the loop's output still feeds what follows the pipe
            elif killword(i, toks) and not probe([w for w, _ in toks[i + 1:i + 3]]):
                return True
        elif names and source:
            depth, names, fed = 1, False, True
        elif piped and start and t == "for" and stdin_cat(toks, i):
            depth, fed = 1, True
        elif start and (t == "for" or t == "select" and not piped):
            names = True
        elif t in PIPES:
            piped = seen
        elif t in ENDS:
            seen = piped = names = armed = fed = False
        elif start and source:
            seen = True
        elif piped and start and t in ("while", "until") and "read" in [w for w, _ in toks[i + 1:i + 3]]:
            depth, fed = 1, True
        elif piped and start and t == "select" and select_fed(toks, i):
            depth, fed = 1, True
        if t in PIPES:
            j = i - 1
            while j >= 0 and toks[j][0] in ("\n", ";", "}"):
                j -= 1
            if j >= 0 and toks[j][0] == "done" and depth == 0:
                armed = fed
        if start and t in LOOPS:
            armed = False
        if armed and stdin_kill(i, toks) and killword(i, toks) and not probe([w for w, _ in toks[i + 1:i + 3]]):
            return True
        # still the same command after sudo -n, x=1, timeout 5
        start = t in OPENS or start and bool(word in WRAPPERS or t[:1] == "-" or ASSIGN.match(t) or NUMBER.match(t)
                                             or i and TAKES_VALUE.fullmatch(toks[i - 1][0]))
    return False


def pattern_kill(cmd, level=0, under=""):
    """under: the command this text is an argument of, by substitution."""
    if level > 6:
        return False
    toks = lex(cmd)
    if loop_kill([(t, inner) for _, t, inner in toks]):
        return True
    stack, words, piped, target = [], [], False, False  # target: this word is a redirection's file
    lfeed = lfilt = False  # the current pipeline contains an unfiltered listing / a port or PID filter
    bodies = []  # heredocs and here-strings of this pipeline: cat <<EOF | bash
    bd = 0  # open { groups: their heredoc bodies still feed what follows
    hs = False  # a here-string whose value is $(...): its substitution feeds the shell

    def runs():
        split = env_split(words)
        if split and pattern_kill(split, level + 1):
            return True
        i, xargs = command_at(words)
        if i is None:
            return False
        name, args = words[i].rsplit("/", 1)[-1], words[i + 1:]
        if name in ("pkill", "killall") and not no_pattern(args):
            return True
        if name == "pgrep" and "kill" in (under, *(receiver(w) for w, _, read, _, _, _, _ in stack[-1:] if not read)):
            return True
        if name == "kill" and not probe(args) and (xargs and piped or lfeed and not lfilt):
            return True
        if bodies and reads_script(words) and any(pattern_kill(b, level + 1) for b in bodies):
            return True
        script = script_of(name, args)
        if xargs and piped and name in SHELLS and any(
                name_of(c) == "kill" and re.search(r"\{\}|\$\{?[@*\d]", " ".join(c)) for c in commands(script)):
            return True
        return bool(script) and pattern_kill(script, level + 1)

    for kind, t, inner in toks + [("op", "\n", [])]:
        if kind == "word":
            if isinstance(inner, tuple):
                body, plain = inner
                bodies.append(body)
                inner = [] if plain else substitutions(body)
            if any(pattern_kill(s, level + 1, name_of(words[:40])) for s in inner):  # 40: stay fast
                return True
            if target == "<<<":
                bodies.append(t)
                hs = hs and t == "$"
            if not target:
                words.append(t)
            target = False
        elif t == "(":
            array = bool(words) and bool(re.fullmatch(r"\w+\+?=", words[-1]))  # NAME=(...): its words are not run
            # a <(...) is not a word: keep a placeholder so an option before it still skips its value, not the command
            hold = ["-"] if target == "<" and words else []
            stack.append((words + hold, piped, target == "<", bodies, target in ("<", "<<<") or hs, lfeed, lfilt))  # "<" before it: <(...), whose output this command reads
            words, piped, target, bodies = ["\0"] if array else [], False, False, []
            lfeed = lfilt = False
        elif t == ")":
            if stack:  # else a case pattern
                cur_lfeed = (lfeed or listing_cmd(words)) and not (lfilt or listing_filt(words))
                if runs():
                    return True
                if cur_lfeed and not stack[-1][2] and "kill" in (name_of(stack[-1][0]),):
                    return True
                fed = piped or name_of(words) == "pgrep" or cur_lfeed
                inner = bodies  # a heredoc inside <(...) or $(...): its body reaches the shell that reads it
                words, piped, read, bodies, feeds, lfeed, lfilt = stack.pop()
                piped = piped or read and fed
                if feeds and any(reads_script(words) and pattern_kill(b, level + 1) for b in inner):
                    return True
            else:
                words = []
        elif t in ENDS or t in PIPES or t in "{}":
            if t == "\n" and (words[:1] == ["\0"] or not words and piped):
                continue
            if runs():
                return True
            if (t not in PIPES and "kill" in (under, *(receiver(w) for w, _, read, _, _, _, _ in stack[-1:] if not read))
                    and (lfeed or listing_cmd(words)) and not (lfilt or listing_filt(words))):
                return True
            if t in PIPES and (text := said(words)):
                bodies = [text]
            if t in PIPES:
                lfeed = lfeed or listing_cmd(words)
                lfilt = lfilt or listing_filt(words)
            elif t in ENDS or t in "{}":
                lfeed = lfilt = False
            piped = t in PIPES and (piped or name_of(words) == "pgrep")
            keep = t in PIPES and not reads_script(words) or bd > 0 or t in "{}" or stack
            bodies = bodies if keep else []
            if t == "{":
                bd += 1
            elif t == "}":
                bd -= 1
            words = []
        else:
            target = t if "&" not in t or t[0] == "&" else False
            hs = t == "<<<"
    return False


def said(words):
    """Text echo or printf prints from literal arguments, "" for anything else."""
    i, _ = command_at(words)
    if i is None or words[i].rsplit("/", 1)[-1] not in ("echo", "printf"):
        return ""
    name, args = words[i].rsplit("/", 1)[-1], [a for a in words[i + 1:] if not re.fullmatch(r"-[neE]+", a)]
    if name == "printf" and len(args) > 1 and "%" in args[0]:
        args = args[1:]
    return " ".join(args)


def word_suffix(cmd, i):
    """The characters glued to an assignment's value after its $(...) or `...` closes, quoted parts included, so x=$(echo pk)"ill" holds pkill."""
    out, k, n = [], i, len(cmd)
    while k < n:
        c = cmd[k]
        if c.isalnum() or c in "._-":
            out.append(c); k += 1
        elif c in "'\"":
            j = k + 1
            while j < n and cmd[j] != c:
                j += 2 if cmd[j] == "\\" else 1
            if j >= n:
                break
            out.append(cmd[k + 1:j]); k = j + 1
        else:
            break
    return "".join(out)


def filled_cmds(cmd):
    """cmd with uses of a variable holding a quoted command line (c='pkill -f x'; $c) or an ss/lsof listing (P=$(ss ...)) filled in."""
    vals = {}
    for m in re.finditer(r"""(?<![\w$])([A-Za-z_]\w*)=(['"])((?:\\.|(?!\2).)*)\2""", cmd, re.S):
        if re.search(r"\s", m[3]):
            vals[m[1]] = re.sub(r"\\([\\$`\"])", r"\1", m[3])
    for m in re.finditer(r"(?<![\w$])([A-Za-z_]\w*)=\$\(", cmd):
        start, depth, i, n = m.end(), 1, m.end(), len(cmd)
        while i < n and depth:
            c = cmd[i]
            if c == "\\":
                i += 2
                continue
            if c == "'":
                j = cmd.find("'", i + 1)
                i = n if j < 0 else j + 1
                continue
            if c == '"':
                i += 1
                while i < n and cmd[i] != '"':
                    i += 2 if cmd[i] == "\\" else 1
                i += 1
                continue
            if c == "(":
                depth += 1
            elif c == ")":
                depth -= 1
            i += 1
        if not depth:
            vals[m[1]] = "$(" + cmd[start:i - 1] + ")" + word_suffix(cmd, i)
    for m in re.finditer(r"(?<![\w$])([A-Za-z_]\w*)=`([^`]*)`", cmd):
        vals[m[1]] = "$(" + m[2] + ")" + word_suffix(cmd, m.end())
    if not vals:
        return cmd
    return re.sub(r"\$(?:\{([A-Za-z_]\w*)\}|([A-Za-z_]\w*))", lambda m: vals.get(m[1] or m[2], m[0]), cmd)


def strip_substs(s):
    """Shell text with $(...), `...` and ${...} removed, so p$(true)kill reads as pkill; one that is a whole word reads as _."""
    out, i, n = [], 0, len(s)

    def cut(j):
        if (not out or out[-1] in " \t\n;&|(") and (j >= n or s[j] in " \t\n;&|)"):
            out.append("_")
        return j

    while i < n:
        c = s[i]
        if c == "\\" and i + 1 < n:
            out.append(c); out.append(s[i + 1]); i += 2; continue
        if c == "$" and i + 1 < n and s[i + 1] == "(":
            depth, j = 1, i + 2
            while j < n and depth:
                if s[j] == "\\": j += 2; continue
                if s[j] == "(": depth += 1
                elif s[j] == ")": depth -= 1
                j += 1
            i = cut(j); continue
        if c == "$" and i + 1 < n and s[i + 1] == "{":
            depth, j = 1, i + 2
            while j < n and depth:
                if s[j] == "\\": j += 2; continue
                if s[j] == "{": depth += 1
                elif s[j] == "}": depth -= 1
                j += 1
            i = cut(j); continue
        if c == "`":
            j = i + 1
            while j < n and s[j] != "`":
                if s[j] == "\\": j += 2; continue
                j += 1
            i = cut(j + 1); continue
        out.append(c); i += 1
    return "".join(out)


def ansi_words(cmd):
    """The command with each $'...' body decoded, for the cheap mention test."""
    return re.sub(r"\$'((?:\\.|[^'\\])*)'?", lambda m: ansi_decode(m[1]), cmd)


def splice_subs(s):
    """Shell text with an echo or printf substitution spliced in place, so $(printf pk)ill reads as pkill."""
    ends, ops = [], []
    depth, q, i = 0, None, 0
    while i < len(s):
        c = s[i]
        if q:
            if q == c:
                q = None
            i += 1
            continue
        if c == "\\":
            i += 2
            continue
        if c in "'\"":
            q = c
            i += 1
            continue
        if c == "`":
            j = s.find("`", i + 1)
            i = len(s) if j < 0 else j + 1
            continue
        if c == "$" and i + 1 < len(s) and s[i + 1] == "(":
            depth += 1
            i += 2
            continue
        if c == "(":
            depth += 1
        elif c == ")":
            depth -= 1
        elif not depth:
            if c in ";&|\n":
                ends.append(i)
            elif c in "<>":
                ops.append(i)
        i += 1
    cmdwords = {}

    def word_of(a):
        k = max((x for x in ends if x < a), default=-1)
        if k not in cmdwords:
            seg = s[k + 1:next((x for x in ends if x > k), len(s))]
            words = seg.split()
            j, cmd = 0, ""
            while j < len(words):
                w = words[j].strip("'\"")
                if w.rsplit("/", 1)[-1] in WRAPPERS or re.fullmatch(r"\w+\+?=", w):
                    j += 1
                    continue
                cmd = w
                break
            cmdwords[k] = cmd
        return cmdwords[k]

    def onward(a, b):
        seg = next((x for x in ends if x > b), len(s))
        return any(a <= x <= seg and s[x] in "<>&|" for x in ops + ends)

    def one(m):
        inner = m[1] if m[1] is not None else m[2]
        if word_of(m.start()) in ("echo", "printf") and not onward(m.end(), m.end()):
            return m[0]  # the substitution is only printed, its operators never run
        try:
            toks = shlex.split(inner)
        except ValueError:
            w = re.fullmatch(r"\s*(?:echo|printf)\s+([^\s;&|<>]+)\s*", inner)
            if not w or "%" in w[1]:
                return m[0]
            return w[1].strip("'\"")
        if not toks or toks[0] not in ("echo", "printf"):
            return m[0]
        rest = toks[1:]
        if toks[0] == "echo":
            while rest and (re.fullmatch(r"-[neE]+", rest[0]) or rest[0] == "--"):
                rest.pop(0)
        else:
            while rest and rest[0] == "--":
                rest.pop(0)
            if rest and rest[0].startswith("-"):
                return m[0]
            if rest and "%" in rest[0] and len(rest) > 1:
                fmt, rest = rest[0], rest[1:]
                if len(rest) > 1 and not re.search(r"\s", fmt):
                    rest = ["".join(rest)]
        if len(rest) != 1 or " " in rest[0] or "%" in rest[0]:
            # a substitution that stands alone as a word feeds its whole output to whatever runs it:
            # eval "$(echo pkill -f x)" runs pkill, so join the words instead of leaving the shell to it
            alone = (m.start() == 0 or s[m.start() - 1] in " \t\n;&|()<>\"'`{}") and \
                    (m.end() == len(s) or s[m.end()] in " \t\n;&|()<>\"'`{}")
            if not alone or not rest or "%" in "".join(rest) or any("%" in r for r in rest):
                return m[0]
            return " ".join(r.strip("'\"") for r in rest)
        return rest[0].strip("'\"")
    return re.sub(r"\$\(([^()]*)\)|`([^`]*)`", one, s)


def main():
    cmd = shell_cmd(payload())
    if not cmd:
        return
    cmd = cmd.replace("\\\r\n", "").replace("\\\n", "")
    cmd = filled_cmds(cmd)
    # as written, with p$(true)kill joined up, with an echo or printf substitution spliced in place, and with $(echo pkill) or k=pkill; $k filled in
    readings = dict.fromkeys((cmd, strip_substs(cmd), splice_subs(cmd), *(resolve(c, r"p?kill|killall|pgrep") for c in (cmd, *scripts(cmd)))))
    if (any(re.search(r"k\W*i\W*l\W*l", c) for c in (cmd, strip_substs(cmd), splice_subs(cmd), ansi_words(cmd)))
            and any(pattern_kill(c) for c in readings)):
        deny(MSG)


main()
