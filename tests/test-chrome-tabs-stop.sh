#!/usr/bin/env bash
# Stop hook: blocks once when Chrome tabs were left open, silent when closed or when re-fired.
set -u
# shellcheck disable=SC1090,SC1091
. "$(dirname "$0")/lib/no-live-model.sh"
H="$(cd "$(dirname "$0")/.." && pwd)/hooks/guards/end-turn.py"
export END_TURN_CONFIG=/dev/null END_TURN_SESSION=
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
use() { printf '{"type":"assistant","message":{"content":[{"type":"tool_use","name":"mcp__claude-in-chrome__%s"}]}}\n' "$1"; }
batch() { printf '{"type":"assistant","message":{"content":[{"type":"tool_use","name":"mcp__claude-in-chrome__browser_batch","input":{"actions":%s}}]}}\n' "$1"; }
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
# ported from infra/chrome-wait-1212: tell-me-when, split blocks, transcript fallback, wait cleared
chk tellwhen-quiet quiet false "Tell me when you have signed in."
chk letmeknow-quiet quiet false "Open. Let me know when you\u2019ve signed in."
chk tell-logged-in-quiet quiet false "Tabs are open. Tell me 'logged in' once you are through."
chk tellwhen-done-block block false "Sign-in succeeded. Let me know when you need another export."
# a failed call opens and closes nothing, unless the tab is already gone or the outcome is unknown
call() { printf '{"type":"assistant","message":{"content":[{"type":"tool_use","id":"%s","name":"mcp__claude-in-chrome__%s"}]}}\n' "$1" "$2"; }
err() { printf '{"type":"user","message":{"content":[{"type":"tool_result","tool_use_id":"%s","is_error":true,"content":[{"type":"text","text":"%s"}]}]}}\n' "$1" "$2"; }
{ call a tabs_create_mcp; err a "boom"; } >"$T/t.jsonl"; chk failed-create quiet false
{ call a navigate; err a "boom"; } >"$T/t.jsonl"; chk failed-navigate quiet false
{ call a tabs_create_mcp; call b tabs_close_mcp; err b "Missing required parameter tabId (integer)"; } >"$T/t.jsonl"; chk failed-close block false
{ call a tabs_create_mcp; call b tabs_close_mcp; err b "Tab 1 is not in Claude's tab group for this session."; } >"$T/t.jsonl"; chk gone-close quiet false
{ call a tabs_create_mcp; call b tabs_close_mcp; err b "Tab 1 is not in Claude's tab group for this session. The input schema is: {\\\"type\\\":\\\"object\\\"}"; } >"$T/t.jsonl"; chk gone-close-quoted quiet false
{ call a tabs_create_mcp; call b tabs_close_mcp; err b "This session's tab group no longer exists. Its tabs were closed."; } >"$T/t.jsonl"; chk gone-group quiet false
{ call a tabs_create_mcp; call b navigate; err b "boom"; } >"$T/t.jsonl"; chk open-failed-navigate block false
{ call a tabs_create_mcp; err a "The connection was lost. The action may have happened."; } >"$T/t.jsonl"; chk unknown-create block false
{ call a browser_batch | sed 's/"name"/"input":{"actions":[{"name":"navigate"}]},"name"/'; err a "boom"; } >"$T/t.jsonl"; chk failed-batch block false
say() { printf '{"type":"assistant","message":{"content":[{"type":"text","text":"%s"}]}}\n' "$1"; }
two() { printf '{"type":"assistant","message":{"content":[{"type":"text","text":"%s"},{"type":"text","text":"%s"}]}}\n' "$1" "$2"; }
nf() { out=$(printf '{"transcript_path":"%s","stop_hook_active":false}' "$T/t.jsonl" | python3 "$H"); case "$2:$out" in block:*close\ your*|quiet:) ;; *) echo "FAIL $1: got '$out'"; fail=1;; esac; }
{ use tabs_create_mcp; two "Please sign in." "I will resume after that."; } >"$T/t.jsonl"
chk split-quiet quiet false "I will resume after that."
{ use tabs_create_mcp; two "Done." "I will resume after that."; } >"$T/t.jsonl"
chk split-block block false "I will resume after that."
{ use tabs_create_mcp; say "Please sign in."; } >"$T/t.jsonl";               nf fallback-quiet quiet
{ use tabs_create_mcp; say "All done, nothing pending."; } >"$T/t.jsonl";    nf fallback-block block
{ use tabs_create_mcp; say "Please sign in."; use navigate; } >"$T/t.jsonl"; nf tool-clears-wait block
{ use tabs_create_mcp; say "Please sign in."; echo '{"type":"user","message":{"content":"done"}}'; } >"$T/t.jsonl"; nf user-turn-keeps-wait quiet
{ use tabs_create_mcp; say "Please sign in."; echo '{"type":"user","message":{"content":"done"}}'; two "Please sign in again." "Waiting."; } >"$T/t.jsonl"; nf rewait-quiet quiet
{ use tabs_create_mcp; say "Please sign in."; say "I will resume after that."; } >"$T/t.jsonl"; nf split-rows-quiet quiet
{ use tabs_create_mcp; echo '{"type":"assistant","message":{"content":[{"type":"text","text":null}]}}'; } >"$T/t.jsonl"; nf null-text-block block
{ use tabs_create_mcp; } >"$T/t.jsonl"; chk want-login-not-wait block false "Done. Let me know when you want to log in to the other account next time."
{ use tabs_create_mcp; } >"$T/t.jsonl"; chk need-signin-not-wait block false "Done. Let me know when you need me to sign in again."
# live 12-13 (Rook): "Sign in, then tell me" was not a wait, and two unrelated asks after it ended the wait; on the third block it closed his tabs
U() { printf '{"type":"user","message":{"content":"%s"}}\n' "$1"; }
{ use tabs_create_mcp; use navigate; } >"$T/t.jsonl"
chk then-tell-quiet quiet false 'The pages are open. **Sign in, then tell me \"signed in\" (5 tabs):** 1. AWS'
# review 12-14: these are not waits
chk let-me-check-block block false 'After login, let me check the dashboard.'
chk tell-me-if-block block false 'Sign-in worked, tell me if the page looks right.'
chk tell-me-what-block block false 'Merged the login page PR, tell me what to do next.'
chk comma-block block false 'Sign-in succeeded, let me know when you need another export.'
chk when-need-block block false 'After login, let me know when you need another export.'
chk when-want-block block false 'After sign-in, tell me when you want another export.'
chk signed-in-quiet quiet false "Sign in, then tell me 'signed in'"
chk please-sign-in-quiet quiet false 'Please sign in and let me know'
chk login-then-quiet quiet false 'log in, then let me know'
chk twofa-done-quiet quiet false 'Sign in, complete 2FA, then tell me when done.'
chk let-me-know-quiet quiet false 'Log in to Porkbun and let me know.'
{ use tabs_create_mcp; use navigate; say "Sign in, then tell me signed in (5 tabs)."; U "make tutor articles"; say "A new session is doing this."; } >"$T/t.jsonl"
chk later-ask-keeps-wait quiet false "A new session is doing this."
{ use tabs_create_mcp; use navigate; say "Sign in, then tell me signed in."; U "x"; use tabs_context_mcp; say "Still on the login pages."; } >"$T/t.jsonl"
chk context-keeps-wait quiet false "Still on the login pages."
{
  use tabs_create_mcp
  say "Please sign in."
  printf '{"type":"user","message":{"content":[{"type":"tool_result","content":"%1048576s"}]}}\n' "output"
  say "Other work is done."
} >"$T/t.jsonl"
chk large-output-keeps-wait quiet false "Other work is done."
use navigate >>"$T/t.jsonl"
chk navigate-after-large-output block false
{
  use tabs_create_mcp
  say "Please sign in."
  batch '[{"name":"tabs_context_mcp"}]'
} >"$T/t.jsonl"
chk batch-context-keeps-wait quiet false
batch '"[{\"name\":\"tabs_context_mcp\"},{\"name\":\"navigate\"}]"' >>"$T/t.jsonl"
chk batch-navigate-ends-wait block false
{
  use tabs_create_mcp
  use tabs_create_mcp
  say "Please sign in."
  batch '[{"name":"tabs_close_mcp"}]'
} >"$T/t.jsonl"
chk batch-close-ends-wait block false
{ use tabs_create_mcp; say "Sign in, then tell me signed in."; U "signed in"; use get_page_text; say "AWS case read."; } >"$T/t.jsonl"
chk chrome-use-ends-wait block false "AWS case read."
{ use tabs_create_mcp; say "Sign-in succeeded. Let me know when you need another export."; U "x"; say "ok"; } >"$T/t.jsonl"
chk done-text-no-wait block false "ok"
{ :; } >"$T/t.jsonl";                                                      chk no-chrome quiet false
{ use tabs_create_mcp; use navigate; } >"$T/t.jsonl"
chk esig-wait-quiet quiet false "IBKR form is filled except the e-signature.\nwaiting on operator: type your legal name in the signature box"
chk cleaned-up-block block false "Done.\ncleaned up: scratch files"
W="IBKR form is filled except the e-signature.\nwaiting on operator: type your legal name in the signature box"
{ use tabs_create_mcp; say "$W"; U "what is the status of PR 296?"; say "PR 296 is merged."; } >"$T/t.jsonl"; nf opwait-next-turn-quiet quiet
{ use tabs_create_mcp; say "$W"; U "what is the status of PR 296?"; use tabs_context_mcp; say "Still on the signature page."; } >"$T/t.jsonl"; nf opwait-chrome-use-quiet quiet
# turn contract: a turn that did work must end with a DONE line; scratch files/branches it left are named
W() { printf '{"type":"assistant","message":{"content":[{"type":"tool_use","id":"%s","name":"%s","input":%s}]}}\n' "$1" "$2" "$3"; }
R() { printf '{"type":"user","message":{"content":[{"type":"tool_result","tool_use_id":"%s","is_error":%s}]},"toolUseResult":{"type":"%s"}}\n' "$1" "$2" "$3"; }
hook() { printf '{"transcript_path":"%s","stop_hook_active":false,"last_assistant_message":"%s"%s}' "$T/t.jsonl" "$1" "${2:-}" | python3 "$H"; }
mkdir -p "$T/repo"; git -C "$T/repo" init -q -b main
GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@t GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@t git -C "$T/repo" commit -q --allow-empty -m a
git -C "$T/repo" branch tmp-left2; : >"$T/repo/tmp-new.md"
{ W t1 Write "{\"file_path\":\"$T/repo/tmp-new.md\"}"; R t1 false create
  W t2 Bash "{\"command\":\"git -C $T/repo switch -c tmp-left2\"}"
  W t3 Bash '{"command":"sleep 5","run_in_background":true}'; } >"$T/t.jsonl"
