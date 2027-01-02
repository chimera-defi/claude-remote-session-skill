#!/usr/bin/env bash
# costate: one-screen desk state from mailbox counts, open asks and READY rows.
set -uo pipefail
ROOT=$(cd "$(dirname "$0")/.." && pwd)
C="$ROOT/scripts/costate"
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
F=0
fail() { echo "FAIL $1"; F=1; }
# never the host's own crss.env
export HOME="$T/home"; mkdir -p "$HOME"
unset CRSS_CONFIG CRSS_HOME XDG_CONFIG_HOME CRSS_AUDIT_BUS_DIR COSTATE_MAILBOXES
out=''; rc=0
run() { out=$("$@" 2>&1); rc=$?; }
has() { grep -q -- "$2" <<<"$out" || fail "$1: missing '$2'"; }
lacks() { grep -q -- "$2" <<<"$out" && fail "$1: unexpected '$2'"; }

mkdir -p "$T/sessions/box-a" "$T/sessions/box-b"
printf '42\n' > "$T/sessions/box-a/bus.seq"
python3 - "$T/db.sqlite" <<'PY'
import sqlite3, sys
con = sqlite3.connect(sys.argv[1])
con.executescript("""
CREATE TABLE coordination_messages(message_id TEXT, sequence INTEGER, sender TEXT,
    recipient TEXT, created_at TEXT, kind TEXT, summary TEXT);
CREATE TABLE coordination_acks(message_id TEXT, recipient TEXT, note TEXT);
INSERT INTO coordination_messages VALUES
 ('m1',1,'x','box-a','t','report','one'),
 ('m2',2,'x','box-a','t','report','two'),
 ('m3',3,'x','box-b','t','report','three');
INSERT INTO coordination_acks VALUES ('m2','box-a','read');
""")
con.commit()
PY
cat > "$T/ASKS_OPEN.json" <<'J'
[
 {"cells":["611","2026-12-20","x","x","ask a"],"open_status":"OPEN"},
 {"cells":["612","2026-12-20","x","x","ask b"],"open_status":"OPEN"},
 {"cells":["610","2026-12-19","x","x","done"],"open_status":""}
]
J
printf 'repo-a\tlane/a\t2\tland\tnone\tREADY\t\nrepo-b\tlane/READY-b\t1\tnone\tnone\t\t\n' > "$T/ready.tsv"
export COORD_DB="$T/db.sqlite" LAUNCHER_LEDGER="$T" COSTATE_STATE_ROOT="$T/sessions" COSTATE_LAND_READY="$T/ready.tsv"

run "$C" box-a box-b
[ "$rc" = 0 ] || fail "exit $rc: $out"
has "seq a" 'box-a seq 42'
has "unacked a" 'box-a seq 42 unacked 1'
has "no seq b" 'box-b seq ?'
has "unacked b" 'box-b seq ? unacked 1'
has "asks count" 'asks: 2 open'
has "asks newest" '(newest 612)'
has "ready count" 'ready: 1 READY branches'
lacks "closed ask" 'done'

run "$C" box-b
[ "$rc" = 0 ] || fail "one mailbox exit $rc: $out"
has "arg override" 'bus: box-b seq'
lacks "arg override excludes a" 'box-a'

export COSTATE_LAND_READY="$T/nope.tsv"
run "$C" box-a
has "missing list is unknown" 'ready: ? READY branches'

mkdir -p "$T/swarm"
cp "$T/ready.tsv" "$T/swarm/LAND_READY.tsv"
unset COSTATE_LAND_READY
run "$C" box-a
has "list default follows LAUNCHER_LEDGER" 'ready: 1 READY branches'
lacks "a fresh list shows no age" 'h old'
touch -d '5 hours ago' "$T/swarm/LAND_READY.tsv"
run "$C" box-a
has "an old list shows its age" 'ready: 1 READY branches (list is 5 h old)'

mkdir -p "$T/overlay"
cp "$T/db.sqlite" "$T/overlay/state.sqlite"
run env -u COORD_DB CRSS_HOME="$T/overlay" "$C" box-a
has "default DB follows CRSS_HOME" 'box-a seq 42 unacked 1'

# the overlay's crss.env is shell: logic, quoting and a failing line must not stop it, nor its output leak
mkdir -p "$T/bus/state" "$HOME/.config/crss"
cp "$T/db.sqlite" "$T/bus/state/state.sqlite"
cat > "$HOME/.config/crss/crss.env" <<E
echo noise
false
if [ "\${1:-}" = send ]; then set -- other; fi
BUS_ROOT="$T/bus"
CRSS_AUDIT_BUS_DIR=\$BUS_ROOT
COSTATE_MAILBOXES="box-a box-b"
E
run env -u COORD_DB "$C"
has "crss.env mailboxes and bus dir" '^bus: box-a seq 42 unacked 1 | box-b seq ? unacked 1$'
lacks "crss.env output" 'noise'
run env -u COORD_DB COSTATE_MAILBOXES=box-b "$C"
has "environment wins over crss.env" '^bus: box-b seq ? unacked 1$'
echo "COORD_DB='$T/none.sqlite'" >> "$HOME/.config/crss/crss.env"
run env -u COORD_DB "$C" box-a
has "COORD_DB in crss.env wins over the bus dir" 'box-a seq 42 unacked ?'
run env -u COORD_DB CRSS_CONFIG="$T/other.env" CRSS_HOME="$T/overlay" "$C" box-a
has "CRSS_CONFIG replaces crss.env" 'box-a seq 42 unacked 1'

