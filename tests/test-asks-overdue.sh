#!/usr/bin/env bash
# crss asks --overdue: open asks past their next check, oldest first, fixed now via CRSS_NOW.
set -u
# shellcheck disable=SC1090,SC1091
. "$(dirname "$0")/lib/no-live-model.sh"
ROOT=$(cd "$(dirname "$0")/.." && pwd); C=$ROOT/scripts/crss.sh
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
mkdir -p "$T/home" "$T/led" "$T/config" "$T/state"
export HOME=$T/home CRSS_CONFIG=$T/none CRSS_STATE=$T/state CRSS_HOME=$T/config
export LAUNCHER_LEDGER=$T/led
printf 'UTC\n' >"$T/config/operator-tz"
unset CRSS_NAME CRSS_SESSION CRSS_OWNER CRSS_BY CLAUDE_CODE_SESSION_ID CRSS_LEDGER_HELPER CRSS_NOW
fail=0
chk() { local name=$1 rc=$2 want=$3
  [ "$RC" = "$rc" ] || { echo "FAIL $name: exit $RC, want $rc"; fail=1; }
  grep -qF -- "$want" <<<"$OUT" || { echo "FAIL $name: missing '$want' in: $OUT"; fail=1; }
}
no() { grep -qF -- "$2" <<<"$OUT" && { echo "FAIL $1: unexpected '$2'"; fail=1; }; }
run() { OUT=$(CRSS_NOW=$NOW "$C" asks --overdue "$@" 2>&1); RC=$?; }

cat >"$T/led/ASKS_OPEN.json" <<'JSON'
[
 {"line":1,"cells":["601","12-01","late ask one","rook","us","OPEN","","12-20"],"open_status":"OPEN"},
 {"line":2,"cells":["602","12-02","not yet due ask","rook","us","OPEN","","2027-01-10"],"open_status":"OPEN"},
 {"line":3,"cells":["603","12-03","year wrap ask","rook","us","OPEN","","01-04 09:00"],"open_status":"OPEN"},
 {"line":4,"cells":["604","12-04","due today no time","rook","us","OPEN","","12-26"],"open_status":"OPEN"},
 {"line":5,"cells":["605","12-05","due today morning","bravo","us","OPEN","","12-26 09:00"],"open_status":"OPEN"},
 {"line":6,"cells":["606","12-06","closed row","rook","us","OPEN","","12-01"],"open_status":null},
 {"line":7,"cells":["607","12-07","no readable date","rook","us","OPEN","","ask bob soon"],"open_status":"OPEN"},
 {"line":8,"cells":["608","12-08","other owner late","delta","us","OPEN","","12-19"],"open_status":"OPEN"},
 {"line":9,"cells":["609","12-09","offset late","rook","us","OPEN","","12-21 -03"],"open_status":"OPEN"},
 {"line":10,"cells":["610","12-10","cet late","rook","us","OPEN","","12-22 CET"],"open_status":"OPEN"},
 {"line":11,"cells":["611","12-11","another undated","rook","us","OPEN","","pending review"],"open_status":"OPEN"}
]
JSON
NOW=2026-12-26T12:00 run
chk "overdue exits 0" 0 "5 overdue open asks"
chk "count line first" 0 "5 overdue open asks"
chk "oldest first is 608" 0 "- 608 | 2026-12-19 | 6d late | delta | other owner late"
chk "late row 601" 0 "- 601 | 2026-12-20 | 5d late | rook | late ask one"
chk "offset row 609" 0 "- 609 | 2026-12-21 | 4d late | rook | offset late"
chk "cet row 610" 0 "- 610 | 2026-12-22 | 3d late | rook | cet late"
no "not yet due listed" "not yet due ask"
no "year wrap listed" "year wrap ask"
no "due today end of day listed" "due today no time"
no "closed row listed" "closed row"
chk "due today morning late" 0 "- 605 | 2026-12-26 09:00 | 3h late | bravo | due today morning"
chk "per-owner counts" 0 "bravo: 1"
chk "per-owner delta count" 0 "delta: 1"
chk "per-owner rook count" 0 "rook: 3"
chk "no date line" 0 "no date: 607 611"
NOW=2026-12-26T12:00 run --owner rook
chk "owner filter exits 0" 0 "3 overdue open asks"
chk "owner filter keeps rook rows" 0 "rook: 3"
no "owner filter other owner" "other owner late"
no "owner filter bravo row" "due today morning"
NOW=2026-12-26T12:00 run --owner rook --limit 1
chk "limit shows oldest only" 0 "(showing 1)"
chk "limit keeps oldest" 0 "- 601 | 2026-12-20 | 5d late | rook | late ask one"
no "limit drops second oldest" "- 609"
NOW=2026-12-26T12:00 run --id 601,605
chk "id filter" 0 "2 overdue open asks"
no "id filter other id" "- 609"
NOW=soon run
chk "bad CRSS_NOW is an error" 2 "bad CRSS_NOW: soon"
NOW=2026-12-27T00:30 run
chk "no-time end of day now late" 0 "- 604 | 2026-12-26 | 1h late | rook | due today no time"
NOW=2027-01-05T12:00 run
chk "year wrap past december is overdue" 0 "- 608 | 2026-12-19 | 16d late | delta | other owner late"
NOW=2026-12-26T12:00 OUT=$(CRSS_NOW=$NOW "$C" asks --overdue --help 2>&1); RC=$?
chk "overdue in asks help" 0 "--overdue"
# A time range is not an offset; UTC-5 is one; an impossible offset does not stop the list.
printf '[%s]' '{"line":1,"cells":["701","12-01","range","rook","us","OPEN","","12-26 09:00-17:00"],"open_status":"OPEN"},{"line":2,"cells":["702","12-01","behind utc","rook","us","OPEN","","12-26 09:00 UTC-5"],"open_status":"OPEN"},{"line":3,"cells":["703","12-01","odd","rook","us","OPEN","","12-25 09:00 +99"],"open_status":"OPEN"},{"line":4,"cells":["704","12-01","glued negative early","rook","us","OPEN","","12-26 06:00-05"],"open_status":"OPEN"},{"line":5,"cells":["705","12-01","short range","rook","us","OPEN","","12-26 13:00-17"],"open_status":"OPEN"}' >"$T/led/ASKS_OPEN.json"
NOW=2026-12-26T12:00 run
chk "range and odd offset" 0 "3 overdue open asks"
chk "range start counts" 0 "- 701 | 2026-12-26 09:00 | 3h late"
chk "glued -05 shifts UTC and is 1h late" 0 "- 704 | 2026-12-26 06:00 | 1h late"
no "UTC-5 is 14:00 UTC, not late yet" "- 702"
no "short range end is not an offset" "- 705"
[ "$fail" = 0 ] && { echo "test-asks-overdue: PASS"; exit 0; }
echo "test-asks-overdue: FAIL"; exit 1
