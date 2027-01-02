#!/usr/bin/env bash
# crss ledger queries (tasks, asks, fleet, repeats, tool) against fixture ledgers; no live state.
set -u
# shellcheck disable=SC1090,SC1091
. "$(dirname "$0")/lib/no-live-model.sh"
ROOT=$(cd "$(dirname "$0")/.." && pwd); C=$ROOT/scripts/crss.sh
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
mkdir -p "$T/home" "$T/led" "$T/config" "$T/state"
export HOME=$T/home CRSS_CONFIG=$T/none CRSS_STATE=$T/state CRSS_HOME=$T/config
export LAUNCHER_LEDGER=$T/led CRSS_REPEATS=$T/repeats.md CRSS_TOOL_INDEX=$T/config/tool-index.md
unset CRSS_NAME CRSS_SESSION CRSS_OWNER CRSS_BY CLAUDE_CODE_SESSION_ID CRSS_LEDGER_HELPER
fail=0
chk() { # name rc want-text (substring)
  local name=$1 rc=$2 want=$3
  [ "$RC" = "$rc" ] || { echo "FAIL $name: exit $RC, want $rc"; fail=1; }
  grep -qF -- "$want" <<<"$OUT" || { echo "FAIL $name: missing '$want' in: $OUT"; fail=1; }
}
no() { # name text
  grep -qF -- "$2" <<<"$OUT" && { echo "FAIL $1: unexpected '$2'"; fail=1; }
}
run() { OUT=$("$C" "$@" 2>&1); RC=$?; }

# --- tasks: markdown rows, --open --owner filter ---
cat >"$T/led/TASKS.md" <<'X'
# sweep log
| # | Item | Owner session | Done check (run it) | Status |
|---|---|---|---|---|
| 1 | open thing | rook | check one | OPEN: due soon |
| 2 | closed thing | rook | check two | CLOSED (done) |
| 3 | half thing | bravo | check three | PARTIAL: half done |
| 4 | stale open | rook | check four | CLOSED (was OPEN) |
| 5 | fleet thing | rook-lane | check five | OPEN: waiting |
X
run tasks --open --owner rook
chk "tasks open rook exits 0" 0 "TASKS.md: 2 matching rows"
chk "tasks lists row 1" 0 "open thing"
chk "tasks lists owner-prefix row 5" 0 "fleet thing"
chk "tasks includes status" 0 "OPEN: due soon"
no "tasks hides closed" "closed thing"
no "tasks hides closed-was-open" "stale open"
no "tasks hides other owner" "half thing"
run tasks --open --owner rook --limit 1
chk "tasks --limit 1 shows one" 0 "(showing 1)"
chk "tasks --limit 1 keeps newest row" 0 "open thing"
no "tasks --limit 1 drops second" "fleet thing"
run tasks --open --owner nobody
chk "tasks no owner exits 0" 0 "0 matching rows"

# --- tasks: escaped pipes and absent columns do not shift owner/status ---
cat >"$T/led/TASKS.md" <<'X'
| # | Item | Owner session | Done check (run it) | Status |
|---|---|---|---|---|
| 10 | fix a \| b in parser | rook | check | OPEN |
X
run tasks --open --owner rook
chk "tasks escaped pipe exits 0" 0 "TASKS.md: 1 matching rows"
chk "tasks escaped pipe item" 0 "fix a | b in parser"
chk "tasks escaped pipe owner" 0 "| rook |"
chk "tasks escaped pipe status" 0 "| OPEN |"
cat >"$T/led/TASKS.md" <<'X'
| # | Item | Owner session | Done check (run it) | Note |
|---|---|---|---|---|
| 11 | note says open | rook | check | OPEN |
X
run tasks --open --owner rook
chk "tasks absent status col not open" 0 "0 matching rows"
cat >"$T/led/TASKS.md" <<'X'
| # | Item | Done check (run it) | Status |
|---|---|---|---|
| 12 | no owner col | rook | OPEN |
X
run tasks --open --owner rook
chk "tasks absent owner col not matched" 0 "0 matching rows"

