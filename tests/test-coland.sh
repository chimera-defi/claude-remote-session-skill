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
# no deployed release here, so this part tests the plain landed.txt fallback, the same on every host

out=$(COLAND_SWARM="$S" COLAND_TEST=true "$C" "$R" main t1 lane1 lane2 --local 2>&1); rc=$?
[ "$rc" = 0 ] || fail "exit $rc: $out"
grep -q 'RECEIPT: coland landed' <<<"$out" || fail "no receipt"
git -C "$R" cat-file -e main:a 2>/dev/null || fail "lane1 not landed"
git -C "$R" cat-file -e main:b 2>/dev/null || fail "lane2 not landed"
grep -qx lane1 "$S/landed.txt" || fail "lane1 not in landed.txt"
grep -qx lane2 "$S/landed.txt" || fail "lane2 not in landed.txt"
[ ! -e "$S/work/coland-t1" ] || fail "worktree not removed"

mkdir -p "$S/work/coland-t9"
out=$(COLAND_SWARM="$S" COLAND_TEST=true "$C" "$R" main t9 lane1 --local 2>&1); rc=$?
[ "$rc" != 0 ] || fail "existing tag should refuse"
grep -q 'exists' <<<"$out" || fail "existing tag message"

echo dirt >> "$R/f"
out=$(COLAND_SWARM="$S" COLAND_TEST=true "$C" "$R" main t2 lane1 --local 2>&1); rc=$?
[ "$rc" != 0 ] || fail "dirty tree should refuse"
grep -q 'dirty' <<<"$out" || fail "dirty message"

git -C "$R" checkout -q -- f
git -C "$R" checkout -qb lane3; echo c > "$R/c"; git -C "$R" add c; git -C "$R" commit -qm c
git -C "$R" checkout -q main
W="$T/caller-wt"
git -C "$R" worktree add -q -b caller "$W"
before=$(git -C "$R" rev-parse main)
out=$(COLAND_SWARM="$S" COLAND_TEST=true "$C" "$W" main t3 lane3 --local 2>&1); rc=$?
[ "$rc" != 0 ] || fail "base in other worktree should refuse"
grep -q 'another worktree' <<<"$out" || fail "other worktree message"
[ "$(git -C "$R" rev-parse main)" = "$before" ] || fail "other worktree base moved"
[ ! -e "$R/c" ] || fail "primary checkout changed"
[ -z "$(git -C "$R" status --porcelain)" ] || fail "primary checkout dirty"
git -C "$R" worktree remove --force "$W"

B="$T/origin.git"; git init -q --bare "$B"
git -C "$R" remote add origin "$B"
git -C "$R" push -q origin main
git -C "$R" checkout -qb lane4; echo d > "$R/d"; git -C "$R" add d; git -C "$R" commit -qm d
git -C "$R" checkout -q main
cat > "$T/gh" <<'SH'
#!/usr/bin/env bash
case "$1 $2" in
  "pr create") echo "https://example.invalid/repo/pull/1"; exit 0;;
  "pr merge") exit 0;;
  "pr view") printf '{"state":"%s"}\n' "${FAKE_PR_STATE:-MERGED}"; exit 0;;
esac
echo "unexpected gh: $*" >&2; exit 1
SH
chmod +x "$T/gh"
out=$(COLAND_SWARM="$S" COLAND_TEST=true PATH="$T:$PATH" FAKE_PR_STATE=OPEN "$C" "$R" main t4 lane4 --pr 2>&1); rc=$?
[ "$rc" != 0 ] || fail "unmerged PR should not succeed"
grep -q 'PR merged' <<<"$out" && fail "unmerged PR printed merged receipt"
grep -q 'pending' <<<"$out" || fail "unmerged PR pending message"
grep -qx lane4 "$S/landed.txt" 2>/dev/null && fail "lane4 marked landed before merge"
[ -e "$S/work/coland-t4" ] || fail "unmerged PR worktree not kept"
out=$(COLAND_SWARM="$S" COLAND_TEST=true PATH="$T:$PATH" FAKE_PR_STATE=MERGED "$C" "$R" main t5 lane4 --pr 2>&1); rc=$?
[ "$rc" = 0 ] || fail "merged PR exit $rc: $out"
grep -q 'RECEIPT: coland PR merged' <<<"$out" || fail "merged PR receipt missing"
grep -qx lane4 "$S/landed.txt" || fail "lane4 not marked landed after merge"
[ ! -e "$S/work/coland-t5" ] || fail "merged PR worktree not removed"

