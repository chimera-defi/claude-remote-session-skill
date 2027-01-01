"""Shared PreToolUse guard plumbing: read stdin JSON, allow quietly, block with exit 2 and one line on stderr."""
import json
import re
import sys

HEREDOC = re.compile(r"(?<!<)<<(?!<)-?[ \t]*(['\"]?)(\w+)\1")
# a heredoc that one of these can read may be executed
SHELL_WORD = re.compile(r"\b(?:bash|sh|zsh|dash|ksh|csh|tcsh|fish|sudo|su|ssh|tmux|watch|eval|xargs|source|python3?|perl|awk|gawk|mawk|node|ruby|php|lua|Rscript)\b")
QUOTED = re.compile(r"'[^']*'|\"[^\"]*\"")


def payload():
    try:
        data = json.load(sys.stdin)
    except (ValueError, RecursionError):
        data = {}
    return data if isinstance(data, dict) else {}


def tool(p):
    name = p.get("tool_name") or p.get("tool") or ""
    args = p.get("tool_input")
    return str(name), args if isinstance(args, dict) else {}


def command(args):
    c = args.get("command")
    return c if isinstance(c, str) else ""


def shell_cmd(p):
    """Bash payload -> its command string; None when the tool is not a shell, and the guard returns."""
    name, args = tool(p)
    if name and name.lower() not in ("bash", "shell"):
        return None
    return command(args)


def quoted(text):
    """(start, end) of each quoted span as bash reads it; an unterminated quote runs to the end."""
    out, i, n, q, s = [], 0, len(text), None, 0
    while i < n:
        c = text[i]
        if q:
            if q == '"' and c == "\\":
                i += 2
                continue
            if c == q:
                out.append((s, i + 1))
                q = None
            i += 1
        elif c == "\\":
            i += 2
        else:
            if c in "'\"":
                q, s = c, i
            i += 1
    if q is not None:
        out.append((s, n))
    return out


def drop_heredocs(cmd):
    """The command without the heredoc bodies that nothing in their segment can execute."""
    lines = cmd.split("\n")
    last = {line.strip(): n for n, line in enumerate(lines)}
    out, n, head = [], 0, ""  # head: earlier lines of a still-open quote
    while n < len(lines):
        line, n = lines[n], n + 1
        out.append(line)
        text = head + line
        # separators inside quotes do not end a segment
        masked = QUOTED.sub(lambda m: "_" * len(m[0]), text)
        head = text + "\n" if "'" in masked or '"' in masked else ""
        spans = quoted(text)
        for h in HEREDOC.finditer(line):
            if any(a <= len(text) - len(line) + h.start() < b for a, b in spans):
                continue
            quote, word = h.groups()
            if last.get(word, -1) < n:
                continue
            end = next(i for i in range(n, len(lines)) if lines[i].strip() == word)
            start = max([s.end() for s in re.finditer(r";|&&|\|\|", masked[:len(text) - len(line) + h.start()])], default=0)
            body = "\n".join(lines[n:end])
            # an unquoted delimiter lets the shell run substitutions in the body
            if SHELL_WORD.search(text[start:]) or (not quote and ("$(" in body or "`" in body)):
                out += lines[n:end + 1]
            n = end + 1
    return "\n".join(out)


def deny(reason):
    sys.stderr.write(reason.strip().splitlines()[0] + "\n")
    raise SystemExit(2)


# bash -c "..." run as a command, its every $ and backquote escaped (group 2), or any other quoted text
SCRIPT = re.compile(r"""((?:^|[;&|\n(])[ \t]*(?:[\w./-]*/)?(?:ba|z|da|k)?sh\s+-[a-z]*c\s+)"((?:\\.|[^"\\$`])*)"(?=[\s;&|)]|$)|'[^']*'|"(?:\\.|[^"\\])*"|\\.""", re.S)
COPY = re.compile(r"""("?)\$(?:(\w+)|\{(\w+)\})\1(?=[\s;&|)`]|$)""")  # the value in k=$j


def scripts(cmd):
    """The scripts of its bash -c "...\\$k..." as bash gets them; each is a shell of its own, so read it apart from cmd."""
    return [re.sub(r"\\([\\$`\"])", r"\1", m[2]) for m in SCRIPT.finditer(drop_heredocs(cmd)) if m[1] and "\\$" in m[2]]


def resolve(cmd, words):
    """cmd with $(... echo WORD), `echo WORD` and uses of a variable last set to WORD replaced by WORD, without its
    path (words: a regex of the ones that matter)."""
    say = rf"""[\s;&|])?(?:echo|printf|which|command\s+-v)\s+(['"]?)(?:[\w.-]*/)*({words})\1\s*"""
    cmd = re.sub(rf"\$\((?:(?:(?!echo|printf)[^()\n])*{say}\)", r"\2", cmd)
    cmd = re.sub(rf"`(?:(?:(?!echo|printf)[^`\n])*{say}`", r"\2", cmd)
    names = {}

    def fill(m):
        if m["set"]:
            name = m["set"]
            if m["val"] is not None:
                names[name] = m["val"]
            else:
                ref = COPY.match(m.string, m.end())
                names[name] = names.get(ref[2] or ref[3]) if ref else None
            return m[0]
        return names.get(m["use"] or m["brace"]) or m[0]
    return re.sub(rf"""(?<![\w$"])(?P<set>[A-Za-z_]\w*)=(?:(?P<q>['"]?)(?:[\w.-]*/)*(?P<val>{words})(?P=q)(?![\w./-]))?"""
                  r"""|\$(?:(?P<use>\w+)|\{(?P<brace>\w+)\})""", fill, cmd)