out=$(hook "Finished the edits.")
for want in "end the turn" "tmp-new.md" "branch -d tmp-left2"; do
  grep -qF "$want" <<<"$out" || { echo "FAIL contract missing '$want': got '$out'"; fail=1; }
done
out=$(hook "cleaned up: checked the scratch file and the branch" ""); case "$out" in
  *"end the turn"*) echo "FAIL DONE line still demanded: got '$out'"; fail=1 ;;
esac
for want in "tmp-new.md" "tmp-left2"; do
  case "$out" in
    *"$want"*) ;;
    *) echo "FAIL DONE dropped scratch name '$want': got '$out'"; fail=1 ;;
  esac
done
{ W t4 Write "{\"file_path\":\"$T/repo/tmp-new.md\"}"; R t4 true update; } >"$T/t.jsonl"
out=$(hook "Done."); [ -z "$out" ] || { echo "FAIL failed Write still flagged: got '$out'"; fail=1; }
{ W t5 Bash '{"command":"sleep 9","run_in_background":true}'; } >"$T/t.jsonl"
out=$(hook "All finished, nothing left."); case "$out" in
  *"end the turn"*) ;;
  *) echo "FAIL background Bash work needs DONE line: got '$out'"; fail=1 ;;
esac
# orphan processes: only procs tagged with this session id, matching a leftover server/browser
P="$T/proc"; mkdir -p "$P/4242"
printf '4242 (python3) S 1 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0\n' >"$P/4242/stat"
echo python3 >"$P/4242/comm"; printf 'python3\0-m\0http.server\0' >"$P/4242/cmdline"; printf 'CLAUDE_CODE_SESSION_ID=SID9\0X=y\0' >"$P/4242/environ"
{ :; } >"$T/t.jsonl"
out=$(printf '{"transcript_path":"%s","stop_hook_active":false,"last_assistant_message":"Done.","session_id":"SID9"}' "$T/t.jsonl" | CRSS_PROC_ROOT="$P" python3 "$H")
case "$out" in *"still running from this session"*"4242"*"kill 4242"*) ;; *) echo "FAIL tagged orphan not named: got '$out'"; fail=1 ;; esac
printf 'CLAUDE_CODE_SESSION_ID=OTHER\0' >"$P/4242/environ"
out=$(printf '{"transcript_path":"%s","stop_hook_active":false,"last_assistant_message":"Done.","session_id":"SID9"}' "$T/t.jsonl" | CRSS_PROC_ROOT="$P" python3 "$H")
[ -z "$out" ] || { echo "FAIL untagged orphan flagged: got '$out'"; fail=1; }
printf 'CLAUDE_CODE_SESSION_ID=SID9\0' >"$P/4242/environ"
out=$(printf '{"transcript_path":"%s","stop_hook_active":false,"last_assistant_message":"Done. kept running: it must stay","session_id":"SID9"}' "$T/t.jsonl" | CRSS_PROC_ROOT="$P" python3 "$H")
[ -z "$out" ] || { echo "FAIL kept-running still flagged: got '$out'"; fail=1; }
[ $fail = 0 ] && echo "test-chrome-tabs-stop: PASS"; exit $fail
