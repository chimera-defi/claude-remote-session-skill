#!/usr/bin/env bash
# coland: merge lanes in a worktree, retest, fast-forward the base, record landed.txt.
set -uo pipefail
ROOT=$(cd "$(dirname "$0")/.." && pwd)
C="$ROOT/scripts/coland"
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
F=0
fail() { echo "FAIL $1"; F=1; }
R="$T/repo"
mkdir -p "$R"
git -C "$R" init -q -b main
git -C "$R" config user.email t@t
git -C "$R" config user.name t
echo base > "$R/f"; git -C "$R" add f; git -C "$R" commit -qm base
git -C "$R" checkout -qb lane1; echo a > "$R/a"; git -C "$R" add a; git -C "$R" commit -qm a
git -C "$R" checkout -q main; git -C "$R" checkout -qb lane2; echo b > "$R/b"; git -C "$R" add b; git -C "$R" commit -qm b
git -C "$R" checkout -q main
S="$T/swarm"; mkdir -p "$S"
[ -f "$HOME/.sessions/launcher-ledger/swarm/land_ready.py" ] && cp "$HOME/.sessions/launcher-ledger/swarm/land_ready.py" "$S/" || echo "note: land_ready.py absent, ImportError fallback tested"

out=$(COLAND_SWARM="$S" COLAND_TEST=true "$C" "$R" main t1 lane1 lane2 --local 2>&1); rc=$?
[ "$rc" = 0 ] || fail "exit $rc: $out"
grep -q 'RECEIPT: coland landed' <<<"$out" || fail "no receipt"
git -C "$R" cat-file -e main:a 2>/dev/null || fail "lane1 not landed"
git -C "$R" cat-file -e main:b 2>/dev/null || fail "lane2 not landed"
grep -qx lane1 "$S/landed.txt" || fail "lane1 not in landed.txt"
grep -qx lane2 "$S/landed.txt" || fail "lane2 not in landed.txt"
[ ! -e "$S/work/coland-t1" ] || fail "worktree not removed"

# base checked out in another worktree: that checkout must move with the ref
git -C "$R" checkout -qb lane3; echo c > "$R/c"; git -C "$R" add c; git -C "$R" commit -qm c
git -C "$R" checkout -q lane1; git -C "$R" worktree add -q "$T/mainwt" main
out=$(COLAND_SWARM="$S" COLAND_TEST=true "$C" "$R" main t3 lane3 --local 2>&1); rc=$?
[ "$rc" = 0 ] || fail "other-worktree exit $rc: $out"
[ -f "$T/mainwt/c" ] && [ -z "$(git -C "$T/mainwt" status --porcelain)" ] || fail "base checkout left stale"
git -C "$R" worktree remove "$T/mainwt"; git -C "$R" checkout -q main

mkdir -p "$S/work/coland-t9"
out=$(COLAND_SWARM="$S" COLAND_TEST=true "$C" "$R" main t9 lane1 --local 2>&1); rc=$?
[ "$rc" != 0 ] || fail "existing tag should refuse"
grep -q 'exists' <<<"$out" || fail "existing tag message"

echo dirt >> "$R/f"
out=$(COLAND_SWARM="$S" COLAND_TEST=true "$C" "$R" main t2 lane1 --local 2>&1); rc=$?
[ "$rc" != 0 ] || fail "dirty tree should refuse"
grep -q 'dirty' <<<"$out" || fail "dirty message"

[ "$F" = 0 ] && echo "PASS test-coland"
exit "$F"
