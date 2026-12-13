#!/usr/bin/env bash
# Stop hook: blocks once when Chrome tabs were left open, silent when closed or when re-fired.
set -u
H="$(cd "$(dirname "$0")/.." && pwd)/hooks/chrome-tabs-stop.py"
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
use() { printf '{"message":{"content":[{"type":"tool_use","name":"mcp__claude-in-chrome__%s"}]}}\n' "$1"; }
batch() { printf '{"message":{"content":[{"type":"tool_use","name":"mcp__claude-in-chrome__browser_batch","input":{"actions":%s}}]}}\n' "$1"; }
fail=0
chk() { # name want(block|quiet) active [last message]
  out=$(printf '{"transcript_path":"%s","stop_hook_active":%s,"last_assistant_message":"%s"}' "$T/t.jsonl" "$3" "${4:-}" | python3 "$H")
  case "$2:$out" in
    block:*'close your Chrome tabs (tabs_context_mcp, tabs_close_mcp) before you finish'*) ;;
    quiet:) ;;
    *) echo "FAIL $1: got '$out'"; fail=1 ;;
  esac
}
{ use tabs_create_mcp; use navigate; } >"$T/t.jsonl";                 chk open-block block false
chk refire-quiet quiet true
{ use tabs_create_mcp; use navigate; use tabs_close_mcp; } >"$T/t.jsonl"; chk closed-quiet quiet false
{ use tabs_close_mcp; use navigate; } >"$T/t.jsonl";                  chk nav-after-close block false
{ batch '[{"name":"navigate","input":{}}]'; } >"$T/t.jsonl"; chk batch-open block false
{ use tabs_create_mcp; batch '"[{\"name\":\"navigate\"},{\"name\":\"tabs_close_mcp\"}]"'; } >"$T/t.jsonl"; chk batch-closed quiet false
{ use tabs_create_mcp; } >"$T/t.jsonl"
chk waiting-quiet quiet false "Please sign in, then tell me when done."
chk done-block block false "Sign-in succeeded and the task is complete."
chk review-block block false "Done. Please review the code changes"
chk encoded-block block false "Finished. Please see the encoded results"
chk tell-block block false "Done; tell me when you want the next step"
chk nofield-block block false
: >"$T/t.jsonl";                                                      chk no-chrome quiet false
[ $fail = 0 ] && echo "test-chrome-tabs-stop: PASS"; exit $fail
