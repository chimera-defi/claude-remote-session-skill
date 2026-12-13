#!/usr/bin/env python3
"""Stop hook: block once if the session left Chrome tabs open (interactive and `claude -p --chrome`).
Open = tabs_create_mcp calls exceed tabs_close_mcp calls, or a tab-touching chrome call came after the last close."""
import json, re, sys
WAIT = re.compile(r"\bwaiting (on|for) you\b|\b(please|need you to)\b.{0,60}\b(sign[- ]?in|log[- ]?in|2fa|(verification|login|2fa) code)\b|\b(sign[- ]?in|log[- ]?in|2fa|verification code) (is )?(needed|required|pending)\b", re.I)
MSG = "close your Chrome tabs (tabs_context_mcp, tabs_close_mcp) before you finish"
P = "mcp__claude-in-chrome__"
TOUCH = {"tabs_create_mcp", "navigate", "computer", "form_input", "javascript_tool", "find",
         "get_page_text", "read_page", "gif_creator", "resize_window",
         "upload_image", "file_upload", "read_console_messages", "read_network_requests", "shortcuts_execute"}

def main():
    try:
        h = json.load(sys.stdin)
        if h.get("stop_hook_active"):
            return
        seq = []
        with open(h["transcript_path"], errors="ignore") as f:
            for line in f:
                if P not in line:
                    continue
                try:
                    c = (json.loads(line).get("message") or {}).get("content")
                except ValueError:
                    continue
                for b in c if isinstance(c, list) else []:
                    n = b.get("name", "")
                    if b.get("type") == "tool_use" and n.startswith(P):
                        n = n[len(P):]
                        if n == "browser_batch":  # actions arrive as a list or a JSON string
                            a = (b.get("input") or {}).get("actions")
                            try:
                                a = json.loads(a) if isinstance(a, str) else a
                            except ValueError:
                                a = []
                            seq += [x.get("name", "") for x in a or [] if isinstance(x, dict)]
                        else:
                            seq.append(n)
        creates, closes = seq.count("tabs_create_mcp"), seq.count("tabs_close_mcp")
        last_close = max((i for i, n in enumerate(seq) if n == "tabs_close_mcp"), default=-1)
        touched_after = any(n in TOUCH for n in seq[last_close + 1:])
        if WAIT.search((h.get("last_assistant_message") or "")[-1500:]):
            return  # mid-task, waiting on the operator: keep the tabs open
        if creates > closes or touched_after:
            print(json.dumps({"decision": "block", "reason": MSG}))
    except Exception:
        pass  # never break a session's stop

main()
