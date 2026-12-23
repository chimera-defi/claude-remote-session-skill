#!/usr/bin/env bash
# asks.py: SQLite import of ASKS.md/OPERATOR_TODO.md, byte-identical render, asks-open parity.
# Uses fixtures; also migrates a COPY of the live ledger when one is present.
set -u
# shellcheck disable=SC1090,SC1091
. "$(dirname "$0")/lib/no-live-model.sh"
ROOT=$(cd "$(dirname "$0")/.." && pwd); A=${ASKS_PY:-$ROOT/scripts/asks.py}
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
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

for name in ASKS.md OPERATOR_TODO.md; do
  fresh r2; echo "appended after build" >>"$D/$name"
  before=$(sum "$D/ASKS.md" "$D/OPERATOR_TODO.md")
  run render --db "$D/db" --out "$D"; refused "render over a changed $name" "$D/ASKS.md" "$D/OPERATOR_TODO.md"
  run render --db "$D/db" --out "$D/elsewhere"
  if [ "$RC" = 0 ] || [ -e "$D/elsewhere/ASKS.md" ]; then echo "FAIL render from a changed source $name"; fail=1; fi
done
fresh r2; sql "delete from meta where key='schema_version'"
before=$(sum "$D/ASKS.md"); run render --db "$D/db" --out "$D"; refused "render without a completed build" "$D/ASKS.md"
run render --db "$D/nodb" --out "$D"
if [ "$RC" = 0 ] || [ -e "$D/nodb" ]; then echo "FAIL render created a missing DB"; fail=1; fi

# Atomic replace: a new inode, the old mode, no temp files.
fresh r3; chmod 640 "$D/ASKS.md"; ino=$(stat -c %i "$D/ASKS.md")
setcell 1 5 'OPEN a|b'
run render --db "$D/db" --out "$D"; chk "render in place" 0 "render"
[ "$(stat -c %i "$D/ASKS.md")" != "$ino" ] || { echo "FAIL written in place, not replaced"; fail=1; }
eq "mode kept" "$(stat -c %a "$D/ASKS.md")" 640
eq "no temp files" "$(find "$D" -name '.ASKS.md.*' -o -name '.OPERATOR_TODO.md.*')" ""
grep -qF 'OPEN a\|b' "$D/ASKS.md" || { echo "FAIL pipe not escaped"; fail=1; }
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

# Locks: render waits for a holder, then sees what the holder appended.
for held in ledger todo; do
  fresh r6
  if [ "$held" = ledger ]; then lock=$D/ASKS.md file=$D/ASKS.md; else lock=$ASKS_TODO_LOCK file=$D/OPERATOR_TODO.md; fi
  : >>"$lock"; exec 9<"$lock"; flock 9
  python3 "$A" render --db "$D/db" --out "$D" >"$D/log" 2>&1 9<&- & pid=$!
  sleep 2
  kill -0 "$pid" 2>/dev/null || { echo "FAIL $held lock: render did not wait"; fail=1; }
  echo "row added by the lock holder" >>"$file"
  exec 9<&-
  wait "$pid"; RC=$?
  [ "$RC" != 0 ] || { echo "FAIL $held lock: stale render accepted: $(cat "$D/log")"; fail=1; }
  grep -q "added by the lock holder" "$file" || { echo "FAIL $held lock: holder's row lost"; fail=1; }
done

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
run render --db "$D/db" --out "$D"; chk "stale render warns of loss" 1 "would lose"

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

# The second replace fails; the same render then finishes.
fresh r9; setcell 1 5 DONE; sql "update todo set checked=1 where body like 'first%'"
ASKS_OPEN_BIN=$STUB python3 - "$A" render --db "$D/db" --out "$D" >/dev/null 2>&1 <<'PY'
import os, runpy, sys
real = os.replace
def replace(a, b):
    if str(b).endswith("OPERATOR_TODO.md"):
        raise OSError("injected")
    real(a, b)
os.replace = replace
sys.argv = sys.argv[1:]
runpy.run_path(sys.argv[0], run_name="__main__")
PY
grep -q '| DONE |' "$D/ASKS.md" || { echo "FAIL half render: first file not replaced"; fail=1; }
run render --db "$D/db" --out "$D"; chk "retry after half render" 0 "render"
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
    replaced.append((d / "created", None))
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
ASKS_OPEN_BIN=$STUB python3 - "$A" render --db "$D/db" --out "$D" >/dev/null 2>&1 <<'PY'
import os, runpy, sys
real = os.replace
def replace(a, b):
    if str(b).endswith("OPERATOR_TODO.md"):
        raise OSError("injected")
    real(a, b)
os.replace = replace
sys.argv = sys.argv[1:]
runpy.run_path(sys.argv[0], run_name="__main__")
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
  fresh e6; echo "appended elsewhere" >>"$D/$name"; before=$(state)
  for c in "note 1 x" "close 1 --receipt bus:1" "add x"; do
    # shellcheck disable=SC2086
    ed $c; chk "$c over a changed $name" 1 "changed since build"
  done
  same "source changed ($name)"
done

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
import os, runpy, sqlite3, sys
what = sys.argv[1]
sys.argv = sys.argv[2:]
real_replace, real_connect, fired = os.replace, sqlite3.connect, []
def replace(a, b):
    if str(b).endswith(what) and not fired:
        fired.append(1)
        raise OSError("injected")
    real_replace(a, b)
class Con(sqlite3.Connection):
    def execute(self, sql, *args):
        if sql == what:
            raise sqlite3.OperationalError("injected")
        return super().execute(sql, *args)
os.replace = replace
sqlite3.connect = lambda *a, **k: real_connect(*a, factory=Con, **k)
runpy.run_path(sys.argv[0], run_name="__main__")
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
fresh e8; exec 9<"$D/ASKS.md"; flock 9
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

if [ "$fail" = 0 ]; then echo "PASS test-asks-db"; else echo "FAILED test-asks-db"; exit 1; fi
