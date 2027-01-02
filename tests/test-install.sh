#!/usr/bin/env bash
# scripts/install.sh: check mode reports and exits 1 without writing; --apply installs, links,
# reloads units once, and a second check is clean. Temp dirs only; systemctl is a PATH stub.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
TMP="$(mktemp -d)"; trap 'rm -rf "$TMP"' EXIT
mkdir -p "$TMP/stub"
printf '#!/bin/sh\necho "$@" >> "%s/systemctl.log"\n' "$TMP" > "$TMP/stub/systemctl"
chmod +x "$TMP/stub/systemctl"
export PATH="$TMP/stub:$PATH" CRSS_BIN_DIR="$TMP/bin" CRSS_UNIT_DIR="$TMP/units" CRSS_CLAUDE_DIR="$TMP/claude" CRSS_GITHOOKS_DIR="$TMP/githooks" CRSS_INSTALL_ANY_REF=1 CRSS_STATE="$TMP/state"
fail() { echo "FAIL $1"; exit 1; }
if bash "$ROOT/scripts/install.sh" > "$TMP/check1" 2>/dev/null; then fail "check exits 1 when targets are missing"; fi
grep -q '^NEW crss$' "$TMP/check1" || fail "check lists NEW crss"
[[ ! -e $TMP/bin/crss ]] || fail "check writes nothing"
bash "$ROOT/scripts/install.sh" --apply > "$TMP/apply"
cmp -s "$ROOT/scripts/crss.sh" "$TMP/bin/crss" || fail "crss installed"
[[ -x $TMP/bin/bus-audit && -x $TMP/bin/crss-pr-watch && -x $TMP/bin/cf2 && -x $TMP/claude/hooks/end-turn/end-turn.py ]] || fail "renamed targets installed"
[[ $(readlink "$TMP/bin/session-send") == crss-compat ]] || fail "compat symlink"
[[ $(grep -c daemon-reload "$TMP/systemctl.log") == 1 ]] || fail "one daemon-reload"
! grep -qE 'enable|start' "$TMP/systemctl.log" || fail "never enables or starts units"
bash "$ROOT/scripts/install.sh" > "$TMP/check2" || fail "clean after apply"
! grep -qE '^(NEW|UPDATE|LINK) ' "$TMP/check2" || fail "clean after apply"
echo '# local edit' >> "$TMP/bin/rook-report"
if bash "$ROOT/scripts/install.sh" > "$TMP/check3" 2>/dev/null; then fail "drift exits 1"; fi
grep -q '^UPDATE rook-report$' "$TMP/check3" && grep -q '^-# local edit' "$TMP/check3" || fail "drift shows deployed-only line"
if CRSS_INSTALL_ANY_REF=0 bash "$ROOT/scripts/install.sh" --apply >/dev/null 2>&1; then
  [[ $(git -C "$ROOT" rev-parse HEAD) == "$(git -C "$ROOT" rev-parse origin/main 2>/dev/null)" ]] || fail "apply off origin/main refused"
