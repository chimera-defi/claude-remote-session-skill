#!/usr/bin/env bash
# cmd_review looks the branch's worktree up with `git worktree list --porcelain | awk ... exit`,
# which closed the pipe at the first match: with output still queued git died 141 (SIGPIPE) and
# pipefail made `crss review` exit 141 silent. awk must drain git's output and print only the first match.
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
git -C "$R" checkout -qb session/demo
printf 'change\n' >"$R/a.txt"; git -C "$R" commit -qam change
git -C "$R" checkout -q main
git -C "$R" worktree add -q "$T/wt-demo" session/demo

cat >"$T/swarm" <<'SQ'
#!/usr/bin/env bash
printf '%s\n' "$*" >>"$FAKE_LOG"
cat >"$FAKE_BRIEF" 2>/dev/null || true
SQ
chmod +x "$T/swarm"
: >"$T/log"; : >"$T/brief.md"

# a stub git answers `worktree list --porcelain` with the branch's worktree early and a lot of
# porcelain after it (a repo with many worktrees), and passes everything else to the real git
REAL_GIT=$(command -v git)
mkdir -p "$T/bin"
cat >"$T/bin/git" <<'GIT'
#!/bin/sh
case " $* " in
*" worktree list --porcelain "*)
  printf 'worktree %s\nHEAD 0000000000000000000000000000000000000000\nbranch refs/heads/main\n\n' "$WT_MAIN"
  printf 'worktree %s\nHEAD 0000000000000000000000000000000000000000\nbranch refs/heads/session/demo\n\n' "$WT_DEMO"
  i=0
  while [ "$i" -lt 20000 ]; do printf 'worktree /pad/%s\nHEAD 0000000000000000000000000000000000000000\n\n' "$i"; i=$((i + 1)); done
  exit 0 ;;
esac
exec "${REAL_GIT:?}" "$@"
GIT
chmod +x "$T/bin/git"

out=$(cd "$R" && PATH="$T/bin:$PATH" REAL_GIT="$REAL_GIT" WT_MAIN="$R" WT_DEMO="$T/wt-demo" \
  CRSS_SWARM="$T/swarm" FAKE_LOG="$T/log" FAKE_BRIEF="$T/brief.md" "$C" review session/demo 2>&1); rc=$?
check "review: drains git worktree list before awk's first match (no SIGPIPE 141)" bash -c '[ "$1" = 0 ] && [ "$2" = "rv-demo" ] && [ "$(cat "$3")" = "add /dev/stdin --id rv-demo" ]' _ "$rc" "$out" "$T/log"

[ "$F" = 0 ] && echo "ok test-crss-review-sigpipe" || exit 1
