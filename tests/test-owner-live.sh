#!/usr/bin/env bash
# owner-live: a base name resolves to its newest live session, never to a stopped one.
set -u
ROOT=$(cd "$(dirname "$0")/.." && pwd); T=$(mktemp -d); trap 'rm -rf "$T"' EXIT; fail=0
cat >"$T/crss" <<'E'
#!/bin/sh
[ -n "$BAD" ] && { echo nope; exit 0; }
cat <<'J'
[{"name":"desk-a-1214","status":"idle"},{"name":"desk-a-1221","status":"down"},{"name":"desk-a-1130","status":"busy"},
 {"name":"desk-ab-1222","status":"idle"},{"name":"solo","status":"idle"},{"name":"solo-1222","status":"idle"},
 {"name":"gone-1220","status":"down"},{"status":"idle"},7,
 {"name":"s-1224","status":"idle"},{"name":"s-0102","status":"idle"},{"name":"s-0101","status":"idle"},{"name":"s-desk","status":"idle"},
 {"name":"d-1224a","status":"idle"},{"name":"d-1101","status":"idle"},
 {"name":"inv-0231","status":"idle"},{"name":"inv-0301","status":"idle"}]
J
E
chmod +x "$T/crss"
export OWNER_LIVE_TODAY=2026-12-25 # the MMDD suffixes below are relative to this day
chk() { # LABEL WANT_RC WANT_OUT ARGS...
  local l=$1 rc=$2 want=$3 out r; shift 3
  out=$(CRSS_BIN="$T/crss" python3 "$ROOT/scripts/owner-live" "$@" 2>&1); r=$?
  [ "$r" = "$rc" ] && [ "$out" = "$want" ] || { echo "FAIL $l: rc $r, got '$out', want '$want'"; fail=1; }
}
chk "newest live, down one skipped" 0 desk-a-1214 desk-a
chk "exact name wins" 0 solo solo
chk "a letter-suffixed date is still dated" 0 d-1224a d
chk "only a stopped session" 1 "gone: no live session" gone
chk "json" 1 '{"desk-a": "desk-a-1214", "gone": null}' --json desk-a gone
OWNER_LIVE_TODAY=2027-01-03 chk "January beats last December, undated below dated" 0 s-0102 s
OWNER_LIVE_TODAY=2026-12-31 chk "New Year's Eve keeps this December over last January" 0 s-1224 s
OWNER_LIVE_TODAY=2026-12-24 chk "a name dated today is the newest, also after February in a non-leap year" 0 s-1224 s
chk "an impossible date is not a date suffix" 0 inv-0301 inv
export BAD=1; chk "unreadable crss" 2 "owner-live: crss ls --json unreadable" desk-a
if [ "$fail" = 0 ]; then echo "PASS test-owner-live"; else echo "FAILED test-owner-live"; exit 1; fi