fi
[[ -L $TMP/claude/commands/create-session.md && -f $TMP/claude/commands/create-session.md ]] || fail "create-session command linked"
# applied from a temporary worktree, the link goes to the main checkout and outlives the worktree
git clone -q "$ROOT" "$TMP/repo"; git -C "$TMP/repo" worktree add -q --detach "$TMP/wt" HEAD
cp "$ROOT/scripts/install.sh" "$TMP/wt/scripts/install.sh"
for n in 1 2; do CRSS_CLAUDE_DIR="$TMP/claude-wt" bash "$TMP/wt/scripts/install.sh" --apply > "$TMP/wt$n"; done
mv "$TMP/repo/.claude/commands/create-session.md" "$TMP/held"
CRSS_CLAUDE_DIR="$TMP/claude-no" bash "$TMP/wt/scripts/install.sh" --apply > "$TMP/wt3"
grep -q '^SKIP commands/create-session.md' "$TMP/wt3" && [[ ! -L $TMP/claude-no/commands/create-session.md ]] || fail "no link into a worktree when the main checkout lacks the file"
mv "$TMP/held" "$TMP/repo/.claude/commands/create-session.md"
git -C "$TMP/repo" worktree remove --force "$TMP/wt"
[[ $(readlink "$TMP/claude-wt/commands/create-session.md") == "$(cd "$TMP/repo" && pwd -P)/.claude/commands/create-session.md" ]] || fail "link from a worktree goes to the main checkout"
grep -q '^same commands/create-session.md' "$TMP/wt2" || fail "second apply from a worktree is clean"
# a person's own command file is reported and kept; a commands/ that is the repo's folder is left alone
D="$TMP/claude/commands"
rm -f "$D/create-session.md"; echo mine > "$D/create-session.md"
bash "$ROOT/scripts/install.sh" --apply > "$TMP/own"
grep -q '^KEEP commands/create-session.md' "$TMP/own" && [[ $(cat "$D/create-session.md") == mine ]] || fail "own command file kept"
rm -f "$D/create-session.md"; rmdir "$D"
ln -s "$ROOT/.claude/commands" "$D"
bash "$ROOT/scripts/install.sh" --apply > "$TMP/own"
grep -q '^same commands/create-session.md' "$TMP/own" && [[ ! -L $ROOT/.claude/commands/create-session.md ]] || fail "repo's own command file kept"
rm -f "$D"; bash "$ROOT/scripts/install.sh" --apply > /dev/null
# a directory where a file belongs is refused and kept
rm -f "$TMP/bin/costate"; mkdir "$TMP/bin/costate"; echo keep > "$TMP/bin/costate/f"
if bash "$ROOT/scripts/install.sh" --apply > /dev/null 2> "$TMP/dir.err"; then fail "directory target refused"; fi
grep -q 'is a directory; refusing' "$TMP/dir.err" && [[ $(ls "$TMP/bin/costate") == f ]] || fail "directory target left alone"
rm -f "$TMP/bin/costate/f"; rmdir "$TMP/bin/costate"
# hooks/guards: absent stays report-only; drift is backed up and updated on --apply; a live-only
# patch is refused; check mode writes nothing.
G="$TMP/claude/hooks/guards"
bash "$ROOT/scripts/install.sh" --apply > "$TMP/g0"
[[ ! -e $G ]] || fail "--apply must not install absent guards"
grep -q '^ABSENT guards/_hook.py$' "$TMP/g0" || fail "absent guard reported"
mkdir -p "$G"
cp "$ROOT/hooks/guards/swarm-status-hint.py" "$G/swarm-status-hint.py"
oldrev=$(git -C "$ROOT" rev-list origin/main -- hooks/guards/_hook.py 2>/dev/null | tail -n1 || true); [[ -n $oldrev ]] || oldrev=$(git -C "$ROOT" rev-list main -- hooks/guards/_hook.py | tail -n1)
git -C "$ROOT" show "$oldrev:hooks/guards/_hook.py" > "$G/_hook.py"
chmod 644 "$G/_hook.py"
printf '# live only patch\n' >> "$G/swarm-status-hint.py"
echo '# unknown' > "$G/live-only.py"
snap() { (cd "$G" && stat -c '%n %a' -- *.py && cat -- *.py); }
before=$(snap)
if bash "$ROOT/scripts/install.sh" --check > "$TMP/g1" 2> "$TMP/g1.err"; then fail "check exits nonzero on guard changes"; fi
grep -q "^UPDATE guards/_hook.py (backup " "$TMP/g1" || fail "drift listed with its backup path (check)"
grep -q '^EXTRA guards/live-only.py$' "$TMP/g1" || fail "live-only guard reported (check)"
grep -q '^LIVE-PATCH guards/swarm-status-hint.py$' "$TMP/g1" || fail "live patch reported (check)"
[[ $(snap) == "$before" ]] || fail "check writes nothing"
[[ ! -e $TMP/state ]] || fail "check writes no backup"
if bash "$ROOT/scripts/install.sh" --apply > "$TMP/g2" 2> "$TMP/g2.err"; then fail "live patch refused (apply)"; fi
grep -q '^LIVE-PATCH guards/swarm-status-hint.py$' "$TMP/g2" || fail "live patch printed (apply)"
cmp -s "$ROOT/hooks/guards/_hook.py" "$G/_hook.py" || fail "drift updated live guard"
[[ $(stat -c %a "$G/_hook.py") == 644 ]] || fail "live guard mode kept"
[[ $(cat "$G/swarm-status-hint.py") == *"# live only patch" ]] || fail "live patch guard untouched"
[[ $(cat "$G/live-only.py") == '# unknown' ]] || fail "extra guard untouched"
bk=$(find "$TMP/state" -name _hook.py | head -n1)
[[ -n $bk ]] || fail "backup kept"
git -C "$ROOT" show "$oldrev:hooks/guards/_hook.py" | cmp -s - "$bk" || fail "backup holds the live file"
cp "$ROOT/hooks/guards/swarm-status-hint.py" "$G/swarm-status-hint.py"
rm -f "$G/live-only.py"
bash "$ROOT/scripts/install.sh" --check > "$TMP/g3" || fail "clean after landed patch"
grep -q '^same guards/swarm-status-hint.py$' "$TMP/g3" || fail "same guard (check)"
! grep -qE '^(NEW|UPDATE|LINK|UPDATED|EXTRA|LIVE-PATCH) ' "$TMP/g3" || fail "clean after landed patch lists nothing"
# the end-turn Stop hook: an older repo version (the name it moved from) is backed up and updated,
# a locally patched one is left alone
S="$TMP/claude/hooks/end-turn/end-turn.py"
oldhook=$(git -C "$ROOT" log origin/main -1 --format=%H --diff-filter=AM -- hooks/chrome-tabs-stop.py)
git -C "$ROOT" show "$oldhook:hooks/chrome-tabs-stop.py" > "$S"
rm -rf "$TMP/state"
bash "$ROOT/scripts/install.sh" --apply > "$TMP/s1"
grep -q '^UPDATED end-turn.py (backup ' "$TMP/s1" || fail "old Stop hook updated with a backup"
cmp -s "$ROOT/hooks/guards/end-turn.py" "$S" || fail "Stop hook updated"
bk=$(find "$TMP/state" -name end-turn.py | head -n1)
[[ -n $bk ]] && git -C "$ROOT" show "$oldhook:hooks/chrome-tabs-stop.py" | cmp -s - "$bk" || fail "Stop hook backup holds the live file"
echo '# live only patch' >> "$S"
if bash "$ROOT/scripts/install.sh" --apply > "$TMP/s2" 2>/dev/null; then fail "patched Stop hook refused"; fi
grep -q '^LIVE-PATCH end-turn.py$' "$TMP/s2" && grep -q '^# live only patch$' "$S" || fail "patched Stop hook left alone"
# a special file (not a regular file, symlink, or directory) is refused without reading it
rm -f "$TMP/bin/costate"; mkfifo "$TMP/bin/costate"
if timeout 5 bash "$ROOT/scripts/install.sh" --check > /dev/null 2> "$TMP/fifo.err"; then fail "FIFO target refused"; fi
grep -q 'is not a regular file; refusing' "$TMP/fifo.err" && [[ -p $TMP/bin/costate ]] || fail "FIFO target left alone"
rm -f "$TMP/bin/costate"
# a symlink to a FIFO is also refused before it is read
mkfifo "$TMP/fifo"; ln -s "$TMP/fifo" "$TMP/bin/costate"
if timeout 5 bash "$ROOT/scripts/install.sh" --check > /dev/null 2> "$TMP/fifo.err"; then fail "FIFO symlink target refused"; fi
grep -q 'is not a regular file; refusing' "$TMP/fifo.err" && [[ -L $TMP/bin/costate ]] || fail "FIFO symlink target left alone"
rm -f "$TMP/bin/costate" "$TMP/fifo"
# a permissive umask must not make the commands dir or guard backups group/world-writable
U="$TMP/umask"; mkdir -p "$U/claude/hooks/guards"
git -C "$ROOT" show "$oldrev:hooks/guards/_hook.py" > "$U/claude/hooks/guards/_hook.py"
(umask 000; CRSS_BIN_DIR="$U/bin" CRSS_UNIT_DIR="$U/units" CRSS_CLAUDE_DIR="$U/claude" CRSS_GITHOOKS_DIR="$U/githooks" CRSS_STATE="$U/state" \
  bash "$ROOT/scripts/install.sh" --apply > /dev/null)
[[ $(stat -c %a "$U/claude/commands") == 700 ]] || fail "commands dir follows permissive umask"
bkdir=$(find "$U/state/guards-backup" -mindepth 1 -maxdepth 1 -type d | head -n1)
[[ -n $bkdir && $(stat -c %a "$bkdir") == 700 ]] || fail "guard backup dir follows permissive umask"
echo "ok install"
