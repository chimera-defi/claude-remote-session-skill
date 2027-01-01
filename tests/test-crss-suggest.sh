#!/usr/bin/env bash
# crss suggest: off by default; the last answer of a finished turn, else the pane, goes to suggest-next; nothing is sent.
set -u
ROOT=$(cd "$(dirname "$0")/.." && pwd)
# shellcheck source=tests/lib/crss-test-setup.sh
. "$ROOT/tests/lib/crss-test-setup.sh"
export CRSS_CONFIG=$T/cfg/crss.env
has() { grep -qF -- "$1" <<<"$out"; }
mkdir -p "$T/fake"; printf '#!/bin/sh\ncat >%s\nprintf '"'"'{"result":"Push it\\\\nShow the diff\\\\nRun it again","usage":{}}'"'"'\n' "$T/asked" >"$T/fake/claude"; chmod +x "$T/fake/claude"
sug() { : >"$T/asked"; out=$(PATH=$T/fake:$PATH "$C" suggest "$@" 2>&1); rc=$?; }
check "spawn s1" "$C" spawn s1 "$T/work"

unset CRSS_SUGGEST; sug s1; check "off by default: exit 2, says how to turn it on" bash -c '[ "$1" = 2 ] && grep -qF "CRSS_SUGGEST=haiku" <<<"$2"' _ "$rc" "$out"
sug --check; check "--check: 2 when off" [ "$rc" = 2 ]
export CRSS_SUGGEST=maybe; sug --check; check "a bad setting is refused" [ "$rc" = 2 ]
export CRSS_SUGGEST=haiku; sug --check; check "--check: 0 when on, no call" [ "$rc/$(wc -c <"$T/asked")" = 0/0 ]
mkdir -p "$T/nohelper"; cp "$C" "$ROOT/scripts/crss-records.py" "$T/nohelper/"
out=$(PATH=$T/fake:$PATH "$T/nohelper/crss.sh" suggest --check 2>&1); rc=$?
check "--check: 0 when on even without suggest-next beside crss" [ "$rc/$out" = 0/ ]
sug nosuch; check "unknown session: 2" [ "$rc" = 2 ]
sug s1 4; check "at most three" [ "$rc" = 2 ]

mkdir -p "$HOME/.claude/projects/p"; f=$HOME/.claude/projects/p/$(. "$CRSS_STATE/s1.env"; echo "$SID").jsonl
say() { printf '{"type":"assistant","message":{"id":"%s","stop_reason":%s,"content":[{"type":"%s","%s":"%s"}]}}\n' "$@" >>"$f"; }
echo '{"type":"user","message":{"content":"go"}}' >"$f"
say m1 '"tool_use"' text text OLDER; say m2 '"end_turn"' thinking thinking SECRETTHOUGHT; say m2 '"end_turn"' text text "Tests pass, not pushed."
sug s1; check "prints three replies" [ "$out" = $'Push it\nShow the diff\nRun it again' ]
check "reads the last answer only, no thinking" bash -c 'grep -q "Tests pass, not pushed" "$1" && ! grep -qE "OLDER|SECRETTHOUGHT" "$1"' _ "$T/asked"
sug s1 1; check "N limits the list" [ "$out" = "Push it" ]
echo '{"type":"user","message":{"content":"more"}}' >>"$f"
sug s1; check "mid-turn: exit 1, no call" [ "$rc/$(wc -c <"$T/asked")" = 1/0 ]

say m3 '"end_turn"' text text "Answer without an env file."; mv "$CRSS_STATE/s1.env" "$T/s1.env"
check "a Claude session without an env file: its last answer" wait_for 10 'sug s1; grep -qx "Answer without an env file." "$T/asked"'
mv "$T/s1.env" "$CRSS_STATE/s1.env"

