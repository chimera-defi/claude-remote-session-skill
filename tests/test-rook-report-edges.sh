#!/usr/bin/env bash
# rook-report edge branches: malformed PR metadata keeps checks/review, malformed timers are UNAVAILABLE.
set -u
# shellcheck disable=SC1090,SC1091
. "$(dirname "$0")/lib/no-live-model.sh"
S=$(cd "$(dirname "$0")/.." && pwd)/scripts/rook-report.py
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
fail=0
mkdir -p "$T/bin" "$T/led" "$T/st" "$T/proj"
: >"$T/led/DEADLINES.tsv"
cat >"$T/bin/crss" <<'X'
#!/bin/sh
printf '%s\n' "${FAKE_LS:-[]}"
X
cat >"$T/bin/systemctl" <<'X'
#!/bin/sh
if [ "$2" = list-timers ]; then printf '%s\n' "$FAKE_TIMERS"; exit 0; fi
[ "$2" = cat ] || exit 0
shift 2; rc=0  # like systemctl cat: print the units it has, fail when one has no file
for u in "$@"; do
  if [ -f "$FAKE_UNITS/$u" ]; then echo "# /units/$u"; cat "$FAKE_UNITS/$u"; else echo "No files found for $u." >&2; rc=1; fi
done
exit $rc
X
cat >"$T/bin/gh" <<'X'
#!/bin/sh
case "$1 $2" in
  "search prs") cat "$FAKE_GH_SEARCH" ;;
  "pr view") cat "$FAKE_GH_VIEW" ;;
  *) exit 1 ;;
esac
X
chmod +x "$T/bin/"*
export CRSS_CONFIG=/dev/null # not the host's own file
run() { PATH="$T/bin:$PATH" LAUNCHER_LEDGER="$T/led" CRSS_STATE="$T/st" CLAUDE_PROJECTS="$T/proj" \
  ROOK_REPORT_NOW="${ROOK_REPORT_NOW:-2027-01-02T00:00Z}" FAKE_GH_SEARCH="$T/search.json" FAKE_GH_VIEW="$T/view.json" \
  FAKE_TIMERS="$1" FAKE_UNITS="$T/units" python3 "$S" "$2"; }
has() { grep -qF -- "$2" <<<"$1" || { echo "FAIL $3: missing '$2' in '$1'"; fail=1; }; }

echo '{"statusCheckRollup":[{"conclusion":"FAILURE"}],"reviewDecision":"APPROVED"}' >"$T/view.json"
echo '[{"repository":{"nameWithOwner":"o/r"},"number":7,"title":"Add x","updatedAt":"not-a-date"}]' >"$T/search.json"
out=$(run '[]' prs 2>&1); rc=$?
[ "$rc" = 0 ] || { echo "FAIL prs malformed timestamp exit $rc: $out"; fail=1; }
grep -qE 'o/r#7 +fail +approved +\?' <<<"$out" || { echo "FAIL prs malformed timestamp lost checks/review: $out"; fail=1; }
echo '[{"repository":{"nameWithOwner":"o/r"},"number":8,"title":"No date"}]' >"$T/search.json"
out=$(run '[]' prs 2>&1); rc=$?
[ "$rc" = 0 ] || { echo "FAIL prs missing updatedAt exit $rc: $out"; fail=1; }
grep -qE 'o/r#8 +fail +approved +\?' <<<"$out" || { echo "FAIL prs missing updatedAt lost checks/review: $out"; fail=1; }

out=$(run 'not json' timers 2>&1); rc=$?
[ "$rc" = 1 ] || { echo "FAIL timers malformed exit $rc, want 1: $out"; fail=1; }
has "$out" 'UNAVAILABLE: systemctl --user list-timers malformed output' "timers malformed reports UNAVAILABLE"
grep -q '  none' <<<"$out" && { echo "FAIL timers malformed printed none: $out"; fail=1; }
out=$(run '{"unit":"x"}' timers 2>&1); rc=$?
[ "$rc" = 1 ] || { echo "FAIL timers non-list exit $rc, want 1: $out"; fail=1; }
has "$out" 'UNAVAILABLE: systemctl --user list-timers malformed output' "timers non-list reports UNAVAILABLE"
for bad in '"soon"' '1e30' 'true'; do
  out=$(run "[{\"unit\":\"rook-x.timer\",\"next\":$bad}]" timers 2>&1); rc=$?
  [ "$rc" = 1 ] || { echo "FAIL timers bad next ($bad) exit $rc, want 1: $out"; fail=1; }
  has "$out" 'UNAVAILABLE: systemctl --user list-timers malformed output' "timers bad next ($bad) reports UNAVAILABLE"
  grep -q Traceback <<<"$out" && { echo "FAIL timers bad next ($bad) traceback: $out"; fail=1; }