# --- tasks: TSV source preferred when present ---
printf 'id\titem\towner\tcheck\tstatus\n7\ttsv open row\trook\tc\tOPEN\n' >"$T/led/TASKS.tsv"
run tasks --open --owner rook
chk "tasks reads TSV" 0 "tsv open row"
chk "tasks TSV exits 0" 0 "TASKS.tsv: 1 matching rows"
rm -f "$T/led/TASKS.tsv"

# --- asks: open only from ASKS_OPEN.json, id exact and wildcard ---
cat >"$T/led/ASKS_OPEN.json" <<'X'
[
 {"line":1,"cells":["599","12-01","closed ask","alpha","CLOSED"],"open_status":null},
 {"line":2,"cells":["600","12-02","first open ask","alpha","OPEN"],"open_status":"OPEN"},
 {"line":3,"cells":["601","12-03","second open ask","bravo","PARTIAL"],"open_status":"PARTIAL ask"},
 {"line":4,"cells":["625","12-04","late open ask","rook-lane","OPEN"],"open_status":"OPEN: now"}
]
X
run asks --open --id 6xx
chk "asks wildcard exits 0" 0 "3 matching of 3 open"
chk "asks lists 600" 0 "first open ask"
chk "asks lists 625" 0 "late open ask"
chk "asks shows open status" 0 "PARTIAL ask"
no "asks hides closed 599" "closed ask"
run asks --open --id 601
chk "asks exact id exits 0" 0 "1 matching"
chk "asks exact id row" 0 "second open ask"
no "asks exact id hides others" "first open ask"
run asks --open --id 60x
chk "asks x wildcard length" 0 "2 matching"
chk "asks x wildcard includes 600" 0 "first open ask"
no "asks x wildcard excludes 625" "late open ask"
run asks --open --id 999
chk "asks no id exits 0" 0 "0 matching"
run asks --open --owner rook
chk "asks owner exits 0" 0 "1 matching of 3 open"
chk "asks owner lists 625" 0 "late open ask"
no "asks owner hides other owner" "first open ask"
run asks --open --owner alpha
chk "asks owner exits 0" 0 "1 matching of 3 open"
chk "asks owner row" 0 "first open ask"
no "asks owner hides other" "second open ask"
run asks --open --owner rook-lane
chk "asks owner exact match" 0 "1 matching of 3 open"
run asks --open --owner rook
chk "asks owner prefix matches" 0 "1 matching of 3 open"
chk "asks owner lists rook ask" 0 "late open ask"
no "asks owner hides alpha ask" "first open ask"
run asks --open --owner nobody
chk "asks no owner exits 0" 0 "0 matching"

# --- asks --id N --all: open and closed rows with that id, duplicates both printed ---
mkdir -p "$T/all"; long=$(printf 'x%.0s' {1..300})
cat >"$T/all/ASKS_OPEN.json" <<X
[
 {"line":1,"cells":["599","12-01","closed ask","alpha","us","CLOSED 12-01","","12-09"],"open_status":null},
 {"line":2,"cells":["600","12-02","first open ask","alpha","bravo","OPEN","","12-10"],"open_status":"OPEN"},
 {"line":3,"cells":["600","12-03","dup closed ask","rook","","DONE 12-03","",""],"open_status":null},
 {"line":4,"cells":["602","12-04","$long","alpha","us","OPEN","",""],"open_status":"OPEN"}
]
X
LAUNCHER_LEDGER=$T/all run asks --id 599 --all
chk "asks --all closed row exits 0" 0 "status: closed (CLOSED 12-01)"
chk "asks --all closed row ask" 0 "ask: closed ask"
chk "asks --all closed row due" 0 "due: 12-09"
no "asks --all closed row not open" "status: open"
LAUNCHER_LEDGER=$T/all run asks --id 600 --all
chk "asks --all prints open dup" 0 "ask: first open ask"
chk "asks --all prints closed dup" 0 "ask: dup closed ask"
chk "asks --all dup open status" 0 "status: open (OPEN)"
chk "asks --all dup closed status" 0 "status: closed (DONE 12-03)"
chk "asks --all waiting-on" 0 "waiting-on: bravo"
chk "asks --all dash for empty due" 0 "due: -"
LAUNCHER_LEDGER=$T/all run asks --id 600
chk "asks --id without --all keeps open only" 0 "1 matching of 2 open"
no "asks --id without --all hides closed dup" "dup closed ask"
LAUNCHER_LEDGER=$T/all run asks --id 999 --all
chk "asks --all unknown id exits 1" 1 "no ask with id 999"
LAUNCHER_LEDGER=$T/all run asks --id 602 --all
chk "asks --all cuts long ask" 0 "ask: $(printf 'x%.0s' {1..199})…"
no "asks --all long ask not full" "$long"
LAUNCHER_LEDGER=$T/all run asks --id 600 --all --owner rook
chk "asks --all honours owner" 0 "ask: dup closed ask"
no "asks --all owner hides other" "first open ask"
LAUNCHER_LEDGER=$T/all run asks --all
chk "asks --all without --id is refused" 2 "--all needs --id"
mv "$T/led/ASKS_OPEN.json" "$T/led/ASKS_OPEN.good"
run asks --open
chk "asks missing snapshot exits 1" 1 "run asks-open"
mv "$T/led/ASKS_OPEN.good" "$T/led/ASKS_OPEN.json"

