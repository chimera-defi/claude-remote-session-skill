"""Shared PreToolUse guard plumbing: read stdin JSON, allow quietly, block with exit 2 and one line on stderr."""
import json
import re
import sys

HEREDOC = re.compile(r"(?<!<)<<(?!<)-?[ \t]*(['\"]?)(\w+)\1")
# a heredoc that one of these can read may be executed
SHELL_WORD = re.compile(r"\b(?:bash|sh|zsh|dash|su|ssh|tmux|watch|eval|xargs|source)\b")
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
        for h in HEREDOC.finditer(line):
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


def resolve(cmd, words):
    """cmd with $(... echo WORD), `echo WORD` and variables set to WORD replaced by WORD (words: a regex of the ones that matter)."""
    word = rf"""(['"]?)((?:[\w.-]*/)*(?:{words}))"""
    cmd = re.sub(rf"\$\((?:[^()\n]*[\s;&|])?(?:echo|printf|which|command\s+-v)\s+{word}\1\s*\)", r"\2", cmd)
    cmd = re.sub(rf"`(?:[^`\n]*[\s;&|])?(?:echo|printf|which|command\s+-v)\s+{word}\1\s*`", r"\2", cmd)
    names = {m[1]: m[3] for m in re.finditer(rf"(?<![\w$])([A-Za-z_]\w*)={word}\2(?![\w./-])", cmd)}
    return re.sub(r"\$(?:(\w+)|\{(\w+)\})", lambda m: names.get(m[1] or m[2], m[0]), cmd) if names else cmd