tmux -L "$SOCK" new-session -d -s ah_cdx -x 80 -y 20 "echo codex-says-done; sleep 600"
check "no transcript: the pane text is used" wait_for 10 'sug cdx; grep -q codex-says-done "$T/asked" && [ "$rc" = 0 ]'
# --push, the Stop hook: only for a session with a recent prompt from the app
printf '#!/bin/sh\nfor a; do printf "%%s|" "$a"; done >>%s\n' "$T/pushed" >"$T/fake/push"; chmod +x "$T/fake/push"
export CRSS_SUGGEST_PUSH="$T/fake/push --x" CRSS_SUGGEST_WAIT=0
pane=$(tmux -L "$SOCK" display-message -p -t =ah_s1: '#{pane_id}'); sid=${f##*/}; sid=${sid%.jsonl}
prompt() { printf '{"type":"user","promptSource":"%s","origin":{"kind":"human"},"timestamp":"%s",%s"message":{"content":"go"}}\n' "$1" "$2" "${3:-}" >>"$f"; }
app='"queueSkipSlashCommands":true,'; now=$(date -u +%FT%T.000Z)
push() { : >"$T/pushed"; out=$(printf '{"session_id":"%s","transcript_path":"%s"}' "${1:-$sid}" "$f" | TMUX_PANE=$pane PATH=$T/fake:$PATH "$C" suggest --push 2>&1); rc=$?; got=$(<"$T/pushed"); }
want='--x|s1|Push it|Show the diff|Run it again|'
prompt typed "$now"; say p1 '"end_turn"' text text "Done, not pushed."
push; check "--push: a session nobody opened: nothing" [ "$rc/$out/$got" = 0// ]
prompt queued "$now" "$app"; say p2 '"end_turn"' text text "Done, not pushed."
push; check "--push: his prompt from the app: three choices, no output" [ "$rc/$out/$got" = "0//$want" ]
push; check "--push: the same turn stopping twice: one send" [ "$rc/$got" = 0/ ]
prompt queued "$now" "$app"; say p2b '"end_turn"' text text "Done, not pushed."
push; check "--push: his next prompt: no gap" [ "$got" = "$want" ]
say p2c '"end_turn"' text text "Done, not pushed."
push other-id; check "--push: a one-shot claude inside the session: nothing" [ "$rc/$got" = 0/ ]
CRSS_SUGGEST=0 push; check "--push: suggestions off: nothing" [ "$rc/$got" = 0/ ]
CRSS_SUGGEST_PUSH='' push; check "--push: no command set: nothing" [ "$rc/$got" = 0/ ]
prompt typed "$now"; say p3 '"end_turn"' text text "Done, not pushed."
push; check "--push: open, another prompt since: replies for this turn too" [ "$got" = "$want" ]
say p3b '"end_turn"' text text 'Which one?\n1. Push it\n2. Wait\n\ncleaned up: none'
push; check "--push: an answer with its own numbered replies still counts" [ "$got" = "$want" ]
cp "$T/fake/claude" "$T/claude.sav"; sed -i "2i echo newer >'$CRSS_STATE/s1.suggested'" "$T/fake/claude"; say p3c '"end_turn"' text text "Done, not pushed."
push; check "--push: a later turn ended meanwhile: nothing" [ "$rc/$got" = 0/ ]
 printf '#!/bin/sh\nprintf '"'"'{"result":"NONE","usage":{}}'"'"'\n' >"$T/fake/claude"; say p4 '"end_turn"' text text "All done."
push; check "--push: nothing to answer: the command runs with no replies" [ "$rc/$got" = "0/--x|s1|" ]
mv "$T/claude.sav" "$T/fake/claude"
prompt queued "$now" "$app"; push; check "--push: a new turn began: nothing" [ "$rc/$got" = 0/ ]
prompt queued 2020-01-01T00:00:00.000Z "$app"; say p5 '"end_turn"' text text "Done, not pushed."
push; check "--push: his prompt is old: nothing" [ "$got" = "" ]
"$C" pin s1 >/dev/null; push; check "--push: pinned but not open: nothing" [ "$got" = "" ]
prompt queued "$now" "$app"
printf '#!/bin/sh\necho ran >>%s; echo noise; exit 1\n' "$T/pushed" >"$T/fake/push"; say p6 '"end_turn"' text text "Done, not pushed."
push; check "--push: a failing command: run, exits 0, prints nothing" [ "$rc/$out/$got" = 0//ran ]
rm -f "$CRSS_STATE/s1.suggested"; printf 'ORIGINAL\n' >"$T/victim"; ln -s "$T/victim" "$CRSS_STATE/s1.suggested"
say p7 '"end_turn"' text text "Done, not pushed."
push; check "--push: a symlinked state file is not written through" bash -c '[ "$(cat "$1")" = ORIGINAL ] && [ -L "$2" ] && [ -z "$3" ]' _ "$T/victim" "$CRSS_STATE/s1.suggested" "$got"
rm -f "$CRSS_STATE/s1.suggested"
printf '#!/bin/sh\necho ran >%s\n' "$T/session-cmd" >"$T/fake/s1"; chmod +x "$T/fake/s1"
prompt queued "$now" "$app"; say p8 '"end_turn"' text text "Done, not pushed."
CRSS_SUGGEST_PUSH='   ' push; check "--push: a whitespace-only command runs nothing" bash -c '[ "$1/$2/$3" = 0// ] && [ ! -e "$4" ]' _ "$rc" "$out" "$got" "$T/session-cmd"
[ "$F" = 0 ] && echo "ALL PASS"
exit "$F"
