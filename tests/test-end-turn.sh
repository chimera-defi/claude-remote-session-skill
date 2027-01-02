#!/usr/bin/env bash
# The parts end-turn adds: lint command, open-row push, paste-ready footer, reply-options line, one combined block.
set -u
# shellcheck disable=SC1090,SC1091
. "$(dirname "$0")/lib/no-live-model.sh"
H="$(cd "$(dirname "$0")/.." && pwd)/hooks/guards/end-turn.py"
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
mkdir -p "$T/bin" "$T/proc" "$T/home"
export HOME="$T/home" XDG_STATE_HOME="$T/state" CRSS_PROC_ROOT="$T/proc" END_TURN_CONFIG="$T/none" END_TURN_SESSION=me PATH="$T/bin:$PATH"
unset END_TURN_LINT END_TURN_ROWS END_TURN_STATE TMUX AH_SESSION
printf '#!/bin/sh\necho %s\n' "'[{\"name\":\"kid\",\"status\":\"busy\",\"by\":\"me\"},{\"name\":\"other\",\"status\":\"busy\",\"by\":\"them\"}]'" >"$T/bin/crss"; chmod +x "$T/bin/crss"
fail=0
user() { printf '{"type":"user","message":{"content":"go"}}\n'; }
tool() { printf '{"type":"assistant","message":{"content":[{"type":"tool_use","id":"%s","name":"%s","input":{"command":"%s"}}]}}\n' "$1" "$2" "$3"; }
run() { printf '{"session_id":"S1","transcript_path":"%s","stop_hook_active":%s,"last_assistant_message":"%s"}' "$T/t.jsonl" "${ACTIVE:-false}" "$1" | python3 "$H"; }
has() { case $out in *"$2"*) ;; *) echo "FAIL $1: want '$2' got '$out'"; fail=1 ;; esac; }
hasnt() { case $out in *"$2"*) echo "FAIL $1: unwanted '$2' in '$out'"; fail=1 ;; esac; }
quiet() { [ -z "$out" ] || { echo "FAIL $1: got '$out'"; fail=1; }; }
user >"$T/t.jsonl"
out=$(run "Done."); quiet no-sources
out=$(run "Should I merge?"); has question-alone-blocks "numbered reply options"; has default-ask-list "posting in the user's name"
out=$(END_TURN_ASK_LIST="100% of spend" run "Should I merge?"); has own-ask-list "ask list (100% of spend)"
out=$(run "Built it. Tell me which colour you want."); has choice-blocks "numbered reply options"
out=$(run "Which one?\n1. a (recommended)\n2. b"); quiet numbered-options
out=$(run "Why did it fail? The path was wrong. Fixed.\nTests pass.\nMerged.\nAll good."); quiet early-question
out=$(run 'Log:\n```\nok?\n```\nDone.'); quiet fenced-question
out=$(run 'The button says \"Continue?\"'); quiet quoted-question
out=$(ACTIVE=true run "Should I merge?"); quiet question-refire
out=$(run "Why did it fail?\nThe path was wrong; fixed."); quiet self-answered
out=$(run "All done.\nLet me know if you need anything else."); quiet courtesy
out=$(run "All done.\nAnything else?"); quiet courtesy-question
out=$(run "Let me know if you want me to merge it."); has offer-is-choice "numbered reply options"
out=$(run "1. Built it\n2. Tested it\nShould I merge?"); has numbered-work-then-question "numbered reply options"
out=$(run "1. merge\n2. wait\nWhich one?"); quiet options-then-which
out=$(run "Merge it?\n**1.** yes\n**2.** no"); quiet bold-options
out=$(END_TURN_LINT='echo "{\"decision\":\"block\",\"reason\":{\"a\":1}}"' run "Should I merge?"); has odd-reason "numbered reply options"
# the closing text comes from the transcript when stdin has none, before the footer check
{ user; tool a Write ''; printf '{"type":"assistant","message":{"content":[{"type":"text","text":"Done.\\ncleaned up: nothing"}]}}\n'; } >"$T/t.jsonl"
out=$(run ""); quiet footer-from-transcript
user >"$T/t.jsonl"
python3 -c 'import json,sys; print(json.dumps({"transcript_path": sys.argv[1], "last_assistant_message": "\n" * 300000 + "All good."}))' "$T/t.jsonl" >"$T/big.json"
out=$(END_TURN_ROWS='echo 4 big' timeout 5 python3 "$H" <"$T/big.json"); has blank-lines-fast "4 big"
out=$(END_TURN_ROWS='false' run x); quiet rows-fail
out=$(END_TURN_ROWS='echo nonsense; sleep 9' run x); quiet rows-timeout
out=$(END_TURN_LINT='echo not-json' END_TURN_ROWS='echo 7 ship it' run x); has bad-lint-skipped "keep going"
out=$(END_TURN_ROWS='echo 7 ship it' run x); quiet same-rows-once
out=$(END_TURN_ROWS='printf "7 new text\n"' run x); quiet same-ids-once
out=$(END_TURN_ROWS='printf "7 a\n8 b\n"' run x); has new-set "8 b"
out=$(END_TURN_ROWS='echo "$END_TURN_SESSION-9 x"' run x); has session-env "me-9"
out=$(ACTIVE=true END_TURN_ROWS='echo 99 x' run x); quiet refire
printf '{"END_TURN_ROWS":"echo 55 from-config"}' >"$T/cfg.json"
out=$(END_TURN_CONFIG="$T/cfg.json" run x); has config-file "from-config"
# a planted symlink at the rows state file is neither read nor appended through
printf 'ORIGINAL\n' >"$T/victim"; mkdir -p "$T/symstate"; ln -s "$T/victim" "$T/symstate/rows-S1"
out=$(END_TURN_STATE="$T/symstate" END_TURN_ROWS='echo 77 planted' run x); quiet symlink-rows-state
[ "$(cat "$T/victim")" = ORIGINAL ] && [ -L "$T/symstate/rows-S1" ] || { echo "FAIL symlink rows state followed"; fail=1; }
block='echo "{\"decision\":\"block\",\"reason\":\"LINTED u=$END_TURN_UNCHANGED\"}"'
out=$(END_TURN_LINT="$block" run "All good."); has lint-unchanged "LINTED u=1"; hasnt no-footer "paste-ready"; hasnt no-ask "numbered reply"
out=$(END_TURN_LINT="$block" run "Merge it?"); has asked-is-changed 'LINTED u=;'; has options "numbered reply options"
out=$(END_TURN_LINT="$block" run "Which?\n1. a\n2. b"); hasnt numbered-already "numbered reply options"
: >"$T/t.jsonl"; out=$(END_TURN_LINT="$block" run "All good."); has unknown-transcript 'LINTED u="'
{ user; tool a Write ''; } >"$T/t.jsonl"
out=$(END_TURN_LINT="$block" END_TURN_ROWS='echo 12 row' run "Done.")
has combined-footer "cleaned up:"; has combined-lint "LINTED"; has combined-rows "keep going"; has changed 'LINTED u=;'
has paste "paste-ready"; has own-child "kid <busy"; hasnt others-child "other <"
[ "$(printf '%s\n' "$out" | wc -l)" = 1 ] || { echo "FAIL not one block"; fail=1; }
out=$(run "Done.\ncleaned up: nothing"); quiet busy-child-alone
# REPL mode: inner calls are tool_use rows whose results are isVirtual user rows
{ user; tool o REPL ''; tool repl_1 Edit ''; printf '{"type":"user","isVirtual":true,"message":{"content":[{"type":"tool_result","tool_use_id":"repl_1","content":""}]}}\n'; } >"$T/t.jsonl"
out=$(run "Done."); has repl-inner-work "cleaned up:"
user >"$T/t.jsonl"
# a numbered list anywhere in the closing block is the reply options; work done plus a question is not
for m in '1. merge\n2. hold\nWhat do you prefer?' '1. merge\n2. hold\nOK?' '- 1. merge\n- 2. hold\nShould I merge?' '```\n1. merge\n2. hold\n```\nWhich one?' \
  '1. merge now,\n   after the checks\n2. hold until the review\n   lands\nShould I merge?' 'Reply 1 to merge or 2 to hold?'; do out=$(run "$m"); quiet "list: $m"; done
