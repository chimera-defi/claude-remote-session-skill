#!/usr/bin/env bash
# rook-report against fixtures: a fake crss, a fake ledger folder, no real host state.
# Set ASKS_OPEN_BIN to the host-tools asks-open.py executable to test regeneration.
set -u
# shellcheck disable=SC1090,SC1091
. "$(dirname "$0")/lib/no-live-model.sh"
S="$(cd "$(dirname "$0")/.." && pwd)/scripts/rook-report.py"
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
mkdir -p "$T/bin" "$T/led" "$T/st" "$T/proj"
cat >"$T/bin/crss" <<EOF
#!/bin/sh
echo '[{"name":"zz-priv-1","status":"idle","sid":"s3","dir":"/z","by":"Boss","title":"P"},{"name":"other-x-1","status":"idle","sid":"s4","dir":"$T/repo","by":"Boss","title":"G"},{"name":"sterling-a-1","status":"idle","sid":"s1","dir":"/x","by":"Boss","title":"T"},{"name":"wren-b-1","status":"shell","sid":"s2","dir":"/y","by":"Boss","title":"W"}]'
EOF
printf '#!/bin/sh\necho "[]"\n' >"$T/bin/systemctl"
cat >"$T/bin/gh" <<'X'
#!/bin/sh
case "$1 $2" in
  "search prs") echo '[{"repository":{"nameWithOwner":"o/r"},"number":7,"title":"Add x","updatedAt":"2026-12-30T00:00:00Z"}]' ;;
  "pr view") echo '{"statusCheckRollup":[{"conclusion":"FAILURE"}],"reviewDecision":"APPROVED"}' ;;
esac
X
# The legacy generator reads the ledger but never publishes JSON.
cat >"$T/legacy" <<'X'
#!/usr/bin/env python3
import os
from pathlib import Path
Path(os.environ["ASKS_DIR"], "ASKS.md").read_bytes()
X
chmod +x "$T/bin/"* "$T/legacy"
generator=${ASKS_OPEN_BIN:-"$T/legacy"}
[[ -f "$generator" && -x "$generator" ]] || { echo "FAIL invalid generator: $generator"; exit 1; }
ln -s "$(realpath "$generator")" "$T/bin/asks-open" || exit 1
git init -q "$T/repo" && git -C "$T/repo" -c user.name=t -c user.email=t@t.t commit -q --allow-empty -m one && echo x >"$T/repo/u.txt"
echo 'ARGS=(--model claude-opus-5-5 )' >"$T/st/sterling-a-1.env"
echo 'ARGS=(--model=claude-sonnet-5 )' >"$T/st/other-x-1.env"
ln -s "$(cd "$(dirname "$0")/.." && pwd)/scripts/whoowns" "$T/bin/whoowns" || exit 1
export WHOOWNS_BUS_DB="$T/bus.sqlite"
python3 - "$WHOOWNS_BUS_DB" <<'P'
import sqlite3, sys, datetime
con = sqlite3.connect(sys.argv[1])
con.execute("create table coordination_messages(sequence integer primary key, sender, recipient, summary, created_at)")
stamp = (datetime.datetime.now(datetime.timezone.utc) - datetime.timedelta(hours=1)).isoformat()[:19] + "+00:00"
rows = [("mail-a", "mail-b", "zebra quota rebase urgent fix"),
        ("mail-a", "mail-c", "zebra quota rebase urgent fix"),
        ("mail-b", "mail-d", "quota rebase please again"),
        ("mail-b", "mail-e", "quota rebase please again"),
        ("mail-c", "mail-d", "lunch menu soup salad pick"),
        ("mail-c", "mail-e", "lunch menu soup salad pick"),
        ("mail-d", "mail-a", "fourth topic never shown"),
        ("mail-d", "mail-b", "fourth topic never shown")]