# --- fleet: open view filtered by --mine and --owner ---
cat >"$T/led/FLEET_TASKS_OPEN.md" <<'X'
# Open fleet tasks
| ID | task | owner | status | source |
|---|---|---|---|---|
| F1 | mine open | Rook | OPEN | [L1](FLEET_TASKS.md#L1) |
| F2 | mine other | Rook | AMBIGUOUS | [L2](FLEET_TASKS.md#L2) |
| F3 | bravo work | bravo | TWO STATES | [L3](FLEET_TASKS.md#L3) |
| F4 | shared work | Rook (was bravo) | OPEN | [L4](FLEET_TASKS.md#L4) |
X
OUT=$(CRSS_NAME=rook "$C" fleet --mine 2>&1); RC=$?
chk "fleet --mine exits 0" 0 "3 open rows for rook"
chk "fleet --mine lists F1" 0 "mine open"
chk "fleet --mine lists shared" 0 "shared work"
no "fleet --mine hides bravo only" "bravo work"
run fleet --owner bravo
chk "fleet --owner exits 0" 0 "1 open rows for bravo"
chk "fleet --owner lists bravo" 0 "bravo work"
CRSS_NAME=rook run fleet --mine --owner bravo
chk "fleet --owner wins over --mine" 0 "1 open rows for bravo"
no "fleet --owner hides mine" "mine open"
run fleet --owner nobody
chk "fleet nobody exits 0" 0 "0 open rows for nobody"
# headerless open view: first data row must not be mistaken for the header
cat >"$T/led/FLEET_TASKS_OPEN.md" <<'X'
| F1 | first row | Rook | OPEN | [L1](FLEET_TASKS.md#L1) |
| F2 | second row | Rook | OPEN | [L2](FLEET_TASKS.md#L2) |
X
run fleet --owner Rook
chk "fleet headerless keeps first row" 0 "first row"
chk "fleet headerless keeps second row" 0 "second row"
chk "fleet headerless count" 0 "2 open rows for Rook"
cat >"$T/led/FLEET_TASKS_OPEN.md" <<'X'
# Open fleet tasks
| ID | task | owner | status | source |
|---|---|---|---|---|
| F1 | mine open | Rook | OPEN | [L1](FLEET_TASKS.md#L1) |
| F2 | mine other | Rook | AMBIGUOUS | [L2](FLEET_TASKS.md#L2) |
| F3 | bravo work | bravo | TWO STATES | [L3](FLEET_TASKS.md#L3) |
| F4 | shared work | Rook (was bravo) | OPEN | [L4](FLEET_TASKS.md#L4) |
X
# fallback: no snapshot, derive open rows from FLEET_TASKS.md with the generator's rule
mv "$T/led/FLEET_TASKS_OPEN.md" "$T/led/FLEET_TASKS_OPEN.good"
cat >"$T/led/FLEET_TASKS.md" <<'X'
# FLEET_TASKS
- [ ] A1 | proj | raw open task | rook | check | OPEN
- [x] A2 | proj | raw closed task | rook | check | CLOSED 12-01
- [x] A3 | proj | checked waiting task | rook | check | DONE - WAITING on review
X
run fleet --owner rook
chk "fleet fallback reads raw ledger" 0 "raw open task"
chk "fleet fallback keeps checked waiting row" 0 "checked waiting task"
chk "fleet fallback counts open rows" 0 "2 open rows for rook"
no "fleet fallback skips closed" "raw closed task"
rm -f "$T/led/FLEET_TASKS.md"; mv "$T/led/FLEET_TASKS_OPEN.good" "$T/led/FLEET_TASKS_OPEN.md"

# --- stale snapshots: a source hash mismatch is reported; fleet reads the source instead ---
mkdir -p "$T/old"; zero=$(printf '%064d' 0)
printf '| 700 | 12-05 | new ask | b | us | OPEN |\n' >"$T/old/ASKS.md"
printf '[{"line":1,"cells":["699","12-04","old ask","b","us","OPEN"],"open_status":"OPEN","source_sha256":"%s"}]\n' "$zero" >"$T/old/ASKS_OPEN.json"
printf -- '- [ ] F2 | proj | new task | b | check | OPEN\n' >"$T/old/FLEET_TASKS.md"
printf 'Source: FLEET_TASKS.md sha256:%s\n\n| ID | Task | Owner | Status | Source |\n|---|---|---|---|---|\n' "$zero" >"$T/old/FLEET_TASKS_OPEN.md"
LAUNCHER_LEDGER=$T/old run asks --open
chk "stale asks snapshot warns" 0 "ASKS_OPEN.json is older than ASKS.md"
LAUNCHER_LEDGER=$T/old run fleet --owner b
chk "stale fleet view warns" 0 "FLEET_TASKS_OPEN.md is older than FLEET_TASKS.md"
chk "stale fleet view reads source" 0 "new task"

# --- repeats: desk filter, RECURRED only, limit and order ---
cat >"$T/repeats.md" <<'X'
# repeated rules
| # | Rule | Said | Agents | Fix location | Kind | Fix date | Check | Status | After-fix repeats |
|---|---|---|---|---|---|---|---|---|---|
| 1 | First rule for perp. | 2 | perp | card | code | 01-01->01-02 | - | RECURRED | P 01-02,01-05; K 01-03 |
| 2 | Second rule for kestrel only. | 2 | kestrel | card | code | 01-01 | - | RECURRED | K 01-04 |
| 3 | Third rule also perp. | 3 | all | card | code | 01-01 | - | RECURRED-REGRESSION | P 01-06; F 01-07 |
| 4 | Fixed rule not repeated. | 1 | perp | card | code | 01-01 | - | FIXED-CODE | P 01-08 |
X
CRSS_NOW=2027-01-09 run repeats --desk P --limit 12  # fixture dates are 01-01..01-08
chk "repeats desk P exits 0" 0 "2 repeated rules for desk P"
chk "repeats lists newest first" 0 "#3 RECURRED-REGRESSION"
first=$(sed -n '2p' <<<"$OUT"); [[ $first == *'#3 RECURRED-REGRESSION'* ]] || { echo "FAIL repeats order: #3 is not first row"; fail=1; }
chk "repeats lists rule 1" 0 "First rule for perp."
chk "repeats names desk dates" 0 "P 01-06"
no "repeats hides K-only" "Second rule for kestrel"
no "repeats hides FIXED-CODE" "Fixed rule not repeated"
CRSS_NOW=2027-01-09 run repeats --desk P --limit 1
chk "repeats --limit 1" 0 "(1 shown, newest repeat first)"
no "repeats --limit 1 drops older" "First rule for perp."
run repeats --desk Z
chk "repeats bad desk exits 2" 2 "--desk must be one of P"
# year rollover: in January, December repeats are from the previous year
cat >"$T/repeats.md" <<'X'
| # | Rule | Said | Agents | Fix location | Kind | Fix date | Check | Status | After-fix repeats |
|---|---|---|---|---|---|---|---|---|---|
| 1 | December repeat. | 2 | perp | card | code | 01-01 | - | RECURRED | P 12-30 |
| 2 | January \| repeat. | 2 | perp | card | code | 01-01 | - | RECURRED | P 01-02 |
X
OUT=$(CRSS_NOW=2027-01-01 "$C" repeats --desk P 2>&1); RC=$?
chk "repeats rollover exits 0" 0 "2 repeated rules for desk P"
chk "repeats escaped pipe rule" 0 "January | repeat."
first=$(sed -n '2p' <<<"$OUT"); [[ $first == *'#2 RECURRED'* ]] || { echo "FAIL repeats rollover order: January not first: $first"; fail=1; }
mv "$T/repeats.md" "$T/repeats.good"
run repeats --desk F
chk "repeats missing ledger exits 1" 1 "crss repeats:"
mv "$T/repeats.good" "$T/repeats.md"

# --- tool: case-insensitive rows from tool-index.md ---
cat >"$T/config/tool-index.md" <<'X'
# Tool index
| tool | path | owner | does |
|---|---|---|---|
| crss | scripts/crss.sh | owner | Claude session manager |
| crss-ledger | scripts/crss-ledger.py | owner | Ledger row queries |
| bus | scripts/bus | owner | Coordination bus |
X
run tool CRSS-LEDGER
chk "tool match exits 0" 0 "1 row(s) matching CRSS-LEDGER"
chk "tool prints row" 0 "Ledger row queries"
no "tool hides other rows" "Coordination bus"
run tool crss
chk "tool substring matches rows" 0 "2 row(s) matching crss"
chk "tool includes manager row" 0 "Claude session manager"
chk "tool includes ledger row" 0 "Ledger row queries"
run tool nonexistent-tool
chk "tool no match exits 1" 1 "0 row(s) matching nonexistent-tool"
mv "$T/config/tool-index.md" "$T/config/tool-index.good"
run tool crss
chk "tool missing index exits 1" 1 "crss tool:"
mv "$T/config/tool-index.good" "$T/config/tool-index.md"

# --- usage and helper wiring ---
run tasks --help
chk "tasks --help exits 0" 0 "crss tasks --open"
run help
chk "help lists tasks" 0 "crss tasks --open"
chk "help lists asks" 0 "crss asks --open"
chk "help lists fleet" 0 "crss fleet --mine"
chk "help lists repeats" 0 "crss repeats --desk P"
chk "help lists tool" 0 "crss tool NAME"
OUT=$(CRSS_LEDGER_HELPER=$T/missing "$C" tool crss 2>&1); RC=$?
chk "missing helper is refused" 1 "crss-ledger helper not found"

# --- env-named ledgers stay inside the allowed roots; CRSS_LEDGER_ROOTS still widens ---
OUT=$(CRSS_TOOL_INDEX=/etc/hostname "$C" tool crss 2>&1); RC=$?
chk "tool outside roots refused" 1 "outside the ledgers"
OUT=$(CRSS_REPEATS=/etc/hostname "$C" repeats --desk F 2>&1); RC=$?
chk "repeats outside roots refused" 1 "outside the ledgers"
OUT=$(CRSS_LEDGER_ROOTS=/etc CRSS_TOOL_INDEX=/etc/hostname "$C" tool crss 2>&1); RC=$?
chk "sanctioned root still reads" 1 "0 row(s) matching crss"
OUT=$(CRSS_LEDGER_ROOTS=/ CRSS_TOOL_INDEX=/etc/hostname "$C" tool crss 2>&1); RC=$?
chk "root / as sanctioned root reads" 1 "0 row(s) matching crss"

[ "$fail" = 0 ] && { echo "test-crss-ledger: PASS"; exit 0; }
echo "test-crss-ledger: FAIL"; exit 1
