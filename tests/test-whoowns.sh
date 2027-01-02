#!/usr/bin/env bash
# whoowns: finds the owner of a topic, hints on a send to someone else, counts messages that went to several sessions.
set -uo pipefail
# shellcheck disable=SC1091
# shellcheck source=tests/lib/crss-test-setup.sh
. "$(dirname "$0")/lib/crss-test-setup.sh"
W=$(cd "$(dirname "$0")/.." && pwd)/scripts/whoowns
export LAUNCHER_LEDGER=$T/ledger WHOOWNS_SESSIONS=$T/sessions WHOOWNS_BUS_DB=$T/bus.sqlite CRSS_BIN=$T/fake-crss
mkdir -p "$T/ledger/swarm/queue" "$T/sessions/film-owner-1220"
cat >"$T/ledger/ASKS_OPEN.json" <<'J'
[{"cells":["41","12-20","Rebuild the telescope sitemap and its canonical links","maps-owner-1220","","open","",""],"open_status":"open"},
 {"cells":["42","12-20","Payment webhook retries drop the invoice total","pay-owner","","open","",""],"open_status":"open"},
 {"cells":["43","12-20","Zeppelin mooring survey","gone-owner-1219","","done","",""],"open_status":null},
 {"cells":null,"open_status":"open"},7]
J
printf '%s\n' '| # | Group | Owner | Desk |' '|---|---|---|---|' '| 4 | Books | **pay-owner** | pay-desk |' >"$T/ledger/FLEET_HIERARCHY.md"
echo "Cut the glacier documentary trailer" >"$T/sessions/film-owner-1220/BRIEF.md"
printf 'cwd: /x\nby: ah_film-owner-1220\nColour grade the glacier trailer\n' >"$T/ledger/swarm/queue/grade-1.md"
printf '#!/bin/sh\necho %s\n' "'[{\"name\":\"maps-owner-1221\",\"status\":\"idle\"},{\"name\":\"film-owner-1220\",\"status\":\"idle\"}]'" >"$CRSS_BIN"; chmod +x "$CRSS_BIN"

has() { case $2 in *"$1"*) ;; *) echo "  got: $2"; return 1 ;; esac; }
out=$("$W" telescope sitemap); rc=$?
check "an open row, and the live successor of its owner" has "maps-owner-1220 (live: maps-owner-1221) | ASKS 41" "$out"
check "a match exits 0" test "$rc" = 0
out=$("$W" payment webhook); check "an owner with no session says so" has "pay-owner (not running) | ASKS 42" "$out"
out=$("$W" glacier trailer)
check "a live session's brief" has "film-owner-1220/BRIEF.md" "$out"
check "a queued swarm job, by its owner" has "film-owner-1220 (live: film-owner-1220) | swarm queue grade-1" "$out"
out=$("$W" zeppelin mooring); rc=$?
check "a closed row is not a match" test "$rc:$out" = "1:whoowns: no open work matches"

"$C" spawn a-owner "$T/work" >/dev/null; "$C" spawn pay-owner "$T/work" >/dev/null; "$C" spawn pay-desk "$T/work" >/dev/null
idle a-owner; idle pay-owner; idle pay-desk
msg="The payment webhook drops the invoice total again, please fix the retries"
hint() { BUS_SENDER=$1 "$W" --hint "$2" <<<"$3"; }
"$C" spawn boss "$T/work" >/dev/null
check "hint names the row and its owner" has "ASKS 42 (Payment webhook retries drop the invoice total) is owned by pay-owner, not a-owner" "$(hint boss a-owner "$msg")"
check "a cited row number is enough" has "ASKS 41" "$(hint boss a-owner "asks #41: any news?")"
check "no hint to the owner" test -z "$(hint boss pay-owner "$msg")"
check "no hint to the owner's desk" test -z "$(hint boss pay-desk "$msg")"
check "no hint when the owner writes" test -z "$(hint pay-owner a-owner "$msg")"
check "no hint for a shared mailbox" test -z "$(hint boss launcher-mail "$msg")"
check "no hint from a script" test -z "$(hint some-timer a-owner "$msg")"
check "no hint on another topic" test -z "$(hint boss a-owner "Lunch menu for the office party on Friday")"

out=$(BUS_SENDER=boss "$C" send a-owner "$msg" 2>"$T/err"); rc=$?
check "crss send: hint on stderr, message still delivered" has "0:delivered:whoowns: ASKS 42" "$rc:$out:$(cat "$T/err")"
idle pay-owner; out=$(BUS_SENDER=boss "$C" send pay-owner "$msg" 2>&1); check "crss send to the owner: no hint" test "$out" = delivered
echo '{broken' >"$T/ledger/ASKS_OPEN.json"; idle a-owner
out=$(BUS_SENDER=boss "$C" send a-owner "$msg" 2>&1); check "an unreadable ledger never stops a send" test "$out" = delivered

