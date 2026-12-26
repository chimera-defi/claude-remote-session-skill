#!/usr/bin/env bash
# scripts/install.sh: check mode reports and exits 1 without writing; --apply installs, links,
# reloads units once, and a second check is clean. Temp dirs only; systemctl is a PATH stub.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
TMP="$(mktemp -d)"; trap 'rm -rf "$TMP"' EXIT
mkdir -p "$TMP/stub"
printf '#!/bin/sh\necho "$@" >> "%s/systemctl.log"\n' "$TMP" > "$TMP/stub/systemctl"
chmod +x "$TMP/stub/systemctl"
export PATH="$TMP/stub:$PATH" CRSS_BIN_DIR="$TMP/bin" CRSS_UNIT_DIR="$TMP/units" CRSS_CLAUDE_DIR="$TMP/claude" CRSS_INSTALL_ANY_REF=1
fail() { echo "FAIL $1"; exit 1; }
if bash "$ROOT/scripts/install.sh" > "$TMP/check1" 2>/dev/null; then fail "check exits 1 when targets are missing"; fi
grep -q '^NEW crss$' "$TMP/check1" || fail "check lists NEW crss"
[[ ! -e $TMP/bin/crss ]] || fail "check writes nothing"
bash "$ROOT/scripts/install.sh" --apply > "$TMP/apply"
cmp -s "$ROOT/scripts/crss.sh" "$TMP/bin/crss" || fail "crss installed"
[[ -x $TMP/bin/bus-audit && -x $TMP/bin/crss-pr-watch && -x $TMP/bin/cf2 && -x $TMP/claude/hooks/chrome-tabs-stop/stop.py ]] || fail "renamed targets installed"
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
[[ $(readlink -f "$TMP/claude/commands/create-session.md") == "$ROOT/.claude/commands/create-session.md" ]] || fail "create-session command linked"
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
# hooks/guards: reported in both modes, never written, exit code unchanged.
G="$TMP/claude/hooks/guards"
bash "$ROOT/scripts/install.sh" --apply > "$TMP/g0"
[[ ! -e $G ]] || fail "--apply must not install guards"
grep -q '^ABSENT guards/_hook.py$' "$TMP/g0" || fail "absent guard reported"
mkdir -p "$G"
cp "$ROOT/hooks/guards/_hook.py" "$G/_hook.py"
echo '# live only' > "$G/commit-trailer-guard.py"
echo '# unknown' > "$G/live-only.py"
before=$(cd "$G" && stat -c '%n %a %Y' -- *.py && cat -- *.py)
for mode in --check --apply; do
  bash "$ROOT/scripts/install.sh" "$mode" > "$TMP/g1" 2> "$TMP/g1.err" || fail "guard drift keeps exit 0 ($mode)"
  grep -q '^same guards/_hook.py$' "$TMP/g1" || fail "same guard ($mode)"
  grep -q '^DRIFT guards/commit-trailer-guard.py$' "$TMP/g1" && grep -q '^-# live only' "$TMP/g1" || fail "guard drift shown with diff ($mode)"
  grep -q '^EXTRA guards/live-only.py$' "$TMP/g1" || fail "live-only guard reported ($mode)"
  grep -q '2 live file(s) differ' "$TMP/g1.err" || fail "guard summary ($mode)"
done
[[ $(cd "$G" && stat -c '%n %a %Y' -- *.py && cat -- *.py) == "$before" ]] || fail "--apply must leave live guards alone"
echo "ok install"
