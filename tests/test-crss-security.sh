#!/usr/bin/env bash
# Security cases for scripts/crss.sh: rejected session names, reap size guard.
set -uo pipefail
# shellcheck disable=SC1090,SC1091
. "$(dirname "$0")/lib/no-live-model.sh"
ROOT=$(cd "$(dirname "$0")/.." && pwd); C=$ROOT/scripts/crss.sh
T=$(mktemp -d) || exit 1
trap 'rm -rf "$T"' EXIT
F=0
# shellcheck disable=SC1090,SC1091
. "$(dirname "$0")/lib/check.sh"
export HOME=$T/home CRSS_STATE=$T/state CRSS_TMUX=true CRSS_CONFIG=$T/none CRSS_NO_SYSTEMD=1
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@example.com GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@example.com
mkdir -p "$HOME" "$CRSS_STATE" "$T/work" "$T/bin"

# A name with ../ must not source or delete files outside $CRSS_STATE.
cat >"$T/outside.env" <<EOF
DIR=$T/work
SID=00000000-0000-4000-8000-000000000000
ARGS=()
ENVS=()
touch '$T/pwned'
EOF
printf 'brief\n' >"$T/outside.brief"
"$C" reap ../outside >/dev/null 2>&1; rc=$?
check "reap: path traversal name refused" [ "$rc" != 0 ]
check "reap: path traversal does not source the env file" [ ! -e "$T/pwned" ]
check "reap: path traversal does not delete files outside state" bash -c "[ -f '$T/outside.env' ] && [ -f '$T/outside.brief' ]"
"$C" reap nosuch >/dev/null 2>&1; check "reap: ordinary unknown name still refused" [ $? != 0 ]

# State files that are symlinks must not be sourced, replaced or followed.
cat >"$T/outside.env" <<EOF
DIR=$T/work
SID=00000000-0000-4000-8000-000000000000
ARGS=()
ENVS=()
touch '$T/symlinked'
EOF
ln -s "$T/outside.env" "$CRSS_STATE/sym.env"
"$C" reap sym >/dev/null 2>&1; rc=$?
check "reap: symlinked env refused" [ "$rc" != 0 ]
check "reap: symlinked env not sourced" [ ! -e "$T/symlinked" ]
check "reap: symlinked env left intact" [ -L "$CRSS_STATE/sym.env" ]
"$C" spawn sym "$T/work" >/dev/null 2>&1; rc=$?
check "spawn: symlinked env refused" [ "$rc" != 0 ]
printf 'victim\n' >"$T/victim"
ln -s "$T/victim" "$CRSS_STATE/brief.brief"
printf 'brief\n' >"$T/brief-src"
"$C" spawn brief "$T/work" --brief "$T/brief-src" >/dev/null 2>&1; rc=$?
check "spawn: brief symlink replaced atomically" bash -c "[ '$rc' = 0 ] && [ ! -L '$CRSS_STATE/brief.brief' ]"
check "spawn: brief symlink target untouched" [ "$(cat "$T/victim")" = victim ]
check "spawn: brief is private" [ "$(stat -c %a "$CRSS_STATE/brief.brief")" = 600 ]
out=$("$C" spawn 'a.b' "$T/work" 2>&1); rc=$?
check "spawn: a name with a dot is refused" bash -c '[ "$1" != 0 ] && [[ $2 == *"bad name"* ]] && [ ! -e "$3/a.b.env" ]' _ "$rc" "$out" "$CRSS_STATE"

# Ignored filenames starting with - must not be read as stat options and bypass the 2 GB guard.
mkdir -p "$T/rem.git" && git -c init.defaultBranch=main init -q --bare "$T/rem.git"
git clone -q "$T/rem.git" "$T/repo" 2>/dev/null
git -C "$T/repo" checkout -q -b main && git -C "$T/repo" commit -q --allow-empty -m init
git -C "$T/repo" push -q origin main
git -C "$T/repo" worktree add -q "$T/wt" -b session/s1
printf '%s\n' '--version' 'big' >>"$T/repo/.git/info/exclude"
touch "$T/wt/--version"
truncate -s 3G "$T/wt/big"
check "fixture: pushed worktree with ignored files ready" bash -c "[ -d '$T/wt' ] && [ -z \"\$(git -C '$T/wt' status --porcelain)\" ] && [ -z \"\$(git -C '$T/wt' log HEAD --not --remotes --oneline)\" ]"
cat >"$T/state/s1.env" <<EOF
DIR=$T/repo
WT=$T/wt
SID=00000000-0000-4000-8000-000000000000
ARGS=()
ENVS=()
EOF
printf '#!/bin/sh\ntouch "%s"\nexit 1\n' "$T/tarcalled" >"$T/bin/tar"
chmod +x "$T/bin/tar"
PATH=$T/bin:$PATH "$C" reap s1 >/dev/null 2>&1
check "reap: dash-named ignored files cannot bypass the 2 GB check" [ ! -e "$T/tarcalled" ]
check "reap: over-limit worktree kept" [ -d "$T/wt" ]

# Special files must not be read as messages or briefs: /dev/zero fills /tmp until killed.
out=$(timeout 3 "$C" send n --file /dev/zero 2>&1); rc=$?
check "send: a device file is refused without reading" [ "$rc:$out" = "2:crss: cannot read /dev/zero" ]
out=$(timeout 3 "$C" spawn sp "$T/work" --brief /dev/zero 2>&1); rc=$?
check "spawn: a device brief is refused without reading" [ "$rc:$out" = "1:crss: cannot read /dev/zero" ]

# A symlinked state lock must not truncate or append to its target.
printf 'ORIGINAL\n' >"$T/pinvictim"; ln -s "$T/pinvictim" "$CRSS_STATE/.pinned.lock"
out=$(CRSS_PINNED="$T/pinned" "$C" pin pinned1 2>&1); rc=$?
check "pin: symlinked state lock does not truncate its target" bash -c '[ "$1" != 0 ] && [ "$(cat "$2")" = ORIGINAL ] && [ -L "$3" ]' _ "$rc" "$T/pinvictim" "$CRSS_STATE/.pinned.lock"
exit $F
