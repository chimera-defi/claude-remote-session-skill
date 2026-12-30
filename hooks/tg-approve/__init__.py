"""Run as a PermissionRequest command or load as a Hermes Telegram plugin."""
import asyncio
import base64
import hashlib
import json
import os
from pathlib import Path
import re
import runpy
import secrets
import socket
import struct
import sys
import time

ADDRESS = f"\0crss-tg-approve-{os.getuid()}"
TIMEOUT = 60


def check_peer(writer):
    sock = writer.get_extra_info("socket")
    _, uid, _ = struct.unpack("3i", sock.getsockopt(socket.SOL_SOCKET, socket.SO_PEERCRED, 12))
    if uid != os.getuid():
        raise PermissionError


ANSI_SIMPLE = {"a": "\a", "b": "\b", "e": "\x1b", "E": "\x1b", "f": "\f", "n": "\n",
               "r": "\r", "t": "\t", "v": "\v", "\\": "\\", "'": "'", '"': '"', "?": "?"}
HEX = "0123456789abcdefABCDEF"


def ansi_char(code):
    try:
        return chr(code)
    except (ValueError, OverflowError):
        return ""


def ansi_decode(s):
    out, i = [], 0
    while i < len(s):
        if s[i] != "\\":
            out.append(s[i]); i += 1; continue
        i += 1
        if i >= len(s):
            break
        c = s[i]; i += 1
        if c in ANSI_SIMPLE:
            out.append(ANSI_SIMPLE[c])
        elif c == "c" and i < len(s):
            ch = s[i]; i += 1
            if ch == "?":
                out.append("\x7f")
            elif ch.isascii() and ch.isalpha():
                out.append(ansi_char(ord(ch.upper()) ^ 0x40))
            else:
                out.append(ansi_char(ord(ch) & 0x1f))
        elif c in "xX":
            j = i
            while j < len(s) and j < i + 2 and s[j] in HEX:
                j += 1
            if j > i:
                out.append(ansi_char(int(s[i:j], 16))); i = j
            else:
                out.append("\\" + c)
        elif c in "01234567":
            j = i
            while j < len(s) and j < i + 2 and s[j] in "01234567":
                j += 1
            out.append(ansi_char(int(c + s[i:j], 8))); i = j
        elif c in "uU":
            n = 4 if c == "u" else 8
            j = i
            while j < len(s) and j < i + n and s[j] in HEX:
                j += 1
            if j > i:
                out.append(ansi_char(int(s[i:j], 16))); i = j
            else:
                out.append("\\" + c)
        else:
            out.append(c)
    return "".join(out)


def skip_esc(cmd, j, q):
    """Index after the closing q, honoring backslash escapes; cmd[j] is the opening q."""
    n = len(cmd); j += 1
    while j < n:
        if cmd[j] == "\\" and j + 1 < n:
            j += 2; continue
        if cmd[j] == q:
            return j + 1
        j += 1
    return n


def skip_sq(cmd, j):
    k = cmd.find("'", j + 1)
    return len(cmd) if k < 0 else k + 1


def backtick(cmd, i):
    """(normalized substitution body, index after it): the body is parsed in its own context."""
    n, j = len(cmd), i + 1
    while j < n:
        if cmd[j] == "\\":
            j += 2; continue
        if cmd[j] == "`":
            break
        j += 1
    return normalize_command(cmd[i + 1:j]), (j + 1 if j < n else n)


def dollar_paren(cmd, i):
    """(normalized body of a $(...) substitution, index after its closing paren)."""
    n, j, depth = len(cmd), i + 2, 1
    while j < n:
        c = cmd[j]
        if c == "\\":
            j += 2; continue
        if cmd.startswith("$'", j):
            j = skip_esc(cmd, j + 1, "'"); continue
        if c == "'":
            j = skip_sq(cmd, j); continue
        if c in '"`':
            j = skip_esc(cmd, j, c); continue
        if cmd.startswith("$(", j):
            depth += 1; j += 2; continue
        if c == "(":
            depth += 1; j += 1; continue
        if c == ")":
            depth -= 1
            if depth == 0:
                break
            j += 1; continue
        j += 1
    return normalize_command(cmd[i + 2:j]), (j + 1 if j < n else n)


