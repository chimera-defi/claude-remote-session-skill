#!/usr/bin/env bash
# crss: an empty swarm ls answer does not make every name a swarm job.
set -uo pipefail
ROOT=$(cd "$(dirname "$0")/.." && pwd); C=$ROOT/scripts/crss.sh
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
F=0
# shellcheck disable=SC1090,SC1091
. "$(dirname "$0")/lib/check.sh"
export HOME=$T/home CRSS_STATE=$T/state CRSS_CONFIG=$T/none CRSS_TMUX=false CRSS_NO_SYSTEMD=1
mkdir -p "$HOME/.claude/sessions" "$CRSS_STATE"
printf '#!/bin/sh\nexit 0\n' >"$T/swarm-empty"; chmod +x "$T/swarm-empty"
out=$(CRSS_SWARM=$T/swarm-empty "$C" peek ghost 2>&1); rc=$?
check "an empty swarm ls answer is not a swarm job: peek refuses an unknown name" bash -c '[ "$1" = 2 ] && [[ $2 == *"no such session: ghost"* ]]' _ "$rc" "$out"

# a long job history: a missing name is refused in seconds, not after minutes of bash string work
jq -nc '[range(30000) | {id: "job-\(.)", state: "done", lane: "any", why: ("a b c d " * 8)}]' >"$T/big.json"
printf '#!/bin/sh\n[ "$1" = ls ] && exec cat "%s"\necho "swarm got: $*"\n' "$T/big.json" >"$T/swarm-big"; chmod +x "$T/swarm-big"
big() { CRSS_SWARM=$T/swarm-big timeout 20 "$C" "$@" 2>&1; }
out=$(big peek ghost); rc=$?
check "a long swarm history: peek refuses an unknown name fast" bash -c '[ "$1" = 2 ] && [[ $2 == *"no such session: ghost"* ]]' _ "$rc" "$out"
out=$(big send ghost hello); rc=$?
check "a long swarm history: send refuses an unknown name fast" bash -c '[ "$1" = 2 ] && [[ $2 == *"no such session: ghost"* ]]' _ "$rc" "$out"
out=$(big peek job-29999); rc=$?
check "a long swarm history: a real job still goes to swarm" bash -c '[ "$1" = 0 ] && [ "$2" = "swarm got: peek job-29999" ]' _ "$rc" "$out"
printf '#!/bin/sh\n: >"%s"\n' "$T/asked" >"$T/swarm-mark"; chmod +x "$T/swarm-mark"
out=$(CRSS_SWARM=$T/swarm-mark "$C" reap --dry-run 2>&1); rc=$?
check "reap --dry-run is refused without asking swarm" bash -c '[ "$1" != 0 ] && [ ! -e "$2" ]' _ "$rc" "$T/asked"
[ "$F" = 0 ] && echo "ALL PASS"
exit "$F"
