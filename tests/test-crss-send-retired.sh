#!/usr/bin/env bash
# crss send: a retired (unknown or down) seat redirects one step to a live successor named in the registry.
set -uo pipefail
# shellcheck disable=SC1091
# shellcheck source=tests/lib/crss-test-setup.sh
. "$(dirname "$0")/lib/crss-test-setup.sh"

"$C" spawn live1 "$T/work" >/dev/null
"$C" spawn live2 "$T/work" >/dev/null
"$C" spawn dead "$T/work" >/dev/null
idle live1; idle live2; idle dead
tmux -L "$SOCK" kill-session -t =ah_dead

owners=$T/owners.json
export CRSS_MAILBOX_OWNERS=$owners
printf '%s\n' '{"mailboxes":[{"mailbox":"old","successor":"live1"},{"mailbox":"off","successor":"dead"}],"aliases":{"aliasold":"live1","live1":"live2","old2":"live1","hop":"old2","bad name":"live1"},"unregistered":{}}' >"$owners"

out=$("$C" send old hello 2>"$T/err"); rc=$?
check "retired unknown: delivered to successor and one stderr line" bash -c '[ "$2" = 0 ] && [ "$1" = delivered ] && [ "$(cat "$3")" = "crss: old is retired, sent to live1" ]' _ "$out" "$rc" "$T/err"
check "retired unknown: successor got the text" grep -qx '"hello"' "$FAKE_LOG"

idle live1 # a busy seat answers queued, not delivered
out=$("$C" send aliasold via-alias 2>"$T/err"); rc=$?
check "retired alias: delivered to successor and one stderr line" bash -c '[ "$2" = 0 ] && [ "$1" = delivered ] && [ "$(cat "$3")" = "crss: aliasold is retired, sent to live1" ]' _ "$out" "$rc" "$T/err"

out=$("$C" send off hi 2>"$T/err"); rc=$?
check "successor down: refused as before, no redirect line" bash -c '[ "$2" = 2 ] && ! grep -q retired "$3"' _ "$out" "$rc" "$T/err"

out=$("$C" send nobody hi 2>"$T/err"); rc=$?
check "no entry: refused as before" bash -c '[ "$2" = 2 ] && ! grep -q retired "$3"' _ "$out" "$rc" "$T/err"

idle live1
out=$("$C" send live1 live-msg 2>"$T/err"); rc=$?
check "live name: never redirected, stderr empty" bash -c '[ "$2" = 0 ] && [ "$1" = delivered ] && [ ! -s "$3" ]' _ "$out" "$rc" "$T/err"

out=$("$C" send hop hi 2>"$T/err"); rc=$?
check "one step only: no chain following" bash -c '[ "$2" = 2 ] && ! grep -q retired "$3"' _ "$out" "$rc" "$T/err"

out=$("$C" send "bad name" hi 2>"$T/err"); rc=$?
check "invalid name with an entry: refused, not redirected" bash -c '[ "$2" = 2 ] && ! grep -q retired "$3"' _ "$out" "$rc" "$T/err"

out=$("$C" send dead down-msg 2>"$T/err"); rc=$?
check "down name with no successor: same down error" bash -c '[ "$2" = 2 ] && grep -q "dead is down" "$3" && ! grep -q retired "$3"' _ "$out" "$rc" "$T/err"

exit $F
