#!/usr/bin/env bash
# Input validation for crss and its compat names: no tmux server; a stub CRSS_TMUX.
set -uo pipefail
# shellcheck disable=SC1090,SC1091
. "$(dirname "$0")/lib/no-live-model.sh"
ROOT=$(cd "$(dirname "$0")/.." && pwd); C=$ROOT/scripts/crss.sh
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
mkdir -p "$T/state" "$T/home" "$T/bin"
export HOME=$T/home CRSS_STATE=$T/state CRSS_CONFIG=$T/none CRSS_TMUX=true
F=0
check() { if "${@:2}"; then echo "PASS: $1"; else echo "FAIL: $1"; F=1; fi; }

printf 'DIR=/tmp\nSID=x\nARGS=()\n' >"$T/state/n.env"
printf 'touch "$HOME/pwned"\n' >"$T/victim.env"
: >"$T/empty"

out=$(timeout 10 "$C" peek ../victim 2>&1); check "peek: a path name is refused and not sourced" bash -c '[ "$1" = 2 ] && [ ! -e "$2/pwned" ] && [[ $3 == *"no such session"* ]]' _ "$?" "$T/home" "$out"
out=$(timeout 10 "$C" reap ../victim 2>&1); check "reap: a path name is refused and its file kept" bash -c '[ "$1" = 1 ] && [ -f "$2/victim.env" ] && [ ! -e "$3/pwned" ]' _ "$?" "$T" "$T/home"
for sub in ls wait send restart up compact-idle; do
  out=$(timeout 10 "$C" "$sub" ../victim 2>&1); rc=$?
  case $sub in ls | wait | send) want=2 ;; *) want=1 ;; esac
  check "$sub: a path name is refused without sourcing" bash -c '[ "$1" = "$2" ] && [ ! -e "$3/pwned" ]' _ "$rc" "$want" "$T/home"
done

out=$("$C" send n --file 2>&1); check "send: --file without a value is a refusal" [ "$?/$out" = "2/crss: send: --file needs a value" ]
out=$("$C" send n --expect-identity 2>&1); check "send: --expect-identity without a value is a refusal" [ "$?/$out" = "2/crss: send: --expect-identity needs a value" ]
out=$("$C" send n --file "$T" 2>&1); check "send: a directory as --file is a refusal" [ "$?/$out" = "2/crss: cannot read $T" ]
out=$("$C" send n 2>&1); check "send: no text is a usage refusal" [ "$?/$out" = "2/crss: usage: crss send NAME (TEXT... | --file F)" ]
out=$("$C" send n --file "$T/empty" 2>&1); check "send: an empty file is refused, not pasted as Enter" [ "$?/$out" = "2/crss: empty message; nothing sent" ]
out=$("$C" send n "" 2>&1); check "send: an empty string is refused" [ "$?/$out" = "2/crss: empty message; nothing sent" ]
out=$("$C" spawn n "$T" --brief "$T" 2>&1); check "spawn: a directory as --brief is refused" [ "$?/$out" = "1/crss: cannot read $T" ]

ln -s "$ROOT/scripts/crss-compat.sh" "$T/bin/new-session"
out=$(CRSS_BIN="$C" "$T/bin/new-session" work --alias 2>&1); check "new-session: a flag without its value is refused" [ "$?/$out" = "2/new-session: --alias needs a value" ]
out=$(CRSS_BIN="$C" "$T/bin/new-session" work --alias Foo --dry-run 2>&1); check "new-session: --alias with a value is still accepted" bash -c '[[ $1 == SESSION=ah_foo-* ]]' _ "$out"

mkdir -p "$T/home2/.claude/sessions"
printf '#!/bin/sh\ncase "$1" in has-session) exit 0 ;; display-message) printf "%%s\\n" "$FAKE_PANE_PID" ;; *) exit 0 ;; esac\n' >"$T/tm"
chmod +x "$T/tm"
sleep 30 & PANE=$!
printf 'DIR=%q\nSID=00000000-0000-4000-8000-000000000001\nARGS=()\nENVS=()\n' "$T" >"$T/state/s.env"
printf '{"pid":%s,"sessionId":"x;touch %s/home2/pwned","status":"idle"}\n' "$PANE" "$T" >"$T/home2/.claude/sessions/$PANE.json"
HOME=$T/home2 CRSS_TMUX=$T/tm FAKE_PANE_PID=$PANE "$C" ls >/dev/null 2>&1
HOME=$T/home2 CRSS_TMUX=$T/tm FAKE_PANE_PID=$PANE "$C" ls >/dev/null 2>&1
check "sync_sid: a malformed session id is not written to the sourced env file" bash -c '[ ! -e "$1/pwned" ] && grep -qx "SID=00000000-0000-4000-8000-000000000001" "$2/state/s.env"' _ "$T/home2" "$T"

# A tab in a session record field must not shift ls --json columns; a tmux session name with shell syntax is skipped.
printf '{"pid":%s,"sessionId":"00000000-0000-4000-8000-000000000001","status":"idle","version":"v1\\tFAKE\\tX"}\n' "$PANE" >"$T/home2/.claude/sessions/$PANE.json"
out=$(HOME=$T/home2 CRSS_TMUX=$T/tm FAKE_PANE_PID=$PANE "$C" ls --json)
got=$(jq -c '[.[] | select(.name == "s")]' <<<"$out")
want='[{"name":"s","status":"idle","version":"v1 FAKE X","sid":"00000000-0000-4000-8000-000000000001","dir":"'"$T"'","by":"","title":""}]'
check "ls --json: a tab in a record field stays in its column" [ "$got" = "$want" ]
printf '#!/bin/sh\ncase "$1" in list-sessions) printf "%%s\\n" "ah_bad;touch%stouch";; has-session) exit 0 ;; display-message) printf "%%s\\n" "$FAKE_PANE_PID" ;; *) exit 0 ;; esac\n' "$T/pwn" >"$T/tm2"
chmod +x "$T/tm2"
out=$(HOME=$T/home2 CRSS_TMUX=$T/tm2 FAKE_PANE_PID=$PANE "$C" ls --json)
check "ls --json: a tmux session name with shell syntax is not listed" grep -qv 'bad;touch' <<<"$out"
kill "$PANE" 2>/dev/null || true
exit $F
