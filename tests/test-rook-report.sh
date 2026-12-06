#!/usr/bin/env bash
# rook-report against fixtures: a fake crss, a fake ledger folder, no real host state.
set -u
S="$(cd "$(dirname "$0")/.." && pwd)/scripts/rook-report.py"
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
mkdir -p "$T/bin" "$T/led" "$T/st" "$T/proj"
printf '#!/bin/sh\necho '"'"'[{"name":"zz-priv-1","status":"idle","sid":"s3","dir":"/z","by":"Boss","title":"P"},{"name":"sterling-a-1","status":"idle","sid":"s1","dir":"/x","by":"Boss","title":"T"},{"name":"wren-b-1","status":"shell","sid":"s2","dir":"/y","by":"Boss","title":"W"}]'"'"'\n' >"$T/bin/crss"
printf '#!/bin/sh\necho "[]"\n' >"$T/bin/systemctl"; chmod +x "$T/bin/"*
echo 'ARGS=(--model claude-opus-5-5 )' >"$T/st/sterling-a-1.env"
cat >"$T/led/ASKS.md" <<'X'
| id | date | words | owner | owed | state | ev | next |
| 1 | 12-20 | old ask | sterling-a-1 | us | OPEN | e | - |
| 2 | 12-20 | done ask | wren-b-1 | us | CLOSED | e | - |
X
printf '2020-01-01T00:00Z\tsterling-a-1\told deadline\n' >"$T/led/DEADLINES.tsv"
printf -- '- [ ] do thing\n- [x] done thing\n' >"$T/led/OPERATOR_TODO.md"
out=$(ROOK_REPORT_NOW=2027-01-02T00:00Z ROOK_REPORT_CLUSTERS=Sterling=zz-priv- PATH="$T/bin:$PATH" LAUNCHER_LEDGER="$T/led" CRSS_STATE="$T/st" CLAUDE_PROJECTS="$T/proj" python3 "$S" all) || { echo "FAIL exit"; exit 1; }
fail=0
for w in 'sterling-a-1 .*opus-5-5' 'wren-b-1 .*shell' 'Sterling .*open asks 1' 'ASKS.md:2' 'DEADLINES.tsv:1' 'OPERATOR_TODO.md:1' 'stale ask #1' 'deadline past' 'ROOK REPORT 2027-01-02' 'stale ask #1 \(last dated mention 13d' 'Sterling .*idle 2 .*busy 0' 'Wren .*busy 1'; do
  grep -Eq "$w" <<<"$out" || { echo "FAIL missing: $w"; fail=1; }
done
grep -q 'done ask' <<<"$out" && { echo "FAIL closed row listed"; fail=1; }
grep -q 'done thing' <<<"$out" && { echo "FAIL checked todo listed"; fail=1; }
# failed reads: UNAVAILABLE, no empty "none", exit 1, other sections still print
printf '#!/bin/sh\necho boom >&2; exit 3\n' >"$T/bin/systemctl"
o2=$(PATH="$T/bin:$PATH" LAUNCHER_LEDGER="$T/led" CRSS_STATE="$T/st" CLAUDE_PROJECTS="$T/proj" python3 "$S" all); rc=$?
[ $rc = 1 ] || { echo "FAIL exit $rc, want 1"; fail=1; }
grep -q 'UNAVAILABLE: systemctl --user list-timers exit 3: boom' <<<"$o2" || { echo "FAIL no UNAVAILABLE"; fail=1; }
tsec=$(grep -A2 '## TIMERS' <<<"$o2"); grep -q none <<<"$tsec" && { echo "FAIL empty none"; fail=1; }
grep -q '## ASKS' <<<"$o2" || { echo "FAIL other sections dropped"; fail=1; }
# unreadable data says UNAVAILABLE and exits 1, never an empty section
run() { PATH="$T/bin:$PATH" LAUNCHER_LEDGER="${LEDG:-$T/led}" CRSS_STATE="$T/st" CLAUDE_PROJECTS="$T/proj" python3 "$S" "$@"; }
chk() { # name want-rc want-text
  [ "$RC" = "$2" ] || { echo "FAIL $1: exit $RC, want $2"; fail=1; }
  grep -q "$3" <<<"$OUT" || { echo "FAIL $1: no '$3'"; fail=1; }
}
printf '#!/bin/sh\necho "[]"\n' >"$T/bin/systemctl"
mkdir -p "$T/led2"; cp "$T/led/"* "$T/led2/"; rm -f "$T/led2/ASKS.md" "$T/led2/OPERATOR_TODO.md"
OUT=$(LEDG="$T/led2" run all); RC=$?; chk "missing ASKS" 1 'UNAVAILABLE: .*ASKS.md'; chk "missing TODO" 1 'UNAVAILABLE: .*OPERATOR_TODO.md'
OUT=$(LEDG="$T/led2" run blockers); RC=$?; chk "blockers only" 1 'UNAVAILABLE: .*OPERATOR_TODO.md'
cp "$T/bin/crss" "$T/crss.good"; printf '#!/bin/sh\necho "not json"\n' >"$T/bin/crss"
OUT=$(run all); RC=$?; chk "malformed crss" 1 'UNAVAILABLE: crss ls --json malformed'
grep -q 'FLEET  (0 sessions' <<<"$OUT" && { echo "FAIL empty fleet"; fail=1; }
printf '#!/bin/sh\necho boom >&2; exit 4\n' >"$T/bin/crss"
OUT=$(run forgotten); RC=$?; chk "forgotten w/ crss down" 1 'UNAVAILABLE: crss ls --json exit 4: boom'
grep -q 'FORGOTTEN' <<<"$OUT" && grep -q '  none' <<<"$OUT" && { echo "FAIL forgotten none"; fail=1; }
cp "$T/crss.good" "$T/bin/crss"
printf '#!/bin/sh\necho boom >&2; exit 4\n' >"$T/bin/crss"
OUT=$(run timers); RC=$?; chk "timers w/ crss down" 1 'UNAVAILABLE: crss ls --json exit 4: boom'
cp "$T/crss.good" "$T/bin/crss"
printf '#!/bin/sh\n[ "$2" = cat ] && [ $# -lt 3 ] && { echo "Too few arguments." >&2; exit 1; }\necho "[]"\n' >"$T/bin/systemctl"
OUT=$(run timers); RC=$?; chk "empty timer list" 0 '  none'
python3 "$S" bogus >/dev/null 2>&1 && { echo "FAIL bad arg accepted"; fail=1; }
[ $fail = 0 ] && echo "ok rook-report"; exit $fail