done

echo '[{"repository":{"nameWithOwner":"o/r"},"number":7,"title":"t","updatedAt":"2026-12-30T00:00:00Z"}]' >"$T/search.json"
echo '{"statusCheckRollup":[{"conclusion":5}],"reviewDecision":"APPROVED"}' >"$T/view.json"
out=$(run '[]' prs 2>&1); rc=$?
[ "$rc" = 1 ] || { echo "FAIL prs non-string check state exit $rc, want 1: $out"; fail=1; }
has "$out" 'UNAVAILABLE: gh pr view malformed output' "prs bad check state reports UNAVAILABLE"
grep -q Traceback <<<"$out" && { echo "FAIL prs bad check state traceback: $out"; fail=1; }
echo '{"statusCheckRollup":[5],"reviewDecision":"APPROVED"}' >"$T/view.json"
out=$(run '[]' prs 2>&1); rc=$?
[ "$rc" = 1 ] || { echo "FAIL prs non-object check exit $rc, want 1: $out"; fail=1; }
has "$out" 'UNAVAILABLE: gh pr view malformed output' "prs non-object rollup reports UNAVAILABLE"
out=$(run '[{"unit":"x.timer","next":1e30}]' timers 2>&1); rc=$?
[ "$rc" = 1 ] || { echo "FAIL timers out-of-range next exit $rc, want 1: $out"; fail=1; }
has "$out" 'UNAVAILABLE: systemctl --user list-timers malformed output' "timers out-of-range next reports UNAVAILABLE"
grep -q Traceback <<<"$out" && { echo "FAIL timers out-of-range traceback: $out"; fail=1; }
echo '{"statusCheckRollup":[5],"reviewDecision":""}' >"$T/view.json"
out=$(run '[]' prs 2>&1); rc=$?
[ "$rc" = 1 ] || { echo "FAIL prs malformed rollup exit $rc, want 1: $out"; fail=1; }
has "$out" 'UNAVAILABLE: gh pr view malformed output' "prs malformed rollup reports UNAVAILABLE"
grep -q Traceback <<<"$out" && { echo "FAIL prs malformed rollup traceback: $out"; fail=1; }

# idle comes from the transcript under Claude's project slug, where every non-alphanumeric is "-"
mkdir -p "$T/proj/-w-wf-1-x"; touch -d 2026-12-30T00:00Z "$T/proj/-w-wf-1-x/s9.jsonl"
out=$(FAKE_LS='[{"name":"wf-1","status":"idle","sid":"s9","dir":"/w/wf_1.x","title":"t"}]' run '[]' fleet 2>&1)
grep -qE 'wf-1 +parked .* 3d ' <<<"$out" || { echo "FAIL fleet: a dir with _ lost its transcript idle time: $out"; fail=1; }
# a timer whose Unit= names another service: read that service, not NAME.service
mkdir -p "$T/units"; echo 'OnCalendar=*-*-* 06:00' >"$T/units/rook-a.timer"; echo 'ExecStart=crss send wf-1 wake' >"$T/units/rook-b.service"
out=$(run '[{"unit":"rook-a.timer","next":1798848000000000,"activates":"rook-b.service"}]' timers 2>&1); rc=$?
[ "$rc" = 0 ] || { echo "FAIL timers with Unit= elsewhere exit $rc, want 0: $out"; fail=1; }
grep -qE 'rook-a.timer +-> wf-1 ' <<<"$out" || { echo "FAIL timers with Unit= elsewhere lost its send target: $out"; fail=1; }

