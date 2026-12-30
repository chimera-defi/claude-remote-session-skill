#!/usr/bin/env bash
# One name list: titles, registry old names and older dated names resolve to the live session.
set -uo pipefail
# shellcheck disable=SC1091
# shellcheck source=tests/lib/crss-test-setup.sh
. "$(dirname "$0")/lib/crss-test-setup.sh"
export CRSS_MAILBOX_OWNERS=$T/owners.json
printf '%s\n' '{"mailboxes":[],"aliases":{"oldname":"solo-1226"}}' >"$CRSS_MAILBOX_OWNERS"
"$C" spawn solo-1226 "$T/work" --title "Solo desk, fresh" >/dev/null
"$C" spawn twin-1224 "$T/work" >/dev/null
"$C" spawn twin-1226 "$T/work" >/dev/null
"$C" spawn twin-desk "$T/work" >/dev/null
r() { "$C" resolve "$1" 2>/dev/null || echo "none:$?"; }
is() { check "$1 -> $2" [ "$(r "$1")" = "$2" ]; }
is solo-1226 solo-1226
is solo-1214 solo-1226
is solo solo-1226
is oldname solo-1226
is "solo desk, FRESH" solo-1226
is twin-1201 none:2
is twin-desk twin-desk
is nothing-here none:2
idle solo-1226
out=$("$C" send solo-1214 by-old-name 2>"$T/err"); rc=$?
check "send to an older dated name reaches the live session and says so" [ "$rc/$out/$(cat "$T/err")" = "0/delivered/crss: solo-1214 is solo-1226 now, sent there" ]
exit "$F"
