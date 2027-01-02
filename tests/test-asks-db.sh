#!/usr/bin/env bash
# asks.py: SQLite import of ASKS.md/OPERATOR_TODO.md, byte-identical render, asks-open parity.
# Uses fixtures; also migrates a COPY of the live ledger when one is present.
set -u
# shellcheck disable=SC1090,SC1091
. "$(dirname "$0")/lib/no-live-model.sh"
ROOT=$(cd "$(dirname "$0")/.." && pwd); A=${ASKS_PY:-$ROOT/scripts/asks.py}
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
export HOME=$T/home; mkdir -p "$HOME"  # never the live repeats file, lock or ledger
unset CRSS_REPEATS CRSS_HOME LAUNCHER_LEDGER RSI_LEDGER_LOCK RSI_LEDGER_LOCK_TIMEOUT
L=$T/led; mkdir -p "$L"
export ASKS_TODO_LOCK=$T/todo.lock  # never the live lock
# Stand-in for asks-open, so a clean clone checks the import and parity. It calls row 101
# open (the fallback rule says closed) and row 1 closed (the fallback says open).
STUB=$T/asks-open
cat >"$STUB" <<'PY'
#!/usr/bin/env python3
import hashlib, io, json, pathlib, re, sys
src = pathlib.Path(sys.argv[-1])
data = src.read_bytes()
rows = []
for n, line in enumerate(io.StringIO(data.decode(), newline=None), 1):
    if re.match(r"^\|\s*\d+[\w-]*\s*\|", line):
        c = [x.strip() for x in line.strip().strip("|").split("|")]
        is_open = c[0] == "101" or (c[0] != "1" and "OPEN" in line)
        rows.append({"line": n, "cells": c, "open_status": "OPEN" if is_open else None})
if rows:
    rows[0]["source_sha256"] = hashlib.sha256(data).hexdigest()
if "--json" in sys.argv:
    print(json.dumps(rows))
else:
    src.with_name("ASKS_OPEN.json").write_text(json.dumps(rows))
    src.with_name("ASKS_OPEN.sha256").write_text(hashlib.sha256(json.dumps(rows).encode()).hexdigest())
PY
chmod +x "$STUB"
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
| 901e | 12-03 | suffix id | rook | us | OPEN: wait |
| 939 | 12-04 | dup one | a | us | OPEN | e |
| 939 | 12-04 | dup two | b | us | OPEN | e |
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
- [ ] cites ASKS 901e and more
## Archive
- old note
X

OUT=$(ASKS_OPEN_BIN=$STUB python3 "$A" migrate --ledger "$L" --work "$T/w" --parity 2>&1); RC=$?
chk "fixture migrate exits 0" 0 "cmp ASKS.md: OK"
chk "todo render cmp" 0 "cmp OPERATOR_TODO.md: OK"
chk "fixture parity" 0 "asks-open parity: OK"
DB=$T/w/asks.sqlite
eq "table rows imported" "$(q "$DB" 'select count(*) from asks')" 9
eq "suffix id kept" "$(q "$DB" "select count(*) from asks where id='901e'")" 1
eq "duplicate id kept twice" "$(q "$DB" "select count(*) from asks where id='939'")" 2
eq "no id renumbered" "$(q "$DB" "select count(*) from asks where id not in ('1','100','101','901e','939','300','301','310')")" 0
eq "status follows asks-open: open" "$(q "$DB" "select status from asks where id='101'")" open
eq "status follows asks-open: closed" "$(q "$DB" "select status from asks where id='1'")" legacy-import
eq "legacy close has legacy-import" "$(q "$DB" "select status from asks where id='100'")" legacy-import
eq "merged row marked" "$(q "$DB" "select legacy from asks where id='301'")" merged,close-no-receipt
eq "twelve cells kept" "$(q "$DB" "select ncols from asks where id='300'")" 13
eq "todo boxes" "$(q "$DB" 'select count(*) from todo')" 3
eq "todo ask ref" "$(q "$DB" "select ask_id from todo where body like 'cites%'")" 901e
eq "free-form kept" "$(q "$DB" "select count(*) from legacy where source='ASKS.md' and kind='freeform'")" 2
OUT=$(python3 "$A" open --db "$DB" --limit 0 2>&1); RC=$?
chk "open query runs" 0 "legacy-import is not open"
grep -qE '^100 ' <<<"$OUT" && { echo "FAIL open lists legacy-import row 100"; fail=1; }
total=$(q "$DB" "select count(*) from asks where status='open'")
OUT=$(python3 "$A" open --db "$DB" --limit 1 2>&1); RC=$?
chk "capped open reports the total" 0 "showing 1 of $total open"

python3 - "$DB" <<'PY'
import json, sqlite3, sys
con = sqlite3.connect(sys.argv[1])
line, raw = con.execute("select line, cells from asks where id='901e'").fetchone()
cells = json.loads(raw); cells[5] = 'OPEN: changed in db'
con.execute("update asks set cells=?, state=? where id='901e' and line=?", (json.dumps(cells), cells[5], line))
con.commit()
PY
OUT=$(python3 "$A" render --db "$DB" --out "$T/w2" 2>&1); RC=$?
chk "second render runs" 0 "render"
eq "work kept when given" "$([ -f "$DB" ] && echo kept)" kept
grep -q '^| 901e | 12-03 | suffix id | rook | us | OPEN: changed in db |$' "$T/w2/ASKS.md" \
  || { echo "FAIL edited row not rendered from cells"; fail=1; }
eq "edit changes one line" "$(diff "$T/w/out/ASKS.md" "$T/w2/ASKS.md" | grep -c '^[<>]')" 2
eq "line count kept" "$(wc -l <"$T/w/out/ASKS.md")" "$(wc -l <"$T/w2/ASKS.md")"
eq "todo unchanged" "$(cmp -s "$T/w/out/OPERATOR_TODO.md" "$T/w2/OPERATOR_TODO.md" && echo same)" same

# Refusals and write safety, each on its own copy of the fixture.
fresh() { # dir: a ledger copy and its DB
  D=$T/$1; rm -rf "${D:?}"; mkdir -p "$D"; cp "$L/ASKS.md" "$L/OPERATOR_TODO.md" "$D/"
  ASKS_OPEN_BIN=$STUB python3 "$A" build --ledger "$D" --db "$D/db" >/dev/null 2>&1 || { echo "FAIL build $1"; fail=1; }
}
TMO=(timeout 60)  # emptied for non-UTF-8 arguments, which uutils timeout refuses
run() { OUT=$(ASKS_OPEN_BIN=$STUB "${TMO[@]}" python3 "$A" "$@" 2>&1); RC=$?; }
sum() { cat "$@" | sha256sum; }
refused() { # name file...: last run failed and the files still hold $before
  [ "$RC" != 0 ] || { echo "FAIL $1: accepted"; fail=1; }
  local name=$1; shift
  eq "$name: untouched" "$(sum "$@")" "$before"
}
sql() { python3 -c 'import sqlite3,sys; c=sqlite3.connect(sys.argv[1]); c.execute(sys.argv[2]); c.commit()' "$D/db" "$1"; }
setcell() { # id index value: edit cells and the matching column, as a user would
  python3 - "$D/db" "$@" <<'PY'
import json, sqlite3, sys
db, rid, i, val = sys.argv[1:]
con = sqlite3.connect(db)
line, cells = con.execute("select line, cells from asks where id=?", (rid,)).fetchone()
cells = json.loads(cells); cells[int(i)] = val.encode().decode("unicode_escape")
col = ("id", "date", "words", "owner", "owed_by", "state")[int(i)]
con.execute(f"update asks set cells=?, {col}=? where line=?", (json.dumps(cells), cells[int(i)], line))
con.commit()
PY
}

fresh r1
for target in ASKS.md OPERATOR_TODO.md; do
  before=$(sum "$D/$target"); run build --ledger "$D" --db "$D/$target"; refused "build onto $target" "$D/$target"
  ln -sf "$D/$target" "$D/link"; run build --ledger "$D" --db "$D/link"; refused "build onto a link to $target" "$D/$target"
  ln -f "$D/$target" "$D/hard"; run build --ledger "$D" --db "$D/hard"; refused "build onto a hard link to $target" "$D/$target"
done
echo keep >"$D/other"; before=$(sum "$D/other"); run build --ledger "$D" --db "$D/other"; refused "build onto another file" "$D/other"
python3 -c 'import sqlite3,sys; sqlite3.connect(sys.argv[1]).execute("create table asks(x)")' "$D/foreign"
before=$(sum "$D/foreign"); run build --ledger "$D" --db "$D/foreign"; refused "build onto another DB" "$D/foreign"
run build --ledger "$D" --db "$D/db"; chk "rebuild over own DB" 0 "asks 9"
printf '| 1 | \377 |\n' >"$D/ASKS.md"; run build --ledger "$D" --db "$D/new"
[ "$RC" != 0 ] || { echo "FAIL invalid UTF-8 accepted"; fail=1; }
eq "failed build leaves nothing" "$(find "$D" -name new -o -name '.asksdb-*')" ""

fresh r2; echo "appended after build" >>"$D/ASKS.md"
run render --db "$D/db" --out "$D"; chk "render merges append after build" 0 "merged 1"
grep -q '| 940 | .*| appended after build |' "$D/ASKS.md" || { echo "FAIL appended line not imported as row"; fail=1; }
fresh r2; printf '\n| --- |\n| 940 | 12-09 | after a separator | a | us | OPEN | e | - |\n' >>"$D/ASKS.md"
cp "$D/ASKS.md" "$D/appended"
run render --db "$D/db" --out "$D"; chk "render merges append past a separator" 0 "merged 1"
cmp -s "$D/appended" "$D/ASKS.md" || { echo "FAIL appended separator line lost or renumbered"; fail=1; }
fresh r2; echo "appended after build" >>"$D/OPERATOR_TODO.md"
before=$(sum "$D/ASKS.md" "$D/OPERATOR_TODO.md")
run render --db "$D/db" --out "$D"; refused "render over a changed OPERATOR_TODO.md" "$D/ASKS.md" "$D/OPERATOR_TODO.md"
run render --db "$D/db" --out "$D/elsewhere"
if [ "$RC" = 0 ] || [ -e "$D/elsewhere/ASKS.md" ]; then echo "FAIL render from a changed OPERATOR_TODO.md"; fail=1; fi
fresh r2; sql "delete from meta where key='schema_version'"
before=$(sum "$D/ASKS.md"); run render --db "$D/db" --out "$D"; refused "render without a completed build" "$D/ASKS.md"
run render --db "$D/nodb" --out "$D"
if [ "$RC" = 0 ] || [ -e "$D/nodb" ]; then echo "FAIL render created a missing DB"; fail=1; fi
fresh r2; mkdir -p "$T/evil"; cp "$D/OPERATOR_TODO.md" "$T/evil/TODO.md"
before=$(sum "$T/evil/TODO.md")
sql "update meta set value='$T/evil/TODO.md' where key='source_path:OPERATOR_TODO.md'"
run render --db "$D/db" --out "$D"; refused "render to a repointed todo source" "$T/evil/TODO.md"
chk "repointed render message" 1 "asks.py: $T/evil/TODO.md is not OPERATOR_TODO.md; nothing written"
run note 1 hi --db "$D/db"; refused "note with a repointed todo source" "$T/evil/TODO.md"
chk "repointed note message" 1 "asks.py: $T/evil/TODO.md is not OPERATOR_TODO.md; nothing written"

# Atomic exchange replaces the inode while preserving permissions.
fresh r3; chmod 640 "$D/ASKS.md"; ino=$(stat -c %i "$D/ASKS.md")
setcell 1 5 'OPEN a|b'
run render --db "$D/db" --out "$D"; chk "render by exchange" 0 "render"
[ "$(stat -c %i "$D/ASKS.md")" != "$ino" ] || { echo "FAIL render reused inode"; fail=1; }
eq "mode kept" "$(stat -c %a "$D/ASKS.md")" 640
eq "no temp files" "$(find "$D" -name '.ASKS.md.*' -o -name '.OPERATOR_TODO.md.*')" ""
grep -qF 'OPEN a\|b' "$D/ASKS.md" || { echo "FAIL pipe not escaped"; fail=1; }
sed -i '/old fd writer/d' "$D/ASKS.md"
run build --ledger "$D" --db "$D/db"
eq "piped cell reads back" "$(q "$D/db" "select state from asks where id='1'")" 'OPEN a|b'

fresh r4; before=$(sum "$D/ASKS.md")
setcell 1 5 'two\nlines'; run render --db "$D/db" --out "$D"; refused "newline in a cell" "$D/ASKS.md"
fresh r4; sql "update asks set state='DONE' where id='1'"
run render --db "$D/db" --out "$D"; refused "state column only" "$D/ASKS.md"; chk "state-only message" 1 "column state"