# verbs that open an option as often as a report do not make the list work done
for m in '1. Set the cap to 5%\n2. Set it to 10%\nWhich do you prefer?' '1. Split the PR\n2. Cut the scope\nWhich one?' '1. Put it back\n2. Set it aside\nWhich one?'; do out=$(run "$m"); quiet "verb options: $m"; done
out=$(run "1. Fixed the cap\n2. Tested it\nWhich branch do you want?"); has work-done-list "numbered reply options"
# needs nothing: when unsure, do not block
for m in 'Let me know whether that fixes it.' 'The 5% cap was your call and it is applied.' 'Merged and tested. Make sense?' 'I answered the question you left open: why did CI fail?' 'Docs: https://x.y/search?'; do
  out=$(run "$m"); quiet "needs-nothing: $m"; done
out=$(run "Let me know whether to merge it."); has whether-to "numbered reply options"
for m in 'Should I merge?\n- cleaned up: none' 'Should I merge?\n**kept running:** server'; do out=$(run "$m"); has "footer-options: $m" "numbered reply options"; done
# fences are stripped before the tail is cut
F='```'; long=$(printf 'x%.0s' {1..1600})
out=$(run "$F\n$long\n$F\nShould I merge?\n$F\nlog\n$F\nShould I merge?"); has long-fence "numbered reply options"
# a sign-in wait is not asked for options
out=$(run "Please sign in. Should I wait?"); quiet signin-wait
out=$(run "Waiting on operator.\nShould I wait?"); quiet opwait
# foreground changes are work for the lint, not for the footer
for c in 'gh pr merge 5 --merge' 'git -C /x push origin b' 'rm /x/y'; do
  { user; tool b Bash "$c"; } >"$T/t.jsonl"; out=$(END_TURN_LINT="$block" run "All good."); has "changed: $c" 'LINTED u="'; hasnt "footer: $c" "cleaned up:"; done
{ user; tool b Bash 'git merge-base a b'; } >"$T/t.jsonl"; out=$(END_TURN_LINT="$block" run "All good."); has read-only-git "LINTED u=1"
user >"$T/t.jsonl"
# own identity: a claude under another claude, or a -p one, does not take the session name's rows or children
proc() { mkdir -p "$T/proc/$1"; printf '%s (%s) S %s 0\n' "$1" "$3" "$2" >"$T/proc/$1/stat"; echo "$3" >"$T/proc/$1/comm"; printf "$4" >"$T/proc/$1/cmdline"; }
rows='echo "31 $END_TURN_SESSION row"'
own() { rm -rf "$T/state"; out=$(env -u END_TURN_SESSION AH_SESSION=ah_me CLAUDE_PID=900 END_TURN_ROWS="$rows" bash -c "$(declare -f run); T='$T' H='$H'; run \"\$1\"" _ "$1"); }
proc 900 1 claude 'claude\0'; own x; has own-pane "31 me row"; hasnt pane-short-retry "full final answer"
proc 900 800 claude 'claude\0'; proc 800 1 claude 'claude\0'; own x; quiet nested-claude
proc 900 1 claude 'claude\0-p\0'; own x; quiet headless-rows
own "Should I merge?"; quiet headless-options
# a -p run prints only its last message: a block there asks for the whole answer again
END_TURN_LINT="$block" own x; has headless-full-answer "full final answer again"
rm -rf "$T/proc/900" "$T/proc/800"
# codex exec prints only its last message, like claude -p: a shell copy named codex stands in for it
cp "$(command -v bash)" "$T/codex"
cx() { out=$(export T H CRSS_PROC_ROOT=/proc; "$T/codex" -c "$(declare -f run); run 'Should I merge?'; :" codex "$@"); }
cx; has codex-pane "numbered reply options"
cx exec; quiet codex-exec
# Codex Stop payload and rollout JSONL: same parts, Codex record shapes (envelope records, custom_tool_call/function_call and their outputs, task_complete last_agent_message)
cxmk() { python3 - "$@" <<'PY'
import json, sys
rows = []
def rec(t, p): rows.append({"timestamp": "t", "type": t, "payload": p})
rec("session_meta", {"cwd": "/tmp"})
rec("turn_context", {"turn_id": "t1", "cwd": "/tmp"})
rec("response_item", {"type": "message", "role": "user", "content": [{"type": "input_text", "text": "go"}]})
rec("response_item", {"type": "message", "role": "assistant", "content": [{"type": "output_text", "text": "working"}]})
rec("response_item", {"type": "custom_tool_call", "id": "ctc1", "call_id": "call1", "name": "Bash", "status": "completed", "input": {"command": "git status"}})
rec("response_item", {"type": "custom_tool_call_output", "id": "ctco1", "call_id": "call1", "output": [{"type": "input_text", "text": "clean"}]})
rec("response_item", {"type": "function_call", "id": "fc1", "call_id": "call2", "name": "wait", "status": "completed", "arguments": "{}"})
rec("response_item", {"type": "function_call_output", "id": "fco1", "call_id": "call2", "output": [{"type": "input_text", "text": "ok"}]})
rec("response_item", {"type": "message", "role": "assistant", "content": [{"type": "output_text", "text": "done"}]})
rec("event_msg", {"type": "task_complete", "turn_id": "t1", "last_agent_message": sys.argv[2]})
open(sys.argv[1], "w").write("\n".join(json.dumps(r) for r in rows) + "\n")
PY
}
cxrun() { out=$(printf '{"session_id":"S1","turn_id":"t1","transcript_path":"%s","cwd":"/tmp","hook_event_name":"Stop","stop_hook_active":%s,"last_assistant_message":null}' "$T/cx.jsonl" "${ACTIVE:-false}" | python3 "$H"); }
cxmk "$T/cx.jsonl" "All done."; cxrun; quiet codex-plain-pass
cxmk "$T/cx.jsonl" "Merge A or B?"; cxrun; has codex-choice "numbered reply options"; has codex-ask-list "posting in the user's name"
[ "$(printf '%s\n' "$out" | wc -l)" = 1 ] || { echo "FAIL codex one block"; fail=1; }
cxmk "$T/cx.jsonl" "Merge A or B?"; ACTIVE=true cxrun; quiet codex-stop-active
cxmk "$T/cx.jsonl" "All done."; ACTIVE=true cxrun; quiet codex-stop-active-plain
# a tool call whose input is not a dict (exec carries JavaScript) must not crash the parts that read it
python3 - "$T/cx.jsonl" "All done." <<'PY'
import json, sys
rows = [{"timestamp": "t", "type": "response_item", "payload": {"type": "message", "role": "user", "content": [{"type": "input_text", "text": "go"}]}},
        {"timestamp": "t", "type": "response_item", "payload": {"type": "custom_tool_call", "id": "ctc9", "call_id": "call9", "name": "exec", "status": "completed", "input": "await tools.exec_command({cmd: 'echo hi'})"}},
        {"timestamp": "t", "type": "response_item", "payload": {"type": "custom_tool_call_output", "id": "ctco9", "call_id": "call9", "output": [{"type": "input_text", "text": "hi"}]}},
        {"timestamp": "t", "type": "event_msg", "payload": {"type": "task_complete", "turn_id": "t1", "last_agent_message": sys.argv[2]}}]
open(sys.argv[1], "w").write("\n".join(json.dumps(r) for r in rows) + "\n")
PY
cxrun; quiet codex-exec-tool-call
cxmk "$T/cx.jsonl" "Merge A or B?"; cxrun; has codex-still-blocks "numbered reply options"
# out of time: what was already found is still emitted
mkdir -p "$T/proc/77"; mkfifo "$T/proc/77/stat"
out=$(END_TURN_LINT="$block" run "All good."); has alarm-keeps-lint "LINTED"
rm -rf "$T/proc/77"
[ $fail = 0 ] && echo "test-end-turn: PASS"; exit $fail
