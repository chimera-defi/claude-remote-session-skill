#!/usr/bin/env bash
# rook-report against fixtures: a fake crss, a fake ledger folder, no real host state.
set -u
S="$(cd "$(dirname "$0")/.." && pwd)/scripts/rook-report.py"
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
mkdir -p "$T/bin" "$T/led" "$T/st" "$T/proj"
printf '#!/bin/sh\necho '"'"'[{"name":"sterling-a-1","status":"idle","sid":"s1","dir":"/x","by":"Boss","title":"T"},{"name":"wren-b-1","status":"busy","sid":"s2","dir":"/y","by":"Boss","title":"W"}]'"'"'\n' >"$T/bin/crss"
printf '#!/bin/sh\necho "[]"\n' >"$T/bin/systemctl"; chmod +x "$T/bin/"*
echo 'ARGS=(--model claude-opus-5-5 )' >"$T/st/sterling-a-1.env"
cat >"$T/led/ASKS.md" <<'X'
| id | date | words | owner | owed | state | ev | next |
| 1 | 01-01 | old ask | sterling-a-1 | us | OPEN | e | - |
| 2 | 01-01 | done ask | wren-b-1 | us | CLOSED | e | - |
X
printf '2020-01-01T00:00Z\tsterling-a-1\told deadline\n' >"$T/led/DEADLINES.tsv"
printf -- '- [ ] do thing\n- [x] done thing\n' >"$T/led/OPERATOR_TODO.md"
out=$(PATH="$T/bin:$PATH" LAUNCHER_LEDGER="$T/led" CRSS_STATE="$T/st" CLAUDE_PROJECTS="$T/proj" python3 "$S" all) || { echo "FAIL exit"; exit 1; }
fail=0
for w in 'sterling-a-1 .*opus-5-5' 'wren-b-1 .*busy' 'Sterling .*open asks 1' 'ASKS.md:2' 'DEADLINES.tsv:1' 'OPERATOR_TODO.md:1' 'stale ask #1' 'deadline past'; do
  grep -Eq "$w" <<<"$out" || { echo "FAIL missing: $w"; fail=1; }
done
grep -q 'done ask' <<<"$out" && { echo "FAIL closed row listed"; fail=1; }
grep -q 'done thing' <<<"$out" && { echo "FAIL checked todo listed"; fail=1; }
python3 "$S" bogus >/dev/null 2>&1 && { echo "FAIL bad arg accepted"; fail=1; }
[ $fail = 0 ] && echo "ok rook-report"; exit $fail