# CRLF and a lone CR: same bytes back, same line numbers as asks-open, CR kept on an edited row.
D=$T/r5; mkdir -p "$D"
printf '# h\r\nnote with a lone\rcarriage return\r\n| 101 | 12-02 | x | a | us | CLOSED |\r\n' >"$D/ASKS.md"
run build --ledger "$D" --db "$D/db"
eq "line number past a lone CR" "$(q "$D/db" "select line from asks")" 4
eq "status past a lone CR" "$(q "$D/db" "select status from asks")" open
cp "$D/ASKS.md" "$D/orig"; run render --db "$D/db" --out "$D"; cmp -s "$D/orig" "$D/ASKS.md" || { echo "FAIL CR round trip"; fail=1; }
setcell 101 5 DONE; run render --db "$D/db" --out "$D"
eq "edited CRLF row keeps CR" "$(tail -n1 "$D/ASKS.md" | od -An -c | tr -d ' ')" "$(printf '| 101 | 12-02 | x | a | us | DONE |\r\n' | od -An -c | tr -d ' ')"

printf '#!/bin/sh\nexit 3\n' >"$T/broken"; chmod +x "$T/broken"
OUT=$(ASKS_OPEN_BIN=$T/broken python3 "$A" build --ledger "$L" --db "$T/fallback.db" 2>&1 >/dev/null); RC=$?
chk "fallback is announced" 0 "fallback"

# Locks: render waits for a holder, then merges an ASKS.md append (and refuses a TODO change).
for held in ledger todo; do
  fresh r6
  if [ "$held" = ledger ]; then lock=$D/ASKS.md.lock file=$D/ASKS.md; else lock=$ASKS_TODO_LOCK file=$D/OPERATOR_TODO.md; fi
  : >>"$lock"; exec 9<"$lock"; flock 9
  python3 "$A" render --db "$D/db" --out "$D" >"$D/log" 2>&1 9<&- & pid=$!
  sleep 2
  kill -0 "$pid" 2>/dev/null || { echo "FAIL $held lock: render did not wait"; fail=1; }
  echo "row added by the lock holder" >>"$file"
  exec 9<&-
  wait "$pid"; RC=$?
  if [ "$held" = ledger ]; then
    [ "$RC" = 0 ] || { echo "FAIL ledger lock merge exit $RC: $(cat "$D/log")"; fail=1; }
    grep -q "merged 1" "$D/log" || { echo "FAIL ledger lock merge count: $(cat "$D/log")"; fail=1; }
  else
    [ "$RC" != 0 ] || { echo "FAIL todo lock: stale render accepted: $(cat "$D/log")"; fail=1; }
  fi
  grep -q "added by the lock holder" "$file" || { echo "FAIL $held lock: holder's row lost"; fail=1; }
done

# A stale holder must not hang asks for 20 minutes: time out and name the process.
fresh lk
: >>"$D/ASKS.md.lock"; exec 9<"$D/ASKS.md.lock"; flock 9
OUT=$(ASKS_LOCK_TIMEOUT=1 ASKS_OPEN_BIN=$STUB python3 "$A" add "blocked" --db "$D/db" 2>&1); RC=$?
exec 9<&-
chk "asks times out on a busy ledger lock and names its holder" 1 "busy for 1s, held by pid "
eq "timed out add wrote no row" "$(q "$D/db" "select count(*) from asks where words='blocked'")" 0

# Temp folders: the default one is removed; a reused --work forgets earlier files.
mkdir "$T/tmp"
TMPDIR=$T/tmp run migrate --ledger "$L"; chk "default work migrate" 0 "cmp ASKS.md: OK"
eq "default work removed" "$(ls -A "$T/tmp")" ""
TMPDIR=$T/tmp run migrate --ledger "$T/none"
eq "default work removed on failure" "$(ls -A "$T/tmp")" ""
mkdir "$T/noto"; cp "$L/ASKS.md" "$T/noto/"
run migrate --ledger "$T/noto" --work "$T/w" --force; chk "reused work" 0 "cmp ASKS.md: OK"
eq "no stale todo" "$(find "$T/w" -name OPERATOR_TODO.md)" ""
before=$(sum "$L/ASKS.md"); mkdir -p "$T/self"; ln -s "$L" "$T/self/led"
run migrate --ledger "$L" --work "$T/self"; refused "work over the ledger" "$L/ASKS.md"

# A rebuild keeps unrendered edits unless --force; rendered ones do not block it.
for edit in "update asks set cells=replace(cells,'plain open','edited'), words='edited' where id='1'" \
    "update todo set checked=1 where body like 'first%'" "update asks set state='DONE' where id='1'"; do
  fresh r7; sql "$edit"; before=$(sum "$D/db")
  run build --ledger "$D" --db "$D/db"; refused "rebuild over edits ($edit)" "$D/db"
  run build --ledger "$D" --db "$D/db" --force; chk "forced rebuild" 0 "asks 9"
done
fresh r7; setcell 1 5 DONE; run render --db "$D/db" --out "$D"; echo appended >>"$D/ASKS.md"
run build --ledger "$D" --db "$D/db"; chk "rebuild after render and append" 0 "asks 9"
fresh r7; setcell 1 5 DONE; echo appended >>"$D/ASKS.md"
run render --db "$D/db" --out "$D"; chk "stale render merges append" 0 "merged 1"
grep -q '| 1 |.*| DONE |' "$D/ASKS.md" || { echo "FAIL DB edit not rendered beside append"; fail=1; }
grep -q '| 940 | .*| appended |' "$D/ASKS.md" || { echo "FAIL appended line not a new row"; fail=1; }

fresh r7; setcell 1 5 A; run render --db "$D/db" --out "$D"; setcell 1 5 B; run render --db "$D/db" --out "$D"
chk "second edit renders" 0 "render"
grep -q '^| 1 |.*| B |' "$D/ASKS.md" || { echo "FAIL second edit not in the file"; fail=1; }
fresh r7; setcell 1 5 A; run render --db "$D/db" --out "$D"; setcell 1 5 OPEN; before=$(sum "$D/db")
run build --ledger "$D" --db "$D/db"; refused "rebuild over an unrendered revert" "$D/db"
run render --db "$D/db" --out "$D"; cmp -s "$L/ASKS.md" "$D/ASKS.md" || { echo "FAIL revert not restored"; fail=1; }

for suffix in wal journal; do
  fresh r8; : >"$D/db-$suffix"; before=$(sum "$D/db")
  run build --ledger "$D" --db "$D/db"; refused "build beside a -$suffix" "$D/db"; chk "-$suffix message" 1 "close the editor"
done

# The second replace fails; both files are restored and the same render then finishes.
fresh r9; setcell 1 5 DONE; sql "update todo set checked=1 where body like 'first%'"
before=$(sum "$D/ASKS.md" "$D/OPERATOR_TODO.md")
ASKS_OPEN_BIN=$STUB python3 - "$A" "$D/db" "$D" >/dev/null 2>&1 <<'PY'
import importlib.util, sys
script, db, out = sys.argv[1:4]
spec = importlib.util.spec_from_file_location("asks_hr", script)
asks = importlib.util.module_from_spec(spec); spec.loader.exec_module(asks)
real = asks.swap
def write(target, expected, data, **kw):
    if str(target).endswith("OPERATOR_TODO.md"):
        raise OSError("injected")
    return real(target, expected, data, **kw)
asks.swap = write
try:
    asks.main(["render", "--db", db, "--out", out])
except OSError:
    pass
PY
eq "failed second write restores both files" "$(sum "$D/ASKS.md" "$D/OPERATOR_TODO.md")" "$before"
[ ! -e "$D/db-render-pending.json" ] || { echo "FAIL failed render left a pending marker after restoring both files"; fail=1; }
run render --db "$D/db" --out "$D"; chk "retry after half render" 0 "render"
grep -q '| DONE |' "$D/ASKS.md" || { echo "FAIL retry did not finish ASKS.md"; fail=1; }
grep -qF -- '- [x] first step' "$D/OPERATOR_TODO.md" || { echo "FAIL retry did not finish"; fail=1; }

fresh r10; python3 -c 'import sqlite3,sys; c=sqlite3.connect(sys.argv[1]); c.execute("PRAGMA journal_mode=WAL"); c.close()' "$D/db"
run counts --db "$D/db"; eq "no WAL leftover after counts" "$(find "$D" -name 'db-*')" ""
run build --ledger "$D" --db "$D/db"; chk "rebuild of a WAL-mode DB" 0 "asks 9"

for cmd in open counts; do
  run "$cmd" --db "$T/absent.db"; chk "$cmd on a missing DB" 1 "no asks DB"
  [ ! -e "$T/absent.db" ] || { echo "FAIL $cmd created the DB"; fail=1; rm -f "$T/absent.db"; }
done

# note/close/add: edit the DB and re-render in one step.
TODAY=$(date -u +%m-%d)
ed() { run "$@" --db "$D/db"; }
state() { cat "$D/ASKS.md" "$D/OPERATOR_TODO.md" | sha256sum; q "$D/db" "select group_concat(line||id||cells, ';') from asks"; }
same() { eq "$1: nothing changed" "$(state)" "$before"; }
changed() { diff "$L/ASKS.md" "$D/ASKS.md" | grep '^[<>]'; }
rebuilds() { # name: a plain build accepts the edited DB and reads the same cells back
  local had; had=$(q "$D/db" "select group_concat(cells, ';') from (select cells from asks order by line)")
  ed build --ledger "$D"; chk "$1: rebuild" 0 "asks "
  eq "$1: cells read back" "$(q "$D/db" "select group_concat(cells, ';') from (select cells from asks order by line)")" "$had"
}

fresh e1; ed note 1 "a / b ✓"; chk "note" 0 "noted 1"
eq "note changes one row" "$(changed)" "< | 1 | 12-01 | plain open | rook | us | OPEN | e | - |
> | 1 | 12-01 | plain open [$TODAY: a / b ✓] | rook | us | OPEN | e | - |"
eq "note column" "$(q "$D/db" "select words from asks where id='1'")" "plain open [$TODAY: a / b ✓]"
ed note 100 "second note"; chk "second note" 0 "noted 100"
rebuilds note

fresh nx; ed next 1 "2027-01-10 09:00"; chk "next" 0 "next 1: 2027-01-10 09:00"
eq "next column" "$(q "$D/db" "select next_check from asks where id='1'")" "2027-01-10 09:00"
grep -q '| 2027-01-10 09:00 |$' "$D/ASKS.md" || { echo "FAIL next check not rendered"; fail=1; }
ed next 901e x; chk "next on a short row" 1 "not 8"
ed next 1 "a | b"; chk "next with a pipe" 1 "pipe"

fresh e2; ed close 1 --receipt "RECEIPT: bus:77"; chk "close with receipt" 0 "closed 1"
grep -qF "| plain open [$TODAY state before close: OPEN] | rook | us | CLOSED RECEIPT: bus:77 | e |" "$D/ASKS.md" \
  || { echo "FAIL old state not kept beside the receipt"; fail=1; }
eq "receipt status" "$(q "$D/db" "select status from asks where id='1'")" closed
eq "close changes one row" "$(changed | grep -c '^>')" 1
rebuilds close

# Columns are only known on an 8-cell row; a close needs a receipt and a row asks-open then reads as closed.
fresh e10; before=$(state)
ed note 901e x; chk "note on a short row" 1 "not 8"
ed note 1 "a | b"; chk "note with a pipe" 1 "pipe"
ed close 310 --receipt bus:1; chk "close on a short row" 1 "not 8"
ed close 300 --receipt bus:1; chk "close on a long row" 1 "not 8"
ed close 1; chk "close without receipt" 2 "--receipt"
ed close 101 --receipt bus:1; chk "close asks-open reads as open" 1 "would not read"
same "refused rows"
sed -i 's/| OPEN | e | - |$/| waiting | e | - |/' "$D/ASKS.md"; run build --ledger "$D" --db "$D/db" --force
before=$(state); ed close 1 --receipt bus:1; chk "close without a state word" 1 "state word"; same "no state word"
# Status follows the build's code for every row.
fresh e11; sql "update asks set status='closed' where id='101'"; ed close 1 --receipt bus:1
eq "status recomputed from asks-open" "$(q "$D/db" "select status from asks where id='101'")" open

# Symlinked or split sources are refused; an undo removes a file it created.
for name in ASKS.md OPERATOR_TODO.md; do
  D=$T/e12; rm -rf "${D:?}"; mkdir -p "$D/real"; cp "$L/ASKS.md" "$L/OPERATOR_TODO.md" "$D/"
  mv "$D/$name" "$D/real/$name"; ln -s "$D/real/$name" "$D/$name"
  run build --ledger "$D" --db "$D/db"; before=$(state)
  ed note 1 x; chk "edit with $name a symlink" 1 "symlink"; same "symlink $name"
