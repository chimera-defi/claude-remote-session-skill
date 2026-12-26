#!/usr/bin/env bash
# crss spawn pacing: minimum CRSS_SPAWN_GAP seconds between local spawns.
set -uo pipefail
# shellcheck disable=SC1090,SC1091
. "$(dirname "$0")/lib/no-live-model.sh"
ROOT=$(cd "$(dirname "$0")/.." && pwd); C=$ROOT/scripts/crss.sh
T=$(mktemp -d) || exit 1
trap 'rm -rf "$T"' EXIT
mkdir -p "$T/home" "$T/state" "$T/work"
export HOME=$T/home CRSS_STATE=$T/state CRSS_CONFIG=$T/none CRSS_TMUX=true CRSS_NO_SYSTEMD=1 CRSS_CGROUP=/dev/null
unset CRSS_SPAWN_GAP CRSS_BY CLAUDE_CODE_SESSION_ID
F=0
# shellcheck disable=SC1090,SC1091
. "$(dirname "$0")/lib/check.sh"
ns() { date +%s%N; }
spawn_timed() { # NAME [ENV...]: duration in ns of one spawn
  local name=$1 s e; shift
  s=$(ns)
  env "$@" "$C" spawn "$name" "$T/work" >/dev/null || return 1
  e=$(ns)
  echo $((e - s))
}

# The default is small but real: back-to-back spawns are spaced.
spawn_timed p1 >/dev/null || exit 1
d=$(spawn_timed p2) || exit 1
check "spawn: default gap delays the next spawn" [ "$d" -ge 1000000000 ]
check "spawn: default gap is small" [ "$d" -le 4000000000 ]

# Configurable: 1 s gaps, each recorded after the wait so a third spawn waits too.
env CRSS_SPAWN_GAP=0 "$C" spawn p3 "$T/work" >/dev/null || exit 1
d=$(spawn_timed p4 CRSS_SPAWN_GAP=1) || exit 1
check "spawn: CRSS_SPAWN_GAP=1 delays the next spawn" [ "$d" -ge 800000000 ]
d=$(spawn_timed p5 CRSS_SPAWN_GAP=1) || exit 1
check "spawn: the gap is measured from the previous spawn start" [ "$d" -ge 800000000 ]

# 0 turns pacing off.
timeout 2 env CRSS_SPAWN_GAP=0 "$C" spawn p6 "$T/work" >/dev/null 2>&1
check "spawn: CRSS_SPAWN_GAP=0 does not wait" [ $? = 0 ]

# A stamp from the future (the clock moved) or an unreadable number must not hold a spawn.
i=0
for stamp in $(($(ns) + 3600000000000)) 9999999999999999999 0000000000000000008; do
  i=$((i + 1)) # not the stamp's last digits: the clock can end in the same ones
  printf '%s\n' "$stamp" >"$CRSS_STATE/.spawn-last"
  timeout 10 env CRSS_SPAWN_GAP=1 "$C" spawn "f$i" "$T/work" >/dev/null 2>&1
  check "spawn: stamp $stamp does not hold the spawn" [ $? = 0 ]
done

# An invalid value is refused before any state is written.
out=$(CRSS_SPAWN_GAP=fast "$C" spawn bad "$T/work" 2>&1); rc=$?
check "spawn: a bad CRSS_SPAWN_GAP is refused" bash -c '[ "$1" = 2 ] && [[ $2 == *"bad CRSS_SPAWN_GAP: fast"* ]] && [ ! -e "$3/bad.env" ]' _ "$rc" "$out" "$CRSS_STATE"

# A missing folder is refused before pacing and writes no state.
out=$(CRSS_SPAWN_GAP=5 timeout 2 "$C" spawn nodir "$T/missing" 2>&1); rc=$?
check "spawn: a missing dir is refused before the gap" bash -c '[ "$1" = 1 ] && [[ $2 == *"no such dir"* ]] && [ ! -e "$3/nodir.env" ]' _ "$rc" "$out" "$CRSS_STATE"

# Validation comes before pacing: a duplicate fails at once even with a long gap.
timeout 2 env CRSS_SPAWN_GAP=5 "$C" spawn p6 "$T/work" >/dev/null 2>&1; rc=$?
check "spawn: a duplicate is refused without waiting for the gap" [ "$rc" = 1 ]

# Concurrent spawns serialize on the lock and still keep the gap.
env CRSS_SPAWN_GAP=0 "$C" spawn p7 "$T/work" >/dev/null || exit 1
s=$(ns)
CRSS_SPAWN_GAP=1 "$C" spawn p8 "$T/work" >/dev/null &
pid1=$!
CRSS_SPAWN_GAP=1 "$C" spawn p9 "$T/work" >/dev/null &
pid2=$!
wait "$pid1"; wait "$pid2"
e=$(ns)
check "spawn: parallel spawns both start" bash -c '[ -e "$1/p8.env" ] && [ -e "$1/p9.env" ]' _ "$CRSS_STATE"
check "spawn: parallel spawns stay paced" [ $((e - s)) -ge 1000000000 ]

[ "$F" = 0 ] && { echo "test-spawn-pacing: PASS"; exit 0; }
echo "test-spawn-pacing: FAIL"; exit 1
