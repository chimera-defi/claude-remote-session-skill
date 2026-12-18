#!/usr/bin/env bash
# Review regressions for scripts/crss.sh: malformed session-record pids and symlinked state.
set -uo pipefail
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
check() { if "${@:2}"; then echo "PASS: $1"; else echo "FAIL: $1"; F=1; fi; }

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
exit $F
