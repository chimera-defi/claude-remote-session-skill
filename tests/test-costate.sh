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
cat > "$T/land_ready.py" <<'PY'
print("repo-a\tlane/a\t2\tland\tnone\tREADY\t")
print("repo-b\tlane/b\t1\tnone\tnone\t\t")
PY
export COORD_DB="$T/db.sqlite" LAUNCHER_LEDGER="$T" COSTATE_STATE_ROOT="$T/sessions" COSTATE_LAND_READY="$T/land_ready.py"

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

export COSTATE_LAND_READY="$T/nope.py"
run "$C" box-a
has "missing land_ready is unknown" 'ready: ? READY branches'

mkdir -p "$T/swarm"
cat > "$T/swarm/land_ready.py" <<'PY'
print("repo-a\tlane/a\t2\tland\tnone\tREADY\t")
PY
unset COSTATE_LAND_READY
run "$C" box-a
has "land_ready default follows LAUNCHER_LEDGER" 'ready: 1 READY branches'
mkdir -p "$T/swarm/releases/r1"; ln -s releases/r1 "$T/swarm/current"
{ cat "$T/swarm/land_ready.py"; echo 'print("repo-b\tlane/b\t1\tland\tnone\tREADY\t")'; } > "$T/swarm/releases/r1/land_ready.py"
run "$C" box-a
has "deployed swarm/current wins" 'ready: 2 READY branches'
rm -f "$T/swarm/current"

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

run env -u COORD_DB -u LAUNCHER_LEDGER -u COSTATE_STATE_ROOT -u COSTATE_LAND_READY \
  -u COSTATE_MAILBOXES -u CRSS_HOME -u XDG_CONFIG_HOME HOME="$T/empty" "$C"
[ "$rc" = 0 ] || fail "empty env exit $rc: $out"
has "empty env prints bus" 'bus:'
grep -q 'seq' <<<"$out" && fail "empty env still lists default mailboxes: $out"
has "empty env asks unknown" 'asks: ?'
has "empty env ready unknown" 'ready: ? READY branches'

[ "$F" = 0 ] && echo "PASS test-costate"
exit "$F"