done
fresh e13; mkdir "$D/other"; cp "$D/OPERATOR_TODO.md" "$D/other/"; sql "update meta set value='$D/other/OPERATOR_TODO.md' where key='source_path:OPERATOR_TODO.md'"
before=$(state); ed note 1 x; chk "sources in two folders" 1 "different folders"; same "two folders"
OUT=$(python3 - "$A" "$D" 2>&1 <<'PY'
import importlib.util, shutil, sys
from pathlib import Path
spec = importlib.util.spec_from_file_location("asks", sys.argv[1])
asks = importlib.util.module_from_spec(spec)
spec.loader.exec_module(asks)
d = Path(sys.argv[2])
shutil.copy(d / "OPERATOR_TODO.md", d / "other")
asks.connect(d / "db").execute("update meta set value=? where key='source_path:OPERATOR_TODO.md'",
                               (str(d / "OPERATOR_TODO.md"),)).connection.commit()
def publish(con, out, replaced):
    (d / "created").write_text("x")
    replaced.append((d / "created", None, b"x"))
    raise OSError("injected")
asks.publish = publish
try:
    asks.edit_and_render(d / "db", "note", lambda con: None)
except OSError as e:
    print(e)
PY
); RC=$?
chk "undo of a new file" 0 injected
[ ! -e "$D/created" ] || { echo "FAIL undo left the new file"; fail=1; }

# After a render, the built bytes coming back are an outside revert, not ours.
fresh e14; ed note 1 kept; cp "$L/ASKS.md" "$D/ASKS.md"; before=$(state)
ed note 100 more; chk "edit after an outside revert" 1 "changed since build"
run render --db "$D/db" --out "$D"; chk "render after an outside revert" 1 "changed since build"
same "outside revert"
# A half render after an earlier one still finishes: the second file holds the built bytes.
fresh e15; ed note 1 first; setcell 1 3 me; sql "update todo set checked=1 where body like 'first%'"
ASKS_OPEN_BIN=$STUB python3 - "$A" "$D/db" "$D" >/dev/null 2>&1 <<'PY'
import importlib.util, sys
script, db, out = sys.argv[1:4]
spec = importlib.util.spec_from_file_location("asks_hr", script)
asks = importlib.util.module_from_spec(spec); spec.loader.exec_module(asks)
real = asks.swap
def write(target, expected, data, **kw):
    if str(target).endswith("OPERATOR_TODO.md"):
        raise OSError("injected")
    return real(target, expected, data, **kw)
asks.swap = write
try:
    asks.main(["render", "--db", db, "--out", out])
except OSError:
    pass
PY
run render --db "$D/db" --out "$D"; chk "half render after a render finishes" 0 "render"

# Every line separator str.splitlines() knows is refused.
fresh e16; before=$(state)
for sep in '\v' '\f' '\x1c' '\xc2\x85' '\xe2\x80\xa8' '\xe2\x80\xa9'; do
  bad=$(printf '%b' "a${sep}b")
  ed note 1 "$bad"; chk "note with $sep" 1 "note:"; ed add "$bad"; chk "add with $sep" 1 "add:"
done
same "line separators"

fresh e3; ed add "new / ask"; chk "add" 0 "940"
eq "add goes after the last row" "$(grep -A1 '^| 310 |' "$D/ASKS.md" | tail -n1)" "| 940 | $TODAY | new / ask |  |  | OPEN |  |  |"
eq "add changes one line" "$(changed | grep -c .)" 1
rebuilds add
# A suffixed id counts; a file ending without a newline and a CRLF file keep their endings.
for eol in '\n' '\r\n'; do
  D=$T/e4; rm -rf "${D:?}"; mkdir -p "$D"
  printf '%b' "# h$eol| 7 | a |$eol| 950e | b |" >"$D/ASKS.md"; run build --ledger "$D" --db "$D/db"
  ed add x; chk "add without final newline" 0 951
  eq "endings kept ($eol)" "$(od -An -c "$D/ASKS.md" | tr -d ' \n')" \
    "$(printf '%b' "# h$eol| 7 | a |$eol| 950e | b |$eol| 951 | $TODAY | x |  |  | OPEN |  |  |" | od -An -c | tr -d ' \n')"
done

fresh e5; before=$(state); TMO=()
for bad in "" $'two\nlines' $'a\rb' $'\377'; do
  ed note 1 "$bad"; chk "bad note text" 1 "note:"; ed add "$bad"; chk "bad add text" 1 "add:"
done; TMO=(timeout 60)
for bad in "" nonsense "bus:1 and more" $'bus:1\nx'; do ed close 1 --receipt "$bad"; chk "bad receipt '$bad'" 1 "close:"; done
ed note 12345 x; chk "unknown id" 1 "exactly one row"; ed close 939 --receipt bus:1; chk "duplicate id" 1 "exactly one row"
same "refused edits"
run note 1 x --db "$D/absent"; chk "edit on a missing DB" 1 "no completed build"
[ ! -e "$D/absent" ] || { echo "FAIL edit created a DB"; fail=1; }

for name in ASKS.md OPERATOR_TODO.md; do
  fresh e6; echo "appended elsewhere" >>"$D/$name"
  for c in "note 1 x" "close 1 --receipt bus:1" "add x"; do
    # shellcheck disable=SC2086
    ed $c
    case "$c" in note*) want="noted 1";; close*) want="closed 1";; add*) want="940";; esac
    chk "$c over a changed $name" 0 "$want"
  done
  grep -qF "appended elsewhere" "$D/$name" || { echo "FAIL direct append lost ($name)"; fail=1; }
  grep -qF "[$TODAY: x]" "$D/ASKS.md" || { echo "FAIL note lost beside append ($name)"; fail=1; }
  grep -qF "CLOSED RECEIPT: bus:1" "$D/ASKS.md" || { echo "FAIL close lost beside append ($name)"; fail=1; }
  grep -qE "^\| 940 \|" "$D/ASKS.md" || { echo "FAIL add lost beside append ($name)"; fail=1; }
done

# A direct markdown edit is imported before each edit command, not refused or lost.
fresh d1; sed -i 's/plain open/edited in markdown/' "$D/ASKS.md"
ed note 100 "after direct edit"; chk "note after a direct row edit" 0 "noted 100"
grep -q '^| 1 | 12-01 | edited in markdown |' "$D/ASKS.md" || { echo "FAIL direct row edit lost by note"; fail=1; }
grep -qF "after direct edit" "$D/ASKS.md" || { echo "FAIL note lost after direct edit"; fail=1; }
fresh d2; printf '| 102 | 12-02 | second open | rook | us | OPEN | e | - |\n' >>"$D/ASKS.md"
run build --ledger "$D" --db "$D/db"; chk "build with second open row" 0 "asks 10"
sed -i 's/^| 102 | 12-02 | second open | rook | us | OPEN |/| 102 | 12-02 | second open | rook | us | CLOSED RECEIPT: bus:5 |/' "$D/ASKS.md"
ed close 1 --receipt bus:6; chk "close after a direct close edit" 0 "closed 1"
grep -q '^| 102 |.*CLOSED RECEIPT: bus:5' "$D/ASKS.md" || { echo "FAIL direct close lost"; fail=1; }
grep -q '^| 1 |.*CLOSED RECEIPT: bus:6' "$D/ASKS.md" || { echo "FAIL asks close lost"; fail=1; }
fresh d3; printf '| 9999 | 12-09 | appended row | a | us | OPEN | e | - |\n' >>"$D/ASKS.md"
ed add "added row"; chk "add after an appended row" 0 "10000"
grep -q '^| 9999 | 12-09 | appended row |' "$D/ASKS.md" || { echo "FAIL appended row lost by add"; fail=1; }
grep -q '^| 10000 |' "$D/ASKS.md" || { echo "FAIL added row missing after append"; fail=1; }
eq "appended and added ids distinct" "$(grep -cE '^\| (9999|10000) \|' "$D/ASKS.md")" 2
fresh d4; printf '\n- [ ] direct todo line\n' >>"$D/OPERATOR_TODO.md"
printf '| 99 | 12-09 | direct repeats row | all | card | code | 01-02 | - | FIXED | none |\n' >>"$L/operator-repeats.md"
cp "$L/operator-repeats.md" "$D/operator-repeats.md"
run note 1 "after direct edits" --db "$D/db"; chk "note after todo and repeats edits" 0 "noted 1"
grep -qF -- '- [ ] direct todo line' "$D/OPERATOR_TODO.md" || { echo "FAIL direct todo edit lost"; fail=1; }
grep -qF 'direct repeats row' "$D/operator-repeats.md" || { echo "FAIL direct repeats edit lost"; fail=1; }
grep -qF "[$TODAY: after direct edits]" "$D/ASKS.md" || { echo "FAIL note lost after direct edits"; fail=1; }

# A missing source is a changed source, also on a DB that was never rendered.
for name in ASKS.md OPERATOR_TODO.md; do
  for c in render note; do
    fresh e9; rm -f "${D:?}/$name"; had=$(q "$D/db" "select group_concat(line||cells, ';') from asks")
    if [ "$c" = render ]; then run render --db "$D/db" --out "$D"; else run note 1 x --db "$D/db"; fi
    [ "$RC" != 0 ] || { echo "FAIL $c with $name missing: accepted"; fail=1; }
    [ ! -e "$D/$name" ] || { echo "FAIL $c recreated $name"; fail=1; }
    eq "$c with $name missing: DB unchanged" "$(q "$D/db" "select group_concat(line||cells, ';') from asks")" "$had"
  done
done

# A failure after the DB edit, or after a file was replaced, undoes both.
inject() { # what cmd...
  OUT=$(ASKS_OPEN_BIN=$STUB python3 - "$1" "$A" "${@:2}" --db "$D/db" 2>&1 <<'PY'
import importlib.util, sqlite3, sys
what, script, args = sys.argv[1], sys.argv[2], sys.argv[3:]
spec = importlib.util.spec_from_file_location("asks_inj", script)
asks = importlib.util.module_from_spec(spec); spec.loader.exec_module(asks)
real_write, real_connect, fired = asks.swap, sqlite3.connect, []
def write(target, expected, data, **kw):
    if what in ("ASKS.md", "OPERATOR_TODO.md") and str(target).endswith(what) and not fired:
        fired.append(1)
        raise OSError("injected")
    return real_write(target, expected, data, **kw)
class Con(sqlite3.Connection):
    def execute(self, sql, *a):
        if what not in ("ASKS.md", "OPERATOR_TODO.md") and sql == what and not fired:
            fired.append(1)
            raise sqlite3.OperationalError("injected")
        return super().execute(sql, *a)
asks.swap = write
sqlite3.connect = lambda *a, **k: real_connect(*a, factory=Con, **k)
sys.argv = [script] + args
sys.exit(asks.main())
PY
); RC=$?
}
for what in ASKS.md OPERATOR_TODO.md COMMIT; do
  fresh e7; sql "update todo set checked=1 where body like 'first%'"; before=$(state)
  inject "$what" add "doomed"; chk "injected $what failure" 1 injected
  same "failed $what"
  ed add "retried"; chk "retry after $what" 0 940
done

# Parallel edits wait for the locks and all survive.
fresh e8; exec 9>>"$D/ASKS.md.lock"; flock 9
pids=()
for c in "add one" "add two" "note 1 three"; do
  # shellcheck disable=SC2086
  ASKS_OPEN_BIN=$STUB timeout 60 python3 "$A" $c --db "$D/db" >/dev/null 2>&1 9<&- & pids+=($!)
done
sleep 2
eq "edits wait for the ledger lock" "$(cmp -s "$L/ASKS.md" "$D/ASKS.md" && echo waiting)" waiting
exec 9<&-
for pid in "${pids[@]}"; do wait "$pid" || { echo "FAIL parallel edit exit"; fail=1; }; done
eq "both adds survive" "$(grep -cE "^\| (940|941) \| $TODAY \| (one|two) " "$D/ASKS.md")" 2
grep -qF "[$TODAY: three]" "$D/ASKS.md" || { echo "FAIL parallel note lost"; fail=1; }
: >>"$ASKS_TODO_LOCK"; exec 9<"$ASKS_TODO_LOCK"; flock 9
ASKS_OPEN_BIN=$STUB timeout 60 python3 "$A" note 1 four --db "$D/db" >/dev/null 2>&1 9<&- & pid=$!
sleep 2
kill -0 "$pid" 2>/dev/null || { echo "FAIL edit did not wait for the todo lock"; fail=1; }
exec 9<&-; wait "$pid" || { echo "FAIL edit after todo lock"; fail=1; }

# The stand-in asks-open reads the edited file.
OUT=$("$STUB" --json "$D/ASKS.md"); RC=$?
chk "asks-open reads the new rows" 0 '"941"'

