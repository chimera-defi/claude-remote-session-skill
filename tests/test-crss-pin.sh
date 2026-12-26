#!/usr/bin/env bash
# crss pin / unpin: a pinned session survives reap, gc --reap, restart --all, the idle compaction sweep and /clear.
set -u
ROOT=$(cd "$(dirname "$0")/.." && pwd)
C=$ROOT/scripts/crss.sh
# shellcheck source=tests/lib/crss-test-setup.sh
. "$ROOT/tests/lib/crss-test-setup.sh"
export CRSS_CONFIG=$T/cfg/crss.env; P=$T/cfg/pinned
has() { grep -qF -- "$1" <<<"$out"; }

for n in keep1 free1; do "$C" spawn "$n" "$T/work" >/dev/null 2>&1 || bad "spawn $n"; done
out=$("$C" pin keep1 --why $'lesson\tone\nmore' 2>&1); rc=$?
check "pin: exit 0" [ "$rc" = 0 ]
check "pin: one row of four fields" [ "$(awk -F'\t' 'NF == 4' "$P" | wc -l) $(wc -l <"$P")" = "1 1" ]
"$C" pin keep1 --why again >/dev/null 2>&1
check "pin: a second pin replaces the first" [ "$(wc -l <"$P") $(cut -f4 "$P")" = "1 again" ]
out=$("$C" pin nosuch 2>&1); rc=$?
check "pin: an unknown name is refused" [ "$rc" = 2 ]
"$C" pin 'tutor-*' >/dev/null 2>&1; check "pin: PREFIX* needs no session" grep -q '^tutor-\*' "$P"
out=$("$C" pin '*' 2>&1); rc=$?; check "pin: a bare * is refused" [ "$rc" != 0 ]
out=$("$C" ls 2>&1)
check "ls: marks the pinned session only" bash -c 'grep "^keep1 " <<<"$1" | grep -qF "[pinned]" && ! grep "^free1 " <<<"$1" | grep -qF "[pinned]"' _ "$out"
check "ls --json: pinned field" [ "$("$C" ls --json | jq -r 'sort_by(.name) | map(select(.name == "keep1" or .name == "free1") | .pinned) | join(",")')" = "false,true" ]

out=$("$C" reap keep1 2>&1); rc=$?
check "reap: refused, names who and why" bash -c '[ "$1" != 0 ] && grep -q "pinned by orch .*: again" <<<"$2" && [ -e "$3" ]' _ "$rc" "$out" "$CRSS_STATE/keep1.env"
out=$("$C" reap keep1 --force 2>&1); rc=$?
check "reap --force: still refused, still running" bash -c '[ "$1" != 0 ] && $CRSS_TMUX has-session -t =ah_keep1' _ "$rc"
mv "$P" "$P.x"; mkdir "$P"; out=$("$C" reap keep1 2>&1); rc=$?; rmdir "$P"; mv "$P.x" "$P"
check "reap: an unreadable pin file refuses" bash -c '[ "$1" != 0 ] && grep -q "cannot read" <<<"$2"' _ "$rc" "$out"
out=$("$C" send keep1 /clear 2>&1); rc=$?
check "send /clear: refused" bash -c '[ "$1" = 2 ] && grep -q "not sent: pinned by" <<<"$2"' _ "$rc" "$out"
out=$("$C" send keep1 "clear words" 2>&1); check "send: other text still goes" has delivered

old=22222222-2222-4222-8222-222222222222; mkdir -p "$HOME/.claude/projects/p"
echo '{"type":"assistant"}' >"$HOME/.claude/projects/p/$old.jsonl"; touch -d '30 days ago' "$HOME/.claude/projects/p/$old.jsonl"
for n in tutor-old gone-old; do printf 'DIR=%s\nSID=%s\n' "$T/work" "$old" >"$CRSS_STATE/$n.env"; done
out=$("$C" gc 2>&1); check "gc: marks a pinned down session" bash -c 'grep "^tutor-old " <<<"$1" | grep -qF "[pinned]"' _ "$out"
out=$("$C" gc --reap --days 7 2>&1)
check "gc --reap: keeps it, says why, removes the unpinned one" bash -c '[ -e "$1" ] && [ ! -e "${1/tutor/gone}" ] && grep -q "^tutor-old: kept (pinned by" <<<"$2"' _ "$CRSS_STATE/tutor-old.env" "$out"
out=$("$C" restart --all 2>&1); check "restart --all: skips it" has "keep1: skipped, pinned by"

mkdir -p "$T/rep"; out=$(PATH=$T/rep:$PATH bash "$ROOT/scripts/reap-idle-report.sh" 2>&1)
check "reap-idle-report: never proposes it" bash -c '! grep -q "crss reap keep1" <<<"$1"' _ "$out"

out=$("$C" unpin tutor-old 2>&1); rc=$?
check "unpin NAME under a prefix pin: says it is still pinned" bash -c '[ "$1" = 1 ] && grep -qF "still pinned by" <<<"$2"' _ "$rc" "$out"
"$C" unpin 'tutor-*' >/dev/null 2>&1; check "unpin PREFIX*: row gone" bash -c '! grep -q "^tutor" "$1"' _ "$P"
out=$("$C" unpin free1 2>&1); rc=$?; check "unpin: a name with no pin fails" [ "$rc" != 0 ]
out=$("$C" reap keep1 --unpin --force 2>&1); rc=$?
check "reap --unpin: reaps and drops the row" bash -c '[ "$1" = 0 ] && ! grep -q "^keep1" "$2" && ! $CRSS_TMUX has-session -t =ah_keep1 2>/dev/null' _ "$rc" "$P"
"$C" reap free1 --force >/dev/null 2>&1
[ "$F" = 0 ] && echo "ALL PASS"
exit "$F"