con.executemany("insert into coordination_messages(sender, recipient, summary, created_at) values (?,?,?,?)", [(s, r, m, stamp) for s, r, m in rows])
con.commit()
P
for n in mail-a mail-b mail-c mail-d mail-e; do : >"$T/st/$n.env"; done
cat >"$T/led/ASKS.md" <<'X'
| id | date | words | owner | owed | state | ev | next |
| 1 | 12-20 | old ask | sterling-a-1 | us | OPEN | e | - |
| 2 | 12-20 | done ask | wren-b-1 | us | CLOSED | e | - |
| 2a | 12-20 | suffix | a | us | OPEN |
X
printf '2020-01-01T00:00Z\tsterling-a-1\told deadline\n' >"$T/led/DEADLINES.tsv"
printf -- '- [ ] do thing\n- [x] done thing\n- [ ] wire USDC to desk\n' >"$T/led/OPERATOR_TODO.md"
LEDG="$T/led"
export CRSS_CONFIG=$T/crss.env # clusters come from here, never from the host's own file
echo 'ROOK_REPORT_CLUSTERS=Wren=wren-,Sterling=sterling-,Sterling=zz-priv-' >"$CRSS_CONFIG"
run() { PATH="$T/bin:$PATH" LAUNCHER_LEDGER="$LEDG" CRSS_STATE="$T/st" CLAUDE_PROJECTS="$T/proj" python3 "$S" "$@"; }
fail=0
chk() { # name want-rc want-text
  [ "$RC" = "$2" ] || { echo "FAIL $1: exit $RC, want $2"; fail=1; }
  grep -q "$3" <<<"$OUT" || { echo "FAIL $1: no '$3'"; fail=1; }
}
# Offline, require a failed refresh before supplying the recorded snapshot.
# With host-tools, leave the missing/stale file for rook-report to regenerate.
offline_snapshot() {
  [ -z "${ASKS_OPEN_BIN:-}" ] || return 0
  OUT=$(run asks); RC=$?; chk "$1 with legacy generator" 1 'asks-open did not refresh ASKS_OPEN.json'
  python3 - "$LEDG" "$2" <<'X'
import hashlib, json, sys
from pathlib import Path
ledger = Path(sys.argv[1])
rows = [
    dict(line=2, cells=["1","12-20","old ask","sterling-a-1","us","OPEN","e","-"], open_status="OPEN"),
    dict(line=3, cells=["2","12-20","done ask","wren-b-1","us","CLOSED","e","-"], open_status=None),
    dict(line=4, cells=["2a","12-20","suffix","a","us","OPEN"], open_status="OPEN"),
    dict(line=5, cells=["18","12-21","new ask","","","OPEN"], open_status="OPEN"),
]
rows[0]["source_sha256"] = hashlib.sha256((ledger / "ASKS.md").read_bytes()).hexdigest()
rows = rows[:int(sys.argv[2])]
(ledger / "ASKS_OPEN.json").write_text(json.dumps(rows))
blob = json.dumps(rows, ensure_ascii=False, sort_keys=True, separators=(",", ":"))
(ledger / "ASKS_OPEN.sha256").write_text("rows_sha256 " + hashlib.sha256(blob.encode()).hexdigest() + "\n")
X
}
offline_snapshot "missing snapshot" 3
out=$(ROOK_REPORT_NOW=2027-01-02T00:00Z run all) || { echo "FAIL exit: $out"; exit 1; }
for w in 'MONEY .*1 cash' 'wire USDC to desk.*OPERATOR_TODO.md:3' 'o/r#7 +fail +approved +3d' 'other-x-1 +no remote' 'total: 0 of 1 git' 'TIMERCOST' 'sterling-a-1 .*opus-5-5' 'other-x-1 .*sonnet-5' 'wren-b-1 .*shell' 'Sterling .*open asks 1' 'ASKS.md:2' 'DEADLINES.tsv:1' 'OPERATOR_TODO.md:1' 'stale ask #1' 'deadline past' 'ROOK REPORT 2027-01-02' 'stale ask #1 \(last dated mention 13d' 'Sterling .*idle 2 .*busy 0' 'Wren .*busy 1'; do
  grep -Eq "$w" <<<"$out" || { echo "FAIL missing: $w"; fail=1; }
