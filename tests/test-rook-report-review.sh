#!/usr/bin/env bash
# rook-report review regressions: single-token idle ask owners, unreadable snapshot
# sidecars are regenerated, and unit-file comments are not timer headers or commands.
set -u
# shellcheck disable=SC1090,SC1091
. "$(dirname "$0")/lib/no-live-model.sh"
S=$(cd "$(dirname "$0")/.." && pwd)/scripts/rook-report.py
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
fail=0
mkdir -p "$T/bin" "$T/led" "$T/st" "$T/proj/-x" "$T/proj/-y" "$T/proj/-z"
: >"$T/led/DEADLINES.tsv"
cat >"$T/bin/crss" <<'X'
#!/bin/sh
echo '[{"name":"a1","status":"idle","sid":"s1","dir":"/x","by":"","title":"t"},{"name":"sterling-a-1","status":"idle","sid":"s2","dir":"/y","by":"","title":"s"},{"name":"wren-b-1","status":"idle","sid":"s3","dir":"/z","by":"","title":"w"}]'
X
printf '#!/bin/sh\necho "[]"\n' >"$T/bin/systemctl"
cat >"$T/bin/asks-open" <<'X'
#!/bin/sh
# Regenerate ASKS_OPEN.json and its sidecar from ASKS.md, recording the refresh.
python3 - "$ASKS_DIR" <<'PY'
import hashlib, json, re, sys
from pathlib import Path
d = Path(sys.argv[1])
(d / "asks-open.ran").write_text("1")
data = (d / "ASKS.md").read_bytes()
rows = []
for i, line in enumerate(data.decode("utf-8", errors="replace").splitlines(), 1):
    if not re.match(r"^\|\s*(\d+[\w-]*)\s*\|", line):
        continue
    cells = [c.strip() for c in line.strip().strip("|").split("|")]
    rows.append(dict(line=i, cells=cells, open_status="OPEN"))
if rows:
    rows[0]["source_sha256"] = hashlib.sha256(data).hexdigest()
blob = json.dumps(rows, ensure_ascii=False, sort_keys=True, separators=(",", ":"))
(d / "ASKS_OPEN.json").write_text(json.dumps(rows))
(d / "ASKS_OPEN.sha256").write_text("rows_sha256 " + hashlib.sha256(blob.encode()).hexdigest() + "\n")
PY
X
chmod +x "$T/bin/"*
printf '| id | date | words | owner | owed | state |\n| 1 | 12-31 | recent ask | a1 | us | OPEN |\n' >"$T/led/ASKS.md"
echo '{}' >"$T/proj/-x/s1.jsonl"
echo '{}' >"$T/proj/-y/s2.jsonl"
echo '{}' >"$T/proj/-z/s3.jsonl"
touch -d '2026-12-30T00:00Z' "$T/proj/-x/s1.jsonl" "$T/proj/-y/s2.jsonl" "$T/proj/-z/s3.jsonl"
export CRSS_CONFIG=/dev/null # not the host's own file
run() { PATH="$T/bin:$PATH" LAUNCHER_LEDGER="$T/led" CRSS_STATE="$T/st" CLAUDE_PROJECTS="$T/proj" ROOK_REPORT_NOW=2027-01-02T00:00Z python3 "$S" "$@"; }

out=$(run forgotten 2>&1); rc=$?
[ "$rc" = 0 ] || { echo "FAIL forgotten exit $rc: $out"; fail=1; }
grep -qF 'idle 3d owner a1 holds OPEN ask #1' <<<"$out" || { echo "FAIL single-token idle owner missing: $out"; fail=1; }

printf '\377\376' >"$T/led/ASKS_OPEN.sha256"
rm -f "$T/led/asks-open.ran"
out=$(run asks 2>&1); rc=$?
[ "$rc" = 0 ] || { echo "FAIL corrupt sidecar exit $rc, want 0: $out"; fail=1; }
grep -qF '#1' <<<"$out" || { echo "FAIL corrupt sidecar lost ask: $out"; fail=1; }
[ -f "$T/led/asks-open.ran" ] || { echo "FAIL corrupt sidecar did not refresh: $out"; fail=1; }
grep -q 'UNAVAILABLE' <<<"$out" && { echo "FAIL corrupt sidecar printed UNAVAILABLE: $out"; fail=1; }

NX=$(date -u -d 2027-01-02T12:00Z +%s)000000
cat >"$T/bin/systemctl" <<X
#!/bin/sh
if [ "\$2" = list-timers ]; then
  echo '[{"unit":"custom-one.timer","next":$NX},{"unit":"custom-two.timer","next":$NX}]'
else
  printf '%s\n' \
    '# /u/custom-one.timer' \
    '[Timer]' \
    'OnCalendar=*-*-* 00:00:00' \
    '# /u/custom-one.service' \
    '[Service]' \
    '# see custom.service' \
    'ExecStart=crss send sterling-a-1 hi' \
    '# /u/custom-two.timer' \
    '[Timer]' \
    '# /u/custom-two.service' \
    '[Service]' \
    '# old ExecStart=crss send old-name hi' \
    'ExecStart=crss send wren-b-1 hi'
fi
X
chmod +x "$T/bin/systemctl"
out=$(run timers 2>&1); rc=$?
[ "$rc" = 0 ] || { echo "FAIL timers exit $rc: $out"; fail=1; }
grep -qE 'custom-one\.timer .*sterling-a-1 +WAKES session' <<<"$out" || { echo "FAIL timer comment broke header/target: $out"; fail=1; }
grep -qE 'custom-two\.timer .*wren-b-1 +WAKES session' <<<"$out" || { echo "FAIL timer comment target used comment: $out"; fail=1; }
grep -q 'old-name' <<<"$out" && { echo "FAIL timer parsed commented ExecStart: $out"; fail=1; }

[ "$fail" = 0 ] && { echo "test-rook-report-review: PASS"; exit 0; }
echo "test-rook-report-review: FAIL"; exit 1