mkfifo "$T/fifo-db" "$T/fifo-cfg"
run timeout 10 env COORD_DB="$T/fifo-db" "$C" box-a
[ "$rc" = 0 ] || fail "FIFO at COORD_DB hung the desk state: $out"
has "fifo db is unknown" 'unacked ?'
run timeout 10 env AGENT_HOST_BUS_CONFIG="$T/fifo-cfg" "$C" box-a
[ "$rc" = 0 ] || fail "FIFO at AGENT_HOST_BUS_CONFIG hung the desk state: $out"
has "fifo config leaves db known" 'box-a seq 42 unacked 1'

run env -u COORD_DB -u LAUNCHER_LEDGER -u COSTATE_STATE_ROOT -u COSTATE_LAND_READY \
  -u COSTATE_MAILBOXES -u CRSS_HOME -u XDG_CONFIG_HOME HOME="$T/empty" "$C"
[ "$rc" = 0 ] || fail "empty env exit $rc: $out"
has "empty env prints bus" 'bus:'
grep -q 'seq' <<<"$out" && fail "empty env still lists default mailboxes: $out"
has "empty env asks unknown" 'asks: ?'
has "empty env ready unknown" 'ready: ? READY branches'

# board backend: bus.json selects board_data_dir/board.db; copy rows are not unacked
mkdir -p "$T/board" "$T/home/.config/agent-host"
python3 - "$T/board/board.db" <<'PY'
import sqlite3, sys
con = sqlite3.connect(sys.argv[1])
con.executescript("""
CREATE TABLE coordination_messages(message_id TEXT, sequence INTEGER, sender TEXT,
    recipient TEXT, created_at TEXT, kind TEXT, summary TEXT, class TEXT NOT NULL DEFAULT 'mail');
CREATE TABLE coordination_acks(message_id TEXT, recipient TEXT, note TEXT);
CREATE TABLE coordination_unacked(recipient TEXT, sequence INTEGER, message_id TEXT);
INSERT INTO coordination_messages VALUES
 ('m1',1,'x','box-a','t','report','one','mail'),
 ('m2',2,'x','box-a','t','report','two','mail'),
 ('m3',3,'x','box-a','t','report','mirror','copy');
INSERT INTO coordination_acks VALUES ('m2','box-a','read');
INSERT INTO coordination_unacked VALUES ('box-a',1,'m1');
""")
con.commit()
PY
cat > "$T/home/.config/agent-host/bus.json" <<J
{"backend":"board","board_data_dir":"$T/board"}
J
run env -u COORD_DB -u CRSS_AUDIT_BUS_DIR CRSS_HOME="$T/nohome" "$C" box-a
[ "$rc" = 0 ] || fail "board exit $rc: $out"
has "board unacked ignores copy" 'box-a seq 42 unacked 1'

# explicit COORD_DB still wins over the board default
cp "$T/board/board.db" "$T/board/alt.db"
python3 - "$T/board/alt.db" <<'PY'
import sqlite3, sys
con = sqlite3.connect(sys.argv[1])
con.execute("INSERT INTO coordination_unacked VALUES ('box-a',4,'m4')")
con.commit()
PY
run env -u CRSS_AUDIT_BUS_DIR COORD_DB="$T/board/alt.db" CRSS_HOME="$T/nohome" "$C" box-a
has "explicit COORD_DB wins in board mode" 'box-a seq 42 unacked 2'

# env AGENT_HOST_BOARD_DB wins over bus.json, and env backend=old overrides bus.json
run env -u COORD_DB -u CRSS_AUDIT_BUS_DIR CRSS_HOME="$T/nohome" AGENT_HOST_BOARD_DB="$T/board/alt.db" "$C" box-a
has "AGENT_HOST_BOARD_DB override" 'box-a seq 42 unacked 2'
run env -u CRSS_AUDIT_BUS_DIR AGENT_HOST_BUS_BACKEND=old COORD_DB="$T/db.sqlite" CRSS_HOME="$T/nohome" "$C" box-a
has "env old overrides bus.json board" 'box-a seq 42 unacked 1'

[ "$F" = 0 ] && echo "PASS test-costate"
exit "$F"