# 3. A source restored to an earlier render is refused, not overwritten.
fresh rv; setcell 1 5 DONE; run render --db "$D/db" --out "$D"
cp "$D/ASKS.md" "$T/earlier_render"
setcell 1 5 OPEN; run render --db "$D/db" --out "$D"
cp "$T/earlier_render" "$D/ASKS.md"; before=$(sum "$D/ASKS.md" "$D/OPERATOR_TODO.md")
run render --db "$D/db" --out "$D"; refused "render over an earlier restored source" "$D/ASKS.md" "$D/OPERATOR_TODO.md"
chk "restored source message" 1 "changed since build"

# 4. An explicit markdown status column is imported on rebuild.
H=$T/h; mkdir -p "$H"
cat >"$H/ASKS.md" <<'X'
# ASKS status column
| id | date | their words | owner | owed-by | state | evidence | next | status |
|---|---|---|---|---|---|---|---|---|
| 1 | 12-01 | plain open | rook | us | OPEN | e | - | open |
X
printf '# todo\n' >"$H/OPERATOR_TODO.md"
run build --ledger "$H" --db "$H/db"; chk "status column build" 0 "asks 1"
eq "status column imported open" "$(q "$H/db" "select status from asks where id='1'")" open
sed -i 's/| open |$/| closed |/' "$H/ASKS.md"
run build --ledger "$H" --db "$H/db"; chk "status column rebuild" 0 "asks 1"
eq "status-column-only edit imported" "$(q "$H/db" "select status from asks where id='1'")" closed
run add "another ask" --db "$H/db"; chk "add beside a status column" 0 "2"
eq "status column kept by an edit elsewhere" "$(q "$H/db" "select status from asks where id='1'")" closed

# Status-only SQL edits survive render, rebuild and another byte-identical render.
for layout in explicit state; do
  if [ "$layout" = explicit ]; then D=$H; id=1; desired=open
  else fresh sqlstatus; id=101; desired=closed
  fi
  sql "update asks set status='$desired' where id='$id'"
  run build --ledger "$D" --db "$D/db"; chk "pending SQL status $layout" 1 "unrendered edits"
  run render --db "$D/db" --out "$D"; chk "SQL status render $layout" 0 "render"
  cp "$D/ASKS.md" "$T/status-render"
  run build --ledger "$D" --db "$D/db"; chk "SQL status rebuild $layout" 0 "asks"
  eq "SQL status kept $layout" "$(q "$D/db" "select status from asks where id='$id'")" "$desired"
  run render --db "$D/db" --out "$D"; chk "SQL status rerender $layout" 0 "render"
  cmp "$D/ASKS.md" "$T/status-render" || fail=1
done

# 5. DB edits plus an outside ASKS.md append merge on render, ids by max+1.
fresh m1; setcell 1 5 DONE
printf '| 950 | 12-09 | outside ask | rook | us | OPEN | e | - |\n' >>"$D/ASKS.md"
run render --db "$D/db" --out "$D"; chk "table-row append merges" 0 "merged 1"
grep -q '^| 1 |.*| DONE |' "$D/ASKS.md" || { echo "FAIL DB edit lost in append merge"; fail=1; }
grep -q '^| 940 | 12-09 | outside ask | rook | us | OPEN | e | - |$' "$D/ASKS.md" \
  || { echo "FAIL appended row id not max+1"; fail=1; }
eq "merged row in DB" "$(q "$D/db" "select count(*) from asks where id='940'")" 1
fresh m2; setcell 1 5 DONE; echo "freeform outside ask" >>"$D/ASKS.md"
run render --db "$D/db" --out "$D"; chk "freeform append merges" 0 "merged 1"
grep -q "^| 940 | $TODAY | freeform outside ask |  |  | OPEN |  |  |$" "$D/ASKS.md" \
  || { echo "FAIL freeform append not a new row"; fail=1; }
fresh m3; sed -i 's/plain open/edited in markdown/' "$D/ASKS.md"; before=$(sum "$D/ASKS.md")
run render --db "$D/db" --out "$D"; refused "render refuses a non-append edit" "$D/ASKS.md"
chk "non-append edit message" 1 "changed since build"

# An appended table separator is kept as legacy text, not silently dropped.
fresh m5; printf '| 950 | 12-09 | outside ask | rook | us | OPEN | e | - |\n|---|---|---|---|---|---|---|---|\n' >>"$D/ASKS.md"
run render --db "$D/db" --out "$D"; chk "separator append merges" 0 "merged 1"
eq "separator append kept" "$(grep -c '^|---' "$D/ASKS.md")" 2
fresh m6; setcell 1 5 DONE
printf '|---|---|---|---|---|---|---|---|\n' >>"$D/ASKS.md"
run render --db "$D/db" --out "$D"; chk "separator append beside a DB edit" 0 "render"
grep -q '^| 1 |.*| DONE |' "$D/ASKS.md" || { echo "FAIL DB edit lost beside separator append"; fail=1; }
eq "separator beside DB edit kept" "$(grep -c '^|---' "$D/ASKS.md")" 2

# 5b. An append rendered to another folder is consumed once, not merged twice.
fresh m4; setcell 1 5 DONE
printf '| 950 | 12-09 | outside ask | rook | us | OPEN | e | - |\n' >>"$D/ASKS.md"
run render --db "$D/db" --out "$D/preview1"; chk "append to preview merges" 0 "merged 1"
run render --db "$D/db" --out "$D/preview2"; chk "second preview no duplicate" 0 "render"
eq "append imported once in DB" "$(q "$D/db" "select count(*) from asks where words='outside ask'")" 1
eq "preview outputs agree" "$(cmp -s "$D/preview1/ASKS.md" "$D/preview2/ASKS.md" && echo same)" same
run render --db "$D/db" --out "$D"; chk "render source after previews" 0 "render"
eq "still one appended row" "$(q "$D/db" "select count(*) from asks where words='outside ask'")" 1

# 2. A locked or read-only DB: render leaves both files untouched.
fresh w1; before=$(sum "$D/ASKS.md" "$D/OPERATOR_TODO.md")
python3 - "$D/db" <<'PY' &
import sqlite3, sys, time
c = sqlite3.connect(sys.argv[1])
c.execute("BEGIN IMMEDIATE")
time.sleep(4)
PY
holder=$!
sleep 1
run render --db "$D/db" --out "$D"; refused "render with locked DB" "$D/ASKS.md" "$D/OPERATOR_TODO.md"
chk "locked DB message" 1 "locked or read-only"
wait "$holder" || true
fresh w1; before=$(sum "$D/ASKS.md" "$D/OPERATOR_TODO.md")
inject "UPDATE meta SET value=value WHERE key='schema_version'" render --out "$D"
refused "render with read-only DB" "$D/ASKS.md" "$D/OPERATOR_TODO.md"
chk "read-only DB message" 1 "locked or read-only"

# 6. A hard kill between writing the files and COMMIT is detected and recovered.
fresh k1; before=$(sum "$D/ASKS.md" "$D/OPERATOR_TODO.md")
ASKS_OPEN_BIN=$STUB python3 - "$A" "$D/db" >/dev/null 2>&1 <<'PY'
import importlib.util, os, signal, sqlite3, sys
script, db = sys.argv[1:3]
spec = importlib.util.spec_from_file_location("asks_kill", script)
asks = importlib.util.module_from_spec(spec); spec.loader.exec_module(asks)
real_connect = sqlite3.connect
class Con(sqlite3.Connection):
    def execute(self, sql, *a):
        if sql == "COMMIT":
            os.kill(os.getpid(), signal.SIGKILL)
        return super().execute(sql, *a)
sqlite3.connect = lambda *a, **k: real_connect(*a, factory=Con, **k)
sys.argv = [script, "note", "1", "killed note", "--db", db]
asks.main()
PY
RC=$?
[ "$RC" != 0 ] || { echo "FAIL kill wrapper survived"; fail=1; }
[ -f "$D/db-render-pending.json" ] || { echo "FAIL killed render left no pending marker"; fail=1; }
grep -q "killed note" "$D/ASKS.md" || { echo "FAIL killed render files not ahead of DB"; fail=1; }
eq "killed note not committed in DB" "$(q "$D/db" "select count(*) from asks where words like '%killed note%'")" 0
run render --db "$D/db" --out "$D"; chk "next run recovers killed render" 0 "render"
eq "recovered files match DB" "$(sum "$D/ASKS.md" "$D/OPERATOR_TODO.md")" "$before"
[ ! -e "$D/db-render-pending.json" ] || { echo "FAIL pending marker left after recovery"; fail=1; }
# A kill between the two files: the next run puts both back.
fresh k3; before=$(sum "$D/ASKS.md" "$D/OPERATOR_TODO.md")
ASKS_OPEN_BIN=$STUB python3 - "$A" "$D/db" >/dev/null 2>&1 <<'PY'
import importlib.util, os, signal, sys
script, db = sys.argv[1:3]
spec = importlib.util.spec_from_file_location("asks_kill_mid", script)
asks = importlib.util.module_from_spec(spec); spec.loader.exec_module(asks)
real = asks.swap
def write(target, expected, data, **kw):
    if str(target).endswith("OPERATOR_TODO.md"):
        os.kill(os.getpid(), signal.SIGKILL)
    return real(target, expected, data, **kw)
asks.swap = write
sys.argv = [script, "note", "1", "mid-write note", "--db", db]
asks.main()
PY
RC=$?
[ "$RC" != 0 ] || { echo "FAIL mid-write kill wrapper survived"; fail=1; }
[ -f "$D/db-render-pending.json" ] || { echo "FAIL mid-write kill left no pending marker"; fail=1; }
grep -q "mid-write note" "$D/ASKS.md" || { echo "FAIL mid-write kill did not write the first file"; fail=1; }
run render --db "$D/db" --out "$D"; chk "render after mid-write kill" 0 "render"
eq "both files restored after mid-write kill" "$(sum "$D/ASKS.md" "$D/OPERATOR_TODO.md")" "$before"
[ ! -e "$D/db-render-pending.json" ] || { echo "FAIL pending marker left after mid-write recovery"; fail=1; }
# Simulate a legacy journal from before atomic exchange and its torn write.
kill_torn() { # bytes cut off the end, then the edit command
  ASKS_OPEN_BIN=$STUB python3 - "$A" "$D/db" "$@" >/dev/null 2>&1 <<'PY'
import importlib.util, os, signal, sys
script, db, cut = sys.argv[1:4]
spec = importlib.util.spec_from_file_location("asks_kill_torn", script)
asks = importlib.util.module_from_spec(spec); spec.loader.exec_module(asks)
def write(target, expected, data, **kw):
    import json
    journal = asks.pending_path(db)
    payload = json.loads(journal.read_text())
    del payload["atomic"]
    journal.write_text(json.dumps(payload))
    with open(target, "wb") as fh:
        fh.write(data[:len(data) - int(cut)])
        fh.flush()
        os.kill(os.getpid(), signal.SIGKILL)
asks.swap = write
sys.argv = [script, *sys.argv[4:], "--db", db]
asks.main()
PY
  ! cmp -s "$D/ASKS.md" "$L/ASKS.md" || { echo "FAIL kill did not tear ASKS.md"; fail=1; }
}
for torn in "400 note 1 torn" "9 add torn"; do # the second cut falls inside the new last row
  fresh k4; before=$(sum "$D/ASKS.md" "$D/OPERATOR_TODO.md")
  # shellcheck disable=SC2086
  kill_torn $torn
  run render --db "$D/db" --out "$D"; chk "next run after a torn write ($torn)" 0 "render"
  eq "torn file restored ($torn)" "$(sum "$D/ASKS.md" "$D/OPERATOR_TODO.md")" "$before"
  [ ! -e "$D/db-render-pending.json" ] || { echo "FAIL pending marker left after torn recovery ($torn)"; fail=1; }