done
# messages: whoowns --dups 24 summary with per-session recipient counts, topics truncated to the first three
MOUT=$(run messages); MRC=$?
[ "$MRC" = 0 ] || { echo "FAIL messages exit $MRC"; fail=1; }
grep -q '4 topics to 2+ sessions' <<<"$MOUT" || { echo "FAIL no summary"; fail=1; }
grep -q 'to=mail-b:2, to=mail-d:2, to=mail-e:2, to=mail-a:1, to=mail-c:1' <<<"$MOUT" || { echo "FAIL no per-session recipient counts"; fail=1; }
grep -q 'zebra quota rebase urgent fix' <<<"$MOUT" || { echo "FAIL first topic missing"; fail=1; }
grep -q 'quota rebase please again' <<<"$MOUT" || { echo "FAIL second topic missing"; fail=1; }
grep -q 'lunch menu soup salad pick' <<<"$MOUT" || { echo "FAIL third topic missing"; fail=1; }
grep -q 'fourth topic never shown' <<<"$MOUT" && { echo "FAIL fourth topic shown"; fail=1; }
grep -q '## MESSAGES' <<<"$MOUT" || { echo "FAIL no messages header"; fail=1; }
grep -q 'done ask' <<<"$out" && { echo "FAIL closed row listed"; fail=1; }
grep -q 'done thing' <<<"$out" && { echo "FAIL checked todo listed"; fail=1; }
if [ ! -f "$LEDG/ASKS_OPEN.json" ] || ! grep -q "2 OPEN of 3 rows" <<<"$out"; then
  echo "FAIL missing snapshot regeneration"; fail=1
fi
# failed reads: UNAVAILABLE, no empty "none", exit 1, other sections still print
printf '#!/bin/sh\necho boom >&2; exit 3\n' >"$T/bin/systemctl"
none=$(ROOK_REPORT_CLUSTERS='' run clusters)
if grep -Eq 'Wren|Sterling' <<<"$none" || ! grep -q '^  Other ' <<<"$none"; then echo "FAIL no clusters set: $none"; fail=1; fi
# A config that stops before its end says so instead of quietly putting every session in Other.
{ cat "$CRSS_CONFIG"; echo 'exit 0'; } >"$T/stop.env"
stop=$(CRSS_CONFIG=$T/stop.env run clusters 2>&1)
grep -q 'stops before its end' <<<"$stop" || { echo "FAIL a config that stops early is silent: $stop"; fail=1; }
o2=$(run all); rc=$?
[ $rc = 1 ] || { echo "FAIL exit $rc, want 1"; fail=1; }
grep -q 'UNAVAILABLE: systemctl --user list-timers exit 3: boom' <<<"$o2" || { echo "FAIL no UNAVAILABLE"; fail=1; }
tsec=$(grep -A2 '## TIMERS' <<<"$o2"); grep -q none <<<"$tsec" && { echo "FAIL empty none"; fail=1; }
grep -q '## ASKS' <<<"$o2" || { echo "FAIL other sections dropped"; fail=1; }
printf '#!/bin/sh\necho "[]"\n' >"$T/bin/systemctl"
# An append can share the snapshot timestamp.
echo '| 18 | 12-21 | new ask | | | OPEN |' >>"$LEDG/ASKS.md"
touch -r "$LEDG/ASKS.md" "$LEDG/ASKS_OPEN.json"
offline_snapshot "equal-time append" 4
OUT=$(run asks); RC=$?; chk "equal-time append" 0 '#18 .*new ask .*ASKS.md:5'
chk "blank cells render empty" 0 'owner  *owed-by  *new ask'
# Corrupt the snapshot without touching the source. Require both a usable
# report and a repaired snapshot, including when the IDs and hash still match.
cp "$LEDG/ASKS_OPEN.json" "$T/good.json"
for defect in missing-fields integer-cell short-row; do
  python3 - "$T/good.json" "$defect" >"$LEDG/ASKS_OPEN.json" <<'X' || exit 1
import json, sys
with open(sys.argv[1]) as f:
    rows = json.load(f)
if sys.argv[2] == "missing-fields":
    rows = [{}]
elif sys.argv[2] == "integer-cell":
    rows[-1]["cells"][2] = 42
else:
    rows[0]["cells"].pop()
print(json.dumps(rows))
X
  offline_snapshot "$defect" 4
  OUT=$(run asks); RC=$?; chk "$defect" 0 '#18 .*new ask .*ASKS.md:5'
  cmp -s "$T/good.json" "$LEDG/ASKS_OPEN.json" || { echo "FAIL $defect not repaired"; fail=1; }