cat >"$T/led/ASKS_OPEN.json" <<'X'
[{"line":2,"cells":["1","01-01","year boundary","a1","us","OPEN"]}]
X
out=$(ROOK_REPORT_NOW=2027-12-31T00:00Z run '[]' forgotten 2>&1); rc=$?
[ "$rc" = 0 ] || { echo "FAIL year-end date exit $rc: $out"; fail=1; }
grep -q 'stale ask #1' <<<"$out" && { echo "FAIL year-end date used the wrong year: $out"; fail=1; }

printf 'not-a-date\towner\twhat\n' >"$T/led/DEADLINES.tsv"
out=$(run '[]' asks 2>&1); rc=$?
[ "$rc" = 1 ] || { echo "FAIL malformed deadline exit $rc, want 1: $out"; fail=1; }
has "$out" 'UNAVAILABLE:' "malformed deadline reports UNAVAILABLE"
has "$out" 'DEADLINES.tsv:1' "malformed deadline identifies its source line"
grep -q 'overdue DEADLINES (0' <<<"$out" && { echo "FAIL malformed deadline looked empty: $out"; fail=1; }
: >"$T/led/DEADLINES.tsv"

# a range must not count; a bracketed, ISO or plain inline date must; a stale row stays stale
cat >"$T/led/ASKS_OPEN.json" <<'X'
[{"line":2,"cells":["11","11-01","range ask","a1","us","OPEN","closed PR 12-31 items 2-10"]},
 {"line":3,"cells":["12","11-01","bracket ask","a1","us","OPEN","note [12-30] kept"]},
 {"line":4,"cells":["13","11-01","iso ask","a1","us","OPEN","2026-12-30 landed"]},
 {"line":5,"cells":["14","12-01","plain stale ask","a1","us","OPEN","saw steps 1-12 PR 11-20"]},
 {"line":6,"cells":["15","11-01","inline ask","a1","us","OPEN","followed up 12-30, no reply"]},
 {"line":7,"cells":["16","11-01","future ask","a1","us","OPEN","due 2027-03-31"]}]
X
out=$(run '[]' forgotten 2>&1); rc=$?
[ "$rc" = 0 ] || { echo "FAIL date standing exit $rc: $out"; fail=1; }
grep -q 'stale ask #11' <<<"$out" || { echo "FAIL range 12-31 refreshed the row: $out"; fail=1; }
grep -q 'stale ask #12' <<<"$out" && { echo "FAIL bracketed 12-30 did not count: $out"; fail=1; }
grep -q 'stale ask #13' <<<"$out" && { echo "FAIL ISO 2026-12-30 did not count: $out"; fail=1; }
grep -q 'stale ask #15' <<<"$out" && { echo "FAIL inline 12-30 did not count: $out"; fail=1; }
grep -q 'stale ask #16' <<<"$out" || { echo "FAIL a future ISO date refreshed the row: $out"; fail=1; }
grep -q 'stale ask #14' <<<"$out" || { echo "FAIL stale row with ranges lost staleness: $out"; fail=1; }

# A cell with an escaped pipe counts as one cell, matching the rendered ASKS.md row.
printf '| id | date | words | owner | owed | state |\n| 1 | 12-30 | fix a \\| b | a1 | us | OPEN |\n' >"$T/led/ASKS.md"
python3 - "$T/led" <<'P'
import hashlib, json, sys
from pathlib import Path
d = Path(sys.argv[1])
rows = [dict(line=2, cells=["1", "12-30", "fix a | b", "a1", "us", "OPEN"], open_status="OPEN")]
rows[0]["source_sha256"] = hashlib.sha256((d / "ASKS.md").read_bytes()).hexdigest()
(d / "ASKS_OPEN.json").write_text(json.dumps(rows))
blob = json.dumps(rows, ensure_ascii=False, sort_keys=True, separators=(",", ":"))
(d / "ASKS_OPEN.sha256").write_text("rows_sha256 " + hashlib.sha256(blob.encode()).hexdigest() + "\n")
P
: >"$T/led/DEADLINES.tsv"
out=$(run '[]' asks 2>&1); rc=$?
[ "$rc" = 0 ] || { echo "FAIL escaped pipe row exit $rc: $out"; fail=1; }
has "$out" 'fix a | b' "escaped pipe row is reported from an intact snapshot"

[ "$fail" = 0 ] && { echo "test-rook-report-edges: PASS"; exit 0; }
echo "test-rook-report-edges: FAIL"; exit 1
