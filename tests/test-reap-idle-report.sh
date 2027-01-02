#!/usr/bin/env bash
# reap-idle-report against fixtures: fake crss, ledger and transcripts; reports only.
set -u
# shellcheck disable=SC1090,SC1091
. "$(dirname "$0")/lib/no-live-model.sh"
S="$(cd "$(dirname "$0")/.." && pwd)/scripts/reap-idle-report.sh"
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
mkdir -p "$T/bin" "$T/led" "$T/proj/-d-p" "$T/proj/-d-p-q-r"
cat >"$T/bin/crss" <<'X'
#!/bin/sh
echo "$*" >>"$CRSS_CALLS"
[ "$1" = ls ] && [ "$2" = --json ] || exit 9
cat "$CRSS_FIXTURE"
X
chmod +x "$T/bin/crss"
cat >"$T/led/ASKS.md" <<'X'
| id | date | words | owner | owed-by | state | ev | next |
|---|---|---|---|---|---|---|---|
| 1 | 12-20 | open ask | asks-open | us | OPEN | e | - |
| 2 | 12-20 | closed ask | asks-closed | us | CLOSED | e | - |
| 3 | 12-20 | another | prefix-other | us | OPEN | e | - |
| 4 | 12-20 | open with old note | asks-oldnote | us | OPEN | [CLOSED 12-15 earlier] | - |
| 5 | 12-20 | owner word looks closed | done | us | OPEN | e | - |
6 | 12-20 | row without leading pipe | nopipe-open | us | OPEN | e | - |
| 7 | 12-20 | pending with old note | asks-pending | us | PENDING | [CLOSED 12-01 earlier] | - |
| 8 | 12-20 | verified ask | asks-verified | us | VERIFIED | e | - |
| 9 | 12-20 | completed ask | asks-completed | us | COMPLETED | e | - |
| 10 | 12-20 | still open ask | asks-still | us | STILL OPEN | [CLOSED 12-15 earlier] | - |
X
cat >"$T/led/FLEET_TASKS.md" <<'X'
- [ ] T1 | p | task | tasks-open | cmd | status
- [x] T2 | p | done | tasks-closed | cmd | status
X
cat >"$T/sessions.json" <<'X'
[
 {"name":"free-old","status":"idle","sid":"s-free","dir":"/d/p"},
 {"name":"asks-open","status":"idle","sid":"s-asks","dir":"/d/p"},
 {"name":"asks-closed","status":"idle","sid":"s-aclose","dir":"/d/p"},
 {"name":"asks-oldnote","status":"idle","sid":"s-anote","dir":"/d/p"},
 {"name":"asks-pending","status":"idle","sid":"s-pend","dir":"/d/p"},
 {"name":"asks-verified","status":"idle","sid":"s-verd","dir":"/d/p"},
 {"name":"asks-completed","status":"idle","sid":"s-comp","dir":"/d/p"},
 {"name":"asks-still","status":"idle","sid":"s-still","dir":"/d/p"},
 {"name":"prefix","status":"idle","sid":"s-prefix","dir":"/d/p"},
 {"name":"tasks-open","status":"idle","sid":"s-task","dir":"/d/p"},
 {"name":"tasks-closed","status":"idle","sid":"s-tclose","dir":"/d/p"},
 {"name":"fresh","status":"idle","sid":"s-fresh","dir":"/d/p"},
 {"name":"busy-old","status":"busy","sid":"s-busy","dir":"/d/p"},
 {"name":"down-old","status":"down","sid":"s-down","dir":"/d/p"},
 {"name":"missing","status":"idle","sid":"s-missing","dir":"/d/p"},
 {"name":"done","status":"idle","sid":"s-done","dir":"/d/p"},
 {"name":"nopipe-open","status":"idle","sid":"s-nopipe","dir":"/d/p"},
 {"name":"bad;touch","status":"idle","sid":"s-bad","dir":"/d/p"},
 {"name":"under-score","status":"idle","sid":"s-under","dir":"/d/p_q.r"}
]
X
for s in s-free s-asks s-aclose s-anote s-pend s-prefix s-task s-tclose s-busy s-down s-done s-nopipe s-bad s-verd s-comp s-still; do
  : >"$T/proj/-d-p/$s.jsonl"
  touch -d '3 hours ago' "$T/proj/-d-p/$s.jsonl"
done
: >"$T/proj/-d-p/s-fresh.jsonl"; touch -d '30 minutes ago' "$T/proj/-d-p/s-fresh.jsonl"
: >"$T/proj/-d-p-q-r/s-under.jsonl"; touch -d '3 hours ago' "$T/proj/-d-p-q-r/s-under.jsonl"
out=$(PATH="$T/bin:$PATH" LAUNCHER_LEDGER="$T/led" CLAUDE_PROJECTS="$T/proj" CRSS_CALLS="$T/calls" CRSS_FIXTURE="$T/sessions.json" bash "$S")
rc=$?
fail=0
[ "$rc" = 0 ] || { echo "FAIL exit $rc"; fail=1; }
want=$(printf '%s\n' 'crss reap asks-closed' 'crss reap asks-completed' 'crss reap asks-verified' 'crss reap free-old' 'crss reap prefix' 'crss reap tasks-closed' 'crss reap under-score' | sort)
[ "$out" = "$want" ] || { echo "FAIL output:"; printf '%s\n' "$out"; fail=1; }
[ "$(cat "$T/calls")" = "ls --json" ] || { echo "FAIL calls: $(cat "$T/calls")"; fail=1; }
run() { PATH="$T/bin:$PATH" LAUNCHER_LEDGER="$T/led" CLAUDE_PROJECTS="$T/proj" CRSS_CALLS="$T/calls" CRSS_FIXTURE="$1" bash "$S"; }
echo 'not-json' >"$T/bad.json"
run "$T/bad.json" >/dev/null 2>&1 && { echo "FAIL malformed --json exited 0"; fail=1; }
for row in '{"name":"x","status":"idle","dir":{},"sid":"s"}' '{"name":"x","status":"idle","dir":"/d/p","sid":7}' \
           '{"name":"x","status":[],"dir":"/d/p","sid":"s"}'; do
  out=$(run <(printf '[%s]\n' "$row") 2>&1) && { echo "FAIL non-string field row exited 0: $row"; fail=1; }
  grep -qF 'did not return a JSON array of sessions' <<<"$out" || { echo "FAIL non-string field row message: $out"; fail=1; }
done
err=$(REAP_IDLE_HOURS=08 run "$T/sessions.json" 2>&1 >/dev/null); rc=$?
[ "$rc" = 0 ] && [ -z "$err" ] || { echo "FAIL REAP_IDLE_HOURS=08 rc=$rc err=$err"; fail=1; }
[ "$fail" = 0 ] && { echo "test-reap-idle-report: PASS"; exit 0; }
echo "test-reap-idle-report: FAIL"; exit 1
