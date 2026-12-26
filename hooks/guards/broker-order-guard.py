#!/usr/bin/env python3
"""PreToolUse guard: deny brokerage order submit/stage/cancel/What-If and EXECUTION_APPROVED_HUMAN."""
import json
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


def main():
    p = payload()
    name, args = tool(p)
    name_l = name.lower()
    if ACTION.search(name_l) or (("ibkr" in name_l or "broker" in name_l) and "order" in name_l and re.search(r"(?:place|submit|stage|cancel|modify|replace|what)", name_l)):
        deny(MSG)
    cmd = command(args)
    blob = cmd + "\n" + json.dumps(args, sort_keys=True)
    if APPROVAL.search(blob) or ACTION.search(blob) or ORDER_HTTP.search(cmd):
        deny(MSG)


main()