done
mv "$LEDG/ASKS.md" "$T/source.md"
sed -i 's/"new ask", *"", *""/"new ask", null, null/' "$LEDG/ASKS_OPEN.json"
OUT=$(run asks); RC=$?; chk "standalone null cells" 0 'owner  *owed-by  *new ask'
sed -i 's/"18"/null/' "$LEDG/ASKS_OPEN.json"
OUT=$(run asks); RC=$?; chk "standalone null id ignored" 0 '2 OPEN of 3 rows'
mv "$T/source.md" "$LEDG/ASKS.md"
offline_snapshot "incomplete snapshot" 4
OUT=$(run asks); RC=$?; chk "incomplete snapshot" 0 '#18 .*new ask .*ASKS.md:5'
# No generator on PATH. A current snapshot still works, a stale one must fail.
mv "$T/bin/asks-open" "$T/generator"
ln -s "$(command -v python3)" "$T/bin/python3"
touch -t 200001010000 "$LEDG/ASKS_OPEN.json"
OUT=$(PATH="$T/bin" run asks); RC=$?; chk "fresh snapshot" 0 '#18 .*new ask .*ASKS.md:5'
# Invalid UTF-8 and a bare CR affect decoding, not the hash of the source bytes.
mkdir "$T/mixed"; touch "$T/mixed/DEADLINES.tsv"
printf '# comment \377\r| 19 | 12-21 | mixed | | | OPEN |\n| 202ax | 12-21 | odd id | | | OPEN |\n' >"$T/mixed/ASKS.md"
printf '[{"line":2,"cells":["19","12-21","mixed","","","OPEN"],"open_status":"OPEN","source_sha256":"%s"},{"line":3,"cells":["202ax","12-21","odd id","","","OPEN"],"open_status":"OPEN"}]\n' \
  "$(sha256sum "$T/mixed/ASKS.md" | cut -d' ' -f1)" >"$T/mixed/ASKS_OPEN.json"
