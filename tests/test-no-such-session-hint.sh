#!/usr/bin/env bash
# no-such-session-hint: a missing session name points at the real one it prefixes, else at crss ls.
set -u
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
mkdir -p "$T/state"; touch "$T/state/swarm-status-1224b.env"
fail=0
out=$(CRSS_STATE="$T/state" timeout 20 bash "$ROOT/scripts/crss.sh" send swarm-status hi </dev/null 2>&1); rc=$?
[ "$rc" -eq 2 ] || { echo "FAIL prefix: rc=$rc"; fail=1; }
case "$out" in *"no such session: swarm-status (did you mean: swarm-status-1224b?)"*) ;; *) echo "FAIL prefix: $out"; fail=1 ;; esac
out=$(CRSS_STATE="$T/state" timeout 20 bash "$ROOT/scripts/crss.sh" send nosuch hi </dev/null 2>&1)
[ "$out" = "crss: no such session: nosuch" ] || { echo "FAIL miss: $out"; fail=1; }
[ "$fail" -eq 0 ] && echo "ok test-no-such-session-hint"
exit "$fail"
