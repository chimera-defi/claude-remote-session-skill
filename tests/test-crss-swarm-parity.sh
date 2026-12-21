#!/usr/bin/env bash
# crss lanes, lint-brief and notify wrappers over swarm.
set -uo pipefail
ROOT=$(cd "$(dirname "$0")/.." && pwd); C=$ROOT/scripts/crss.sh
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
F=0
check() { if "${@:2}"; then echo "PASS: $1"; else echo "FAIL: $1"; F=1; fi; }
export HOME=$T/home CRSS_STATE=$T/state CRSS_CONFIG=$T/none CRSS_TMUX=true CRSS_NO_SYSTEMD=1
mkdir -p "$HOME/.claude/sessions" "$CRSS_STATE"

cat >"$T/routing.json" <<'JSON'
{"lanes": {"alpha": {"cap": 2}, "beta": {"cap": 0}, "gamma": {"cap": 5}},
 "kinds": {}, "repos": {}, "quota": {}, "schedule": {}}
JSON
cat >"$T/METERS.md" <<'MD'
# read me
alpha daily=40 weekly=10 at=2026-12-21 05:00Z
gamma rolling=7 weekly=3
MD
out=$(CRSS_ROUTING=$T/routing.json CRSS_METERS=$T/METERS.md "$C" lanes 2>&1); rc=$?
check "lanes: one line per lane with cap and meter" bash -c '[ "$1" = 0 ] && [ "$(wc -l <<<"$2")" = 3 ] && grep -q "^alpha *cap=2 *meters=daily=40 weekly=10 at=2026-12-21 05:00Z$" <<<"$2" && grep -q "^beta *cap=0 *meters=-$" <<<"$2" && grep -q "^gamma *cap=5 *meters=rolling=7 weekly=3$" <<<"$2"' _ "$rc" "$out"
out=$(CRSS_ROUTING=$T/nope.json "$C" lanes 2>&1); rc=$?
check "lanes: missing routing file is refused" bash -c '[ "$1" = 1 ] && [[ $2 == *"no routing file"* ]]' _ "$rc" "$out"

cat >"$T/swarm" <<'SH'
#!/usr/bin/env bash
printf '%s\n' "$*" >>"$FAKE_LOG"
case ${1:-} in
  lint-brief) echo "ok $2"; exit "${FAKE_LINT_RC:-0}";;
  notify) echo "swarm-notify $*";;
esac
SH
chmod +x "$T/swarm"
cat >"$T/card-lint.py" <<'PY'
import os, sys
open(os.environ["FAKE_LOG"], "a").write("card-lint " + " ".join(sys.argv[1:]) + "\n")
print("LIMIT demo.md:1: only use | only use the tool")
print("LIMITS total=1")
PY
printf 'cwd: /tmp\nlane: any\nFix the thing and test it.\n' >"$T/b.md"
: >"$T/log"
out=$(CRSS_SWARM=$T/swarm CRSS_CARD_LINT=$T/card-lint.py FAKE_LOG=$T/log "$C" lint-brief "$T/b.md" 2>&1); rc=$?
check "lint-brief: runs swarm lint-brief and card-lint --limits, prints hits" bash -c '[ "$1" = 0 ] && [[ $2 == *"ok $3"* && $2 == *"LIMIT demo.md:1"* && $2 == *"LIMITS total=1"* ]] && [ "$(sed -n 1p "$4")" = "lint-brief $3" ] && [ "$(sed -n 2p "$4")" = "card-lint --limits $3" ]' _ "$rc" "$out" "$T/b.md" "$T/log"
: >"$T/log"
out=$(CRSS_SWARM=$T/swarm CRSS_CARD_LINT=$T/card-lint.py FAKE_LOG=$T/log FAKE_LINT_RC=1 "$C" lint-brief "$T/b.md" 2>&1); rc=$?
check "lint-brief: a swarm lint failure sets exit 1 but card-lint still runs" bash -c '[ "$1" = 1 ] && [ "$(wc -l <"$3")" = 2 ]' _ "$rc" "$out" "$T/log"
out=$(CRSS_SWARM=$T/swarm "$C" lint-brief "$T/missing.md" 2>&1); rc=$?
check "lint-brief: missing brief is refused" bash -c '[ "$1" = 1 ] && [[ $2 == *"cannot read"* ]]' _ "$rc" "$out"

: >"$T/log"
out=$(CRSS_SWARM=$T/swarm FAKE_LOG=$T/log "$C" notify add pfx --to box 2>&1); rc1=$?
CRSS_SWARM=$T/swarm FAKE_LOG=$T/log "$C" notify ls >/dev/null 2>&1; rc2=$?
CRSS_SWARM=$T/swarm FAKE_LOG=$T/log "$C" notify rm pfx >/dev/null 2>&1; rc3=$?
check "notify: add/ls/rm pass through to swarm notify" bash -c '[ "$1$2$3" = 000 ] && [ "$(sed -n 1p "$4")" = "notify add pfx --to box" ] && [ "$(sed -n 2p "$4")" = "notify ls" ] && [ "$(sed -n 3p "$4")" = "notify rm pfx" ] && [[ $5 == *"swarm-notify notify add pfx --to box"* ]]' _ "$rc1" "$rc2" "$rc3" "$T/log" "$out"
out=$(CRSS_SWARM=$T/nope "$C" notify ls 2>&1); rc=$?
check "notify: missing swarm CLI is refused" bash -c '[ "$1" = 1 ] && [[ $2 == *"swarm CLI not found"* ]]' _ "$rc" "$out"

[ "$F" = 0 ] && echo "ok test-crss-swarm-parity" || exit 1
