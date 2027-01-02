#!/usr/bin/env bash
# One command for the CLAUDE.md "Deploying" table: diff each deployable against its
# installed copy, then install only on --apply. Never enables or starts units.
#   scripts/install.sh            check: print same/UPDATE/NEW (+ diff), exit 1 if anything differs
#   scripts/install.sh --apply    install what differs; units -> daemon-reload only
# hooks/guards installs like any other deployable once tested, reviewed and merged: a live guard that
# differs is backed up dated under the crss state folder and updated (UPDATE, or UPDATED once done, guards/NAME (backup PATH));
# ABSENT (also needs a settings.json entry) and live-only EXTRA stay report-only; a live-only patch prints
# LIVE-PATCH guards/NAME and exits 1 in both modes. Check mode writes nothing.
# Overrides for tests: CRSS_BIN_DIR, CRSS_UNIT_DIR, CRSS_CLAUDE_DIR, CRSS_GITHOOKS_DIR, CRSS_INSTALL_ANY_REF=1.
set -euo pipefail
ROOT="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"
git() { command git -c core.fsmonitor=false -c core.hooksPath=/dev/null -c log.showSignature=false "$@"; } # do not run repo config hooks/helpers
BIN="${CRSS_BIN_DIR:-$HOME/.local/bin}"
UNITS="${CRSS_UNIT_DIR:-${XDG_CONFIG_HOME:-$HOME/.config}/systemd/user}"
CLAUDE_DIR="${CRSS_CLAUDE_DIR:-$HOME/.claude}"
GITHOOKS="${CRSS_GITHOOKS_DIR:-$HOME/.local/share/crss/githooks}"
apply=0
case "${1:-}" in
  --apply) apply=1 ;;
  ''|--check) ;;
  *) echo "usage: $0 [--check|--apply]" >&2; exit 2 ;;
esac
if (( apply )) && [[ ${CRSS_INSTALL_ANY_REF:-0} != 1 ]]; then
  # Deploy only what is on origin/main (CLAUDE.md: canonical checkout must reflect origin/main).
  head=$(git -C "$ROOT" rev-parse HEAD)
  main=$(git -C "$ROOT" rev-parse origin/main 2>/dev/null || true)
  if [[ $head != "$main" ]]; then
    echo "refusing --apply: HEAD ${head:0:7} is not origin/main ${main:0:7} (CRSS_INSTALL_ANY_REF=1 overrides)" >&2
    exit 3
  fi
  # A dirty tree at origin/main would deploy uncommitted edits.
  if ! git -C "$ROOT" diff --quiet HEAD -- || [ -n "$(git -C "$ROOT" --no-optional-locks status --porcelain --untracked-files=all -- scripts agents systemd hooks)" ]; then
    echo "refusing --apply: uncommitted changes in $ROOT (CRSS_INSTALL_ANY_REF=1 overrides)" >&2
    exit 3
  fi
