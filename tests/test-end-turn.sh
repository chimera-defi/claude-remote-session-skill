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
out=$(run "Should I merge?"); has question-alone-blocks "numbered reply options"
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
[ $fail = 0 ] && echo "test-end-turn: PASS"; exit $fail