def param_expand(cmd, i, join=False):
    """(normalized default/alternate/replacement word of a ${...} expansion, index after its brace)."""
    n, j, depth = len(cmd), i + 2, 1
    while j < n:
        c = cmd[j]
        if c == "\\":
            j += 2; continue
        if cmd.startswith("$'", j):
            j = skip_esc(cmd, j + 1, "'"); continue
        if c == "'":
            j = skip_sq(cmd, j); continue
        if c in '"`':
            j = skip_esc(cmd, j, c); continue
        if cmd.startswith("${", j):
            depth += 1; j += 2; continue
        if c == "}":
            depth -= 1
            if depth == 0:
                break
        j += 1
    body = cmd[i + 2:j]
    word = ""
    for k, c in enumerate(body):
        if c in "-=+" and (k == 0 or body[k - 1] != ":"):
            word = body[k + 1:]; break
        if c == ":" and k + 1 < len(body) and body[k + 1] in "-=+":
            word = body[k + 2:]; break
        if c == "/" and k > 0:
            rest = body[k + 2:] if body[k + 1:k + 2] == "/" else body[k + 1:]
            word = rest.split("/", 1)[1] if "/" in rest else ""; break
    return normalize_command(word, join, join), (j + 1 if j < n else n)


NUM_RANGE = re.compile(r"^([+-]?\d+)\.\.([+-]?\d+)(?:\.\.([+-]?\d+))?\Z")


def brace_seq(body, limit=256):
    """Alternatives of a bash sequence {x..y[..step]} (numeric or character), or None when not one."""
    m = NUM_RANGE.match(body)
    if m:
        start, end = int(m.group(1)), int(m.group(2))
        step = abs(int(m.group(3))) if m.group(3) is not None else 1
        step = step or 1
        if start > end:
            step = -step
        count = abs(end - start) // abs(step) + 1
        if count > limit:
            raise ValueError
        a, b = m.group(1).lstrip("+-"), m.group(2).lstrip("+-")
        pad = (len(a) > 1 and a.startswith("0")) or (len(b) > 1 and b.startswith("0"))
        width = max(len(a), len(b))
        out, x = [], start
        for _ in range(count):
            if pad:
                out.append(("-" if x < 0 else "") + str(abs(x)).zfill(width))
            else:
                out.append(str(x))
            x += step
        return out
    m = re.fullmatch(r"(.)\.\.(.)(?:\.\.([+-]?\d+))?", body, re.S)
    if not m:
        return None
    a, b = ord(m[1]), ord(m[2])
    step = abs(int(m[3])) if m[3] else 1
    step = step or 1
    count = abs(b - a) // step + 1
    if count > limit:
        raise ValueError
    rng = range(a, b + 1, step) if a <= b else range(a, b - 1, -step)
    return [chr(x) for x in rng]


def brace_group(s):
    stack, i, n = [], 0, len(s)
    while i < n:
        c = s[i]
        if c == "'":
            i = skip_sq(s, i)
            continue
        if c == '"':
            i = skip_esc(s, i, '"')
            continue
        if c == "\\":
            i += 2
            continue
        if s.startswith("$'", i):
            i = skip_esc(s, i + 1, "'")
            continue
        if c == "{":
            stack.append((i, []))
        elif c == "," and stack:
            stack[-1][1].append(i)
        elif c == "}" and stack:
            start, commas = stack.pop()
            if commas:
                return start, i, commas, None
            seq = brace_seq(s[start + 1:i])
            if seq is not None:
                return start, i, None, seq
        i += 1
    return None


def brace_expand(cmd, limit=256):
    results, queue = [], [cmd]
    while queue:
        if len(results) + len(queue) > limit:
            raise ValueError  # too many to check: fusing the alternatives could hide an rm
        s = queue.pop(0)
        group = brace_group(s)
        if group is None:
            results.append(s)
            continue
        start, end, commas, seq = group
        if seq is not None:
            alts = seq
        else:
            cuts = [start] + commas + [end]
            alts = [s[a + 1:b] for a, b in zip(cuts, cuts[1:])]
        prefix, suffix = s[:start], s[end + 1:]
        for alt in alts:
            queue.append(prefix + alt + suffix)
    return " ".join(results)


