#!/usr/bin/env python3
"""PreToolUse guard: queue swarm work through `swarm add FILE`, not direct opencode run or hand-written queue files."""
import os
import re
import shlex
from _hook import HEREDOC, command, deny, payload, tool

QUEUE = re.compile(
    r"(?:\.sessions/launcher-ledger/swarm/queue|(?:^|[\s'\"=:/])swarm/queue)(?:/|\b)"
)
COMMENT_LINE = re.compile(r"^((?:[^'\"\n]*?[\s;])?)#.*$", re.M)  # only when no quote comes before it on the line
ATTACHED_QUEUE = re.compile(r"(?:^|\s)-[^\s;&|]*swarm/queue(?:/|\b)")
OPENCODE_RUN = re.compile(r"(?:^|[;&|(\s\"'])(?:\S*/)?opencode\s+run\b")
REDIR = re.compile(r"(?:>>?|\btee(?:\s+-a)?)\s*['\"]?[^\s;&|]*queue")
WRITE_OPEN = re.compile(r"\bopen\s*\([^\n;]*queue[^\n;]*['\"](?:w|a|wb|ab)['\"]")
COPY = re.compile(r"\b(?:cp|mv|install|touch|truncate|ln)\b([^\n;&|]*)")
REDIRECTION = re.compile(r"\d*>&[\d-]|(?:&|\d*)(?:>>?|<)\s*[^\s;&|<>]+")
# a heredoc that one of these can read may be executed
SHELL_WORD = re.compile(r"\b(?:bash|sh|zsh|dash|su|ssh|tmux|watch|eval|xargs|source)\b")
QUOTED = re.compile(r"'[^']*'|\"[^\"]*\"")
MSG = "queue swarm work with `swarm add FILE`; caps belong to the fleet's swarm queue (no direct opencode run or hand-written queue files)"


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


def runs_opencode(cmd, depth=0, executed=False):
    """True when the command executes it; a quoted mention (grep, commit message) does not count."""
    cmd = cmd.replace("\\\n", "")
    if not executed:  # text handed to a runner keeps its heredocs
        cmd = drop_heredocs(cmd)
    lex = shlex.shlex(cmd, posix=True, punctuation_chars="();<>|&\n")
    lex.whitespace, lex.whitespace_split, lex.commenters = " \t\r", True, ""
    try:
        toks = list(lex)
    except ValueError:
        return bool(OPENCODE_RUN.search(cmd))
    runner = False  # inside a call that executes its string arguments
    for i, tok in enumerate(toks):
        base, prev = os.path.basename(tok), toks[i - 1] if i else ""
        if base == "opencode" and toks[i + 1:i + 2] == ["run"]:
            return True
        # a quoted string that something will execute is parsed again
        nested = "$(" in tok or prev in ("eval", "-S") or (runner and " " in tok)
        run = executed or prev in ("eval", "-S") or runner
        if nested and depth < 3 and tok != cmd and runs_opencode(tok, depth + 1, run):
            return True
        if not set(tok) - set(";|&()\n"):
            runner = False
        elif base in ("bash", "sh", "zsh", "dash", "su", "ssh", "tmux", "watch"):
            runner = True
    return False


def writes_queue(cmd):
    cmd = COMMENT_LINE.sub(r"\1", cmd)  # a trailing comment is not executed, but must not hide the destination
    if REDIR.search(cmd) or WRITE_OPEN.search(cmd) or re.search(r"\bsed\s+-i\b[^\n;]*queue", cmd):
        return True
    for m in COPY.finditer(REDIRECTION.sub(" ", cmd)):  # a trailing 2>&1 is not the destination
        toks = m.group(1).split()
        if not toks:
            continue
        dests = [toks[-1]]  # the last operand, plus any -t/--target-directory directory
        for i, t in enumerate(toks[:-1]):
            nxt = toks[i + 1]
            if t in ("-t", "--target-directory"):
                dests.append(nxt)
            elif t.startswith("--target-directory="):
                dests.append(t.split("=", 1)[1])
            elif t.startswith("-t"):
                dests.append(t[2:].lstrip("="))
        if any(QUEUE.search(d) for d in dests):
            return True
    for m in re.finditer(r"\bdd\b[^\n;&|]*\bof=([^\s;&|]+)", cmd):
        if QUEUE.search(m.group(1)):
            return True
    for m in re.finditer(r"\brsync\b([^\n;&|]*)", cmd):
        pos = [t for t in m.group(1).split() if not t.startswith("-")]
        if len(pos) >= 2 and any(QUEUE.search(t) for t in pos[1:]):
            return True
    for tool, flags in (("unzip", ("-d", "--directory")), ("tar", ("-C", "--directory"))):
        for flag in flags:
            sep = r"(?:=|\s+)" if flag.startswith("--") else r"(?:\s+|=|(?=\S))"
            for m in re.finditer(r"\b" + tool + r"\b[^\n;&|]*?(?:^|\s)" + re.escape(flag) + sep, cmd):
                rest = cmd[m.end():].lstrip("= ").split()
                if rest and QUEUE.search(rest[0]):
                    return True
    for m in re.finditer(r"\bunzip\b([^\n;&|]*)", cmd):
        toks = [t for t in m.group(1).split() if not t.startswith("-")]
        if toks and not re.search(r"(?:^|\s)(?:-l|-Z|-p|-t)(?:\s|$)", m.group(1)) and any(QUEUE.search(t) for t in toks):
            return True
    for m in re.finditer(r"\btar\b([^\n;&|]*)", cmd):
        toks = [t for t in m.group(1).split() if not t.startswith("-")]
        if toks and re.search(r"(?:^|\s)-[a-zA-Z]*[xXeE][a-zA-Z]*|--extract|--get", m.group(1)) and any(QUEUE.search(t) for t in toks):
            return True
    return False


def main():
    p = payload()
    name, args = tool(p)
    if name in ("Write", "Edit", "MultiEdit", "NotebookEdit"):
        fp = args.get("file_path") or args.get("path") or ""
        if isinstance(fp, str) and QUEUE.search(fp):
            deny(MSG)
        return
    if name and name not in ("Bash", "bash", "Shell"):
        return
    cmd = command(args)
    if runs_opencode(cmd):
        deny(MSG)
    if (QUEUE.search(cmd) or ATTACHED_QUEUE.search(cmd)) and writes_queue(cmd):
        deny(MSG)


main()