python3 - "$T/mixed" <<'PY'
import hashlib, json, sys
d = sys.argv[1]
blob = json.dumps(json.load(open(d + "/ASKS_OPEN.json")), ensure_ascii=False, sort_keys=True, separators=(",", ":"))
open(d + "/ASKS_OPEN.sha256", "w").write("rows_sha256 " + hashlib.sha256(blob.encode()).hexdigest() + "\n")
PY
OUT=$(PATH="$T/bin" LEDG="$T/mixed" run asks); RC=$?; chk "mixed encoding" 0 '#19 .*mixed .*ASKS.md:2'
chk "odd id row is reported" 0 '#202ax .*odd id'
sed -i 's/new ask/edited ask/' "$LEDG/ASKS.md"
touch -t 200001010000 "$LEDG/ASKS.md"
touch "$LEDG/ASKS_OPEN.json"
OUT=$(PATH="$T/bin" run asks 2>&1); RC=$?; chk "missing generator" 1 'UNAVAILABLE: .*asks-open'
grep -Eq 'Traceback|new ask|edited ask' <<<"$OUT" && { echo "FAIL generator error"; fail=1; }
ln -s "$T/legacy" "$T/bin/asks-open"
OUT=$(run asks); RC=$?; chk "generator left stale JSON" 1 'UNAVAILABLE: .*asks-open did not refresh ASKS_OPEN.json'
mv "$LEDG/ASKS_OPEN.json" "$T/stale.json"
mv "$T/bin/asks-open" "$T/old-generator"
OUT=$(PATH="$T/bin" run asks 2>&1); RC=$?; chk "no Markdown fallback" 1 'UNAVAILABLE: .*asks-open'
mv "$T/generator" "$T/bin/asks-open"
mkdir -p "$T/led2"; cp "$T/led/"* "$T/led2/"; rm -f "$T/led2/ASKS.md" "$T/led2/OPERATOR_TODO.md"
OUT=$(LEDG="$T/led2" run all); RC=$?; chk "missing ASKS" 1 'UNAVAILABLE: .*ASKS.md'; chk "missing TODO" 1 'UNAVAILABLE: .*OPERATOR_TODO.md'
grep -q 'Traceback' <<<"$OUT" && { echo "FAIL missing ASKS traceback"; fail=1; }
OUT=$(LEDG="$T/led2" run blockers); RC=$?; chk "blockers only" 1 'UNAVAILABLE: .*OPERATOR_TODO.md'
cp "$T/bin/crss" "$T/crss.good"; printf '#!/bin/sh\necho "not json"\n' >"$T/bin/crss"
OUT=$(run all); RC=$?; chk "malformed crss" 1 'UNAVAILABLE: crss ls --json malformed'
grep -q 'FLEET  (0 sessions' <<<"$OUT" && { echo "FAIL empty fleet"; fail=1; }
printf '#!/bin/sh\necho boom >&2; exit 4\n' >"$T/bin/crss"
OUT=$(run forgotten); RC=$?; chk "forgotten w/ crss down" 1 'UNAVAILABLE: crss ls --json exit 4: boom'
grep -q 'FORGOTTEN' <<<"$OUT" && grep -q '  none' <<<"$OUT" && { echo "FAIL forgotten none"; fail=1; }
OUT=$(run timers); RC=$?; chk "timers w/ crss down" 1 'UNAVAILABLE: crss ls --json exit 4: boom'
cp "$T/crss.good" "$T/bin/crss"
printf '#!/bin/sh\n[ "$2" = cat ] && [ $# -lt 3 ] && { echo "Too few arguments." >&2; exit 1; }\necho "[]"\n' >"$T/bin/systemctl"
OUT=$(run timers); RC=$?; chk "empty timer list" 0 '  none'
# money: no match prints none; branches: remote with unpushed commit + dirty file; timercost: wakes vs scripts
printf -- '- [ ] plain chore\n' >"$T/led2/OPERATOR_TODO.md"
OUT=$(LEDG="$T/led2" run money); RC=$?; chk "money none" 0 '  none'
git init -q --bare "$T/remote.git" && git -C "$T/repo" remote add origin "$T/remote.git" && git -C "$T/repo" push -q origin HEAD 2>/dev/null
git -C "$T/repo" -c user.name=t -c user.email=t@t.t commit -q --allow-empty -m two
OUT=$(run branches); RC=$?; chk "branches" 0 'other-x-1 .*unpushed 1  dirty 1'; chk "branches total" 0 'total: 1 of 1 git'
NX=$(date -u -d 2027-01-02T12:00Z +%s)000000
cat >"$T/bin/systemctl" <<X
#!/bin/sh
if [ "\$2" = list-timers ]; then echo '[{"unit":"rook-a.timer","next":$NX},{"unit":"rook-b.timer","next":$NX},{"unit":"rook-c.timer","next":1900000000000000}]'
else printf '# /u/rook-a.timer\n# /u/rook-a.service\nExecStart=crss send sterling-a-1 hi\n# /u/rook-b.timer\n# /u/rook-b.service\nExecStart=/bin/true\n# /u/rook-c.timer\n# /u/rook-c.service\nExecStart=crss send sterling-a-1 hi\n'; fi
X
OUT=$(ROOK_REPORT_NOW=2027-01-02T00:00Z run timercost); RC=$?; chk "timercost" 0 'sterling-a-1 .* 1 wakes'; chk "timercost total" 0 'total: 1 wakes, 1 script runs'
printf '#!/bin/sh\necho boom >&2; exit 5\n' >"$T/bin/gh"
OUT=$(run prs); RC=$?; chk "gh down" 1 'UNAVAILABLE: gh search prs exit 5: boom'
# branches: a failing repo (broken gitdir, no commits) is UNAVAILABLE, never "no remote" or clean
printf '#!/bin/sh\necho "[]"\n' >"$T/bin/systemctl"
rm -rf "$T/repo" && mkdir "$T/repo" && printf 'gitdir: /nonexistent\n' >"$T/repo/.git"
OUT=$(run branches); RC=$?; chk "broken gitdir" 1 'UNAVAILABLE: git -C'
grep -q 'no remote' <<<"$OUT" && { echo "FAIL broken gitdir said no remote"; fail=1; }
rm -rf "$T/repo" && git init -q "$T/repo" && git -C "$T/repo" remote add origin "$T/remote.git"
OUT=$(run branches); RC=$?; chk "no commits" 1 'UNAVAILABLE: git -C'
# prs: a truncated list is never the total
printf '#!/bin/sh\ncase "$1 $2" in "search prs") python3 -c '"'"'import json; print(json.dumps([{"repository":{"nameWithOwner":"o/r"},"number":i,"title":"t","updatedAt":"2026-12-30T00:00:00Z"} for i in range(40)]))'"'"';; *) echo "{}";; esac\n' >"$T/bin/gh"
OUT=$(run prs); RC=$?; chk "prs shown of" 0 '25 shown of 40 open'
# A row flipped in the JSON alone (source hash untouched) fails the rows sidecar, so the ask is not hidden.
if [ -f "$LEDG/ASKS_OPEN.json" ]; then  # only with a real generator that published the snapshot
python3 - "$LEDG/ASKS_OPEN.json" <<'PY'
import json, sys
rows = json.load(open(sys.argv[1]))
for r in rows:
    r["open_status"] = None
    r["cells"][5:6] = ["CLOSED"]