# with a deployed release, coland names the repo and the base that has the lanes, and reports a refused mark
mkdir -p "$S/releases/r1/src/swarm/core/landing"; ln -s releases/r1 "$S/current"
touch "$S/current/src/swarm/core/landing/__init__.py"
echo 'import os; open(os.environ["MARK_LOG"], "a").write("app\n")' > "$S/current/src/swarm/app.py"
cat > "$S/current/src/swarm/core/landing/ready.py" <<'PY'
import os
LANDED_F, LANDED = None, set()
def mark_landed(br, repo=None, main=None):
    with open(os.environ["MARK_LOG"], "a") as f: f.write(f"{br} {repo} {main}\n")
    return br != "lane6"
PY
export MARK_LOG="$T/marks"
for l in lane5 lane6 lane7; do
  git -C "$R" checkout -qb "$l" main; echo "$l" > "$R/$l"; git -C "$R" add "$l"; git -C "$R" commit -qm "$l"
done
git -C "$R" checkout -q main
out=$(COLAND_SWARM="$S" COLAND_TEST=true "$C" "$R" main t6 lane5 lane6 --local 2>&1); rc=$?
[ "$rc" = 0 ] || fail "land_ready exit $rc: $out"
grep -qx "lane5 $R main" "$MARK_LOG" || fail "land_ready not given repo and base: $(cat "$MARK_LOG")"
grep -qx app "$MARK_LOG" || fail "swarm.app, which sets the landing hooks, not imported"
grep -q 'not marked for lane6' <<<"$out" || fail "refused mark not reported: $out"
grep -q 'not marked for lane5' <<<"$out" && fail "accepted mark reported as refused"
git -C "$R" push -q origin main
out=$(COLAND_SWARM="$S" COLAND_TEST=true PATH="$T:$PATH" FAKE_PR_STATE=MERGED "$C" "$R" main t7 lane7 --pr 2>&1); rc=$?
[ "$rc" = 0 ] || fail "land_ready PR exit $rc: $out"
grep -qx "lane7 $R origin/main" "$MARK_LOG" || fail "PR landing not proved on origin/main: $(cat "$MARK_LOG")"

# a release that does not import marks nothing: no unproved line in landed.txt
echo 'import no_such_module' > "$S/current/src/swarm/app.py"
git -C "$R" checkout -qb lane8 main; echo 8 > "$R/lane8"; git -C "$R" add lane8; git -C "$R" commit -qm lane8
git -C "$R" checkout -q main
out=$(COLAND_SWARM="$S" COLAND_TEST=true "$C" "$R" main t8 lane8 --local 2>&1); rc=$?
[ "$rc" = 0 ] || fail "broken release exit $rc: $out"
grep -q 'not marked for lane8 (swarm release does not import' <<<"$out" || fail "broken release not reported: $out"
grep -qx lane8 "$S/landed.txt" && fail "lane8 marked landed without proof"
rm -rf "$S/current" "$S/releases"

# Cleanup never deletes an ignored result the test wrote: a kept worktree is better than lost data.
git -C "$R" checkout -qb lane9 main; echo 9 > "$R/lane9"; git -C "$R" add lane9; git -C "$R" commit -qm lane9
git -C "$R" checkout -q main
echo artifact.bin >>"$R/.git/info/exclude"
printf '#!/bin/sh\necho result > artifact.bin\n' >"$T/write-artifact"; chmod +x "$T/write-artifact"
out=$(COLAND_SWARM="$S" COLAND_TEST="$T/write-artifact" "$C" "$R" main t9art lane9 --local 2>&1); rc=$?
[ "$rc" = 0 ] || fail "artifact landing exit $rc: $out"
[ "$(cat "$S/work/coland-t9art/artifact.bin" 2>/dev/null)" = result ] || fail "ignored test artifact deleted with the worktree"
grep -q 'worktree kept' <<<"$out" || fail "kept artifact worktree not named"

# ... an untracked result counts even when the repo hides untracked files from git status ...
git -C "$R" config status.showUntrackedFiles no
printf '#!/bin/sh\necho result > result.txt\n' >"$T/write-result"; chmod +x "$T/write-result"
git -C "$R" checkout -qb lane10 main; echo 10 > "$R/lane10"; git -C "$R" add lane10; git -C "$R" commit -qm lane10
git -C "$R" checkout -q main
out=$(COLAND_SWARM="$S" COLAND_TEST="$T/write-result" "$C" "$R" main t10 lane10 --local 2>&1); rc=$?
[ "$rc" = 0 ] || fail "hidden untracked landing exit $rc: $out"
[ "$(cat "$S/work/coland-t10/result.txt" 2>/dev/null)" = result ] || fail "hidden untracked result deleted with the worktree"
git -C "$R" config --unset status.showUntrackedFiles