done
# A row added after the killed render's own bytes is never merged: every run stops, changes
# nothing and names the bytes from before, until the file is put right.
late='| 950 | 12-09 | late row | a | us | OPEN | e | - |'
stopped() { # name
  local was; was=$(sum "$D/ASKS.md" "$D/OPERATOR_TODO.md" "$D/db")
  run render --db "$D/db" --out "$D"; chk "$1" 1 "db-render-pending.json.ASKS.md.before"
  run note 1 again --db "$D/db"; chk "$1, second run" 1 "an earlier render was cut off"
  run build --ledger "$D" --db "$D/db"; chk "$1, build" 1 "an earlier render"
  eq "$1: nothing changed" "$(sum "$D/ASKS.md" "$D/OPERATOR_TODO.md" "$D/db")" "$was"
}
put_right() { # name: copy the file back, run, add the row, run again
  cp "$D/db-render-pending.json.ASKS.md.before" "$D/ASKS.md"
  run render --db "$D/db" --out "$D"; chk "$1: copied back" 0 "render"
  echo "$late" >>"$D/ASKS.md"
  run render --db "$D/db" --out "$D"; chk "$1: put right" 0 "render"
  eq "$1: row imported once" "$(q "$D/db" "select count(*) from asks where words='late row' and ncols=8")" 1
  eq "$1: recovery files gone" "$(find "$D" -name 'db-render-pending*' | wc -l)" 0
}
fresh k5; kill_torn 400 note 1 torn; printf '\n%s\n' "$late" >>"$D/ASKS.md"
stopped "torn file with a new row"; put_right "torn file with a new row"
fresh k5; kill_torn 400 note 1 torn; echo "$late" >>"$D/ASKS.md"
run build --ledger "$D" --db "$D/db" --force; chk "forced build takes the files" 0 "asks"
eq "forced build drops the marker" "$(find "$D" -name 'db-render-pending*' | wc -l)" 0
# A ledger ending at its last row: a cut-short added row still starts with the old bytes.
table_end() { # dir
  fresh "$1"; sed -i '/^free-form/,$d' "$D/ASKS.md"; cp "$D/ASKS.md" "$D/old"
  run build --ledger "$D" --db "$D/db" --force; chk "build $1" 0 "asks 9"
}
table_end k6; kill_torn 20 add torn; echo "$late" >>"$D/ASKS.md"
stopped "row added to a cut-short row"; put_right "row added to a cut-short row"
table_end k6; kill_torn 20 add torn; cp "$D/old" "$D/ASKS.md"; echo "$late" >>"$D/ASKS.md"
stopped "whole row where the added row went"; put_right "whole row where the added row went"
# Untouched old bytes plus a row, which the killed note cannot have written: the row is imported.
fresh k6; kill_torn 0 note 1 whole; cp "$L/ASKS.md" "$D/ASKS.md"; echo "$late" >>"$D/ASKS.md"
run render --db "$D/db" --out "$D"; chk "row after the old bytes" 0 "merged 1"
eq "row after the old bytes imported" "$(q "$D/db" "select count(*) from asks where words='late row' and ncols=8")" 1
# A recovery that is itself killed inside its write is finished by the next run.
fresh k7; before=$(sum "$D/ASKS.md" "$D/OPERATOR_TODO.md"); kill_torn 400 note 1 torn
head -c 500 "$L/ASKS.md" >"$D/ASKS.md"
run render --db "$D/db" --out "$D"; chk "run after a killed recovery" 0 "render"
eq "file restored after a killed recovery" "$(sum "$D/ASKS.md" "$D/OPERATOR_TODO.md")" "$before"
fresh k8; kill_torn 0 note 1 whole; echo "$late" >>"$D/ASKS.md"
stopped "row after a whole write"; put_right "row after a whole write"
eq "killed note rolled back" "$(grep -c whole "$D/ASKS.md")" 0
# A render killed while it merged one appended row, then a second row: neither is lost.
fresh k9; echo "${late/late row/first row}" >>"$D/ASKS.md"; setcell 1 5 DONE
kill_torn 0 render --out "$D"; echo "$late" >>"$D/ASKS.md"
stopped "row after a killed merge"; put_right "row after a killed merge"
eq "first row kept in DB" "$(q "$D/db" "select count(*) from asks where words='first row'")" 1
eq "both rows once in the file" "$(grep -cE 'first row|late row' "$D/ASKS.md")" 2
# A row equal to the killed one, added before the render wrote anything, looks like the render's
# own: it is undone, but the run says so and keeps the bytes.
fresh k9; kill_torn 0 add twin; cp "$D/ASKS.md" "$D/held"
run render --db "$D/db" --out "$D"; chk "undone render is named" 0 "what it held is in"
eq "undone bytes kept" "$(sum "$D"/db-undone-*.ASKS.md)" "$(sum "$D/held")"
# A second recovery, after one killed inside its write, does not replace that copy.
cp "$D/held" "$T/held"; fresh k9; kill_torn 0 add twin; cp "$D/db-render-pending.json" "$D/marker"
run render --db "$D/db" --out "$D"; cp "$D/marker" "$D/db-render-pending.json"; head -c 300 "$L/ASKS.md" >"$D/ASKS.md"
run render --db "$D/db" --out "$D"; chk "second recovery" 0 "render"
chk "existing undone copy is named" 0 "what it held is in"
eq "first undone copy kept" "$(sum "$D"/db-undone-*.ASKS.md)" "$(sum "$T/held")"
# A database that cannot be written: the run says what to do, and works once that is done.
fresh k9; kill_torn 0 note 1 whole; python3 -c 'import sqlite3,sys,time
c=sqlite3.connect(sys.argv[1]); c.execute("BEGIN IMMEDIATE"); print("held",flush=True); time.sleep(60)' "$D/db" >"$D/hold" & pid=$!
for _ in $(seq 50); do [ -s "$D/hold" ] && break; sleep 0.1; done
run render --db "$D/db" --out "$D"; chk "recovery with a held database" 1 "then run this again"
kill "$pid"; wait "$pid" 2>/dev/null
run render --db "$D/db" --out "$D"; chk "recovery once the database is free" 0 "render"
eq "no record left after that" "$(find "$D" -name 'db-render-pending*' | wc -l)" 0
# A to-do line added after a kill is refused, not lost, and build then works with no leftovers.
fresh k9; kill_torn 0 note 1 whole; echo "- [ ] later" >>"$D/OPERATOR_TODO.md"
run render --db "$D/db" --out "$D"; chk "to-do line after a kill" 1 "source OPERATOR_TODO.md changed since build"
grep -q '^- \[ \] later' "$D/OPERATOR_TODO.md" || { echo "FAIL to-do line lost after a kill"; fail=1; }
run build --ledger "$D" --db "$D/db"; chk "build after that refusal" 0 "asks 9"
# A record that cannot be read is kept, not dropped.
fresh k9; kill_torn 400 note 1 torn; echo '{' >"$D/db-render-pending.json"; before=$(sum "$D/ASKS.md" "$D/db")
run render --db "$D/db" --out "$D"; chk "unreadable record" 1 "cannot be read"
eq "unreadable record: nothing changed" "$(sum "$D/ASKS.md" "$D/db")" "$before"
[ -f "$D/db-render-pending.json" ] || { echo "FAIL unreadable record dropped"; fail=1; }
# A kill after COMMIT (before the marker is removed) keeps the committed files.
fresh k2
ASKS_OPEN_BIN=$STUB python3 - "$A" "$D/db" >/dev/null 2>&1 <<'PY'
import importlib.util, os, signal, sys
script, db = sys.argv[1:3]
spec = importlib.util.spec_from_file_location("asks_kill2", script)
asks = importlib.util.module_from_spec(spec); spec.loader.exec_module(asks)
def clear(db_path):
    os.kill(os.getpid(), signal.SIGKILL)
asks.clear_pending = clear
sys.argv = [script, "note", "1", "committed note", "--db", db]
asks.main()
PY
[ -f "$D/db-render-pending.json" ] || { echo "FAIL post-commit kill left no marker"; fail=1; }
run render --db "$D/db" --out "$D"; chk "next run finishes a committed render" 0 "render"
eq "committed note kept once" "$(grep -c 'committed note' "$D/ASKS.md")" 1
[ ! -e "$D/db-render-pending.json" ] || { echo "FAIL post-commit pending marker left"; fail=1; }

# 6b. Failure with a partial staged file leaves the live ledger intact.
fresh p1; before=$(state); dbsum=$(sha256sum <"$D/db")
OUT=$(ASKS_OPEN_BIN=$STUB python3 - "$A" "$D/db" <<'PY'
import importlib.util, pathlib, sys
script, db = sys.argv[1:3]
spec = importlib.util.spec_from_file_location("asks_partial", script)
asks = importlib.util.module_from_spec(spec); spec.loader.exec_module(asks)
def partial(tmp, target, flags):
    tmp.write_bytes(tmp.read_bytes()[:8])
    raise OSError("injected partial")
asks.rename = partial
sys.argv = [script, "note", "1", "doomed", "--db", db]
try:
    asks.main()
except OSError as e:
    print(e)
PY
); RC=$?
chk "partial write note reports" 0 "injected partial"
eq "partial write note leaves files" "$(state)" "$before"
eq "partial write note leaves DB" "$(sha256sum <"$D/db")" "$dbsum"
fresh p2; setcell 1 5 DONE; before=$(sum "$D/ASKS.md" "$D/OPERATOR_TODO.md")
OUT=$(ASKS_OPEN_BIN=$STUB python3 - "$A" "$D/db" "$D" <<'PY'
import importlib.util, pathlib, sys
script, db, out = sys.argv[1:4]
spec = importlib.util.spec_from_file_location("asks_partial_render", script)
asks = importlib.util.module_from_spec(spec); spec.loader.exec_module(asks)
def partial(tmp, target, flags):
    tmp.write_bytes(tmp.read_bytes()[:8])
    raise OSError("injected partial")
asks.rename = partial
sys.argv = [script, "render", "--db", db, "--out", out]
try:
    asks.main()
except OSError as e:
    print(e)
PY
); RC=$?
chk "partial render reports" 0 "injected partial"
eq "partial render leaves files" "$(sum "$D/ASKS.md" "$D/OPERATOR_TODO.md")" "$before"
run render --db "$D/db" --out "$D"; chk "retry partial render" 0 "render"
grep -q '| 1 |.*| DONE |' "$D/ASKS.md" || { echo "FAIL retry did not render edit"; fail=1; }

# 7. tidy lists refused open rows and a proposed tidy, computed on a copy.
fresh t1
before=$(state); dbsum=$(sha256sum <"$D/db")
run tidy --db "$D/db"; chk "tidy runs" 0 "nothing changed"
grep -qF 'id 101: close would still read open; tidy:' <<<"$OUT" || { echo "FAIL tidy missed would-read-open row: $OUT"; fail=1; }
grep -qF 'id 901e: 6 cells, not 8; tidy: | 901e | 12-03 | suffix id | rook | us | OPEN: wait |  |  |' <<<"$OUT" \
  || { echo "FAIL tidy missed short row: $OUT"; fail=1; }
grep -qF 'id 939: id appears 2 times; tidy:' <<<"$OUT" || { echo "FAIL tidy missed duplicate id: $OUT"; fail=1; }
eq "tidy left files" "$(state)" "$before"
eq "tidy left DB" "$(sha256sum <"$D/db")" "$dbsum"
# In WAL mode with a reader open, the last commit is only in the -wal file: tidy still sees it.
fresh t3; python3 -c 'import sqlite3,sys,time
c=sqlite3.connect(sys.argv[1]); c.execute("PRAGMA journal_mode=WAL"); c.execute("BEGIN")
c.execute("SELECT count(*) FROM asks").fetchone(); print("held",flush=True); time.sleep(60)' "$D/db" >"$D/hold" & pid=$!
for _ in $(seq 50); do [ -s "$D/hold" ] && break; sleep 0.1; done
run add "in the wal" --db "$D/db"; chk "add in WAL mode" 0 "940"
run tidy --db "$D/db"; chk "tidy sees a commit in the -wal" 0 "nothing changed"
kill "$pid"; wait "$pid" 2>/dev/null
D=$T/t2; mkdir -p "$D"
printf '# h\n| 2 | 12-01 | OPEN thing | rook | us | waiting | e | - |\n' >"$D/ASKS.md"
printf '# t\n' >"$D/OPERATOR_TODO.md"
ASKS_OPEN_BIN=$STUB python3 "$A" build --ledger "$D" --db "$D/db" >/dev/null 2>&1
run tidy --db "$D/db"; chk "tidy on no-state-word row" 0 "nothing changed"
grep -qF 'id 2: no state word; tidy: | 2 | 12-01 | OPEN thing | rook | us | OPEN: waiting | e | - |' <<<"$OUT" \
  || { echo "FAIL tidy missed no-state-word row: $OUT"; fail=1; }
D=$T/t4; mkdir -p "$D"
printf '# h\n| id | date | words | owner | owed-by | state | evidence | next |\n|---|---|---|---|---|---|---|---|\n| 7 | 12-01 | piped | rook | us | OPEN a\\|b | e | - |\n' >"$D/ASKS.md"
printf '# t\n' >"$D/OPERATOR_TODO.md"
ASKS_OPEN_BIN=$STUB python3 "$A" build --ledger "$D" --db "$D/db" >/dev/null 2>&1
run tidy --db "$D/db"; chk "tidy on a piped state row" 0 "nothing changed"
grep -qF 'id 7: state cell contains a pipe; tidy: close without the state-before-close note: | 7 | 12-01 | piped | rook | us | CLOSED RECEIPT: bus:0 | e | - |' <<<"$OUT" \
  || { echo "FAIL tidy missed piped-state row: $OUT"; fail=1; }
