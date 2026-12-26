#!/usr/bin/env python3
"""PreToolUse guard: deny brokerage order submit/stage/cancel/What-If and EXECUTION_APPROVED_HUMAN."""
import json
import os
import re
from _hook import command, deny, payload, tool

ACTION = re.compile(
    r"(?i)(?:(?:place|submit|stage|cancel|modify|replace)[a-z0-9_-]*orders?(?:_|\b)"
    r"|(?:place|submit|stage|cancel|modify|replace)[a-z0-9_-]*order"
    r"|orders?[_-]?(?:place|submit|stage|cancel|modify|replace)\b"
    r"|what[_-]?if)"
)
APPROVAL = re.compile(r"EXECUTION_APPROVED_HUMAN", re.I)
ORDER_HTTP = re.compile(
    r"(?i)(?:-X\s*|--request(?:\s+|=))(?:POST|PUT|DELETE|PATCH)\b[^\n;]*(?:order|what[_-]?if)"
)
MSG = "Brokerage order submission, staging, cancel, What-If and EXECUTION_APPROVED_HUMAN stay operator-only"
PLAIN_TERM = re.compile(r"[A-Za-z0-9_-]{3,}")
ORDER_NAME = re.compile(r"(?:place|submit|stage|cancel|modify|replace|what)")


def private_terms():
    path = os.environ.get("CRSS_LEAK_DENYLIST")
    if not path:
        home = os.environ.get("CRSS_HOME") or os.path.join(
            os.environ.get("XDG_CONFIG_HOME") or os.path.expanduser("~/.config"), "crss")
        path = os.path.join(home, "leak-denylist.txt")
    try:
        with open(path, encoding="utf-8") as fh:
            lines = fh.read().splitlines()
    except (OSError, ValueError):
        return None
    terms = []
    for line in lines:
        term = line.split("\t", 1)[0].split("#", 1)[0].strip().replace(r"\b", " ").strip()
        if PLAIN_TERM.fullmatch(term):
            terms.append(term.lower())
    return terms or None


def main():
    p = payload()
    name, args = tool(p)
    name_l = name.lower()
    terms = private_terms()
    private_name = terms is None or any(t in name_l for t in terms)
    if ACTION.search(name_l) or ((private_name or "broker" in name_l) and "order" in name_l and ORDER_NAME.search(name_l)):
        deny(MSG)
    cmd = command(args)
    blob = cmd + "\n" + json.dumps(args, sort_keys=True)
    if APPROVAL.search(blob) or ACTION.search(blob) or ORDER_HTTP.search(cmd):
        deny(MSG)


main()