def normalize_command(cmd, drop_subs=False, join_params=False):
    """Words bash would run. join_params inlines ${...} words with no padding, as bash joins them."""
    cmd = brace_expand(cmd)
    out, i, n = [], 0, len(cmd)
    while i < n:
        c = cmd[i]
        if c == "'":
            j = cmd.find("'", i + 1)
            if j < 0:
                out.append(cmd[i + 1:]); break
            out.append(cmd[i + 1:j]); i = j + 1; continue
        if c == '"':
            i += 1
            buf = []
            while i < n and cmd[i] != '"':
                if cmd[i] == "\\" and i + 1 < n and cmd[i + 1] in '$`"\\\n':
                    if cmd[i + 1] != "\n":
                        buf.append(cmd[i + 1])
                    i += 2; continue
                if cmd.startswith("${", i):
                    seg, i = param_expand(cmd, i, join_params)
                    if join_params: buf.append(seg)
                    elif not drop_subs: buf.append(" " + seg + " ")
                    continue
                if cmd.startswith("$(", i):
                    seg, i = dollar_paren(cmd, i)
                    if not drop_subs: buf.append(" " + seg + " ")
                    continue
                if cmd[i] == "`":
                    seg, i = backtick(cmd, i)
                    if not drop_subs: buf.append(" " + seg + " ")
                    continue
                # a nested $() or `` context re-reads these; keep them from hiding an rm
                if cmd[i] in "'\\":
                    i += 1; continue
                buf.append(cmd[i]); i += 1
            out.append("".join(buf)); i += 1; continue
        if c == "\\" and i + 1 < n:
            if cmd[i + 1] == "\n":
                i += 2; continue
            if cmd[i + 1] == "\r" and i + 2 < n and cmd[i + 2] == "\n":
                i += 3; continue
            out.append(cmd[i + 1]); i += 2; continue
        if cmd.startswith("$'", i):
            j, buf = i + 2, []
            while j < n:
                if cmd[j] == "\\" and j + 1 < n:
                    buf.append(cmd[j:j + 2]); j += 2; continue
                if cmd[j] == "'":
                    break
                buf.append(cmd[j]); j += 1
            if j < n and cmd[j] == "'":
                out.append(ansi_decode("".join(buf))); i = j + 1; continue
        if cmd.startswith("${", i):
            seg, i = param_expand(cmd, i, join_params)
            if join_params: out.append(seg)
            elif not drop_subs: out.append(" " + seg + " ")
            continue
        if cmd.startswith("$(", i):
            seg, i = dollar_paren(cmd, i)
            if not drop_subs: out.append(" " + seg + " ")
            continue
        if c == "`":
            seg, i = backtick(cmd, i)
            if not drop_subs: out.append(" " + seg + " ")
            continue
        if c == "\\":
            i += 1; continue
        out.append(c); i += 1
    return "".join(out)


POSIX_CLASSES = {
    "alnum": lambda c: c.isascii() and c.isalnum(),
    "alpha": lambda c: c.isascii() and c.isalpha(),
    "ascii": lambda c: ord(c) < 128,
    "blank": lambda c: c in " \t",
    "cntrl": lambda c: ord(c) < 32 or ord(c) == 127,
    "digit": lambda c: c in "0123456789",
    "graph": lambda c: 33 <= ord(c) <= 126,
    "lower": lambda c: "a" <= c <= "z",
    "print": lambda c: 32 <= ord(c) <= 126,
    "punct": lambda c: 33 <= ord(c) <= 126 and not c.isalnum(),
    "space": lambda c: c in " \t\n\r\v\f",
    "upper": lambda c: "A" <= c <= "Z",
    "word": lambda c: (c.isascii() and c.isalnum()) or c == "_",
    "xdigit": lambda c: c in "0123456789abcdefABCDEF",
}


def bracket_end(pat, i):
    n, j = len(pat), i + 1
    if j < n and pat[j] in "!^":
        j += 1
    if j < n and pat[j] == "]":
        j += 1
    while j < n:
        if pat[j] == "\\" and j + 1 < n:
            j += 2; continue
        if pat[j] == "[" and j + 1 < n and pat[j + 1] in ":.=":
            k = pat.find(pat[j + 1] + "]", j + 2)
            if k >= 0:
                j = k + 2; continue
        if pat[j] == "]":
            return j + 1
        j += 1
    return i + 1