ed close 7 --receipt bus:1; chk "close still refuses a piped state row" 1 "contains a pipe"

# 8. Closing an already closed row is a no-op with a message.
fresh n1; ed close 1 --receipt bus:7; chk "first close" 0 "closed 1"
before=$(state)
ed close 1 --receipt bus:8; chk "second close" 0 "already closed"; same "second close is a no-op"
eq "one state-before-close note" "$(grep -c 'state before close' "$D/ASKS.md")" 1
grep -q 'bus:7' "$D/ASKS.md" || { echo "FAIL first receipt lost"; fail=1; }
! grep -q 'bus:8' "$D/ASKS.md" || { echo "FAIL second receipt written"; fail=1; }

# 9. A DB built by an older asks.py (schema 1, as built by 5027488) is refused until rebuilt.
fresh v1; sql "update meta set value='1' where key='schema_version'"
before=$(sum "$D/ASKS.md" "$D/OPERATOR_TODO.md")
for c in "render --db $D/db --out $D" "open --db $D/db" "counts --db $D/db" "tidy --db $D/db" \
         "note 1 x --db $D/db" "add x --db $D/db"; do
  # shellcheck disable=SC2086
  run $c
  [ "$RC" != 0 ] || { echo "FAIL old schema accepted: $c"; fail=1; }
  grep -q "older asks.py" <<<"$OUT" || { echo "FAIL old schema message for $c: $OUT"; fail=1; }
done
eq "old schema left files untouched" "$(sum "$D/ASKS.md" "$D/OPERATOR_TODO.md")" "$before"
run build --ledger "$D" --db "$D/db"; chk "rebuild old-schema DB" 0 "asks 9"
chk "old-schema rebuild message" 0 "schema 1 -> 3"
run render --db "$D/db" --out "$D"; chk "render after old-schema rebuild" 0 "render"
# A schema-1 DB built before the tool marker existed still names the older schema and rebuilds.
fresh v1b; sql "delete from meta where key='tool'"; sql "update meta set value='1' where key='schema_version'"
before=$(sum "$D/ASKS.md" "$D/OPERATOR_TODO.md")
for c in "render --db $D/db --out $D" "open --db $D/db" "counts --db $D/db" "tidy --db $D/db" \
         "note 1 x --db $D/db" "add x --db $D/db"; do
  # shellcheck disable=SC2086
  run $c
  [ "$RC" != 0 ] || { echo "FAIL schema-1-no-tool accepted: $c"; fail=1; }
  grep -q "older asks.py" <<<"$OUT" || { echo "FAIL schema-1-no-tool message for $c: $OUT"; fail=1; }
done
eq "schema-1-no-tool left files untouched" "$(sum "$D/ASKS.md" "$D/OPERATOR_TODO.md")" "$before"
run build --ledger "$D" --db "$D/db"; chk "rebuild schema-1-no-tool DB" 0 "asks 9"
chk "schema-1-no-tool rebuild message" 0 "schema 1 -> 3"

# An old-schema DB holding unrendered edits is refused like a current one.
fresh v2; sql "update meta set value='2' where key='schema_version'"
sql "update asks set cells=replace(cells,'plain open','edited'), words='edited' where id='1'"
before=$(sum "$D/db")
run build --ledger "$D" --db "$D/db"; refused "rebuild old-schema DB over edits" "$D/db"
chk "old-schema unrendered message" 1 "holds unrendered edits"
run build --ledger "$D" --db "$D/db" --force; chk "forced old-schema rebuild" 0 "asks 9"

LIVE=${LAUNCHER_LEDGER:-$HOME/.sessions/launcher-ledger}
if [ -f "$LIVE/ASKS.md" ] && [ -f "$LIVE/OPERATOR_TODO.md" ]; then
  OUT=$(python3 "$A" migrate --ledger "$LIVE" --work "$T/live" --parity 2>&1); RC=$?
  chk "live copy migrate exits 0" 0 "cmp ASKS.md: OK"
  chk "live copy todo cmp" 0 "cmp OPERATOR_TODO.md: OK"
  chk "live copy asks-open parity" 0 "asks-open parity: OK"
else
  echo "skip live ledger migrate (no ledger at LAUNCHER_LEDGER)"
fi

# render --out refuses a symlinked target: the write would go through it.
D2=$T/symr; L2=$T/symled; rm -rf "$D2" "$L2"; mkdir -p "$D2/real" "$L2"
cp "$L/ASKS.md" "$L2/ASKS.md"; cp "$L/OPERATOR_TODO.md" "$L2/OPERATOR_TODO.md" 2>/dev/null || true
python3 "$A" build --ledger "$L2" --db "$T/symdb.sqlite" >/dev/null
cp "$L2/ASKS.md" "$D2/real/victim.md"; ln -s "$D2/real/victim.md" "$D2/ASKS.md"
OUT=$(ASKS_TODO_LOCK="$ASKS_TODO_LOCK" python3 "$A" render --db "$T/symdb.sqlite" --out "$D2" 2>&1); RC=$?
chk "render refuses a symlinked target" 1 "is a symlink"
cmp -s "$D2/real/victim.md" "$L2/ASKS.md" || { echo "FAIL victim rewritten through symlink"; fail=1; }

# Recovery and render never write through a symlink.
fresh s1; kill_torn 0 note 1 whole
printf 'changed after kill\n' >"$D/ASKS.md"; printf 'safe\n' >"$T/victim"
ln -s "$T/victim" "$D/db-render-pending.json.ASKS.md.before"
run render --db "$D/db" --out "$D"; chk "recovery refuses symlinked before file" 1 "is a symlink"
eq "before symlink victim unchanged" "$(cat "$T/victim")" safe
fresh s2; kill_torn 0 note 1 whole; cp "$D/ASKS.md" "$T/victim2"; was=$(sum "$T/victim2")
rm "$D/ASKS.md"; ln -s "$T/victim2" "$D/ASKS.md"
run render --db "$D/db" --out "$D"; chk "recovery refuses symlinked target" 1 "is a symlink"
eq "target symlink victim unchanged" "$(sum "$T/victim2")" "$was"
fresh s3; before=$(state); ln -s "$D/db" "$D/linkdb"
run render --db "$D/linkdb" --out "$D"; chk "render refuses a symlinked DB" 1 "is a symlink"
same "render with a symlinked DB"
fresh s4; kill_torn 0 note 1 whole; mkdir -p "$T/evil"; printf 'ORIGINAL\n' >"$T/evil/ASKS.md"
python3 - "$D/db-render-pending.json" "$T/evil/ASKS.md" <<'PY'
import base64, json, sys
p, victim = sys.argv[1:]
cur = open(victim, "rb").read()
d = json.load(open(p))
d["files"] = [{"path": victim, "old": base64.b64encode(b"PWNED\n").decode(), "new": base64.b64encode(cur).decode()}]
open(p, "w").write(json.dumps(d))
PY
run render --db "$D/db" --out "$D"; chk "recovery refuses a journal target outside the run" 1 "outside the folders this run may write into"
eq "journal victim unchanged" "$(cat "$T/evil/ASKS.md")" ORIGINAL

# 10. operator-repeats.md: every column kept, byte-exact render, missing file tolerated.
RR=$T/rr; rm -rf "$RR"; mkdir -p "$RR/led" "$RR/out"
cp "$L/ASKS.md" "$L/OPERATOR_TODO.md" "$RR/led/"
cat >"$RR/led/operator-repeats.md" <<'X'
# repeats fixture
Notes said twice: fan out, then keep working.
| # | Rule | Said | Agents | Fix location | Kind | Fix date | Check | Status | After-fix repeats |
|---|---|---|---|---|---|---|---|---|---|---|
| 1 | Fan out to subagents. | 2 | perp | card | code | 01-02->01-03 | - | RECURRED | P 01-04; K 01-05 |
| 2 | Escaped \| pipe rule. | 1 | all | card | prose | 01-02 | - | FIXED-CODE | none (checked 01-05) |
| 3 | Short row. | 1 | perp | card | code | 01-02 | - | RECURRED-REGRESSION |
Also said twice: stop on every position.
X
run migrate --ledger "$RR/led" --work "$RR/w"; chk "repeats migrate exits 0" 0 "cmp operator-repeats.md: OK"
eq "repeats rows imported" "$(q "$RR/w/asks.sqlite" 'select count(*) from repeats')" 3
eq "repeats id kept" "$(q "$RR/w/asks.sqlite" "select id from repeats where rule='Fan out to subagents.'")" 1
eq "repeats status column" "$(q "$RR/w/asks.sqlite" "select status from repeats where id='3'")" RECURRED-REGRESSION
eq "repeats after-fix kept" "$(q "$RR/w/asks.sqlite" "select after_fix from repeats where id='1'")" "P 01-04; K 01-05"
eq "repeats escaped pipe kept" "$(q "$RR/w/asks.sqlite" "select rule from repeats where id='2'")" "Escaped | pipe rule."
eq "repeats short row cells" "$(q "$RR/w/asks.sqlite" "select ncols from repeats where id='3'")" 9
cmp -s "$RR/led/operator-repeats.md" "$RR/w/out/operator-repeats.md" || { echo "FAIL repeats render differs"; fail=1; }
eq "repeats non-table lines kept" "$(q "$RR/w/asks.sqlite" "select count(*) from legacy where source='operator-repeats.md' and kind='freeform'")" 2
run counts --db "$RR/w/asks.sqlite"; chk "repeats counts" 0 "repeats: 3"
# A DB edit of a repeats row renders back from cells.
python3 - "$RR/w/asks.sqlite" <<'PY'
import json, sqlite3, sys
con = sqlite3.connect(sys.argv[1])
line, cells = con.execute("select line, cells from repeats where id='1'").fetchone()
cells = json.loads(cells); cells[1] = "edited rule"
con.execute("update repeats set cells=? where line=?", (json.dumps(cells), line))
con.commit()
PY
run render --db "$RR/w/asks.sqlite" --out "$RR/out2"
grep -qF '| 1 | edited rule |' "$RR/out2/operator-repeats.md" || { echo "FAIL repeats edit not rendered"; fail=1; }
grep -qF 'Escaped \| pipe rule.' "$RR/out2/operator-repeats.md" || { echo "FAIL untouched repeats row rewritten"; fail=1; }
# A changed repeats source is refused, like the other two files.
run build --ledger "$RR/led" --db "$RR/db"; [ "$RC" = 0 ] || { echo "FAIL repeats build"; fail=1; }
echo appended >>"$RR/led/operator-repeats.md"
before=$(sum "$RR/led/operator-repeats.md")
run render --db "$RR/db" --out "$RR/out3"; refused "render over a changed repeats" "$RR/led/operator-repeats.md"
chk "changed repeats message" 1 "source operator-repeats.md changed since build"
# A missing repeats file leaves the other two untouched.
rm "$RR/led/operator-repeats.md"
run migrate --ledger "$RR/led" --work "$RR/w2"; chk "migrate without repeats" 0 "cmp OPERATOR_TODO.md: OK"
[ ! -e "$RR/w2/out/operator-repeats.md" ] || { echo "FAIL render wrote repeats without a source"; fail=1; }
run migrate --ledger "$RR/led" --work "$RR/w3"; chk "no repeats announces none found" 0 "repeats: none found"

# 11. Deployed names: install.sh drops the .py from both scripts, asks loads crss-ledger beside it.
TB=$T/bin; rm -rf "$TB"; mkdir -p "$TB"
cp "$ROOT/scripts/asks.py" "$TB/asks"; cp "$ROOT/scripts/crss-ledger.py" "$TB/crss-ledger"; chmod +x "$TB/asks"
OUT=$(ASKS_OPEN_BIN=$STUB "$TB/asks" --help 2>&1); RC=$?
chk "deployed asks starts" 0 "build"
OUT=$(ASKS_OPEN_BIN=$STUB "$TB/asks" migrate --ledger "$L" --work "$T/wd" 2>&1); RC=$?
chk "deployed names migrate" 0 "cmp ASKS.md: OK"
chk "deployed names todo cmp" 0 "cmp OPERATOR_TODO.md: OK"

