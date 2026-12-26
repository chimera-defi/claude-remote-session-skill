#!/usr/bin/env bash
# Review regressions for scripts/crss.sh: malformed session-record pids and symlinked state.
set -uo pipefail
export CRSS_NO_BUS_MIRROR=1 # never post test sends to a real bus
# shellcheck disable=SC1090,SC1091
. "$(dirname "$0")/lib/no-live-model.sh"
ROOT=$(cd "$(dirname "$0")/.." && pwd); C=$ROOT/scripts/crss.sh
T=$(mktemp -d) || exit 1
LP=''
cleanup() { [ -z "$LP" ] || kill "$LP" 2>/dev/null || true; rm -rf "$T"; }
trap cleanup EXIT
export HOME=$T/home CRSS_STATE=$T/state CRSS_CONFIG=$T/none CRSS_TMUX=true CRSS_NO_SYSTEMD=1
mkdir -p "$HOME/.claude/sessions" "$HOME/.claude/projects/p" "$CRSS_STATE" "$T/work"
F=0
# shellcheck disable=SC1090,SC1091
. "$(dirname "$0")/lib/check.sh"

# A malformed pid in a session record must be skipped like any other bad record, not crash the scan.
SID=00000000-0000-4000-8000-000000000001
printf '{"timestamp":"%s","cwd":"/srv/demo","entrypoint":"cli","type":"assistant","message":{"stop_reason":"end_turn","content":[{"type":"text","text":"done"}]}}\n' "$(date -u -d '-3 hours' +%Y-%m-%dT%H:%M:%S.000Z)" >"$HOME/.claude/projects/p/$SID.jsonl"
sleep 60 & LP=$!
printf '{"pid":"²","sessionId":"bad","status":"idle"}\n' >"$HOME/.claude/sessions/aa.json"
printf '{"pid":%s,"sessionId":"%s","status":"idle"}\n' "$LP" "$SID" >"$HOME/.claude/sessions/zz.json"
out=$("$C" ls --all --tmp --json 2>/dev/null)
got=$(jq -r --arg sid "$SID" '.[] | select(.sid == $sid) | "\(.status) \(.pid)"' <<<"$out")
check "ls --all: a non-ASCII digit pid in one session record does not hide a live session" [ "$got" = "live $LP" ]
kill "$LP" 2>/dev/null || true; LP=''

# A session record with pid 0 must not count as live (os.kill(0,0) probes the process group).
SID2=00000000-0000-4000-8000-000000000002
printf 'DIR=%q\nSID=%s\nARGS=()\nENVS=()\n' "$T/work" "$SID2" >"$CRSS_STATE/s0.env"
printf '{"pid":0,"sessionId":"%s","status":"idle"}\n' "$SID2" >"$HOME/.claude/sessions/zero.json"
cat >"$T/tm" <<'SH'
#!/bin/sh
case "$1" in
  has-session) exit 1 ;;
  new-session) printf '%s\n' "$*" >>"$FAKE_TM_LOG"; exit 0 ;;
  *) exit 0 ;;
esac
SH
chmod +x "$T/tm"; : >"$T/tm.log"
out=$(CRSS_TMUX="$T/tm" FAKE_TM_LOG="$T/tm.log" "$C" up s0 2>&1); rc=$?
check "up: a session record with pid 0 is not treated as a live claude" bash -c '[ "$1" = 0 ] && [ -s "$2" ] && [[ $3 != *"not started"* ]]' _ "$rc" "$T/tm.log" "$out"
rm -f "$CRSS_STATE/s0.env" "$HOME/.claude/sessions/zero.json"

# A broken env file is skipped without starting a tmux session.
printf 'ARGS=(\n' >"$CRSS_STATE/sbad.env"; : >"$T/tm.log"
out=$(CRSS_TMUX="$T/tm" FAKE_TM_LOG="$T/tm.log" timeout 10 "$C" up sbad 2>&1); rc=$?
check "up: a broken env file is skipped without starting a session" bash -c '[ "$1" = 0 ] && [[ $2 == *"sbad: bad env file, skipped"* ]] && [ ! -s "$3" ]' _ "$rc" "$out" "$T/tm.log"
rm -f "$CRSS_STATE/sbad.env"

# A digit-string pid too large for os.kill must be skipped, not crash the scan: a malformed record
# sorted before a live one must not hide it (a hidden live claude means up starts a twin).
printf 'DIR=%q\nSID=%s\nARGS=()\nENVS=()\n' "$T/work" "$SID2" >"$CRSS_STATE/s0.env"
sleep 60 & LP=$!
printf '{"pid":99999999999999999999,"sessionId":"%s","status":"idle"}\n' "$SID2" >"$HOME/.claude/sessions/aa-big.json"
printf '{"pid":%s,"sessionId":"%s","status":"idle"}\n' "$LP" "$SID2" >"$HOME/.claude/sessions/zz-live.json"
: >"$T/tm.log"
out=$(CRSS_TMUX="$T/tm" FAKE_TM_LOG="$T/tm.log" "$C" up s0 2>&1); rc=$?
check "up: a huge digit-string pid in one record does not hide the live claude in a later one" bash -c '[ ! -s "$1" ] && [[ $2 == *"not started"* ]]' _ "$T/tm.log" "$out"
kill "$LP" 2>/dev/null || true; LP=''
rm -f "$CRSS_STATE/s0.env" "$HOME/.claude/sessions/aa-big.json" "$HOME/.claude/sessions/zz-live.json"