fi
differs=0 units_changed=0 guards_refused=0 stamp=$(date +%Y%m%d-%H%M%S)
refuse_target() {  # path install|link
  local dst=$1 action=${2:-install}
  if [[ -d $dst && ! -L $dst ]]; then
    echo "install: $dst is a directory; refusing to $action into it" >&2
    exit 2
  fi
  if [[ -e $dst && ! -d $dst && ! -f $dst ]]; then
    echo "install: $dst is not a regular file; refusing to $action over it" >&2
    exit 2
  fi
}
one() {  # source target mode
  local src=$1 dst=$2 mode=$3 name=${2##*/} curmode=''
  refuse_target "$dst" install
  if [[ -e $dst || -L $dst ]]; then
    curmode=''
    if [[ ! -L $dst ]]; then curmode=$(stat -c %a -- "$dst" 2>/dev/null || true); fi
    if [[ ! -L $dst && -f $dst && $curmode == "$mode" ]] && cmp -s -- "$src" "$dst"; then
      printf 'same %s\n' "$name"; return
    fi
    printf 'UPDATE %s\n' "$name"
    [[ -L $dst ]] || diff -u -- "$dst" "$src" || true
  else
    printf 'NEW %s\n' "$name"
  fi
  differs=1
  [[ $dst == "$UNITS"/* ]] && units_changed=1
  if (( apply )); then
    [[ -L $dst ]] && rm -f -- "$dst"
    install -D -m "$mode" -- "$src" "$dst"
  fi
  return 0
}
# A live hook is replaced only when its content is a version this repo had; anything else is somebody's own patch.
checked() {  # source target label repo-path...
  local f=$1 dst=$2 label=$3 past bk base verb=UPDATE live_mode
  shift 3
  refuse_target "$dst" install
  if [[ ! -L $dst ]] && cmp -s -- "$f" "$dst"; then printf 'same %s\n' "$label"; return; fi
  bk=${CRSS_STATE:-${XDG_STATE_HOME:-$HOME/.local/state}/crss}/guards-backup/$stamp
  (( ! apply )) || verb=UPDATED
  base=$(git -C "$ROOT" rev-parse -q --verify origin/main) || base=HEAD
  past=$(git -C "$ROOT" rev-list --objects "$base" -- "$@")
  if [[ ! -L $dst ]] && ! grep -q "^$(git hash-object --no-filters -- "$dst") " <<<"$past"; then
    printf 'LIVE-PATCH %s\n' "$label"; [[ -L $dst ]] || diff -u -- "$dst" "$f" || true; guards_refused=1; return
  fi
  printf '%s %s (backup %s)\n' "$verb" "$label" "$bk/${dst##*/}"
  [[ -L $dst ]] || diff -u -- "$dst" "$f" || true
  differs=1
  if (( apply )); then
    (umask 077; mkdir -p -- "$bk"); live_mode=$(stat -Lc %a -- "$dst" 2>/dev/null || true)
    if [[ -L $dst ]]; then live_mode=$(stat -c %a -- "$f"); fi
    install -m "$live_mode" -- "$f" "$dst.new.$$"
    # the backup is the live file itself where a hard link works, so an edit saved during this run is in it;
    # the rename means no session ever runs a half-written guard; a symlink target is never linked or read
    if [[ -L $dst ]]; then cp -P -- "$dst" "$bk/${dst##*/}"; else ln -L -- "$dst" "$bk/${dst##*/}" 2>/dev/null || cp -p -- "$dst" "$bk/${dst##*/}"; fi
    mv -fT -- "$dst.new.$$" "$dst"
  fi
}
guards() {
  local src=$ROOT/hooks/guards dst=$CLAUDE_DIR/hooks/guards f n
  local stop=$CLAUDE_DIR/hooks/end-turn/end-turn.py
  # end-turn is the one Stop hook, in its own folder; its history includes the name it was moved from
  if [[ -L $stop ]] || { [[ -f $stop ]] && ! cmp -s -- "$src/end-turn.py" "$stop"; }; then
    checked "$src/end-turn.py" "$stop" end-turn.py hooks/guards/end-turn.py hooks/chrome-tabs-stop.py
  else
    one "$src/end-turn.py" "$stop" 755
  fi
  for f in "$src"/*.py; do
    n=${f##*/}
    [[ $n != end-turn.py ]] || continue
    if [[ ! -e $dst/$n && ! -L $dst/$n ]]; then printf 'ABSENT guards/%s\n' "$n"; continue; fi
    checked "$f" "$dst/$n" "guards/$n" "hooks/guards/$n"
  done
  for f in "$dst"/*.py; do
    n=${f##*/}
    [[ ! -e $f || -e $src/$n ]] || printf 'EXTRA guards/%s\n' "$n"
  done
  if (( guards_refused )); then echo "hooks/guards: LIVE-PATCH files have changes this repo never had and were left alone; land them in the repo first" >&2; fi
}
cmd_link() {  # .claude/commands/create-session.md symlink
  local rel=.claude/commands/create-session.md dst=$CLAUDE_DIR/commands/create-session.md src common
  src=$ROOT/$rel
  # a linked worktree can be removed right after the install: link to the main checkout's copy instead
  common=$(git -C "$ROOT" rev-parse --path-format=absolute --git-common-dir 2>/dev/null) || common=
  if [[ $common == */.git ]]; then src=${common%/.git}/$rel; fi
  if [[ ! -f $src ]]; then printf 'SKIP commands/create-session.md: not in the main checkout, pull it first\n'; return; fi
  refuse_target "$dst" link
  if [[ $dst -ef $src || ( ! -L $dst && $dst -ef $ROOT/$rel ) ]]; then  # linked, or commands/ itself is the repo's folder
    printf 'same commands/create-session.md\n'; return
  fi
  if [[ -e $dst && ! -L $dst ]]; then  # a person's own file: shown, never replaced
    printf 'KEEP commands/create-session.md: a regular file, not a link to the repo\n'
    diff -- "$dst" "$src" || true
    return
  fi
  printf 'LINK commands/create-session.md -> .claude/commands/create-session.md\n'; differs=1
  (( apply )) && { (umask 077; mkdir -p -- "$CLAUDE_DIR/commands"); rm -f -- "$dst"; ln -sT -- "$src" "$dst"; }
  return 0
}
link() {  # name -> crss-compat
  local dst=$BIN/$1
  refuse_target "$dst" link
  if [[ -L $dst && $(readlink -- "$dst") == crss-compat ]]; then printf 'same %s\n' "$1"; return; fi
  printf 'LINK %s -> crss-compat\n' "$1"; differs=1
  (( apply )) && ln -sfn crss-compat "$dst"
  return 0
}
one "$ROOT/scripts/crss-records.py" "$BIN/crss-records" 755 # before crss, which will not run without it
one "$ROOT/scripts/crss.sh" "$BIN/crss" 755
one "$ROOT/scripts/suggest-next.py" "$BIN/suggest-next" 755
one "$ROOT/scripts/bus-audit.py" "$BIN/bus-audit" 755
one "$ROOT/scripts/crss-ledger.py" "$BIN/crss-ledger" 755
one "$ROOT/scripts/costate" "$BIN/costate" 755
one "$ROOT/scripts/coland" "$BIN/coland" 755
one "$ROOT/scripts/crss-compat.sh" "$BIN/crss-compat" 755
for n in new-session session-send session-handoff session-doctor session-preserve; do link "$n"; done
one "$ROOT/scripts/workspace-audit.py" "$BIN/crss-workspace-audit" 755
one "$ROOT/scripts/pr-watch.py" "$BIN/crss-pr-watch" 755
one "$ROOT/scripts/rook-report.py" "$BIN/rook-report" 755
one "$ROOT/scripts/cf2.py" "$BIN/cf2" 755
one "$ROOT/scripts/owner-live" "$BIN/owner-live" 755
one "$ROOT/scripts/whoowns" "$BIN/whoowns" 755
one "$ROOT/scripts/asks.py" "$BIN/asks" 755
shopt -s nullglob
for f in "$ROOT"/systemd/*.service "$ROOT"/systemd/*.timer; do one "$f" "$UNITS/${f##*/}" 644; done
for f in "$ROOT"/agents/*.md; do one "$f" "$CLAUDE_DIR/agents/${f##*/}" 644; done
# The shared git hook: one script, linked under each hook name git looks for. Turning it on is a one-time
# git config (CLAUDE.md "Deploying"), not done here.
githooks() {
  local n dst
  one "$ROOT/hooks/git/strip-session-links.py" "$GITHOOKS/strip-session-links.py" 644
  one "$ROOT/hooks/git/dispatch" "$GITHOOKS/dispatch" 755
  # not push-to-checkout, reference-transaction and the like: an empty stand-in changes what git does there
  for n in applypatch-msg pre-applypatch post-applypatch pre-commit pre-merge-commit prepare-commit-msg commit-msg \
    post-commit pre-rebase post-checkout post-merge pre-push pre-receive update post-receive post-update \
    pre-auto-gc post-rewrite sendemail-validate; do
    dst=$GITHOOKS/$n
    refuse_target "$dst" link
    [[ -L $dst && $(readlink -- "$dst") == dispatch ]] && continue
    printf 'LINK githooks/%s -> dispatch\n' "$n"; differs=1
    if (( apply )); then ln -sfn dispatch "$dst"; fi
  done
}
githooks
cmd_link
if (( apply && units_changed )) && command -v systemctl >/dev/null 2>&1; then
  systemctl --user daemon-reload
fi
guards  # last: a problem here must not skip the reload above
if (( guards_refused )); then exit 1; fi
if (( ! apply && differs )); then
  echo "deployed copies differ from $(git -C "$ROOT" rev-parse --short HEAD); if a diff shows deployed-only changes, land them in the repo first, then rerun with --apply" >&2
  exit 1
fi