# 12. A repeats file in another folder: every write goes back to its own source path.
RF=$T/rf; rm -rf "$RF"; mkdir -p "$RF/led" "$RF/rep"
cp "$L/ASKS.md" "$L/OPERATOR_TODO.md" "$RF/led/"
cat >"$RF/rep/operator-repeats.md" <<'X'
# repeats elsewhere
Notes said twice: fan out.
| # | Rule | Said | Agents | Fix location | Kind | Fix date | Check | Status | After-fix repeats |
|---|---|---|---|---|---|---|---|---|---|
| 1 | Fan out to subagents. | 2 | perp | card | code | 01-02 | - | RECURRED | P 01-04 |
X
run build --ledger "$RF/led" --db "$RF/db" --repeats "$RF/rep/operator-repeats.md"
chk "build announces repeats path" 0 "repeats: $RF/rep/operator-repeats.md"
eq "repeats elsewhere imported" "$(q "$RF/db" 'select count(*) from repeats')" 1
ino=$(stat -c %i "$RF/rep/operator-repeats.md"); repbefore=$(sum "$RF/rep/operator-repeats.md"); before=$(sum "$RF/rep/operator-repeats.md" "$RF/led/ASKS.md")
run note 1 "elsewhere note" --db "$RF/db"; chk "note with repeats elsewhere" 0 "noted 1"
eq "unchanged repeats left alone" "$(sum "$RF/rep/operator-repeats.md")" "$repbefore"
eq "repeats inode kept" "$(stat -c %i "$RF/rep/operator-repeats.md")" "$ino"
[ ! -e "$RF/led/operator-repeats.md" ] || { echo "FAIL repeats copied beside ASKS.md"; fail=1; }
grep -qF "elsewhere note" "$RF/led/ASKS.md" || { echo "FAIL note lost"; fail=1; }
python3 - "$RF/db" <<'PY'
import json, sqlite3, sys
con = sqlite3.connect(sys.argv[1])
line, cells = con.execute("select line, cells from repeats where id='1'").fetchone()
cells = json.loads(cells); cells[1] = "edited elsewhere"
con.execute("update repeats set cells=? where line=?", (json.dumps(cells), line)); con.commit()
PY
run render --db "$RF/db" --out "$RF/led"; chk "render to ledger writes repeats back" 0 "render"
[ "$(stat -c %i "$RF/rep/operator-repeats.md")" != "$ino" ] || { echo "FAIL repeats reused inode"; fail=1; }
grep -qF "edited elsewhere" "$RF/rep/operator-repeats.md" || { echo "FAIL repeats edit not in its own file"; fail=1; }
[ ! -e "$RF/led/operator-repeats.md" ] || { echo "FAIL repeats written beside ASKS.md"; fail=1; }
rm -rf "$RF/other"; run render --db "$RF/db" --out "$RF/other"; chk "render elsewhere writes all three" 0 "render"
cmp -s "$RF/rep/operator-repeats.md" "$RF/other/operator-repeats.md" || { echo "FAIL other folder misses repeats"; fail=1; }
# ASKS.md and OPERATOR_TODO.md must still share a folder.
mkdir "$RF/other2"; cp "$RF/led/OPERATOR_TODO.md" "$RF/other2/"
python3 - "$RF/db" "$RF/other2/OPERATOR_TODO.md" <<'PY'
import sqlite3, sys
con = sqlite3.connect(sys.argv[1])
con.execute("update meta set value=? where key='source_path:OPERATOR_TODO.md'", (sys.argv[2],)); con.commit()
PY
before=$(sum "$RF/rep/operator-repeats.md" "$RF/led/ASKS.md")
run note 1 "split folders" --db "$RF/db"; refused "note with split sources" "$RF/rep/operator-repeats.md" "$RF/led/ASKS.md"
chk "split folders message" 1 "different folders"
python3 - "$RF/db" "$RF/led/OPERATOR_TODO.md" <<'PY'
import sqlite3, sys
con = sqlite3.connect(sys.argv[1])
con.execute("update meta set value=? where key='source_path:OPERATOR_TODO.md'", (sys.argv[2],)); con.commit()
PY
# A symlinked repeats source is refused by the edit commands.
mv "$RF/rep/operator-repeats.md" "$RF/real.md"; ln -s "$RF/real.md" "$RF/rep/operator-repeats.md"
before=$(sum "$RF/rep/operator-repeats.md" "$RF/led/ASKS.md")
run note 1 "symlink source" --db "$RF/db"; refused "note with a symlinked repeats source" "$RF/rep/operator-repeats.md" "$RF/led/ASKS.md"
chk "symlinked source message" 1 "symlink"
rm "$RF/rep/operator-repeats.md"; mv "$RF/real.md" "$RF/rep/operator-repeats.md"

# 13. The repeats lock other writers hold: unchanged repeats need no lock, an edit does.
export RSI_LEDGER_LOCK=$T/rsi.lock RSI_LEDGER_LOCK_TIMEOUT=2
repbefore=$(sum "$RF/rep/operator-repeats.md")
: >>"$RSI_LEDGER_LOCK"; exec 9>>"$RSI_LEDGER_LOCK"; flock 9
run render --db "$RF/db" --out "$RF/led"; chk "render under a held lock, repeats unchanged" 0 "render"
run note 1 "unlocked note" --db "$RF/db"; chk "note under a held lock, repeats unchanged" 0 "noted 1"
eq "unchanged repeats untouched under a held lock" "$(sum "$RF/rep/operator-repeats.md")" "$repbefore"
exec 9<&-
grep -qF "unlocked note" "$RF/led/ASKS.md" || { echo "FAIL unlocked note not written"; fail=1; }
python3 - "$RF/db" <<'PY'
import json, sqlite3, sys
con = sqlite3.connect(sys.argv[1])
line, cells = con.execute("select line, cells from repeats where id='1'").fetchone()
cells = json.loads(cells); cells[1] = "pending elsewhere"
con.execute("update repeats set cells=? where line=?", (json.dumps(cells), line)); con.commit()
PY
before=$(sum "$RF/rep/operator-repeats.md" "$RF/led/ASKS.md" "$RF/led/OPERATOR_TODO.md"); dbsum=$(sha256sum <"$RF/db")
: >>"$RSI_LEDGER_LOCK"; exec 9>>"$RSI_LEDGER_LOCK"; flock 9
run note 1 "locked edit" --db "$RF/db"; refused "note under a held repeats lock" "$RF/rep/operator-repeats.md" "$RF/led/ASKS.md" "$RF/led/OPERATOR_TODO.md"
chk "held lock message" 1 "repeats lock"
eq "refused edit leaves DB" "$(sha256sum <"$RF/db")" "$dbsum"
[ ! -e "$RF/db-render-pending.json" ] || { echo "FAIL refused edit left a journal"; fail=1; }
exec 9<&-
run render --db "$RF/db" --out "$RF/led"; chk "render after the lock frees" 0 "render"
grep -qF "pending elsewhere" "$RF/rep/operator-repeats.md" || { echo "FAIL repeats edit not rendered"; fail=1; }
grep -qF "locked edit" "$RF/led/ASKS.md" && { echo "FAIL locked note was written"; fail=1; }

# 14. Another writer's repeats row survives; an unchanged repeats file is not checked or written.
editrep() { # db value
python3 - "$1" "$2" <<'PY'
import json, sqlite3, sys
con = sqlite3.connect(sys.argv[1])
line, cells = con.execute("select line, cells from repeats where id='1'").fetchone()
cells = json.loads(cells); cells[1] = sys.argv[2]
con.execute("update repeats set cells=? where line=?", (json.dumps(cells), line)); con.commit()
PY
}
mkrep() { # dir
  local d=$1; rm -rf "$d"; mkdir -p "$d/led" "$d/rep"
  cp "$L/ASKS.md" "$L/OPERATOR_TODO.md" "$d/led/"
  cat >"$d/rep/operator-repeats.md" <<'X'
# repeats lock fixture
| # | Rule | Said | Agents | Fix location | Kind | Fix date | Check | Status | After-fix repeats |
|---|---|---|---|---|---|---|---|---|---|
| 1 | Fan out. | 2 | perp | card | code | 01-02 | - | RECURRED | P 01-04 |
X
  ASKS_OPEN_BIN=$STUB python3 "$A" build --ledger "$d/led" --db "$d/db" --repeats "$d/rep/operator-repeats.md" >/dev/null 2>&1 \
    || { echo "FAIL build $d"; fail=1; }
}
export RSI_LEDGER_LOCK_TIMEOUT=10

# A DB repeats edit waits for the lock; the row appended while note waits merges, not lost.
LR=$T/lr1; mkrep "$LR"; editrep "$LR/db" "pending lock edit"
: >>"$RSI_LEDGER_LOCK"; exec 9>>"$RSI_LEDGER_LOCK"; flock 9
ASKS_OPEN_BIN=$STUB timeout 60 python3 "$A" note 1 "locked out" --db "$LR/db" >"$LR/log" 2>&1 9<&- & pid=$!
sleep 2
echo "| 2 | other writer row. | 1 | all | card | code | 01-02 | - | FIXED | none |" >>"$LR/rep/operator-repeats.md"
exec 9<&-
wait "$pid"; RC=$?; OUT=$(cat "$LR/log")
chk "note over an edited repeats merges the awaited write" 0 "noted 1"
grep -qF "pending lock edit" "$LR/rep/operator-repeats.md" || { echo "FAIL DB repeats edit lost: $OUT"; fail=1; }
grep -qF "other writer row" "$LR/rep/operator-repeats.md" || { echo "FAIL other writer row lost"; fail=1; }
grep -qF "locked out" "$LR/led/ASKS.md" || { echo "FAIL note lost beside repeats merge"; fail=1; }
eq "merged repeats edit kept in DB" "$(q "$LR/db" "select count(*) from asks where words like '%locked out%'")" 1
[ ! -e "$LR/db-render-pending.json" ] || { echo "FAIL repeats merge left a journal"; fail=1; }

# A plain note needs no repeats lock: it lands and the other writer's row stays.
LR=$T/lr2; mkrep "$LR"
: >>"$RSI_LEDGER_LOCK"; exec 9>>"$RSI_LEDGER_LOCK"; flock 9
ASKS_OPEN_BIN=$STUB timeout 60 python3 "$A" note 1 "plain note" --db "$LR/db" >"$LR/log" 2>&1 9<&- & pid=$!
sleep 2
echo "| 2 | other writer row. | 1 | all | card | code | 01-02 | - | FIXED | none |" >>"$LR/rep/operator-repeats.md"
exec 9<&-
wait "$pid"; RC=$?; OUT=$(cat "$LR/log")
chk "plain note under a held lock" 0 "noted 1"
grep -qF "plain note" "$LR/led/ASKS.md" || { echo "FAIL plain note not written"; fail=1; }
grep -qF "other writer row" "$LR/rep/operator-repeats.md" || { echo "FAIL plain note lost other writer row"; fail=1; }

# Repeats edited after build: note, close and add all succeed and leave it byte-identical.
LR=$T/lr3; mkrep "$LR"
echo "| 2 | edited after build. | 1 | all | card | code | 01-02 | - | FIXED | none |" >>"$LR/rep/operator-repeats.md"
repbefore=$(sum "$LR/rep/operator-repeats.md")
run note 1 "after repeats edit" --db "$LR/db"; chk "note after repeats edit" 0 "noted 1"
run close 1 --receipt bus:9 --db "$LR/db"; chk "close after repeats edit" 0 "closed 1"
run add "after repeats edit" --db "$LR/db"; chk "add after repeats edit" 0 "940"
eq "repeats byte-identical after note close add" "$(sum "$LR/rep/operator-repeats.md")" "$repbefore"

# A held lock with a repeats edit pending refuses, rolls back the DB and leaves no journal.
LR=$T/lr4; mkrep "$LR"; editrep "$LR/db" "pending blocked edit"
before=$(sum "$LR/led/ASKS.md"); dbsum=$(sha256sum <"$LR/db")
RSI_LEDGER_LOCK_TIMEOUT=2
: >>"$RSI_LEDGER_LOCK"; exec 9>>"$RSI_LEDGER_LOCK"; flock 9
run note 1 "blocked edit" --db "$LR/db"
exec 9<&-
[ "$RC" != 0 ] || { echo "FAIL pending repeats edit accepted under a held lock"; fail=1; }
grep -qF "repeats lock" <<<"$OUT" || { echo "FAIL pending lock message: $OUT"; fail=1; }
eq "held lock leaves DB" "$(sha256sum <"$LR/db")" "$dbsum"
eq "held lock leaves ASKS.md" "$(sum "$LR/led/ASKS.md")" "$before"
[ ! -e "$LR/db-render-pending.json" ] || { echo "FAIL held lock left a journal"; fail=1; }

