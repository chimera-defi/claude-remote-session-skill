#!/usr/bin/env bash
# crss guard branches: send option values and a dialog refusal, reap busy refusal and --force.
set -u
export CRSS_NO_BUS_MIRROR=1 # never post test sends to a real bus
# shellcheck disable=SC1090,SC1091
. "$(dirname "$0")/lib/no-live-model.sh"
ROOT=$(cd "$(dirname "$0")/.." && pwd); C=$ROOT/scripts/crss.sh
T=$(mktemp -d); trap 'kill "$PANE" 2>/dev/null; rm -rf "$T"' EXIT
fail=0
mkdir -p "$T/home/.claude/sessions" "$T/state"
cat >"$T/tm" <<'SH'
#!/bin/sh
case "$1" in
  has-session) exit 0 ;;
  display-message) printf '%s\n' "$FAKE_PANE_PID" ;;
  kill-session | load-buffer | send-keys) echo "$1" >>"$FAKE_TM_LOG" ;;
  paste-buffer) [ -z "${FAKE_TM_FAIL_PASTE:-}" ] || exit 1; echo "$1" >>"$FAKE_TM_LOG" ;;
  capture-pane)
    if [ -n "${FAKE_TM_DRAFT:-}" ]; then printf '\342\235\257 draft text\n\342\224\200\342\224\200\342\224\200\342\224\200\n'
    else printf '\342\235\257 \n\342\224\200\342\224\200\342\224\200\342\224\200\n'; fi ;;
  *) exit 0 ;;
esac
SH
chmod +x "$T/tm"
export HOME=$T/home CRSS_STATE=$T/state CRSS_TMUX=$T/tm CRSS_CONFIG=$T/none CRSS_NO_SYSTEMD=1 FAKE_TM_LOG=$T/tm.log
sleep 60 & PANE=$!
export FAKE_PANE_PID=$PANE
SID=00000000-0000-4000-8000-000000000001
rec() { printf '{"pid":%s,"sessionId":"%s","status":"%s"}\n' "$PANE" "$SID" "$1" >"$HOME/.claude/sessions/$PANE.json"; }
make_env() { printf 'DIR=%q\nSID=%s\nARGS=()\nENVS=()\n' "$T" "$SID" >"$CRSS_STATE/s.env"; }
ok() { [ "$1" = "$2" ] || { echo "FAIL $3: got '$1', want '$2'"; fail=1; }; }
has() { grep -qF -- "$2" <<<"$1" || { echo "FAIL $3: missing '$2' in '$1'"; fail=1; }; }

make_env; rec waiting; : >"$FAKE_TM_LOG"
out=$("$C" send s hi 2>&1); rc=$?
ok "$rc" 2 "send to a dialog exits 2"
has "$out" "waiting on a dialog" "send to a dialog explains why"
grep -qE 'paste-buffer|load-buffer|send-keys' "$FAKE_TM_LOG" && { echo "FAIL send to a dialog touched the pane"; fail=1; }

make_env; rm -f "$HOME/.claude/sessions/$PANE.json"; : >"$FAKE_TM_LOG"
out=$("$C" send s hi 2>&1); rc=$?
ok "$rc" 2 "send with no live claude exits 2"
has "$out" "has no live claude yet" "send with no live claude explains why"
grep -qE 'paste-buffer|load-buffer|send-keys' "$FAKE_TM_LOG" && { echo "FAIL send with no live claude touched the pane"; fail=1; }

make_env; rec waiting; : >"$FAKE_TM_LOG"
out=$(timeout 5 "$C" wait s --timeout 30 2>&1); rc=$?
ok "$rc" 2 "wait on a dialog settles with exit 2"
ok "$out" "s waiting" "wait on a dialog reports waiting"

