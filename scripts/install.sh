#!/usr/bin/env bash
# One command for the CLAUDE.md "Deploying" table: diff each deployable against its
# installed copy, then install only on --apply. Never enables or starts units.
#   scripts/install.sh            check: print same/UPDATE/NEW (+ diff), exit 1 if anything differs
#   scripts/install.sh --apply    install what differs; units -> daemon-reload only
# hooks/guards installs like any other deployable once tested, reviewed and merged: a live guard that
# differs is backed up dated under the crss state folder and updated (UPDATED guards/NAME (backup PATH));
# ABSENT (also needs a settings.json entry) and live-only EXTRA stay report-only; a live-only patch prints
# LIVE-PATCH guards/NAME and exits 1 in both modes. Check mode writes nothing.
# Overrides for tests: CRSS_BIN_DIR, CRSS_UNIT_DIR, CRSS_CLAUDE_DIR, CRSS_INSTALL_ANY_REF=1.
set -euo pipefail
ROOT="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"
git() { command git -c core.fsmonitor=false -c core.hooksPath=/dev/null -c log.showSignature=false "$@"; } # do not run repo config hooks/helpers
BIN="${CRSS_BIN_DIR:-$HOME/.local/bin}"
UNITS="${CRSS_UNIT_DIR:-${XDG_CONFIG_HOME:-$HOME/.config}/systemd/user}"
CLAUDE_DIR="${CRSS_CLAUDE_DIR:-$HOME/.claude}"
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
differs=0 units_changed=0 guards_refused=0
one() {  # source target mode
  local src=$1 dst=$2 mode=$3 name=${2##*/} curmode=''
  if [[ -d $dst && ! -L $dst ]]; then
    echo "install: $dst is a directory; refusing to install into it" >&2
    exit 2
  fi
  if [[ -e $dst || -L $dst ]]; then
    curmode=$(stat -c %a -- "$dst" 2>/dev/null || true)
    if [[ ! -L $dst && -f $dst && $curmode == "$mode" ]] && cmp -s -- "$src" "$dst"; then
      printf 'same %s\n' "$name"; return
    fi
    printf 'UPDATE %s\n' "$name"
    diff -u -- "$dst" "$src" || true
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
report_guards() {  # safety hooks for every session: installed like any other deployable once the change is
  # tested, reviewed and merged; a live-only patch is refused until it is landed in the repo
  local src=$ROOT/hooks/guards dst=$CLAUDE_DIR/hooks/guards f n drift=0 livepatch=0
  local state="${CRSS_STATE:-${XDG_STATE_HOME:-$HOME/.local/state}/crss}"
  local base; base=$(git -C "$ROOT" rev-parse --verify -q origin/main 2>/dev/null) || base=$(git -C "$ROOT" rev-parse --verify -q main)
  local bkroot; bkroot="$state/guards-backup/$(date +%Y%m%d-%H%M%S)"
  for f in "$src"/*.py; do
    n=${f##*/}
    if [[ ! -e $dst/$n ]]; then printf 'ABSENT guards/%s\n' "$n"; continue; fi  # report-only: also needs a settings.json entry, never installed here
    if cmp -s -- "$f" "$dst/$n"; then printf 'same guards/%s\n' "$n"; continue; fi
    local liveblob pastb c b
    liveblob=$(git hash-object -- "$dst/$n" 2>/dev/null || true)
    pastb=''
    while read -r c; do b=$(git -C "$ROOT" rev-parse -q --verify "$c:hooks/guards/$n" 2>/dev/null) || continue; pastb+="$b"$'\n'; done < <(git -C "$ROOT" rev-list "$base" -- "hooks/guards/$n" 2>/dev/null)
    if [[ -n $liveblob ]] && ! grep -qxF -- "$liveblob" <<<"$pastb"; then
      printf 'LIVE-PATCH guards/%s\n' "$n"; livepatch=$((livepatch + 1)); continue
    fi
    local curmode mode; curmode=$(stat -c %a -- "$dst/$n" 2>/dev/null || true); mode=755
    [[ $curmode == 755 || -z $curmode ]] || mode=$curmode
    printf 'UPDATED guards/%s (backup %s/%s)\n' "$n" "$bkroot" "$n"
    diff -u -- "$dst/$n" "$f" || true
    drift=$((drift + 1)); differs=1
    if (( apply )); then
      mkdir -p -- "$bkroot"
      cp -p -- "$dst/$n" "$bkroot/$n"
      [[ -L $dst/$n ]] && rm -f -- "$dst/$n"
      install -D -m "$mode" -- "$f" "$dst/$n"
    fi
  done
  for f in "$dst"/*.py; do
    n=${f##*/}
    [[ -e $src/$n ]] || printf 'EXTRA guards/%s\n' "$n"  # report-only: live-only file, never installed or removed here
  done
  if (( drift )); then echo "hooks/guards: $drift live file(s) updated from the repo" >&2; fi
  if (( livepatch )); then echo "hooks/guards: live-only patch above; land it in the repo first" >&2; guards_refused=1; fi
}
cmd_link() {  # .claude/commands/create-session.md symlink
  local dst=$CLAUDE_DIR/commands/create-session.md src=$ROOT/.claude/commands/create-session.md
  if [[ -d $dst && ! -L $dst ]]; then
    echo "install: $dst is a directory; refusing to link into it" >&2
    exit 2
  fi
  if [[ $dst -ef $src ]]; then  # linked, or commands/ itself is the repo's folder
    printf 'same commands/create-session.md\n'; return
  fi
  if [[ -e $dst && ! -L $dst ]]; then  # a person's own file: shown, never replaced
    printf 'KEEP commands/create-session.md: a regular file, not a link to the repo\n'
    diff -- "$dst" "$src" || true
    return
  fi
  printf 'LINK commands/create-session.md -> .claude/commands/create-session.md\n'; differs=1
  (( apply )) && { mkdir -p -- "$CLAUDE_DIR/commands"; rm -f -- "$dst"; ln -sT -- "$src" "$dst"; }
  return 0
}
link() {  # name -> crss-compat
  local dst=$BIN/$1
  if [[ -d $dst && ! -L $dst ]]; then
    echo "install: $dst is a directory; refusing to link into it" >&2
    exit 2
  fi
  if [[ -L $dst && $(readlink -- "$dst") == crss-compat ]]; then printf 'same %s\n' "$1"; return; fi
  printf 'LINK %s -> crss-compat\n' "$1"; differs=1
  (( apply )) && ln -sfn crss-compat "$dst"
  return 0
}
one "$ROOT/scripts/crss.sh" "$BIN/crss" 755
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
one "$ROOT/scripts/asks.py" "$BIN/asks" 755
one "$ROOT/hooks/chrome-tabs-stop.py" "$CLAUDE_DIR/hooks/chrome-tabs-stop/stop.py" 755
shopt -s nullglob
for f in "$ROOT"/systemd/*.service "$ROOT"/systemd/*.timer; do one "$f" "$UNITS/${f##*/}" 644; done
for f in "$ROOT"/agents/*.md; do one "$f" "$CLAUDE_DIR/agents/${f##*/}" 644; done
cmd_link
report_guards
if (( apply && units_changed )) && command -v systemctl >/dev/null 2>&1; then
  systemctl --user daemon-reload
fi
if (( guards_refused )); then exit 1; fi  # after daemon-reload, so units written above still reload
if (( ! apply && differs )); then
  echo "deployed copies differ from $(git -C "$ROOT" rev-parse --short HEAD); if a diff shows deployed-only changes, land them in the repo first, then rerun with --apply" >&2
  exit 1
fi
