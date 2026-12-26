"""Shared PreToolUse guard plumbing: read stdin JSON, allow quietly, block with exit 2 and one line on stderr."""
import json
import re
import sys

HEREDOC = re.compile(r"(?<!<)<<(?!<)-?[ \t]*(['\"]?)(\w+)\1")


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
    if name and name not in ("Bash", "bash", "Shell"):
        return None
    return command(args)


def deny(reason):
    sys.stderr.write(reason.strip().splitlines()[0] + "\n")
    raise SystemExit(2)