python3 - "$WHOOWNS_BUS_DB" <<'P'
import sqlite3, sys
con = sqlite3.connect(sys.argv[1])
con.execute("create table coordination_messages(sequence integer primary key, sender, recipient, summary, created_at)")
t = "The payment webhook drops the invoice total again, please fix the retries"
rows = [("boss", "a-owner", t), ("boss", "audit", "to=pay-owner outcome=delivered " + t), ("boss", "ah_pay-owner", t),
        ("boss", "audit", "to=boss outcome=refused " + t), ("boss", "launcher-mail", t), ("some-timer", "pay-desk", t), ("a-owner", "boss", t), ("a-owner", "pay-desk", t),
        ("boss", "audit", "to=pay-owner outcome=delivered part 2/2 " + t),
        ("boss", "pay-desk", "Lunch menu for the office party on Friday, choose soup or salad")]
con.executemany("insert into coordination_messages(sender, recipient, summary, created_at) values (?,?,?,'2026-01-02T10:00:00+00:00')", rows)
con.execute("insert into coordination_messages(sender, recipient, summary, created_at) values ('boss','pay-desk',?,'2025-12-30T10:00:00+00:00')", (t,))
con.commit()
P
out=$("$W" --dups 24 --until 2026-01-02T12:00:00+00:00)
check "counts one topic to three sessions once, a forward included; replies, later parts, refused sends, mailboxes, scripts and older mail do not count" has "6 messages, 1 topics to 2+ sessions, 2 extra copies (33.3%)" "$out"
check "summary names top recipient sessions, per-session counts over the same direct-message rows" has "top recipients to=pay-desk:2, to=pay-owner:2, to=a-owner:1, to=boss:1" "$out"
# board backend: board.db from bus.json; copy rows do not count as duplicate mail
python3 - "$T/board.sqlite" <<'P'
import sqlite3, sys
con = sqlite3.connect(sys.argv[1])
con.execute("create table coordination_messages(sequence integer primary key, sender, recipient, summary, created_at, class text not null default 'mail')")
t = "The payment webhook drops the invoice total again, please fix the retries"
rows = [("boss", "a-owner", t, "mail"), ("boss", "pay-desk", t, "mail"),
        ("hook", "a-owner", "Zebra budget ledger reconciliation note", "copy"),
        ("hook", "pay-desk", "Zebra budget ledger reconciliation note", "copy")]
con.executemany("insert into coordination_messages(sender, recipient, summary, created_at, class) values (?,?,?,'2026-01-02T10:00:00+00:00',?)", rows)
con.commit()
P
mkdir -p "$T/home/.config/agent-host"
cat > "$T/home/.config/agent-host/bus.json" <<J
{"backend":"board","board_db":"$T/board.sqlite"}
J
out=$(env -u WHOOWNS_BUS_DB AGENT_HOST_BUS_BACKEND=board HOME="$T/home" "$W" --dups 24 --until 2026-01-02T12:00:00+00:00)
check "board dups excludes class=copy rows" has "2 messages, 1 topics to 2+ sessions, 1 extra copies (50.0%)" "$out"
out=$(env -u WHOOWNS_BUS_DB HOME="$T/home" "$W" --dups 24 --until 2026-01-02T12:00:00+00:00)
check "bus.json backend=board selects board_db" has "2 messages, 1 topics to 2+ sessions, 1 extra copies (50.0%)" "$out"
python3 - "$T/board-alt.sqlite" <<'P'
import sqlite3, sys
con = sqlite3.connect(sys.argv[1])
con.execute("create table coordination_messages(sequence integer primary key, sender, recipient, summary, created_at, class text not null default 'mail')")
con.execute("insert into coordination_messages(sender, recipient, summary, created_at) values ('boss','a-owner','Solo unique topic alpha','2026-01-02T10:00:00+00:00')")
con.commit()
P
out=$(env WHOOWNS_BUS_DB="$T/board-alt.sqlite" HOME="$T/home" "$W" --dups 24 --until 2026-01-02T12:00:00+00:00)
check "explicit WHOOWNS_BUS_DB wins over board default" has "1 messages, 0 topics" "$out"
mkfifo "$T/fifo-db" "$T/fifo-cfg"
out=$(timeout 5 env -u WHOOWNS_BUS_DB HOME="$T/home" AGENT_HOST_BUS_CONFIG="$T/fifo-cfg" "$W" --dups 24 2>&1); rc=$?
check "a FIFO bus config does not hang" test "$rc" = 1
out=$(timeout 5 env WHOOWNS_BUS_DB="$T/fifo-db" HOME="$T/home" "$W" --dups 24 2>&1); rc=$?
check "a FIFO bus DB does not hang" test "$rc" = 1
for h in nan inf -5 1e300; do
  out=$(WHOOWNS_BUS_DB="$T/board-alt.sqlite" "$W" --dups "$h" 2>&1); rc=$?
  case $out in "whoowns: bad --dups: "*) ok=1 ;; *) ok=0 ;; esac
  check "bad --dups $h is refused without a traceback" test "$rc:$ok" = 1:1
done
exit $F