def bracket_match(pat, i, ch):
    n, j = len(pat), i + 1
    neg = j < n and pat[j] in "!^"
    if neg:
        j += 1
    matched, first = False, True
    while j < n:
        c = pat[j]
        if c == "]" and not first:
            return (not matched if neg else matched), j + 1
        first = False
        if c == "[" and j + 1 < n and pat[j + 1] in ":.=":
            kind = pat[j + 1]
            k = pat.find(kind + "]", j + 2)
            if k >= 0 and (kind != "=" or len(pat[j + 2:k]) == 1):
                body = pat[j + 2:k]
                if kind == ":":
                    test = POSIX_CLASSES.get(body)
                    if test and test(ch):
                        matched = True
                elif body == ch:
                    matched = True
                j = k + 2; continue
        if c == "\\" and j + 1 < n:
            j += 1; c = pat[j]
        if j + 2 < n and pat[j + 1] == "-" and pat[j + 2] != "]":
            k = j + 2
            if pat[k] == "\\" and k + 1 < n:
                hi, j = pat[k + 1], k + 2
            else:
                hi, j = pat[k], k + 1
            if c <= ch <= hi:
                matched = True
            continue
        if c == ch:
            matched = True
        j += 1
    return None, i + 1


def extglob_split(pat, i):
    n, j, depth, start, parts = len(pat), i, 0, i + 1, []
    while j < n:
        c = pat[j]
        if c == "\\" and j + 1 < n:
            j += 2; continue
        if c == "[":
            j = bracket_end(pat, j); continue
        if c == "(":
            depth += 1; j += 1; continue
        if c == ")":
            depth -= 1
            if depth == 0:
                parts.append(pat[start:j])
                return parts, j + 1
            j += 1; continue
        if c == "|" and depth == 1:
            parts.append(pat[start:j]); start = j + 1; j += 1; continue
        j += 1
    return None, i


def glob_match(pat, text):
    n = len(pat)
    memo = {}
    def m(pi, ti):
        key = (pi, ti)
        if key in memo:
            return memo[key]
        if pi == n:
            res = ti == len(text)
        else:
            c = pat[pi]
            if c in "?*+@!" and pi + 1 < n and pat[pi + 1] == "(":
                alts, end = extglob_split(pat, pi + 1)
            else:
                alts, end = None, pi
            if alts is not None:
                def alt(s):
                    return any(glob_match(a, s) for a in alts)
                if c == "@":
                    res = any(alt(text[ti:k]) and m(end, k) for k in range(ti, len(text) + 1))
                elif c == "?":
                    res = m(end, ti) or any(alt(text[ti:k]) and m(end, k) for k in range(ti, len(text) + 1))
                elif c in "*+":
                    def rep(pos):
                        return any(alt(text[pos:k]) and (m(end, k) or rep(k))
                                   for k in range(pos + 1, len(text) + 1))
                    res = rep(ti) or (c == "*" and m(end, ti))
                else:
                    res = any(not alt(text[ti:k]) and m(end, k) for k in range(ti, len(text) + 1))
            elif c == "*":
                res = any(m(pi + 1, k) for k in range(ti, len(text) + 1))
            elif c == "?":
                res = ti < len(text) and m(pi + 1, ti + 1)
            elif c == "[" and ti < len(text):
                ok, end = bracket_match(pat, pi, text[ti])
                res = (ti < len(text) and text[ti] == "[" and m(pi + 1, ti + 1)) if ok is None else (bool(ok) and m(end, ti + 1))
            elif c == "\\" and pi + 1 < n:
                res = ti < len(text) and text[ti] == pat[pi + 1] and m(pi + 2, ti + 1)
            else:
                res = ti < len(text) and text[ti] == c and m(pi + 1, ti + 1)
        memo[key] = res
        return res
    return m(0, 0)


def names_rm(words):
    """rm as a word, or a glob word bash could expand to a path ending in rm (/bin/r[m], /bin/r[[:alpha:]])."""
    if re.search(r"(?<![\w.-])rm(?![\w.-])", words):
        return True
    cand = set(re.split(r"[\s;&|()<>]+", words)) | set(re.split(r"[\s;&|<>]+", words))
    for w in cand:
        if not re.search(r"[*?[]|[?*+@!]\(", w):
            continue
        if glob_match(w.rpartition("/")[2], "rm"):
            return True
    return False


WRAPPERS = frozenset(("sudo", "doas", "su", "env", "command", "builtin", "exec", "eval", "nice", "nohup", "ionice",
                      "setsid", "stdbuf", "timeout", "xargs", "find", "coproc", "time", "sh", "bash", "dash", "zsh", "ksh"))
