#!/usr/bin/env bash
# rook-report against fixtures: a fake crss, a fake ledger folder, no real host state.
set -u
S="$(cd "$(dirname "$0")/.." && pwd)/scripts/rook-report.py"
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
mkdir -p "$T/bin" "$T/led" "$T/st" "$T/proj"
printf '#!/bin/sh\necho '"'"'[{"name":"zz-priv-1","status":"idle","sid":"s3","dir":"/z","by":"Boss","title":"P"},{"name":"other-x-1","status":"idle","sid":"s4","dir":"'"$T"'/repo","by":"Boss","title":"G"},{"name":"sterling-a-1","status":"idle","sid":"s1","dir":"/x","by":"Boss","title":"T"},{"name":"wren-b-1","status":"shell","sid":"s2","dir":"/y","by":"Boss","title":"W"}]'"'"'\n' >"$T/bin/crss"
printf '#!/bin/sh\necho "[]"\n' >"$T/bin/systemctl"
cat >"$T/bin/gh" <<'X'
#!/bin/sh
case "$1 $2" in
  "search prs") echo '[{"repository":{"nameWithOwner":"o/r"},"number":7,"title":"Add x","updatedAt":"2026-12-30T00:00:00Z"}]' ;;
  "pr view") echo '{"statusCheckRollup":[{"conclusion":"FAILURE"}],"reviewDecision":"APPROVED","mergeable":"MERGEABLE"}' ;;
esac
X
cat >"$T/bin/asks-open" <<'X'
#!/usr/bin/env python3
import hashlib, json, os
from pathlib import Path
os.chdir(os.environ["ASKS_DIR"])
if not Path("ASKS.md").exists():
    raise SystemExit("missing ASKS.md")
source = Path("ASKS.md").read_bytes()
rows = json.loads(Path("generated.json").read_text())
if b"| 18 |" in source:
    rows.append({"line":5,"cells":["18","12-21","generated ask",None,None,"OPEN",None]})
rows[0]["source_sha256"] = hashlib.sha256(source).hexdigest()
Path("ASKS_OPEN.json").write_text(json.dumps(rows))
X
chmod +x "$T/bin/"*
git init -q "$T/repo" && git -C "$T/repo" -c user.name=t -c user.email=t@t.t commit -q --allow-empty -m one && echo x >"$T/repo/u.txt"
echo 'ARGS=(--model claude-opus-5-5 )' >"$T/st/sterling-a-1.env"
cat >"$T/led/ASKS.md" <<'X'
| id | date | words | owner | owed | state | ev | next |
| 1 | 12-20 | old ask | sterling-a-1 | us | OPEN | e | - |
| 2 | 12-20 | done ask | wren-b-1 | us | CLOSED | e | - |
| 2a | 12-20 | suffix | a | us | OPEN |
X
printf '2020-01-01T00:00Z\tsterling-a-1\told deadline\n' >"$T/led/DEADLINES.tsv"
printf -- '- [ ] do thing\n- [x] done thing\n- [ ] wire USDC to desk\n' >"$T/led/OPERATOR_TODO.md"
LEDG="$T/led"
cat >"$LEDG/generated.json" <<'X'
[
  {"line":2,"cells":["1","12-20","old ask","sterling-a-1","us","OPEN","e","-"]},
  {"line":3,"cells":["2","12-20","done ask","wren-b-1","us","CLOSED","e","-"]},
  {"line":4,"cells":["2a","12-20","suffix","a","us","OPEN"]}
]
X
run() { PATH="$T/bin:$PATH" LAUNCHER_LEDGER="$LEDG" CRSS_STATE="$T/st" CLAUDE_PROJECTS="$T/proj" python3 "$S" "$@"; }
out=$(ROOK_REPORT_NOW=2027-01-02T00:00Z ROOK_REPORT_CLUSTERS=Sterling=zz-priv- run all) || { echo "FAIL exit"; exit 1; }
fail=0
for w in 'MONEY .*1 cash' 'wire USDC to desk.*OPERATOR_TODO.md:3' 'o/r#7 +fail +approved +3d' 'other-x-1 +no remote' 'total: 0 of 1 git' 'TIMERCOST' 'sterling-a-1 .*opus-5-5' 'wren-b-1 .*shell' 'Sterling .*open asks 1' 'ASKS.md:2' 'DEADLINES.tsv:1' 'OPERATOR_TODO.md:1' 'stale ask #1' 'deadline past' 'ROOK REPORT 2027-01-02' 'stale ask #1 \(last dated mention 13d' 'Sterling .*idle 2 .*busy 0' 'Wren .*busy 1'; do
  grep -Eq "$w" <<<"$out" || { echo "FAIL missing: $w"; fail=1; }
