#!/usr/bin/env python3
"""PreToolUse Bash guard: no pattern kills (pkill, killall, pgrep piped into kill or into a while-read loop that kills,
kill $(pgrep ...)). Only words the shell would run count, also inside $(...), bash -c, eval, ssh and a heredoc fed to
a shell; a mention in a search, an echo, a message or a brief passes."""
import re
from _hook import deny, payload, shell_cmd

MSG = "pattern-kill blocked: record the PID at start and kill only that PID (no pkill -f, killall, or pgrep | xargs kill)"
LEX = re.compile(r"""(?P<sp>[ \t\r]+)|(?P<arith>\$?\(\((?:[^()\n;]|\([^()\n;]*\))*\)\))|(?P<op>\d*[<>]&[\d-]*|&>>?|<<<|<<-?|\d*>>|\|\||&&|\|&|;;|\d*[<>]|[;&|\n()])"""
                 r"""|'(?P<sq>[^']*)'?|"(?P<dq>(?:\\.|\$\((?:[^()]|\([^()]*\))*\)|[^"\\])*)"?|`(?P<bq>[^`]*)`?|\\(?P<esc>.)"""
                 r"""|(?P<w>(?:\$\{[^}\n]{0,200}\}|\{\}|[^\s'"`\\;&|(){}<>\d]|\d+(?![\d<>]))+|\d+)|(?P<brace>[{}])|.""", re.S)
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
        word = (word or "") + text
        quoted = quoted or kind in ("sq", "dq", "esc")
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
            if name == "command" and words[i:i + 1] in (["-v"], ["-V"]):
                return None, xargs
            while i < len(words) and (words[i][:1] == "-" or NUMBER.match(words[i])):
                i += 2 if TAKES_VALUE.fullmatch(words[i]) else 1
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
    if name == "ssh":
        i = 0
        while i < len(args) and args[i][:1] == "-":
            i += 2 if re.fullmatch(r"-[bcDEeFIiJLlmOopQRSWw]", args[i]) else 1
        return " ".join(args[i + 1:])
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


def loop_kill(toks):
    """True when pgrep feeds a `while read` or `for` loop that runs kill. One pass, so a long command stays fast."""
    loops, kills, after = 0, False, False  # open loops; kill in one; just after its done, where < <(pgrep x) feeds it
    seen = piped = False  # pgrep in this pipeline; a pipe after it
    names = False  # in the word list of a for loop
    depth, start = 0, True  # loops open since that pipe; is this word in command position
    for i, (t, inner) in enumerate(toks):
        if t == "\n" and start:  # a pipeline goes on after a trailing |
            continue
        word = t.rsplit("/", 1)[-1]
        pgrep = start and word == "pgrep" or any(isinstance(s, str) and re.match(r"\s*(sudo\s+(-\S+\s+)*)?pgrep\b", s) for s in inner)
        if after == "<" and pgrep:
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
            elif start and word == "kill" and not probe([w for w, _ in toks[i + 1:i + 3]]):
                return True
        elif names and pgrep:
            depth, names = 1, False
        elif start and t == "for":
            names = True
        elif t in PIPES:
            piped = seen
        elif t in ENDS:
            seen = piped = names = False
        elif start and word == "pgrep":
            seen = True
        elif piped and start and t == "while" and "read" in [w for w, _ in toks[i + 1:i + 3]]:
            depth = 1
        # still the same command after sudo -n, x=1, timeout 5
        start = t in OPENS or start and bool(word in WRAPPERS or t[:1] == "-" or ASSIGN.match(t) or NUMBER.match(t)
                                             or i and TAKES_VALUE.fullmatch(toks[i - 1][0]))
    return False


