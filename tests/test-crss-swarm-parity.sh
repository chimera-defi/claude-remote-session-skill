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

cat >"$T/tmux-down" <<'SH'
#!/usr/bin/env bash
case ${1:-} in has-session) exit 1 ;; esac
exit 0
SH
chmod +x "$T/tmux-down"
mkdir -p "$HOME/.claude/projects/p" "$T/down-dir" "$T/dirty"
git -C "$T/dirty" init -q
printf x >"$T/dirty/untracked"
recent=11111111-1111-4111-8111-111111111111
old=22222222-2222-4222-8222-222222222222
dirty=33333333-3333-4333-8333-333333333333
gone=44444444-4444-4444-8444-444444444444
goneold=55555555-5555-4555-8555-555555555555
nodir=66666666-6666-4666-8666-666666666666
notx=77777777-7777-4777-8777-777777777777
for s in "$recent" "$old" "$dirty" "$gone" "$goneold" "$nodir"; do printf '{"type":"assistant"}\n' >"$HOME/.claude/projects/p/$s.jsonl"; done
touch -d '10 days ago' "$HOME/.claude/projects/p/$old.jsonl" "$HOME/.claude/projects/p/$dirty.jsonl" "$HOME/.claude/projects/p/$goneold.jsonl"
printf 'DIR=%s\nSID=%s\n' "$T/down-dir" "$recent" >"$CRSS_STATE/down1.env"
printf 'DIR=%s\nSID=%s\n' "$T/down-dir" "$old" >"$CRSS_STATE/down2.env"
printf 'DIR=%s\nWT=%s\nSID=%s\n' "$T/down-dir" "$T/dirty" "$dirty" >"$CRSS_STATE/down3.env"
printf 'DIR=%s\nSID=%s\n' "$T/gone" "$gone" >"$CRSS_STATE/down4.env"
printf 'DIR=%s\nSID=%s\n' "$T/gone" "$goneold" >"$CRSS_STATE/down5.env"
printf 'DIR=\nSID=%s\n' "$nodir" >"$CRSS_STATE/down6.env"
printf 'DIR=%s\nSID=%s\n' "$T/gone" "$notx" >"$CRSS_STATE/down7.env"
out=$(CRSS_TMUX=$T/tmux-down "$C" gc 2>&1); rc=$?
check "gc: lists a down session with transcript age and worktree state" bash -c '[ "$1" = 0 ] && grep -q "^down1 *down .*no worktree$" <<<"$2"' _ "$rc" "$out"
check "gc: listing leaves a down session resumable" [ -e "$CRSS_STATE/down1.env" ]
out=$(CRSS_TMUX=$T/tmux-down "$C" gc --reap --days 7 2>&1); rc=$?
check "gc --reap --days 7: a recent down session survives" bash -c '[ "$1" = 0 ] && [ -e "$2" ] && grep -q "^down1: kept" <<<"$3"' _ "$rc" "$CRSS_STATE/down1.env" "$out"
check "gc --reap --days 7: an idle down session is removed" [ ! -e "$CRSS_STATE/down2.env" ]
check "gc --reap --days 7: a recent session whose DIR is missing is kept" bash -c '[ -e "$1" ] && grep -q "^down4: kept" <<<"$2"' _ "$CRSS_STATE/down4.env" "$out"
check "gc --reap --days 7: a recent session with an empty DIR is kept" bash -c '[ -e "$1" ] && grep -q "^down6: kept" <<<"$2"' _ "$CRSS_STATE/down6.env" "$out"
check "gc --reap --days 7: an idle session whose DIR is missing is removed" [ ! -e "$CRSS_STATE/down5.env" ]
check "gc --reap --days 7: a missing DIR and no transcript is kept" bash -c '[ -e "$1" ] && grep -q "^down7: kept (no transcript" <<<"$2"' _ "$CRSS_STATE/down7.env" "$out"
check "gc --reap --days 7: a dirty worktree keeps the session and worktree" bash -c '[ -e "$1" ] && [ -d "$2" ] && grep -q "^down3: kept (worktree not removable)" <<<"$3"' _ "$CRSS_STATE/down3.env" "$T/dirty" "$out"
out=$(CRSS_TMUX=$T/tmux-down "$C" gc --reap 2>&1); rc=$?
check "gc: --reap without --days is refused" bash -c '[ "$1" = 1 ] && [[ $2 == *"--reap needs --days"* ]]' _ "$rc" "$out"
out=$(CRSS_TMUX=$T/tmux-down "$C" gc --force 2>&1); rc=$?
check "gc: --force is refused" bash -c '[ "$1" = 1 ] && [[ $2 == *"--force is not supported"* ]]' _ "$rc" "$out"

[ "$F" = 0 ] && echo "ok test-crss-swarm-parity" || exit 1
