#!/usr/bin/env bash
# crss review BRANCH queues an rv brief through swarm add when the branch is ahead with a reviewable diff.
set -uo pipefail
ROOT=$(cd "$(dirname "$0")/.." && pwd); C=$ROOT/scripts/crss.sh
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
F=0
check() { if "${@:2}"; then echo "PASS: $1"; else echo "FAIL: $1"; F=1; fi; }
export HOME=$T/home CRSS_STATE=$T/state CRSS_CONFIG=$T/none CRSS_TMUX=true CRSS_NO_SYSTEMD=1
mkdir -p "$HOME/.claude/sessions" "$CRSS_STATE"
R=$T/repo; git init -q -b main "$R"
git -C "$R" config user.email t@t; git -C "$R" config user.name T
printf 'base\n' >"$R/a.txt"; git -C "$R" add a.txt; git -C "$R" commit -qm base
BASE=$(git -C "$R" rev-parse HEAD)
git -C "$R" checkout -qb session/demo
printf 'change\n' >"$R/a.txt"; git -C "$R" commit -qam change

cat >"$T/swarm" <<'SQ'
#!/usr/bin/env bash
printf '%s\n' "$*" >>"$FAKE_LOG"
cat >"$FAKE_BRIEF" 2>/dev/null || true
SQ
chmod +x "$T/swarm"
: >"$T/log"
out=$(cd "$R" && CRSS_SWARM=$T/swarm FAKE_LOG=$T/log FAKE_BRIEF=$T/brief.md "$C" review session/demo 2>&1); rc=$?
check "review: prints rv id, calls swarm add /dev/stdin with rv-<name>" bash -c '[ "$1" = 0 ] && [ "$2" = "rv-demo" ] && [ "$(cat "$3")" = "add /dev/stdin --id rv-demo" ]' _ "$rc" "$out" "$T/log"
out=$(cd "$R" && CRSS_SWARM=$T/swarm FAKE_LOG=$T/log FAKE_BRIEF=$T/brief.md "$C" review HEAD 2>&1); rc=$?
check "review: HEAD means the branch checked out here" bash -c '[ "$1" = 0 ] && [ "$2" = "rv-demo" ]' _ "$rc" "$out"
check "review: brief mirrors swarm rv format with cwd and merge-base commit" bash -c '[ "$(sed -n 1p "$1")" = "cwd: $2" ] && [ "$(sed -n 2p "$1")" = "lane: any" ] && grep -qx "Independent review of commits ${3:0:10}..HEAD in this repo. Read the diff and run the tests it touches. Fix real defects only (wrong logic, data loss, leaks); skip style and extra tests. End with: VERDICT: land | drop, one reason, and the commands you ran." "$1"' _ "$T/brief.md" "$R" "$BASE"

git -C "$R" checkout -qb session/ws "$BASE"
printf 'base  \n\n' >"$R/a.txt"; git -C "$R" commit -qam whitespace
: >"$T/log"; : >"$T/brief.md"
out=$(cd "$R" && CRSS_SWARM=$T/swarm FAKE_LOG=$T/log FAKE_BRIEF=$T/brief.md "$C" review session/ws 2>&1); rc=$?
check "review: whitespace-only diff against base is refused without queuing" bash -c '[ "$1" = 1 ] && [[ $2 == *"no reviewable diff"* ]] && [ ! -s "$3" ]' _ "$rc" "$out" "$T/log"

git -C "$R" checkout -qb session/empty "$BASE"
: >"$T/log"; : >"$T/brief.md"
out=$(cd "$R" && CRSS_SWARM=$T/swarm FAKE_LOG=$T/log FAKE_BRIEF=$T/brief.md "$C" review session/empty 2>&1); rc=$?
check "review: branch not ahead of base is refused without queuing" bash -c '[ "$1" = 1 ] && [[ $2 == *"not ahead"* ]] && [ ! -s "$3" ]' _ "$rc" "$out" "$T/log"

git -C "$R" checkout -q main
: >"$T/log"; : >"$T/brief.md"
out=$(cd "$R" && CRSS_SWARM=$T/swarm FAKE_LOG=$T/log FAKE_BRIEF=$T/brief.md "$C" review session/demo 2>&1); rc=$?
check "review: branch without a worktree is refused without queuing" bash -c '[ "$1" = 1 ] && [[ $2 == *"not checked out"* ]] && [ ! -s "$3" ]' _ "$rc" "$out" "$T/log"

git -C "$R" worktree add -q "$T/gone" session/demo; rm -rf "$T/gone"
: >"$T/log"
out=$(cd "$R" && CRSS_SWARM=$T/swarm FAKE_LOG=$T/log FAKE_BRIEF=$T/brief.md "$C" review session/demo 2>&1); rc=$?
check "review: a worktree whose folder is gone counts as not checked out" bash -c '[ "$1" = 1 ] && [[ $2 == *"not checked out"* ]] && [ ! -s "$3" ]' _ "$rc" "$out" "$T/log"

[ "$F" = 0 ] && echo "ok test-crss-review-queue" || exit 1