KEYWORDS = frozenset(("!", "{", "if", "then", "else", "elif", "do", "while", "until", "time"))
SPELLED = re.compile(r"(?:\$\(|`)\s*(?:echo|printf)\b")
QUOTED = re.compile(r"""'([^']*)'|"((?:\\.|[^"\\])*)"|\\(.)""", re.S)
ALIAS_SUB = re.compile(r"""(?:^|[;&|\n])\s*['"]?(?:\$\(|`)\s*(?:echo|printf)\b""")
def hidden_alias(word, depth):
    """alias x=$(printf r; printf m), quoted any way or after a ; in the value: the command x runs is spelled out by echo or printf."""
    word_u = QUOTED.sub(lambda m: m[1] or m[3] or re.sub(r"\\([\\$`\"])", r"\1", m[2] or ""), word)
    value = word_u.partition("=")[2]
    if bool(SPELLED.search(value)) and runs_unresolved(value, depth + 1):
        return True
    raw = word.split("=", 1)[1] if re.match(r"[A-Za-z_]\w*=", word) else word
    return bool(ALIAS_SUB.search(raw)) and runs_unresolved(value, depth + 1)
def shell_word(cmd, i):
    """(raw word starting at i, index after it, raw bodies of the $(...) and `...` inside it)."""
    n, j, quoted, subs = len(cmd), i, False, []
    while j < n and (quoted or cmd[j] not in " \t\n;&|()<>"):
        c = cmd[j]
        if c == "\\":
            j += 2; continue
        if c == "'" and not quoted:
            j = skip_sq(cmd, j); continue
        if c == '"':
            quoted = not quoted; j += 1; continue
        if cmd.startswith("$(", j):
            k = dollar_paren(cmd, j)[1]
            subs.append(cmd[j + 2:k - 1]); j = k; continue
        if c == "`":
            k = backtick(cmd, j)[1]
            subs.append(cmd[j + 1:k - 1]); j = k; continue
        if cmd.startswith("${", j):
            j = param_expand(cmd, j)[1]; continue
        j += 1
    return cmd[i:j], j, subs
def runs_unresolved(cmd, depth=0):
    """A command name (or any word after a wrapper like sudo or bash -c) holding $ or a backtick:
    bash only learns what it runs, rm included, when it expands it, so it cannot be checked here."""
    if depth > 8:
        return True
    n, i, head, wrapped = len(cmd), 0, True, False
    while i < n:
        c = cmd[i]
        if c in " \t":
            i += 1; continue
        if c in "\n;&|()":
            head, wrapped = True, False; i += 1; continue
        if c == "#":
            k = cmd.find("\n", i)
            i = n if k < 0 else k; continue
        if c in "<>":
            while i < n and cmd[i] in "<>&| \t":
                i += 1
            i, subs = shell_word(cmd, i)[1:]
        else:
            word, i, subs = shell_word(cmd, i)
            if (head or wrapped) and not (word.isdigit() and i < n and cmd[i] in "<>"):
                if wrapped == "alias":
                    if hidden_alias(word, depth):
                        return True
                elif re.match(r"[A-Za-z_]\w*=", word):
                    pass
                elif "$" in word or "`" in word:
                    return True
                elif word in WRAPPERS or word == "alias" and not wrapped:
                    wrapped = word
                elif word not in KEYWORDS:
                    head = False
        if any(runs_unresolved(s, depth + 1) for s in subs):
            return True
    return False
SHELLS = frozenset(("bash", "sh", "dash", "zsh", "ksh", "su"))
def words_until(cmd, i):
    words, n = [], len(cmd)
    while i < n:
        c = cmd[i]
        if c in " \t":
            i += 1; continue
        if c in "\n;&|()<>":
            break
        w, i, _ = shell_word(cmd, i)
        words.append(w)
    return words, i
def quote_content(raw):
    """Text the word passes on with its quotes gone, as the inner shell re-parses it."""
    out, i, n = [], 0, len(raw)
    while i < n:
        c = raw[i]
        if c == "'":
            k = raw.find("'", i + 1)
            if k < 0:
                out.append(raw[i + 1:]); break
            out.append(raw[i + 1:k]); i = k + 1; continue
        if c == '"':
            j = i + 1
            while j < n:
                if raw[j] == "\\":
                    j += 2; continue
                if raw[j] == '"':
                    break
                j += 1
            if j < n:
                out.append(raw[i + 1:j]); i = j + 1
            else:
                out.append(raw[i + 1:]); break
            continue
        if c == "\\" and i + 1 < n:
            out.append(raw[i + 1]); i += 2; continue
        out.append(c); i += 1
    return "".join(out)