# ... but interpreter and test caches are not results.
echo __pycache__/ >>"$R/.git/info/exclude"
printf '#!/bin/sh\nmkdir -p pkg/__pycache__; echo x > pkg/__pycache__/m.pyc\n' >"$T/write-cache"; chmod +x "$T/write-cache"
git -C "$R" checkout -qb lane11 main; echo 11 > "$R/lane11"; git -C "$R" add lane11; git -C "$R" commit -qm lane11
git -C "$R" checkout -q main
out=$(COLAND_SWARM="$S" COLAND_TEST="$T/write-cache" "$C" "$R" main t11 lane11 --local 2>&1); rc=$?
[ "$rc" = 0 ] || fail "cache landing exit $rc: $out"
[ ! -e "$S/work/coland-t11" ] || fail "worktree kept only for a test cache"

# ... also when the repo does not ignore them: git then needs them gone before it will remove the worktree.
sed -i '/^__pycache__\/$/d' "$R/.git/info/exclude"; git -C "$R" config core.excludesFile /dev/null
git -C "$R" checkout -qb lane14 main; echo 14 > "$R/lane14"; git -C "$R" add lane14; git -C "$R" commit -qm lane14
git -C "$R" checkout -q main
out=$(COLAND_SWARM="$S" COLAND_TEST="$T/write-cache" "$C" "$R" main t14 lane14 --local 2>&1); rc=$?
[ "$rc" = 0 ] || fail "unignored cache landing exit $rc: $out"
[ ! -e "$S/work/coland-t14" ] || fail "worktree kept for an unignored test cache: $out"
git -C "$R" config --unset core.excludesFile

# A git that cannot list the files is not a git that found none.
mkdir -p "$T/badgit"; printf '#!/bin/sh\nfor a; do [ "$a" = ls-files ] && exit 128; done\nexec %s "$@"\n' "$(command -v git)" >"$T/badgit/git"; chmod +x "$T/badgit/git"
echo artifact.bin >>"$R/.git/info/exclude"
printf '#!/bin/sh\necho x > artifact.bin\n' >"$T/write-ignored"; chmod +x "$T/write-ignored"
git -C "$R" checkout -qb lane12 main; echo 12 > "$R/lane12"; git -C "$R" add lane12; git -C "$R" commit -qm lane12
git -C "$R" checkout -q main
out=$(PATH="$T/badgit:$PATH" COLAND_SWARM="$S" COLAND_TEST="$T/write-ignored" "$C" "$R" main t12 lane12 --local 2>&1); rc=$?
[ "$rc" = 0 ] || fail "failed listing landing exit $rc: $out"
[ -e "$S/work/coland-t12/artifact.bin" ] || fail "ignored result deleted when git could not list files"

# --pr tests the lanes on top of what origin has, not only on the local base
git -C "$R" push -q origin main
git clone -q -b main "$B" "$T/other"
echo r > "$T/other/remote-only"; git -C "$T/other" add remote-only
git -C "$T/other" -c user.name=t -c user.email=t@t commit -qm remote-only; git -C "$T/other" push -q origin main
git -C "$R" checkout -qb lane13 main; echo 13 > "$R/lane13"; git -C "$R" add lane13; git -C "$R" commit -qm lane13
git -C "$R" checkout -q main
out=$(COLAND_SWARM="$S" COLAND_TEST='test -f remote-only' PATH="$T:$PATH" "$C" "$R" main t13 lane13 --pr 2>&1); rc=$?
[ "$rc" = 0 ] || fail "PR tested without the remote base: $rc: $out"
case $out in *"on main@$(git -C "$T/other" rev-parse --short=12 HEAD) "*"(1 file changed"*) ;; *) fail "PR receipt does not name the tested base or counts its files: $out" ;; esac

# repo hooks must not run while landing: the landed repo supplies them (AGENTS.md: never run repo config hooks/helpers)
H="$T/hooked"; mkdir -p "$H"; git -C "$H" init -q -b main
git -C "$H" config user.email t@t; git -C "$H" config user.name t
echo base > "$H/f"; git -C "$H" add f; git -C "$H" commit -qm base
git -C "$H" checkout -qb hooklane main; echo hl > "$H/hl"; git -C "$H" add hl; git -C "$H" commit -qm hl
git -C "$H" checkout -q main
mkdir -p "$H/.git/hooks"
for ho in post-checkout pre-merge-commit pre-push post-merge; do printf '#!/bin/sh\necho ran >> %s/hooked-ran\n' "$T" > "$H/.git/hooks/$ho"; chmod +x "$H/.git/hooks/$ho"; done
rm -f "$T/hooked-ran"
out=$(COLAND_SWARM="$S" COLAND_TEST=true "$C" "$H" main th hooklane --local 2>&1); rc=$?
[ "$rc" = 0 ] || fail "hooked repo land exit $rc: $out"
grep -q 'RECEIPT: coland landed' <<<"$out" || fail "hooked repo no receipt"
[ ! -e "$T/hooked-ran" ] || fail "repo hooks ran during land: $(cat "$T/hooked-ran")"
git -C "$H" cat-file -e main:hl 2>/dev/null || fail "hooked lane not landed"

[ "$F" = 0 ] && echo "PASS test-coland"
exit "$F"
