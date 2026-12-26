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
"$C" spawn s1 "$T/work" >/dev/null 2>&1 || bad "spawn s1"

unset CRSS_SUGGEST; sug s1; check "off by default: exit 2, says how to turn it on" bash -c '[ "$1" = 2 ] && grep -qF "CRSS_SUGGEST=haiku" <<<"$2"' _ "$rc" "$out"
sug --check; check "--check: 2 when off" [ "$rc" = 2 ]
export CRSS_SUGGEST=maybe; sug --check; check "a bad setting is refused" [ "$rc" = 2 ]
export CRSS_SUGGEST=haiku; sug --check; check "--check: 0 when on, no call" [ "$rc/$(wc -c <"$T/asked")" = 0/0 ]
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

tmux -L "$SOCK" new-session -d -s ah_cdx -x 80 -y 20 "echo codex-says-done; sleep 600"
check "no transcript: the pane text is used" wait_for 10 'sug cdx; grep -q codex-says-done "$T/asked" && [ "$rc" = 0 ]'
[ "$F" = 0 ] && echo "ALL PASS"
exit "$F"