def nested_scripts(cmd, depth=0):
    """Scripts a shell wrapper or eval re-parses: bash only learns rm when it expands them there."""
    if depth > 4:
        return []
    out, n, i, head, wrapped = [], len(cmd), 0, True, ""
    while i < n:
        c = cmd[i]
        if c in " \t":
            i += 1; continue
        if c in "\n;&|()":
            head, wrapped = True, ""; i += 1; continue
        if c == "#":
            k = cmd.find("\n", i); i = n if k < 0 else k; continue
        if c in "<>":
            while i < n and cmd[i] in "<>&| \t":
                i += 1
            if i < n:
                _, i, _ = shell_word(cmd, i)
            continue
        word, i, subs = shell_word(cmd, i)
        if (head or wrapped) and not (word.isdigit() and i < n and cmd[i] in "<>"):
            if word in SHELLS or word == "eval":
                toks, _ = words_until(cmd, i)
                if word == "eval":
                    out.append(" ".join(quote_content(t) for t in toks))
                else:
                    for k, t in enumerate(toks):
                        if t in ("-c", "-lc") and k + 1 < len(toks):
                            out.append(quote_content(toks[k + 1]))
                            break
            elif word in WRAPPERS or word == "alias" and not wrapped:
                wrapped = word
            elif word not in KEYWORDS:
                head = False
        for s in subs:
            out.extend(nested_scripts(s, depth + 1))
    return out
def script_denies(s, depth=0):
    if depth > 4:
        return True
    if runs_unresolved(s) or any(names_rm(normalize_command(s, drop, join))
                                 for drop, join in ((False, False), (True, False), (True, True))):
        return True
    return any(script_denies(t, depth + 1) for t in nested_scripts(s, depth))
def prompt(event):
    if not isinstance(event, dict):
        raise ValueError
    tool, args, sid = event.get("tool_name"), event.get("tool_input"), event.get("session_id")
    cwd, mode = event.get("cwd"), event.get("permission_mode")
    if (event.get("hook_event_name") != "PermissionRequest" or not isinstance(args, dict)
            or not all(isinstance(s, str) and s.strip() for s in (tool, sid, cwd))):
        raise ValueError
    if tool == "Bash":
        cmd = args.get("command")
        if not isinstance(cmd, str) or not cmd.strip():
            raise ValueError
        if mode == "bypassPermissions" and (runs_unresolved(cmd) or any(
                names_rm(normalize_command(cmd, drop, join))
                for drop, join in ((False, False), (True, False), (True, True)))
                or any(script_denies(s) for s in nested_scripts(cmd))):
            raise ValueError  # preserve rm-prompt-deny even if hooks race
    return json.dumps({"tool": tool, "session": sid, "cwd": cwd, "input": args}, indent=2)


async def ask(event):
    try:
        return await exchange(event)
    except (TimeoutError, OSError, ValueError, TypeError, KeyError):
        return False


async def exchange(event):
    loop = asyncio.get_running_loop()
    deadline = loop.time() + TIMEOUT
    async with asyncio.timeout_at(deadline):
        body = prompt(event)
        if len(body) > 3700:
            return False
        reader, writer = await asyncio.open_unix_connection(ADDRESS)
        try:
            check_peer(writer)
            writer.write(json.dumps([deadline, body]).encode() + b"\n")
            await writer.drain()
            return await reader.readline() == b"allow\n" and loop.time() < deadline
        finally:
            writer.close()