# 15. A repeats file under another name renders itself; its metadata is not keyed by basename.
RN=$T/rn; rm -rf "$RN"; mkdir -p "$RN/led"
cp "$L/ASKS.md" "$L/OPERATOR_TODO.md" "$RN/led/"
cat >"$RN/led/other.md" <<'X'
# repeats other name
| # | Rule | Said | Agents | Fix location | Kind | Fix date | Check | Status | After-fix repeats |
|---|---|---|---|---|---|---|---|---|---|
| 1 | Other-name rule. | 2 | perp | card | code | 01-02 | - | RECURRED | P 01-04 |
X
run migrate --ledger "$RN/led" --work "$RN/w" --repeats "$RN/led/other.md"
chk "other-name repeats migrate exits 0" 0 "cmp operator-repeats.md: OK"
eq "other-name repeats rows" "$(q "$RN/w/asks.sqlite" 'select count(*) from repeats')" 1
cmp -s "$RN/led/other.md" "$RN/w/out/operator-repeats.md" || { echo "FAIL other-name repeats render differs"; fail=1; }
run build --ledger "$RN/led" --db "$RN/db" --repeats "$RN/led/other.md"
editrep "$RN/db" "other-name edited rule"
run note 1 "other-name note" --db "$RN/db"; chk "note with other-name repeats" 0 "noted 1"
grep -qF '| 1 | other-name edited rule |' "$RN/led/other.md" || { echo "FAIL other-name repeats edit not in its source"; fail=1; }
run render --db "$RN/db" --out "$RN/led"; chk "render to ledger with other-name repeats" 0 "render"
[ ! -e "$RN/led/operator-repeats.md" ] || { echo "FAIL other-name repeats also written under default name"; fail=1; }
# A killed render of an other-name repeats file recovers on the next run.
RN2=$T/rn2; rm -rf "$RN2"; mkdir -p "$RN2/led"
cp "$L/ASKS.md" "$L/OPERATOR_TODO.md" "$RN/led/other.md" "$RN2/led/"
run build --ledger "$RN2/led" --db "$RN2/db" --repeats "$RN2/led/other.md"
editrep "$RN2/db" "recovered edit"
ASKS_OPEN_BIN=$STUB python3 - "$A" "$RN2/db" "$RN2/led" >/dev/null 2>&1 <<'PY'
import importlib.util, os, signal, sqlite3, sys
script, db, out = sys.argv[1:4]
spec = importlib.util.spec_from_file_location("asks_rn_kill", script)
asks = importlib.util.module_from_spec(spec); spec.loader.exec_module(asks)
real_connect = sqlite3.connect
class Con(sqlite3.Connection):
    def execute(self, sql, *a):
        if sql == "COMMIT":
            os.kill(os.getpid(), signal.SIGKILL)
        return super().execute(sql, *a)
sqlite3.connect = lambda *a, **k: real_connect(*a, factory=Con, **k)
sys.argv = [script, "render", "--db", db, "--out", out]
asks.main()
PY
[ -f "$RN2/db-render-pending.json" ] || { echo "FAIL other-name kill left no pending marker"; fail=1; }
run render --db "$RN2/db" --out "$RN2/led"; chk "recover other-name repeats render" 0 "undid an unfinished render"
grep -qF '| 1 | recovered edit |' "$RN2/led/other.md" || { echo "FAIL other-name repeats edit lost after recovery"; fail=1; }
eq "other-name recovery leaves no pending files" "$(find "$RN2" -name 'db-render-pending*' | wc -l)" 0

# A direct md editor writing between the checks and the write is never clobbered.
editor_race() { # what the editor does to ASKS.md between checks and write: refuse, keep its bytes
  OUT=$(ASKS_OPEN_BIN=$STUB python3 - "$A" "$D/db" "$1" 2>&1 <<'PY'
import importlib.util, os, sys
script, db, what = sys.argv[1:4]
spec = importlib.util.spec_from_file_location("asks_e17", script)
asks = importlib.util.module_from_spec(spec); spec.loader.exec_module(asks)
real = asks.write_pending
def sneak(d, token, files):
    p = os.path.join(os.path.dirname(db), "ASKS.md")
    if what == "write":
        with open(p, "r+", encoding="utf-8") as fh:
            text = fh.read().replace("plain open", "EDITOR WON")
            fh.seek(0); fh.write(text); fh.truncate()
    else:
        os.unlink(p)
    real(d, token, files)
asks.write_pending = sneak
asks.main(["note", "1", "hello", "--db", db])
PY
  ); RC=$?
}
fresh e17; dw=$(sha256sum <"$D/db"); editor_race write
chk "editor write between checks and write is refused" 1 "changed while it was being written"
grep -qF "EDITOR WON" "$D/ASKS.md" || { echo "FAIL editor's change lost"; fail=1; }
grep -q "hello" "$D/ASKS.md" && { echo "FAIL refused edit was written"; fail=1; }
eq "refused edit leaves DB" "$(sha256sum <"$D/db")" "$dw"
[ ! -e "$D/db-render-pending.json" ] || { echo "FAIL journal left after the refusal"; fail=1; }
fresh e17; editor_race delete
chk "editor delete between checks and write is refused" 1 "changed while it was being written"
[ ! -e "$D/ASKS.md" ] || { echo "FAIL deleted file resurrected"; fail=1; }

# An editor rewriting a file after the render wrote it (before COMMIT) is refused, not lost.
postwrite_race() {
  OUT=$(ASKS_OPEN_BIN=$STUB python3 - "$A" "$D/db" 2>&1 <<'PY'
import importlib.util, os, sys
script, db = sys.argv[1:3]
p = os.path.join(os.path.dirname(db), "ASKS.md")
with open(p, encoding="utf-8") as fh:
    old = fh.read()
spec = importlib.util.spec_from_file_location("asks_e18", script)
asks = importlib.util.module_from_spec(spec); spec.loader.exec_module(asks)
real, fired = asks.swap, []
def sneak(target, expected, data, **kw):
    result = real(target, expected, data, **kw)
    if os.path.abspath(str(target)) == os.path.abspath(p) and not fired:
        fired.append(1)
        with open(p, "w", encoding="utf-8") as fh:
            fh.write(old.replace("plain open", "EDITOR WON"))
    return result
asks.swap = sneak
asks.main(["note", "1", "hello", "--db", db])
PY
  ); RC=$?
}
fresh e18; dw=$(sha256sum <"$D/db"); postwrite_race
chk "editor write after first file is refused" 1 "changed while it was being written"
grep -qF "EDITOR WON" "$D/ASKS.md" || { echo "FAIL post-write editor change lost"; fail=1; }
grep -q "hello" "$D/ASKS.md" && { echo "FAIL refused post-write edit was left in ASKS.md"; fail=1; }
eq "post-write refusal leaves DB" "$(sha256sum <"$D/db")" "$dw"
[ ! -e "$D/db-render-pending.json" ] || { echo "FAIL journal left after post-write refusal"; fail=1; }

# Inject separately in each phase and check the entire file including newlines.
for phase in publish merge render rollback; do
  fresh "p_$phase"
  setcell 101 5 DONE
  sql "update todo set checked=1 where body like 'first%'"
  if [ "$phase" = merge ]; then
    printf '| 950 | 12-09 | appended | rook | us | OPEN | e | - |\n' >>"$D/ASKS.md"
  fi
  ASKS_OPEN_BIN=$STUB python3 - "$A" "$D" "$phase" <<'PY' || fail=1
import importlib.util, sys
from pathlib import Path
script, d, phase = sys.argv[1:]
spec = importlib.util.spec_from_file_location("asks_phase", script)
asks = importlib.util.module_from_spec(spec); spec.loader.exec_module(asks)
p, todo = Path(d)/"ASKS.md", Path(d)/"OPERATOR_TODO.md"
before, boxes = p.read_bytes(), todo.read_bytes()
edited = before.replace(b"plain open", b"EDITOR WON")
assert before != edited
events = []
rename, append, render = asks.rename, asks.import_appended, asks.file_text
def during_swap(tmp, target, flags):
    assert flags == asks.RENAME_EXCHANGE and tmp.parent == target.parent
    if phase == "publish" and target == p:
        if not events:
            p.write_bytes(edited)
        elif len(events) == 1:
            with p.open("ab") as writer:
                writer.write(b"second edit\r\n")
        events.append(target)
    if phase == "rollback" and target == todo and not events:
        events.append(target)
        with p.open("ab") as writer:
            writer.write(b"ask edit\n")
        todo.write_bytes(boxes + b"todo edit\r\n")
        raise OSError("injected second swap failure")
    if phase == "rollback" and events and target == p:
        events.append(target)
        if len(events) == 2:
            with p.open("ab") as writer:
                writer.write(b"during undo\n")
    rename(tmp, target, flags)
def during_append(*args):
    events.append("append")
    p.write_bytes(edited)
    return append(*args)
def during_render(con, name):
    if name == "ASKS.md" and not events:
        events.append("render")
        p.write_bytes(edited)
    return render(con, name)
asks.rename = during_swap
if phase == "merge":
    asks.import_appended = during_append
elif phase == "render":
    asks.file_text = during_render
try:
    asks.main(["render", "--db", str(Path(d)/"db"), "--out", d])
except SystemExit as exc:
    assert phase in ("merge", "render") and "changed since build" in str(exc), exc
    assert events and p.read_bytes() == edited and todo.read_bytes() == boxes
except OSError as exc:
    assert phase == "rollback" and "injected" in str(exc), exc
    assert len(events) >= 2 and p.read_bytes() == before + b"ask edit\nduring undo\n"
    assert todo.read_bytes() == boxes + b"todo edit\r\n"
else:
    assert phase == "publish" and len(events) == 3
    assert p.read_bytes() == edited.replace(b"CLOSED RECEIPT: bus:42", b"DONE") + b"second edit\r\n"
    assert todo.read_bytes() == boxes.replace(b"- [ ] first", b"- [x] first")
PY
done

# 20. write_roots: XDG_CONFIG_HOME is already the config dir; REPEATS is confined to its own roots.
XDG=$T/xdg; mkdir -p "$XDG/crss"
python3 - "$A" "$XDG" <<'PY'
import importlib.util, os, pathlib, sys
script, xdg = sys.argv[1:3]
spec = importlib.util.spec_from_file_location("asks_wr", script)
asks = importlib.util.module_from_spec(spec); spec.loader.exec_module(asks)
os.environ.pop("CRSS_HOME", None); os.environ.pop("CRSS_REPEATS", None)
os.environ["XDG_CONFIG_HOME"] = xdg
roots = asks.write_roots({}, xdg, True, "operator-repeats.md")
home = os.path.expanduser("~")
assert any(asks.under_root(pathlib.Path(f"{xdg}/crss/operator-repeats.md"), r) for r in roots), roots
assert not any(asks.under_root(pathlib.Path(f"{home}/.config/crss/operator-repeats.md"), r) for r in roots), roots
assert not any(asks.under_root(pathlib.Path(f"{home}/other/operator-repeats.md"), r) for r in roots), roots
PY
eq "write_roots uses XDG_CONFIG_HOME/crss and not all of home" "$?" 0
fresh r20; cp "$L/operator-repeats.md" "$D/"; run build --ledger "$D" --db "$D/db"
mkdir -p "$HOME/evil"; cp "$L/ASKS.md" "$HOME/evil/operator-repeats.md"
python3 - "$D/db" "$HOME/evil/operator-repeats.md" <<'PY'
import sqlite3, sys
con = sqlite3.connect(sys.argv[1])
con.execute("update meta set value=? where key='source_path:operator-repeats.md'", (sys.argv[2],)); con.commit()
PY
before=$(sum "$HOME/evil/operator-repeats.md" "$D/ASKS.md")
run render --db "$D/db" --out "$D"; refused "render to a repointed repeats source under HOME" "$HOME/evil/operator-repeats.md" "$D/ASKS.md"
chk "repointed repeats message" 1 "outside the folders this run may write into; nothing written"

# A legacy DB (no ledger_folder/repeats_folder) still renders edits to its repeats source.
LG=$T/legacy; mkdir -p "$LG/led" "$LG/rep"
cp "$L/ASKS.md" "$L/OPERATOR_TODO.md" "$LG/led/"
cat >"$LG/rep/operator-repeats.md" <<'X'
# repeats elsewhere
| # | Rule | Said | Agents | Fix location | Kind | Fix date | Check | Status | After-fix repeats |
|---|---|---|---|---|---|---|---|---|---|
| 1 | original rule | s | a | c | k | 01-01 | x | OK | - |
X
run build --ledger "$LG/led" --db "$LG/db" --repeats "$LG/rep/operator-repeats.md"
chk "legacy repeats build" 0 "repeats: $LG/rep/operator-repeats.md"
python3 - "$LG/db" <<'PY'
import json, sqlite3, sys
con = sqlite3.connect(sys.argv[1])
con.execute("delete from meta where key in ('ledger_folder','repeats_folder')")
line, cells = con.execute("select line, cells from repeats where id='1'").fetchone()
cells = json.loads(cells); cells[1] = "legacy edit"
con.execute("update repeats set rule=?, cells=? where id='1'", ("legacy edit", json.dumps(cells)))
con.commit()
PY
run render --db "$LG/db" --out "$LG/led"; chk "legacy repeats render" 0 "render"
grep -qF '| 1 | legacy edit |' "$LG/rep/operator-repeats.md" || { echo "FAIL legacy repeats render not written to source"; fail=1; }

if [ "$fail" = 0 ]; then echo "PASS test-asks-db"; else echo "FAILED test-asks-db"; exit 1; fi