json.dump(rows, open(sys.argv[1], "w"))
PY
OUT=$(PATH="$T/bin" run asks); RC=$?; grep -q 'UNAVAILABLE\|#18 ' <<<"$OUT" || { echo "FAIL tampered snapshot was read as intact"; fail=1; }
fi
# a leap-day date falls back to the previous year without a traceback; bad dates are skipped
mkdir -p "$T/leap"; : >"$T/leap/DEADLINES.tsv"
cat >"$T/leap/ASKS_OPEN.json" <<'X'
[{"line":2,"cells":["1","02-29","leap ask","wren-b-1","us","OPEN"]},{"line":3,"cells":["2","02-30","bad ask","wren-b-1","us","OPEN"]}]
X
OUT=$(LEDG="$T/leap" ROOK_REPORT_NOW=2028-01-01T00:00Z run asks); RC=$?
chk "leap-day fallback works" 0 '#1 .*leap ask'
chk "impossible date is not fatal" 0 '#2 .*bad ask'
grep -q Traceback <<<"$OUT" && { echo "FAIL leap-day traceback"; fail=1; }
# open_status from asks-open decides what is open, and short rows are kept
mkdir -p "$T/status"; : >"$T/status/DEADLINES.tsv"
cat >"$T/status/ASKS_OPEN.json" <<'X'
[{"line":2,"cells":["902","12-04","half done","wren-b-1","us","PARTIAL"],"open_status":"PARTIAL: half"},{"line":3,"cells":["907","12-04","short row","wren-b-1"],"open_status":"OPEN: no state cell"},{"line":4,"cells":["909","12-04","closed row","wren-b-1","us","OPEN then DONE"],"open_status":null}]
X
OUT=$(LEDG="$T/status" run asks); RC=$?
chk "open_status count" 0 '2 OPEN of 3 rows'
chk "partial row listed" 0 '#902 '
chk "short row listed" 0 '#907 '
python3 "$S" bogus >/dev/null 2>&1 && { echo "FAIL bad arg accepted"; fail=1; }
# messages failure: whoowns down, then the bus db down, both UNAVAILABLE, no topics, exit 1
rm -f "$T/bin/whoowns"
printf '#!/bin/sh\necho boom >&2; exit 3\n' >"$T/bin/whoowns"; chmod +x "$T/bin/whoowns"
OUT=$(run messages); RC=$?; chk "whoowns down" 1 'UNAVAILABLE: whoowns --dups 24 exit 3: boom'
grep -q 'zebra quota' <<<"$OUT" && { echo "FAIL topic leaked past a down whoowns"; fail=1; }
ln -sfn "$(cd "$(dirname "$0")/.." && pwd)/scripts/whoowns" "$T/bin/whoowns"
printf garbage >"$WHOOWNS_BUS_DB"
OUT=$(run messages); RC=$?; chk "bus db down" 1 'UNAVAILABLE: whoowns --dups 24 exit 1'
grep -q Traceback <<<"$OUT" && { echo "FAIL bus db traceback leaked"; fail=1; }
grep -q '## MESSAGES' <<<"$OUT" || { echo "FAIL no messages header when down"; fail=1; }
[ $fail = 0 ] && echo "ok rook-report"; exit $fail