class Relay:
    def __init__(self, bot, owner, app_url):
        self.bot, self.owner, self.url = bot, owner, app_url
        self.pending = None
        self.next_send = 0

    async def request(self, reader, writer):
        try:
            check_peer(writer)
            async with asyncio.timeout(2):
                deadline, body = json.loads(await reader.readline())
            now = asyncio.get_running_loop().time()
            if self.pending or now < self.next_send or not now < deadline <= now + TIMEOUT:
                return
            self.pending = asyncio.get_running_loop().create_future()
            self.mid = None
            self.deadline = deadline
            try:
                async with asyncio.timeout_at(deadline):
                    expires = int(time.time() + deadline - now)
                    until = time.strftime("%H:%M:%SZ", time.gmtime(expires))
                    text = (f"Claude Code · {secrets.token_hex(16)}\n{body}\n"
                            f"Deny by default · expires {until}")
                    payload = f"{expires}\n{text}".encode()
                    self.key = "crss:" + hashlib.sha256(payload).hexdigest()[:32]
                    markup = self.keyboard(payload)
                    self.next_send = now + 1
                    msg = await self.bot.send_message(chat_id=self.owner, text=text,
                                                      reply_markup=markup, protect_content=True,
                                                      disable_web_page_preview=True, parse_mode=None)
                    self.mid = msg.message_id
                    if await self.pending and asyncio.get_running_loop().time() < deadline:
                        writer.write(b"allow\n")
                        await writer.drain()
            finally:
                self.pending = None
        except Exception:
            pass  # EOF denies. Never log prompt or transport exceptions.
        finally:
            writer.close()

    def keyboard(self, payload):
        from telegram import (InlineKeyboardButton, InlineKeyboardMarkup, KeyboardButton,
                              ReplyKeyboardMarkup, WebAppInfo)
        if self.url:
            if not self.url.startswith("https://") or "#" in self.url:
                raise ValueError
            url = self.url + "#request=" + base64.urlsafe_b64encode(payload).decode()
            if len(url) > 2000:
                raise ValueError
            button = KeyboardButton("Review request", web_app=WebAppInfo(url))
            return ReplyKeyboardMarkup([[button]], resize_keyboard=True, one_time_keyboard=True)
        return InlineKeyboardMarkup([[InlineKeyboardButton(label, callback_data=self.key + ":" + action)
                                      for label, action in (("Deny", "deny"), ("Allow once", "allow"))]])

    def decide(self, user, msg, data, web):
        if (not self.pending or self.pending.done() or not self.mid or web != bool(self.url)
                or asyncio.get_running_loop().time() >= self.deadline
                or not user or user.is_bot or user.id != self.owner or not msg
                or msg.chat.type != "private" or msg.chat.id != self.owner
                or (not web and msg.message_id != self.mid)
                or data not in (self.key + ":allow", self.key + ":deny")):
            return False
        self.pending.set_result(data == self.key + ":allow")
        return True

    async def serve(self, app):
        async with asyncio.timeout(90):
            while not app.running:
                await asyncio.sleep(.2)
        async with await asyncio.start_unix_server(self.request, ADDRESS):
            while app.running:
                await asyncio.sleep(1)


def register(ctx):
    from telegram.ext import ApplicationHandlerStop, CallbackQueryHandler, MessageHandler, filters

    def attach(app, adapter):
        handler = Path(__file__).resolve().parents[2] / "hooks/wren-approve/handler.py"
        home, users = runpy.run_path(str(handler))["operator_identity"]()
        if not home.isdecimal() or int(home) <= 0 or users != {home}:
            return
        relay = Relay(app.bot, int(home), os.getenv("TG_APPROVE_APP"))

        async def callback(update, context):
            q = update.callback_query
            ok = relay.decide(q.from_user, q.message, q.data, False)
            await asyncio.sleep(max(0, relay.next_send - asyncio.get_running_loop().time()))
            relay.next_send = asyncio.get_running_loop().time() + 1
            await q.answer("Received" if ok else "Unavailable")
            raise ApplicationHandlerStop

        async def web(update, context):
            msg = update.message
            data = getattr(getattr(msg, "web_app_data", None), "data", None)
            if isinstance(data, str) and data.startswith("crss:"):
                if not msg.sender_chat and not msg.forward_origin and not msg.via_bot:
                    relay.decide(msg.from_user, msg, data, True)
                raise ApplicationHandlerStop

        app.add_handler(CallbackQueryHandler(callback, pattern="^crss:"), group=-101)
        app.add_handler(MessageHandler(filters.StatusUpdate.WEB_APP_DATA, web), group=-101)
        relay.task = asyncio.create_task(relay.serve(app))

    ctx.register_telegram_handler(attach)


if __name__ == "__main__":
    try:
        allowed = asyncio.run(ask(json.load(sys.stdin)))
    except (Exception, KeyboardInterrupt):
        allowed = False
    print(json.dumps({"hookSpecificOutput": {"hookEventName": "PermissionRequest",
                      "decision": {"behavior": "allow" if allowed else "deny"}}}))