# A symlinked state file is not a session; ls NAME must refuse it like any unknown name.
printf 'DIR=%q\nSID=%s\nARGS=()\nENVS=()\n' "$T/work" "$SID2" >"$T/outside.env"
ln -s "$T/outside.env" "$CRSS_STATE/sym.env"
out=$("$C" ls sym 2>&1); rc=$?
check "ls NAME: a symlinked state file is refused as no such session" bash -c '[ "$1" = 2 ] && [[ $2 == *"no such session: sym"* ]]' _ "$rc" "$out"
rm -f "$CRSS_STATE/sym.env"

# A non-string field in one transcript must not abort ls --all: jq stops at the first bad line and, under
# set -e, the whole listing (every other transcript too) disappears.
SID3=00000000-0000-4000-8000-000000000003
printf '%s\n' '{"timestamp":123,"cwd":["x"],"entrypoint":7,"type":"user","message":"plain string"}' '{"type":"assistant","message":"plain string"}' >"$HOME/.claude/projects/p/$SID3.jsonl"
out=$("$C" ls --all --tmp --json 2>&1); rc=$?
check "ls --all: a malformed transcript field does not abort the listing" bash -c '[ "$1" = 0 ] && jq -e --arg a "$2" --arg b "$3" "([.[] | select(.sid == \$a)] | length) == 1 and ([.[] | select(.sid == \$b)] | length) == 1" <<<"$4" >/dev/null' _ "$rc" "$SID" "$SID3" "$out"

# A malformed transcript line must not disable the pre-send compact: idle_ctx reads the same file as
# others(), and one bad field used to make jq fail, silently sending into a big stale context uncompacted.
SID4=00000000-0000-4000-8000-000000000004
sleep 60 & LP=$!
printf 'DIR=%q\nSID=%s\nARGS=()\nENVS=()\n' "$T/work" "$SID4" >"$CRSS_STATE/s4.env"
printf '{"pid":%s,"sessionId":"%s","status":"idle"}\n' "$LP" "$SID4" >"$HOME/.claude/sessions/$LP.json"
cat >"$T/tm2" <<'SH'
#!/bin/sh
case "$1" in
  has-session) exit 0 ;;
  display-message) printf '%s\n' "$FAKE_PID"; exit 0 ;;
  capture-pane) printf '❯\n────\n'; exit 0 ;;
  load-buffer) printf 'LOAD[%s]\n' "$(cat "$4")" >>"$FAKE_TM_LOG" ;;
  send-keys) printf '{"pid":%s,"sessionId":"%s","status":"busy"}\n' "$FAKE_PID" "$FAKE_SID" >"$HOME/.claude/sessions/$FAKE_PID.json" ;;
esac
exit 0
SH
chmod +x "$T/tm2"; : >"$T/tm2.log"
printf '{"type":"assistant","timestamp":"%s","message":{"stop_reason":"end_turn","usage":{"input_tokens":5,"cache_read_input_tokens":200000,"cache_creation_input_tokens":0}}}\n%s\n' "$(date -u -d '-3 hours' +%Y-%m-%dT%H:%M:%S.000Z)" '{"type":"assistant","message":"plain string"}' >"$HOME/.claude/projects/p/$SID4.jsonl"
CRSS_TMUX="$T/tm2" FAKE_TM_LOG="$T/tm2.log" FAKE_PID="$LP" FAKE_SID="$SID4" CRSS_PRECOMPACT_TOKENS=0 CRSS_PRECOMPACT_WAIT=1 "$C" send s4 hi >/dev/null 2>&1 || true
check "send: a malformed transcript line does not skip the pre-send compact" grep -qx 'LOAD\[/compact\]' "$T/tm2.log"
rm -f "$CRSS_STATE/s4.env" "$HOME/.claude/sessions/$LP.json"
kill "$LP" 2>/dev/null || true; LP=''
# A half-written trailing line must not merge with the previous complete line under tac and hide
# the last real message (or the whole transcript) from ls --all.
SID5=00000000-0000-4000-8000-000000000005
printf '{"timestamp":"%s","cwd":"/srv/demo","entrypoint":"cli","type":"assistant","message":{"stop_reason":"end_turn","content":[]}}\n{"type":"user","message":{"content":"writ' "$(date -u -d '-3 hours' +%Y-%m-%dT%H:%M:%S.000Z)" >"$HOME/.claude/projects/p/$SID5.jsonl"
out=$("$C" ls --all --tmp --json 2>/dev/null)
got=$(jq -r --arg sid "$SID5" '.[] | select(.sid == $sid) | "\(.status) \(.dir)"' <<<"$out")
check "ls --all: a half-written trailing transcript line does not hide the last complete message" [ "$got" = "ended /srv/demo" ]
exit $F