make_env; rec waiting; : >"$FAKE_TM_LOG"
out=$(timeout 5 "$C" restart s 2>&1); rc=$?
ok "$rc" 0 "restart skips a dialog session"
ok "$out" "s: skipped, waiting on a dialog" "restart says why it skipped a dialog"
grep -qE 'paste-buffer|load-buffer|send-keys|kill-session' "$FAKE_TM_LOG" && { echo "FAIL restart on a dialog touched the pane"; fail=1; }

make_env; rec busy; : >"$FAKE_TM_LOG"
out=$(FAKE_TM_FAIL_PASTE=1 "$C" send s hi 2>&1); rc=$?
ok "$rc" 2 "send paste failure exits 2"
has "$out" "could not paste" "send paste failure is refused"
case $out in *queued*) echo "FAIL send paste failure reported queued: '$out'"; fail=1 ;; esac
make_env; rec idle; mkdir -p "$HOME/.claude/projects/p"
printf '{"type":"assistant","message":{"stop_reason":"end_turn","usage":{"input_tokens":5,"cache_read_input_tokens":200000,"cache_creation_input_tokens":0}}}\n' >"$HOME/.claude/projects/p/$SID.jsonl"
touch -d '-2 hours' "$HOME/.claude/projects/p/$SID.jsonl"; : >"$FAKE_TM_LOG"
out=$(FAKE_TM_FAIL_PASTE=1 CRSS_PRECOMPACT_WAIT=5 "$C" send s hi 2>&1); rc=$?
ok "$rc" 2 "precompact paste failure exits 2"
has "$out" "could not paste /compact" "precompact paste failure is refused, not reported as unfinished"
case $out in *"did not finish"*) echo "FAIL precompact paste failure waited: '$out'"; fail=1 ;; esac
make_env; rec idle; mkdir -p "$HOME/.claude/projects/p"
printf '{"type":"assistant","message":{"stop_reason":"end_turn","usage":{"input_tokens":5,"cache_read_input_tokens":200000,"cache_creation_input_tokens":0}}}\n' >"$HOME/.claude/projects/p/$SID.jsonl"
touch -d '-2 hours' "$HOME/.claude/projects/p/$SID.jsonl"; : >"$FAKE_TM_LOG"
out=$(FAKE_TM_DRAFT=1 CRSS_PRECOMPACT_WAIT=2 "$C" send s hi 2>&1); rc=$?
ok "$rc" 2 "precompact draft refusal exits 2"
has "$out" "input box is not empty" "precompact refuses a typed draft before pasting"
grep -qE 'paste-buffer|load-buffer|send-keys' "$FAKE_TM_LOG" && { echo "FAIL precompact touched a draft"; fail=1; }
rm -rf "$HOME/.claude/projects/p"
make_env; rec busy; : >"$FAKE_TM_LOG"; echo brief >"$CRSS_STATE/s.brief"
out=$("$C" reap s 2>&1); rc=$?
ok "$rc" 1 "reap busy exits 1"
has "$out" "s is busy (use --force)" "reap busy explains why"
[ -e "$CRSS_STATE/s.env" ] || { echo "FAIL reap busy removed the env file"; fail=1; }
grep -q '^kill-session$' "$FAKE_TM_LOG" && { echo "FAIL reap busy killed the session"; fail=1; }
out=$("$C" reap s --force 2>&1); rc=$?
ok "$rc" 0 "reap busy --force exits 0"
has "$out" "s: reaped" "reap --force reports the reap"
[ ! -e "$CRSS_STATE/s.env" ] || { echo "FAIL reap --force kept the env file"; fail=1; }
[ ! -e "$CRSS_STATE/s.brief" ] || { echo "FAIL reap --force kept the brief file"; fail=1; }
grep -q '^kill-session$' "$FAKE_TM_LOG" || { echo "FAIL reap --force did not kill the session"; fail=1; }

[ "$fail" = 0 ] && { echo "test-coverage-gaps: PASS"; exit 0; }
echo "test-coverage-gaps: FAIL"; exit 1