done
grep -q 'done ask' <<<"$out" && { echo "FAIL closed row listed"; fail=1; }
grep -q 'done thing' <<<"$out" && { echo "FAIL checked todo listed"; fail=1; }
if [ ! -f "$LEDG/ASKS_OPEN.json" ] || ! grep -q "1 OPEN of 2 rows" <<<"$out"; then
  echo "FAIL missing snapshot regeneration"; fail=1
fi
# failed reads: UNAVAILABLE, no empty "none", exit 1, other sections still print
printf '#!/bin/sh\necho boom >&2; exit 3\n' >"$T/bin/systemctl"
o2=$(run all); rc=$?
[ $rc = 1 ] || { echo "FAIL exit $rc, want 1"; fail=1; }
grep -q 'UNAVAILABLE: systemctl --user list-timers exit 3: boom' <<<"$o2" || { echo "FAIL no UNAVAILABLE"; fail=1; }
tsec=$(grep -A2 '## TIMERS' <<<"$o2"); grep -q none <<<"$tsec" && { echo "FAIL empty none"; fail=1; }
grep -q '## ASKS' <<<"$o2" || { echo "FAIL other sections dropped"; fail=1; }
# unreadable data says UNAVAILABLE and exits 1, never an empty section
chk() { # name want-rc want-text
  [ "$RC" = "$2" ] || { echo "FAIL $1: exit $RC, want $2"; fail=1; }
  grep -q "$3" <<<"$OUT" || { echo "FAIL $1: no '$3'"; fail=1; }
}
printf '#!/bin/sh\necho "[]"\n' >"$T/bin/systemctl"
# An append can share the snapshot timestamp. Only the generator knows the new row.
echo '| 18 | 12-21 | new ask | | | OPEN |' >>"$LEDG/ASKS.md"
touch -r "$LEDG/ASKS.md" "$LEDG/ASKS_OPEN.json"
OUT=$(run asks); RC=$?; chk "equal-time append" 0 '#18 .*generated ask .*ASKS.md:5'
chk "null cells render empty" 0 'owner  *owed-by  *generated ask'
mv "$LEDG/ASKS.md" "$T/source.md"
sed -i 's/"18"/null/' "$LEDG/ASKS_OPEN.json"
OUT=$(run asks); RC=$?; chk "standalone null id ignored" 0 '1 OPEN of 2 rows'
mv "$T/source.md" "$LEDG/ASKS.md"
OUT=$(run asks); RC=$?; chk "incomplete snapshot" 0 'generated ask'
# No generator on PATH. A current snapshot still works, a stale one must fail.
mv "$T/bin/asks-open" "$T/generator"
ln -s "$(command -v python3)" "$T/bin/python3"
touch -t 200001010000 "$LEDG/ASKS_OPEN.json"
OUT=$(PATH="$T/bin" run asks); RC=$?; chk "fresh snapshot" 0 'generated ask'
sed -i 's/new ask/edited ask/' "$LEDG/ASKS.md"
touch -t 200001010000 "$LEDG/ASKS.md"
touch "$LEDG/ASKS_OPEN.json"
OUT=$(PATH="$T/bin" run asks 2>&1); RC=$?; chk "missing generator" 1 'UNAVAILABLE: .*asks-open'
grep -Eq 'Traceback|generated ask|new ask' <<<"$OUT" && { echo "FAIL generator error"; fail=1; }
printf '#!/bin/sh\nexit 0\n' >"$T/bin/asks-open"; chmod +x "$T/bin/asks-open"
OUT=$(run asks); RC=$?; chk "generator left stale JSON" 1 'UNAVAILABLE: .*asks-open'
mv "$LEDG/ASKS_OPEN.json" "$T/stale.json"
mv "$T/bin/asks-open" "$T/old-generator"
OUT=$(PATH="$T/bin" run asks 2>&1); RC=$?; chk "no Markdown fallback" 1 'UNAVAILABLE: .*asks-open'
mv "$T/generator" "$T/bin/asks-open"
mkdir -p "$T/led2"; cp "$T/led/"* "$T/led2/"; rm -f "$T/led2/ASKS.md" "$T/led2/OPERATOR_TODO.md"
OUT=$(LEDG="$T/led2" run all); RC=$?; chk "missing ASKS" 1 'UNAVAILABLE: .*ASKS.md'; chk "missing TODO" 1 'UNAVAILABLE: .*OPERATOR_TODO.md'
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
python3 "$S" bogus >/dev/null 2>&1 && { echo "FAIL bad arg accepted"; fail=1; }
[ $fail = 0 ] && echo "ok rook-report"; exit $fail
