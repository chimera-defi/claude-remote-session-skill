#!/usr/bin/env bash
# no-such-session-hint: a missing session name points at the real one it prefixes, else at crss ls.
set -u
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
mkdir -p "$T/state"; touch "$T/state/swarm-status-1224b.env"
fail=0
# a fake tmux for every case: the host's real sessions must not reach the hint
cat >"$T/tmux" <<'X'
#!/usr/bin/env bash
[ "$1" = list-sessions ] && printf 'ah_foo\n'
X
chmod +x "$T/tmux"
out=$(CRSS_STATE="$T/state" CRSS_CONFIG="$T/none" CRSS_TMUX="$T/tmux" timeout 20 bash "$ROOT/scripts/crss.sh" send swarm-status hi </dev/null 2>&1); rc=$?
[ "$rc" -eq 2 ] || { echo "FAIL prefix: rc=$rc"; fail=1; }
case "$out" in *"no such session: swarm-status (did you mean: swarm-status-1224b?)"*) ;; *) echo "FAIL prefix: $out"; fail=1 ;; esac
out=$(CRSS_STATE="$T/state" CRSS_CONFIG="$T/none" CRSS_TMUX="$T/tmux" timeout 20 bash "$ROOT/scripts/crss.sh" send nosuch hi </dev/null 2>&1)
[ "$out" = "crss: no such session: nosuch" ] || { echo "FAIL miss: $out"; fail=1; }
# a dated name whose session was replaced points at the same name with another date
out=$(CRSS_STATE="$T/state" CRSS_CONFIG="$T/none" CRSS_TMUX="$T/tmux" timeout 20 bash "$ROOT/scripts/crss.sh" send swarm-status-1101 hi </dev/null 2>&1)
case "$out" in *"no such session: swarm-status-1101 (did you mean: swarm-status-1224b?)"*) ;; *) echo "FAIL date: $out"; fail=1 ;; esac
# an ah_* tmux session without an env file is a hint for a prefix, not for its own exact name
out=$(CRSS_STATE="$T/state" CRSS_CONFIG="$T/none" CRSS_TMUX="$T/tmux" timeout 20 bash "$ROOT/scripts/crss.sh" up foo </dev/null 2>&1)
[ "$out" = "crss: no such session: foo" ] || { echo "FAIL self: $out"; fail=1; }
out=$(CRSS_STATE="$T/state" CRSS_CONFIG="$T/none" CRSS_TMUX="$T/tmux" timeout 20 bash "$ROOT/scripts/crss.sh" up fo </dev/null 2>&1)
case "$out" in *"no such session: fo (did you mean: foo?)"*) ;; *) echo "FAIL prefix ah_: $out"; fail=1 ;; esac
[ "$fail" -eq 0 ] && echo "ok test-no-such-session-hint"
exit "$fail"