def procsubs(toks):
    """Collapse each `< <(CMD)` process substitution into one ("psub", words) token; CMD's words, quotes off."""
    out, i = [], 0
    while i < len(toks):
        if (i + 2 < len(toks) and toks[i][:2] == ("op", "<") and toks[i + 1][:2] == ("op", "<")
                and toks[i + 2][:2] == ("op", "(")):
            depth, j, words = 1, i + 3, []
            while j < len(toks) and depth:
                kind, t, _ = toks[j]
                if kind == "op" and t == "(":
                    depth += 1
                elif kind == "op" and t == ")":
                    depth -= 1
                    if not depth:
                        j += 1
                        break
                if kind == "word":
                    words.append(t)
                j += 1
            out.append(("psub", "", words))
            i = j
            continue
        out.append(toks[i])
        i += 1
    return out


def pattern_kill(cmd, level=0, under=""):
    """under: the command this text is an argument of, by substitution."""
    if level > 6:
        return False
    toks = lex(cmd)
    if loop_kill([(t, inner) for _, t, inner in toks]):
        return True
    toks = procsubs(toks)
    stack, words, piped, target = [], [], False, False  # target: this word is a redirection's file
    psub = []  # process substitutions `< <(CMD)` feeding this pipeline
    bodies = []  # heredocs and here-strings of this pipeline: cat <<EOF | bash

    def runs():
        i, xargs = command_at(words)
        if i is None:
            return False
        name, args = words[i].rsplit("/", 1)[-1], words[i + 1:]
        if name in ("pkill", "killall") and not no_pattern(args):
            return True
        if name == "pgrep" and "kill" in (under, *(receiver(w) for w, _ in stack[-1:])):
            return True
        feed = psub and any(re.search(r"(?<![A-Za-z0-9_-])pgrep\b", t) for t in psub)
        if name == "kill" and xargs and (piped or feed) and not probe(args):
            return True
        if name == "kill" and xargs and bodies and not probe(args) and any(
                re.search(r"(?<![A-Za-z0-9_-])(pgrep|pkill|killall)\b", b) for b in bodies):
            return True
        if bodies and reads_script(words) and any(pattern_kill(b, level + 1) for b in bodies):
            return True
        script = script_of(name, args)
        if xargs and piped and name in SHELLS and any(
                name_of(c) == "kill" and re.search(r"\{\}|\$\{?[@*\d]", " ".join(c)) for c in commands(script)):
            return True
        return bool(script) and pattern_kill(script, level + 1)

    for kind, t, inner in toks + [("op", "\n", [])]:
        if kind == "psub":
            psub.append(" ".join(inner) if isinstance(inner, list) else str(inner))
            target = False
            continue
        if kind == "word":
            if isinstance(inner, tuple):
                body, plain = inner
                bodies.append(body)
                inner = [] if plain else substitutions(body)
            if any(pattern_kill(s, level + 1, name_of(words[:40])) for s in inner):  # 40: stay fast
                return True
            if target == "<<<":
                bodies.append(t)
            if not target:
                words.append(t)
            target = False
        elif t == "(":
            array = bool(words) and bool(re.fullmatch(r"\w+\+?=", words[-1]))  # NAME=(...): its words are not run
            stack.append((words, piped))
            words, piped = ["\0"] if array else [], False
        elif t == ")":
            if stack:  # else a case pattern
                if runs():
                    return True
                words, piped = stack.pop()
            else:
                words = []
        elif t in ENDS or t in PIPES or t in "{}":
            if t == "\n" and (words[:1] == ["\0"] or not words and piped):
                continue
            if runs():
                return True
            piped = t in PIPES and (piped or name_of(words) == "pgrep")
            bodies = bodies if t in PIPES and not reads_script(words) else []
            words = []
            psub = []
        else:
            target = t if "&" not in t or t[0] == "&" else False
    return False


def main():
    cmd = shell_cmd(payload())
    if cmd and re.search(r"p\W*k\W*i\W*l\W*l|killall|pgrep", cmd) and pattern_kill(cmd.replace("\\\r\n", "").replace("\\\n", "")):
        deny(MSG)


main()
