#!/usr/bin/env bash
# asks.py: SQLite import of ASKS.md/OPERATOR_TODO.md, byte-identical render, asks-open parity.
# Uses fixtures; also migrates a COPY of the live ledger when one is present.
set -u
# shellcheck disable=SC1090,SC1091
. "$(dirname "$0")/lib/no-live-model.sh"
ROOT=$(cd "$(dirname "$0")/.." && pwd); A=$ROOT/scripts/asks.py
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
L=$T/led; mkdir -p "$L"
fail=0
chk() { # name want-rc want-text
  [ "$RC" = "$2" ] || { echo "FAIL $1: exit $RC, want $2"; fail=1; }
  grep -qF -- "$3" <<<"$OUT" || { echo "FAIL $1: no '$3' in: $OUT"; fail=1; }
}
eq() { # name got want
  [ "$2" = "$3" ] || { echo "FAIL $1: got '$2', want '$3'"; fail=1; }
}
q() { python3 -c 'import sqlite3,sys; print(sqlite3.connect(sys.argv[1]).execute(sys.argv[2]).fetchone()[0])' "$1" "$2"; }

cat >"$L/ASKS.md" <<'X'
# ASKS fixture
| id | date | their words | owner | owed-by | state | evidence | next |
|---|---|---|---|---|---|---|---|
| 1 | 12-01 | plain open | rook | us | OPEN | e | - |
| 100 | 12-02 | legacy close | rook | us | CLOSED 12-08 PLAN | e | - |
| 101 | 12-02 | receipt close | rook | us | CLOSED RECEIPT: bus:42 | e | - |
| 199e | 12-03 | suffix id | rook | us | OPEN: wait |
| 239 | 12-04 | dup one | a | us | OPEN | e |
| 239 | 12-04 | dup two | b | us | OPEN | e |
| 300 | 12-05 | twelve | a | b | c | d | e | f | g | h | i | j |
| 301 | 12-06 | merged row | a | us | CLOSED 12-08 MERGED sub-rows [CLOSED 12-08 PLAN] |
| kepler-x | 12-07 | text id unparsed | a | us | OPEN |
| 310 | 12-08 | four cells | done-team |
free-form line one
|
- a dash line

X
cat >"$L/OPERATOR_TODO.md" <<'X'
# Operator to-do fixture
## ONE SITTING
- [ ] first step {g:trading}
- [x] done step
prose line
### Sub
- [ ] cites ASKS 199e and more
## Archive
- old note
X

OUT=$(python3 "$A" migrate --ledger "$L" --work "$T/w" --parity 2>&1); RC=$?
chk "fixture migrate exits 0" 0 "cmp ASKS.md: OK"
chk "todo render cmp" 0 "cmp OPERATOR_TODO.md: OK"
grep -q 'asks-open parity: \(OK\|SKIP\)' <<<"$OUT" || { echo "FAIL parity: $OUT"; fail=1; }
grep -q 'asks-open parity: FAIL' <<<"$OUT" && { echo "FAIL parity reported FAIL"; fail=1; }
DB=$T/w/asks.sqlite
eq "table rows imported" "$(q "$DB" 'select count(*) from asks')" 9
eq "suffix id kept" "$(q "$DB" "select count(*) from asks where id='199e'")" 1
eq "duplicate id kept twice" "$(q "$DB" "select count(*) from asks where id='239'")" 2
eq "no id renumbered" "$(q "$DB" "select count(*) from asks where id not in ('1','100','101','199e','239','300','301','310')")" 0
eq "legacy close has legacy-import" "$(q "$DB" "select status from asks where id='100'")" legacy-import
eq "merged row marked" "$(q "$DB" "select legacy from asks where id='301'")" merged,close-no-receipt
eq "receipt close is closed" "$(q "$DB" "select status from asks where id='101'")" closed
eq "twelve cells kept" "$(q "$DB" "select ncols from asks where id='300'")" 13
eq "todo boxes" "$(q "$DB" 'select count(*) from todo')" 3
eq "todo ask ref" "$(q "$DB" "select ask_id from todo where body like 'cites%'")" 199e
eq "free-form kept" "$(q "$DB" "select count(*) from legacy where source='ASKS.md' and kind='freeform'")" 2
OUT=$(python3 "$A" open --db "$DB" --limit 0 2>&1); RC=$?
chk "open query runs" 0 "legacy-import is not open"
grep -qE '^100 ' <<<"$OUT" && { echo "FAIL open lists legacy-import row 100"; fail=1; }

python3 - "$DB" <<'PY'
import json, sqlite3, sys
con = sqlite3.connect(sys.argv[1])
line, raw = con.execute("select line, cells from asks where id='199e'").fetchone()
cells = json.loads(raw); cells[5] = 'OPEN: changed in db'
con.execute("update asks set cells=?, state=? where id='199e' and line=?", (json.dumps(cells), cells[5], line))
con.commit()
PY
OUT=$(python3 "$A" render --db "$DB" --out "$T/w2" 2>&1); RC=$?
chk "second render runs" 0 "render"
grep -q '^| 199e | 12-03 | suffix id | rook | us | OPEN: changed in db |$' "$T/w2/ASKS.md" \
  || { echo "FAIL edited row not rendered from cells"; fail=1; }
eq "edit changes one line" "$(diff "$T/w/out/ASKS.md" "$T/w2/ASKS.md" | grep -c '^[<>]')" 2
eq "line count kept" "$(wc -l <"$T/w/out/ASKS.md")" "$(wc -l <"$T/w2/ASKS.md")"
eq "todo unchanged" "$(cmp -s "$T/w/out/OPERATOR_TODO.md" "$T/w2/OPERATOR_TODO.md" && echo same)" same

LIVE=${LAUNCHER_LEDGER:-$HOME/.sessions/launcher-ledger}
if [ -f "$LIVE/ASKS.md" ] && [ -f "$LIVE/OPERATOR_TODO.md" ]; then
  OUT=$(python3 "$A" migrate --ledger "$LIVE" --work "$T/live" --parity 2>&1); RC=$?
  chk "live copy migrate exits 0" 0 "cmp ASKS.md: OK"
  chk "live copy todo cmp" 0 "cmp OPERATOR_TODO.md: OK"
  chk "live copy asks-open parity" 0 "asks-open parity: OK"
else
  echo "skip live ledger migrate (no ledger at LAUNCHER_LEDGER)"
fi

[ "$fail" = 0 ] && echo "PASS test-asks-db" || { echo "FAILED test-asks-db"; exit 1; }
