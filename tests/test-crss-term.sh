#!/usr/bin/env bash
# crss term: a marked shell with a command typed (or run), its ssh line, the push command, and close.
set -u
ROOT=$(cd "$(dirname "$0")/.." && pwd)
# shellcheck source=tests/lib/crss-test-setup.sh
. "$ROOT/tests/lib/crss-test-setup.sh"
export CRSS_TERM_HOST=me@box CRSS_TERM_PUSH=''
term() { out=$("$C" term "$@" 2>&1); rc=$?; }
pane() { tmux -L "$SOCK" capture-pane -p -J -t "=ah_$1:"; }
mkdir -p "$T/work"
term --cwd "$T/work" "touch $T/typed"; check "prints NAME and the ssh line" [ "$rc/$out" = "0/term-1"$'\n'"ssh -t me@box tmux attach -t ah_term-1" ]
check "the command is typed" wait_for 10 'pane term-1 | grep -F "touch $T/typed" >/dev/null'
sleep 0.5; check "not run" [ ! -e "$T/typed" ]
tmux -L "$SOCK" send-keys -t =ah_term-1: Enter; check "Enter runs it" wait_for 10 '[ -e "$T/typed" ]'
printf '%s\na  b $x\n' "$(cd "$T/work" && pwd)" >"$T/want"
term --run --cwd "$T/work" "pwd >$T/ran; echo 'a  b \$x' >>$T/ran"
check "a second shell gets its own name" [ "${out%%$'\n'*}" = term-2 ]
check "--run runs it in --cwd, text unchanged" wait_for 10 'cmp -s "$T/want" "$T/ran"'
term touch "$T/a b"; check "several words keep their quoting" wait_for 10 'pane term-3 | grep -F "a\\ b" >/dev/null'; "$C" term --close term-3 >/dev/null
term; check "no command: an empty shell" [ "$rc/${out%%$'\n'*}" = 0/term-3 ]
term $'a\nb'; check "two lines are refused, nothing opened" bash -c '[ "$1" = 1 ] && ! tmux -L "$2" has-session -t =ah_term-4 2>/dev/null' _ "$rc" "$SOCK"
term --cwd "$T/nosuch" ls; check "a missing folder is refused" [ "$rc" = 1 ]
term --run; check "--run without a command is refused" [ "$rc" = 1 ]
CRSS_TERM_HOST='me@box; id' term true; check "a CRSS_TERM_HOST with shell metachars is refused" bash -c '[ "$1" = 1 ] && grep -qF "bad CRSS_TERM_HOST" <<<"$2"' _ "$rc" "$out"
printf '#!/bin/sh\nfor a; do printf "%%s|" "$a"; done >%s\n' "$T/pushed" >"$T/push"; chmod +x "$T/push"
CRSS_TERM_PUSH="$T/push --x" term --title "Log in" true; check "the push command gets NAME, title, ssh line" [ "$(<"$T/pushed")" = '--x|term-4|Log in|ssh -t me@box tmux attach -t ah_term-4|' ]
CRSS_TERM_PUSH=false term true; check "a failed push: exit 1, says the shell is open" bash -c '[ "$1" = 1 ] && grep -qF "term-5 is open" <<<"$2"' _ "$rc" "$out"
CRSS_TERM_PUSH=' ' term true; check "a whitespace-only push: exit 1, says the shell is open, runs no command named for the shell" bash -c '[ "$1" = 1 ] && grep -qF "term-6 is open, but the push command is empty" <<<"$2" && ! grep -qF "unbound variable" <<<"$2" && ! grep -qF "command not found" <<<"$2"' _ "$rc" "$out"
term --close term-1; check "--close closes it" bash -c '[ "$1" = 0 ] && ! tmux -L "$2" has-session -t =ah_term-1 2>/dev/null' _ "$rc" "$SOCK"
tmux -L "$SOCK" new-session -d -s ah_other 'sleep 600'
term --close other; check "--close leaves other sessions alone" bash -c '[ "$1" = 1 ] && tmux -L "$2" has-session -t =ah_other' _ "$rc" "$SOCK"
[ "$F" = 0 ] && echo "ALL PASS"
exit "$F"
