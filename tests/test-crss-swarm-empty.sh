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
[ "$F" = 0 ] && echo "ALL PASS"
exit "$F"
