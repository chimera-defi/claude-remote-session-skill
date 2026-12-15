#!/usr/bin/env bash
# rook-report edge branches: malformed PR metadata keeps checks/review, malformed timers are UNAVAILABLE.
set -u
S=$(cd "$(dirname "$0")/.." && pwd)/scripts/rook-report.py
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
fail=0
mkdir -p "$T/bin" "$T/led" "$T/st" "$T/proj"
: >"$T/led/DEADLINES.tsv"
cat >"$T/bin/crss" <<'X'
#!/bin/sh
echo '[]'
X
cat >"$T/bin/systemctl" <<'X'
#!/bin/sh
if [ "$2" = list-timers ]; then printf '%s\n' "$FAKE_TIMERS"; exit 0; fi
exit 0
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
run() { PATH="$T/bin:$PATH" LAUNCHER_LEDGER="$T/led" CRSS_STATE="$T/st" CLAUDE_PROJECTS="$T/proj" \
  ROOK_REPORT_NOW=2027-01-02T00:00Z FAKE_GH_SEARCH="$T/search.json" FAKE_GH_VIEW="$T/view.json" \
  FAKE_TIMERS="$1" python3 "$S" "$2"; }
has() { grep -qF -- "$2" <<<"$1" || { echo "FAIL $3: missing '$2' in '$1'"; fail=1; }; }

echo '{"statusCheckRollup":[{"conclusion":"FAILURE"}],"reviewDecision":"APPROVED","mergeable":"MERGEABLE"}' >"$T/view.json"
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

[ "$fail" = 0 ] && { echo "test-rook-report-edges: PASS"; exit 0; }
echo "test-rook-report-edges: FAIL"; exit 1
