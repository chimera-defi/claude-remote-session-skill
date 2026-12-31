#!/usr/bin/env bash
# pr-watch against a fake gh and a fake notify: first run silent, red turn sends one digest, no change silent, gh failure, digest carry and cut, flag routes.
set -u
# shellcheck disable=SC1090,SC1091
. "$(dirname "$0")/lib/no-live-model.sh"
S="$(cd "$(dirname "$0")/.." && pwd)/scripts/pr-watch.py"
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
mkdir -p "$T/bin"; fail=0
cat >"$T/bin/gh" <<'X'
#!/bin/sh
[ -f "$FAKE/down" ] && { echo "gh: boom" >&2; exit 4; }
[ -f "$FAKE/viewdown" ] && case "$*" in *"--json state"*) true;; *) false;; esac && { echo "gh: view boom" >&2; exit 5; }
[ -f "$FAKE/viewopen" ] && case "$*" in *"--json state"*) true;; *) false;; esac && { echo '{"state":"OPEN"}'; exit 0; }
case "$1 $2" in
  "search prs") cat "$FAKE/search.json" ;;
  "pr view") case "$*" in *"--json state"*) if [ -f "$FAKE/statejson" ]; then cat "$FAKE/statejson"; else echo '{"state":"MERGED","mergeCommit":{"oid":"abc1234def"},"baseRefName":"main"}'; fi ;; *) cat "$FAKE/view-$3.json" ;; esac ;;
  "api repos/o/r") echo '{"default_branch":"main"}' ;;
  "api repos/o/r/actions/workflows") [ -f "$FAKE/wfdown" ] && { echo "gh: api boom" >&2; exit 6; }; [ -f "$FAKE/wfbad" ] && { cat "$FAKE/wfbad"; exit 0; }; [ -f "$FAKE/wf" ] && echo '{"workflows":[{"id":5,"name":"Deploy site","path":".github/workflows/d.yml"}]}' || echo '{"workflows":[{"id":6,"name":"CI","path":"ci.yml"}]}' ;;
  "run list") echo '[{"headSha":"fff0000"}]' ;;
  api*) case "$2" in */compare/other123*) echo '{"status":"ahead"}' ;; */compare/*) [ -f "$FAKE/cmpdown" ] && { echo "gh: compare boom" >&2; exit 7; }; cat "$FAKE/cmp" ;; esac ;;
esac
X
printf '#!/bin/sh\necho "$1" >>"$FAKE/sent"\n' >"$T/bin/notify"; printf '#!/bin/sh\necho "$1" >>"$FAKE/digest"\necho x >>"$FAKE/dcalls"\n' >"$T/bin/digest"; chmod +x "$T/bin/"*
export PR_WATCH_DIGEST_CMD="$T/bin/digest"
export FAKE="$T" PR_WATCH_STATE="$T/st/pr-watch.json" PR_WATCH_NOTIFY="$T/bin/notify" PATH="$T/bin:$PATH"
echo '[{"repository":{"nameWithOwner":"o/r"},"number":7,"title":"Add x"}]' >"$T/search.json"
echo '{"statusCheckRollup":[{"conclusion":"SUCCESS"}],"reviewDecision":""}' >"$T/view-7.json"
dcalls() { if [ -f "$T/dcalls" ]; then wc -l <"$T/dcalls"; else echo 0; fi; }
sent() { if [ -f "$T/sent" ]; then wc -l <"$T/sent"; else echo 0; fi; }
chk() { [ "$2" = "$3" ] || { echo "FAIL $1: got '$2', want '$3'"; fail=1; }; }
python3 "$S" >/dev/null; chk "first run exit" $? 0; chk "first run silent" "$(sent)" 0
[ -f "$PR_WATCH_STATE" ] || { echo "FAIL no state file"; fail=1; }
chk "state file is private" "$(stat -c %a "$PR_WATCH_STATE")" 600
echo '{"statusCheckRollup":[{"conclusion":"FAILURE"}],"reviewDecision":""}' >"$T/view-7.json"
python3 "$S" >/dev/null; chk "red run exit" $? 0; chk "red: one digest call" "$(dcalls)" 1; chk "red: phone silent" "$(sent)" 0
grep -q 'o/r#7 checks went red' "$T/digest" || { echo "FAIL red text"; fail=1; }
python3 "$S" >/dev/null; chk "no change silent" "$(dcalls)" 1
echo '{"statusCheckRollup":[{"conclusion":"SUCCESS"}],"reviewDecision":"APPROVED"}' >"$T/view-7.json"; : >"$T/digest"
python3 "$S" >/dev/null; chk "green+review: still one call" "$(dcalls)" 2; chk "digest carries both lines" "$(wc -l <"$T/digest")" 2
echo '{"statusCheckRollup":[{"conclusion":"FAILURE"}],"reviewDecision":""}' >"$T/view-7.json"; python3 "$S" >/dev/null; : >"$T/digest"; echo x >"$T/dcalls"  # back to red, counter reset to 1
touch "$T/down"; cp "$PR_WATCH_STATE" "$T/state.before"
python3 "$S" 2>"$T/err" >/dev/null; chk "gh down exit" $? 1; chk "gh down silent" "$(dcalls)" 1
grep -q 'UNAVAILABLE.*boom' "$T/err" || { echo "FAIL no error text"; fail=1; }
cmp -s "$PR_WATCH_STATE" "$T/state.before" || { echo "FAIL state changed on failure"; fail=1; }
rm "$T/down"; echo '[]' >"$T/search.json"
python3 "$S" >/dev/null; chk "merged digests" "$(dcalls)" 2
grep -q 'o/r#7 merged' "$T/digest" || { echo "FAIL merged text"; fail=1; }
# blocker: a PR missing from search whose lookup fails, or is still open, keeps its entry and sends nothing;
# a lookup error is a gh failure (exit 1, state untouched), while a still-open reply is not a change
echo '[{"repository":{"nameWithOwner":"o/r"},"number":7,"title":"Add x"}]' >"$T/search.json"
python3 "$S" >/dev/null; n=$(dcalls)
echo '[]' >"$T/search.json"; touch "$T/viewdown"; cp "$PR_WATCH_STATE" "$T/state.before"
python3 "$S" >/dev/null 2>"$T/err"; chk "lookup fail exit" $? 1
chk "lookup fail silent" "$(dcalls)" "$n"
grep -q 'UNAVAILABLE' "$T/err" || { echo "FAIL lookup fail no UNAVAILABLE"; fail=1; }
cmp -s "$PR_WATCH_STATE" "$T/state.before" || { echo "FAIL lookup fail wrote state"; fail=1; }
grep -q 'o/r#7' "$PR_WATCH_STATE" || { echo "FAIL lookup fail dropped entry"; fail=1; }
printf '[]\n' >"$T/statejson"; cp "$PR_WATCH_STATE" "$T/state.before"
python3 "$S" >/dev/null 2>"$T/err"; chk "lookup malformed exit" $? 1
grep -q 'UNAVAILABLE' "$T/err" || { echo "FAIL lookup malformed no UNAVAILABLE"; fail=1; }
cmp -s "$PR_WATCH_STATE" "$T/state.before" || { echo "FAIL lookup malformed wrote state"; fail=1; }
rm "$T/statejson" "$T/viewdown"; touch "$T/viewopen"
python3 "$S" >/dev/null; chk "still open silent" "$(dcalls)" "$n"
grep -q 'o/r#7' "$PR_WATCH_STATE" || { echo "FAIL still-open dropped entry"; fail=1; }
rm "$T/viewopen"
# blocker: a search that hits the cap is an error
python3 -c 'import json; print(json.dumps([{"repository":{"nameWithOwner":"o/r"},"number":i,"title":"t"} for i in range(200)]))' >"$T/search.json"
python3 "$S" >/dev/null 2>"$T/err"; chk "cap exit" $? 1; grep -q truncated "$T/err" || { echo "FAIL cap msg"; fail=1; }
# blocker: a failed digest carries its lines in `_pending` (state is written) and they resend
echo '[{"repository":{"nameWithOwner":"o/r"},"number":8,"title":"New"}]' >"$T/search.json"; echo '{"statusCheckRollup":[],"reviewDecision":""}' >"$T/view-8.json"
cp "$PR_WATCH_STATE" "$T/state.before"; n=$(dcalls)
printf '#!/bin/sh\nexit 1\n' >"$T/bin/notify-bad"; chmod +x "$T/bin/notify-bad"
PR_WATCH_DIGEST_CMD="$T/bin/notify-bad" python3 "$S" >/dev/null 2>&1; chk "digest fail exit" $? 1
grep -q '_pending' "$PR_WATCH_STATE" || { echo "FAIL digest failure did not carry lines in state"; fail=1; }
python3 "$S" >/dev/null; chk "resend after digest fix" "$(dcalls)" $((n+1)); chk "digest fail never hit phone" "$(sent)" 0
# completion loop: deploy tracking, ASKS rows, flag routing (FLAG_CMD gets flags, NOTIFY keeps PR changes)
printf '#!/bin/sh\necho "$1" >>"$FAKE/flags"\n' >"$T/bin/flag"; chmod +x "$T/bin/flag"
export PR_WATCH_FLAG_CMD="$T/bin/flag" PR_WATCH_ASKS="$T/asks.md"
nflag() { if [ -f "$T/flags" ]; then wc -l <"$T/flags"; else echo 0; fi; }
merge7() { echo '[{"repository":{"nameWithOwner":"o/r"},"number":7,"title":"Add x"}]' >"$T/search.json"; python3 "$S" >/dev/null
  echo '[]' >"$T/search.json"; python3 "$S" >/dev/null; }
cat >"$T/asks.md" <<'X'
| id | what | status |
|---|---|---|
| A1 | ship PR 7 | open |
| A2 | PR #7 in r | OPEN |
| A3 | PR 7 | DONE |
| A4 | ship PR 7 | closed |
| A5 | Done PR 7 | open |
X
rm "$PR_WATCH_STATE"; echo "[]" >"$T/search.json"; python3 "$S" >/dev/null
touch "$T/wf"; echo '{"status":"behind"}' >"$T/cmp"; rm -f "$T/flags"; n=$(dcalls)
merge7; chk "behind: digest got new+merge" "$(dcalls)" $((n+2)); chk "behind: phone silent" "$(sent)" 0; grep -q "^o/r#7 merged" "$T/flags" && { echo "FAIL merge msg in flags"; fail=1; }
grep -qF 'possible: ASKS A1 still open after o/r#7 merged (row names no repo)' "$T/flags" || { echo "FAIL possible flag"; fail=1; }
if ! grep -qF 'ASKS A2 still open after o/r#7 merged' "$T/flags"; then echo "FAIL plain flag"; fail=1
elif grep -q 'possible: ASKS A2' "$T/flags"; then echo "FAIL plain flag"; fail=1; fi
grep -q 'A3' "$T/flags" && { echo "FAIL DONE row flagged"; fail=1; }
grep -q 'A4' "$T/flags" && { echo "FAIL closed row flagged"; fail=1; }
grep -qF 'ASKS A5 still open after o/r#7 merged' "$T/flags" || { echo "FAIL words shadowed state"; fail=1; }
chk "first run: asks only, no deploy flag" "$(nflag)" 3; if ! grep -q '_deploy' "$PR_WATCH_STATE" || ! grep -q abc1234def "$PR_WATCH_STATE"; then echo "FAIL no pending entry"; fail=1; fi
python3 "$S" >/dev/null; chk "second run flags undeployed" "$(nflag)" 4
grep -qF 'o/r#7 merged abc1234 but not deployed (last deploy fff0000): Add x' "$T/flags" || { echo "FAIL deploy flag text"; fail=1; }
python3 "$S" >/dev/null; chk "then silent" "$(nflag)" 4
echo '{"status":"ahead"}' >"$T/cmp"; rm -f "$T/asks.md"; merge7; python3 "$S" >/dev/null; chk "ahead: no flag" "$(nflag)" 4
grep -q abc1234def "$PR_WATCH_STATE" && { echo "FAIL deployed entry kept"; fail=1; }
rm "$T/wf"; echo '{"status":"behind"}' >"$T/cmp"; merge7; python3 "$S" >/dev/null
grep -q abc1234def "$PR_WATCH_STATE" && { echo "FAIL entry without deploy workflow"; fail=1; }
chk "no workflow: no flag" "$(nflag)" 4
# flags out, digest down: state is written, flags do not repeat, the carried lines go first on the next run
cat >"$T/asks.md" <<'X2'
| id | what | status |
|---|---|---|
| A1 | ship PR 7 | open |
X2
rm -f "$PR_WATCH_STATE" "$T/flags"; echo '[{"repository":{"nameWithOwner":"o/r"},"number":7,"title":"Add x"}]' >"$T/search.json"; python3 "$S" >/dev/null
echo '[]' >"$T/search.json"; : >"$T/digest"; n=$(dcalls)
PR_WATCH_DIGEST_CMD="$T/bin/notify-bad" python3 "$S" >/dev/null 2>&1; chk "carry: digest fail exit" $? 1
chk "carry: flag sent once" "$(nflag)" 1; grep -q '_pending' "$PR_WATCH_STATE" || { echo "FAIL carry: no _pending in state"; fail=1; }
python3 "$S" >/dev/null; chk "carry: rerun exit" $? 0; chk "carry: flag count unchanged" "$(nflag)" 1
grep -q 'o/r#7 merged' "$T/digest" || { echo "FAIL carry: lines not resent"; fail=1; }
chk "carry: one digest call" "$(dcalls)" $((n+1)); grep -q '_pending' "$PR_WATCH_STATE" && { echo "FAIL carry: _pending kept"; fail=1; }
python3 "$S" >/dev/null; chk "carry: then silent" "$(dcalls)" $((n+1))
# default digest command: HOME/.local/bin/bus post claude-launcher, BUS_SENDER=pr-watch, truncated on a line boundary
unset PR_WATCH_DIGEST_CMD; unset BUS_SENDER; export PR_WATCH_FLAG_CMD="$T/bin/flag"
mkdir -p "$T/home/.local/bin"
printf '#!/bin/sh\nprintf "%%s\\n" "$1|$2|${BUS_SENDER-unset}" >"$FAKE/busargs"\nprintf "%%s" "$3" >"$FAKE/bustext"\n' >"$T/home/.local/bin/bus"; chmod +x "$T/home/.local/bin/bus"
python3 -c 'import json; print(json.dumps([{"repository":{"nameWithOwner":"o/r"},"number":i,"title":"PR title number %d" % i} for i in range(100,180)]))' >"$T/search.json"
for i in $(seq 100 179); do echo '{"statusCheckRollup":[],"reviewDecision":""}' >"$T/view-$i.json"; done
rm -f "$PR_WATCH_STATE"; HOME="$T/home" python3 "$S" >/dev/null; chk "default: first run silent" "$([ -f "$T/busargs" ] && echo called || echo none)" none
python3 -c 'import json; print(json.dumps([{"repository":{"nameWithOwner":"o/r"},"number":i,"title":"PR title number %d" % i} for i in range(100,180)]+[{"repository":{"nameWithOwner":"o/r"},"number":i,"title":"PR title number %d %s" % (i, "x"*60)} for i in range(300,380)]))' >"$T/search.json"
for i in $(seq 300 379); do echo '{"statusCheckRollup":[],"reviewDecision":""}' >"$T/view-$i.json"; done
HOME="$T/home" python3 "$S" >/dev/null; chk "default: exit" $? 0
chk "default: argv and sender" "$(cat "$T/busargs")" "post|claude-launcher|pr-watch"
len=$(wc -c <"$T/bustext"); [ "$len" -le 3900 ] || { echo "FAIL digest $len chars"; fail=1; }
grep -qE '^\+[0-9]+ more$' <<<"$(tail -n1 "$T/bustext")" || { echo "FAIL no +N more tail"; fail=1; }
if grep -vE '^(\+[0-9]+ more|New PR o/r#[0-9]+: .*)$' "$T/bustext" >/dev/null; then echo "FAIL cut mid-line"; fail=1; fi
# flag fallback (no FLAG_CMD) is `notify --urgent TEXT`; the digest never uses it
printf '#!/bin/sh\necho "$*" >>"$FAKE/argv"\n' >"$T/bin/notify-argv"; chmod +x "$T/bin/notify-argv"
cat >"$T/asks.md" <<'X2'
| id | what | status |
|---|---|---|
| A9 | ship PR 7 in r | open |
X2
unset PR_WATCH_FLAG_CMD; rm -f "$T/argv" "$PR_WATCH_STATE"; export PR_WATCH_DIGEST_CMD="$T/bin/digest"
echo '[{"repository":{"nameWithOwner":"o/r"},"number":7,"title":"Add x"}]' >"$T/search.json"; PR_WATCH_NOTIFY="$T/bin/notify-argv" python3 "$S" >/dev/null
echo '[]' >"$T/search.json"; PR_WATCH_NOTIFY="$T/bin/notify-argv" python3 "$S" >/dev/null
chk "fallback argv" "$(cat "$T/argv" 2>/dev/null)" "--urgent ASKS A9 still open after o/r#7 merged"
# every digest line arrives exactly once even when one digest cannot hold them (cut lines stay in _pending)
export PR_WATCH_DIGEST_CMD="$T/bin/digest"; rm -f "$PR_WATCH_STATE" "$T/digest" "$T/dcalls"; echo '[]' >"$T/search.json"; python3 "$S" >/dev/null
python3 -c 'import json; print(json.dumps([{"repository":{"nameWithOwner":"o/r"},"number":i,"title":"PR title number %d" % i} for i in list(range(100,180))+list(range(300,340))]))' >"$T/search.json"
python3 "$S" >/dev/null; chk "cut: first run exit" $? 0
for _ in 1 2 3 4 5 6; do python3 "$S" >/dev/null; done
chk "cut: 120 lines in digests" "$(grep -c '^New PR o/r#' "$T/digest")" 120
chk "cut: each exactly once" "$(grep '^New PR o/r#' "$T/digest" | sort | uniq -d | wc -l)" 0
grep -q '_pending' "$PR_WATCH_STATE" && { echo "FAIL cut: _pending not drained"; fail=1; }
chk "cut: needed several digests" "$([ "$(dcalls)" -ge 2 ] && echo yes)" yes
# a flag that fails both routes: exit 1, state untouched, flag retried (not dropped) once a route works
printf '#!/bin/sh\nexit 1\n' >"$T/bin/flag-bad"; chmod +x "$T/bin/flag-bad"
cat >"$T/asks.md" <<'X2'
| id | what | status |
|---|---|---|
| A7 | ship PR 7 in r | open |
X2
export PR_WATCH_ASKS="$T/asks.md"; rm -f "$PR_WATCH_STATE" "$T/flags" "$T/sent"
echo '[{"repository":{"nameWithOwner":"o/r"},"number":7,"title":"Add x"}]' >"$T/search.json"; python3 "$S" >/dev/null
echo '[]' >"$T/search.json"; cp "$PR_WATCH_STATE" "$T/state.before"
PR_WATCH_FLAG_CMD="$T/bin/flag-bad" PR_WATCH_NOTIFY="$T/bin/flag-bad" python3 "$S" >/dev/null 2>&1; chk "bad flag: exit" $? 1
cmp -s "$PR_WATCH_STATE" "$T/state.before" || { echo "FAIL bad flag: state written"; fail=1; }
PR_WATCH_FLAG_CMD="$T/bin/flag" python3 "$S" >/dev/null; chk "bad flag: retry exit" $? 0; chk "bad flag: flag arrives on retry" "$(nflag)" 1
# FLAG_CMD fails, NOTIFY --urgent takes the flag, once
printf '#!/bin/sh\necho "$*" >>"$FAKE/argv2"\n' >"$T/bin/notify-argv2"; chmod +x "$T/bin/notify-argv2"
rm -f "$PR_WATCH_STATE" "$T/argv2"; echo '[{"repository":{"nameWithOwner":"o/r"},"number":7,"title":"Add x"}]' >"$T/search.json"; python3 "$S" >/dev/null
echo '[]' >"$T/search.json"; PR_WATCH_FLAG_CMD="$T/bin/flag-bad" PR_WATCH_NOTIFY="$T/bin/notify-argv2" python3 "$S" >/dev/null; chk "fallback: exit" $? 0
chk "fallback: FLAG down goes to notify --urgent" "$(cat "$T/argv2" 2>/dev/null)" "--urgent ASKS A7 still open after o/r#7 merged"
# pending beyond PENDING_MAX keeps a visible dropped marker
rm -f "$PR_WATCH_STATE"; echo '[]' >"$T/search.json"; python3 "$S" >/dev/null
python3 -c 'import json; print(json.dumps([{"repository":{"nameWithOwner":"o/r"},"number":i,"title":"t"} for i in range(1,181)]))' >"$T/search.json"
for i in $(seq 1 180); do echo '{"statusCheckRollup":[],"reviewDecision":""}' >"$T/view-$i.json"; done
python3 "$S" >/dev/null; python3 "$S" >/dev/null  # no-op filler
python3 -c 'import json; print(json.dumps([{"repository":{"nameWithOwner":"o/r"},"number":i,"title":"t"} for i in range(1,181)]+[{"repository":{"nameWithOwner":"o/r"},"number":i,"title":"t"} for i in range(1000,1019)]))' >"$T/search.json"
for i in $(seq 1000 1018); do echo '{"statusCheckRollup":[],"reviewDecision":""}' >"$T/view-$i.json"; done
PR_WATCH_DIGEST_CMD="$T/bin/notify-bad" python3 "$S" >/dev/null 2>&1
python3 -c 'import json,sys; sys.exit(0 if len(json.load(open(sys.argv[1]))["_pending"])==19 else 1)' "$PR_WATCH_STATE" || { echo "FAIL pending small case"; fail=1; }
python3 - "$PR_WATCH_STATE" <<'PY'
import json,sys; d=json.load(open(sys.argv[1])); d["_pending"]=["old %d"%i for i in range(250)]; json.dump(d,open(sys.argv[1],"w"))
PY
PR_WATCH_DIGEST_CMD="$T/bin/notify-bad" python3 "$S" >/dev/null 2>&1
python3 -c 'import json,sys; p=json.load(open(sys.argv[1]))["_pending"]; sys.exit(0 if len(p)==200 and p[0]=="+51 older dropped" else 1)' "$PR_WATCH_STATE" || { echo "FAIL dropped marker"; fail=1; }
# deploy workflow lookup failure is a gh failure: exit 1, no send, state untouched; retried next run
unset PR_WATCH_ASKS
export PR_WATCH_DIGEST_CMD="$T/bin/digest" PR_WATCH_FLAG_CMD="$T/bin/flag"
rm -f "$PR_WATCH_STATE" "$T/wfdown" "$T/flags" "$T/digest" "$T/dcalls"
echo '{"status":"behind"}' >"$T/cmp"
echo '[{"repository":{"nameWithOwner":"o/r"},"number":7,"title":"Add x"}]' >"$T/search.json"
echo '{"statusCheckRollup":[],"reviewDecision":""}' >"$T/view-7.json"
python3 "$S" >/dev/null; chk "wf-fail: seed exit" $? 0
echo '[]' >"$T/search.json"; touch "$T/wf" "$T/wfdown"; cp "$PR_WATCH_STATE" "$T/state.before"
: >"$T/dcalls"; : >"$T/digest"
python3 "$S" >/dev/null 2>"$T/err"; chk "wf-fail: exit" $? 1
grep -q 'UNAVAILABLE.*api boom' "$T/err" || { echo "FAIL wf-fail err"; fail=1; }
cmp -s "$PR_WATCH_STATE" "$T/state.before" || { echo "FAIL wf-fail state changed"; fail=1; }
[ -s "$T/dcalls" ] && { echo "FAIL wf-fail sent digest"; fail=1; }
rm "$T/wfdown"
python3 "$S" >/dev/null; chk "wf-fail: retry exit" $? 0
grep -q 'o/r#7 merged' "$T/digest" || { echo "FAIL wf-fail merge not resent"; fail=1; }
python3 "$S" >/dev/null; chk "wf-fail: retry deploy flag" "$(nflag)" 1
# malformed workflows responses are errors, not an empty workflow list: state untouched, retried next run
for bad in '[]' '{}' '{"workflows":null}' '{"workflows":{}}' '{"workflows":["x"]}' '{"workflows":[{"name":"Deploy site"}]}'; do
  echo '[{"repository":{"nameWithOwner":"o/r"},"number":7,"title":"Add x"}]' >"$T/search.json"
  rm -f "$PR_WATCH_STATE"; python3 "$S" >/dev/null; chk "wf-bad ($bad): seed exit" $? 0
  echo '[]' >"$T/search.json"; printf '%s\n' "$bad" >"$T/wfbad"; cp "$PR_WATCH_STATE" "$T/state.before"
  python3 "$S" >/dev/null 2>"$T/err"; chk "wf-bad ($bad): exit" $? 1
  grep -q 'UNAVAILABLE.*workflow' "$T/err" || { echo "FAIL wf-bad ($bad) err"; fail=1; }
  grep -q Traceback "$T/err" && { echo "FAIL wf-bad ($bad) traceback"; fail=1; }
  cmp -s "$PR_WATCH_STATE" "$T/state.before" || { echo "FAIL wf-bad ($bad) state changed"; fail=1; }
  rm -f "$T/wfbad"; python3 "$S" >/dev/null; chk "wf-bad ($bad): retry exit" $? 0
done
# malformed workflows response is UNAVAILABLE too, state untouched
echo '[{"repository":{"nameWithOwner":"o/r"},"number":7,"title":"Add x"}]' >"$T/search.json"
rm -f "$PR_WATCH_STATE"; python3 "$S" >/dev/null; chk "wf-bad: seed exit" $? 0
echo '[]' >"$T/search.json"; touch "$T/wfbad"; cp "$PR_WATCH_STATE" "$T/state.before"
python3 "$S" >/dev/null 2>"$T/err"; chk "wf-bad: exit" $? 1
grep -q 'UNAVAILABLE.*not an object' "$T/err" || { echo "FAIL wf-bad err"; fail=1; }
grep -q Traceback "$T/err" && { echo "FAIL wf-bad traceback"; fail=1; }
cmp -s "$PR_WATCH_STATE" "$T/state.before" || { echo "FAIL wf-bad state changed"; fail=1; }
rm -f "$T/wfbad"
# A failed or unrecognized ancestry check must not turn into a deployment verdict.
rm -f "$PR_WATCH_STATE" "$T/flags" "$T/digest" "$T/dcalls"
touch "$T/wf"; echo '{"status":"behind"}' >"$T/cmp"; merge7
python3 - "$PR_WATCH_STATE" <<'PY_STATE'
import json, sys
p = sys.argv[1]
with open(p) as f: state = json.load(f)
state["_deploy"]["o/r#8"] = dict(state["_deploy"]["o/r#7"], sha="other123")
with open(p, "w") as f: json.dump(state, f)
PY_STATE
cp "$PR_WATCH_STATE" "$T/state.before"
n=$(dcalls); f=$(nflag)
touch "$T/cmpdown"
python3 "$S" >/dev/null 2>"$T/err"; chk "compare outage: exit" $? 1
grep -q 'UNAVAILABLE.*compare boom' "$T/err" || { echo "FAIL compare outage diagnostic"; fail=1; }
python3 - "$T/state.before" "$PR_WATCH_STATE" <<'PY_STATE' || fail=1
import json, sys
before, after = [json.load(open(p))["_deploy"] for p in sys.argv[1:]]
assert after == {"o/r#7": before["o/r#7"]}, "healthy PR did not advance or failed PR changed"
PY_STATE
cp "$PR_WATCH_STATE" "$T/state.before"
rm "$T/cmpdown"
for invalid in '{}' '{"status":"unknown"}'; do
  printf '%s\n' "$invalid" >"$T/cmp"
  python3 "$S" >/dev/null 2>"$T/err"; chk "compare invalid $invalid: exit" $? 1
  cmp -s "$PR_WATCH_STATE" "$T/state.before" || { echo "FAIL compare advanced state"; fail=1; }
  chk "compare invalid: no flag" "$(nflag)" "$f"
  chk "compare invalid: no digest" "$(dcalls)" "$n"
done
echo '{"status":"ahead"}' >"$T/cmp"
python3 "$S" >/dev/null; chk "compare recovery: exit" $? 0
chk "compare recovery: no spurious flag" "$(nflag)" "$f"
grep -q abc1234def "$PR_WATCH_STATE" && { echo "FAIL compare recovery kept deployed entry"; fail=1; }
# corrupt state (valid JSON, not an object) is UNAVAILABLE without a traceback and stays untouched
rm -f "$T/wf"; printf '[]' >"$PR_WATCH_STATE"; cp "$PR_WATCH_STATE" "$T/state.before"
echo '[{"repository":{"nameWithOwner":"o/r"},"number":7,"title":"Add x"}]' >"$T/search.json"
python3 "$S" >/dev/null 2>"$T/err"; chk "bad-state: exit" $? 1
grep -q 'UNAVAILABLE' "$T/err" || { echo "FAIL bad-state no UNAVAILABLE"; fail=1; }
grep -q Traceback "$T/err" && { echo "FAIL bad-state traceback"; fail=1; }
cmp -s "$PR_WATCH_STATE" "$T/state.before" || { echo "FAIL bad-state changed"; fail=1; }
printf '{"_pending":{}}' >"$PR_WATCH_STATE"; cp "$PR_WATCH_STATE" "$T/state.before"
python3 "$S" >/dev/null 2>"$T/err"; chk "bad-state shape: exit" $? 1
grep -q 'UNAVAILABLE' "$T/err" || { echo "FAIL bad-state shape no UNAVAILABLE"; fail=1; }
grep -q Traceback "$T/err" && { echo "FAIL bad-state shape traceback"; fail=1; }
cmp -s "$PR_WATCH_STATE" "$T/state.before" || { echo "FAIL bad-state shape changed"; fail=1; }
printf '{"_deploy":{"o/r#7":{"sha":"a","title":"t","seen":"x","wf":5,"t":0}}}' >"$PR_WATCH_STATE"; cp "$PR_WATCH_STATE" "$T/state.before"
python3 "$S" >/dev/null 2>"$T/err"; chk "bad-state deploy shape: exit" $? 1
grep -q 'UNAVAILABLE' "$T/err" || { echo "FAIL bad-state deploy shape no UNAVAILABLE"; fail=1; }
grep -q Traceback "$T/err" && { echo "FAIL bad-state deploy shape traceback"; fail=1; }
cmp -s "$PR_WATCH_STATE" "$T/state.before" || { echo "FAIL bad-state deploy shape changed"; fail=1; }
# malformed gh replies are UNAVAILABLE without a traceback and leave state untouched
printf '[]' >"$PR_WATCH_STATE"; cp "$PR_WATCH_STATE" "$T/state.before"
for bad in '{"x":1}' '[1]' '[{"repository":"o/r","number":7,"title":"t"}]' '[{"repository":{"nameWithOwner":"o/r"},"number":true,"title":"t"}]'; do
  printf '%s\n' "$bad" >"$T/search.json"
  python3 "$S" >/dev/null 2>"$T/err"; chk "bad search shape ($bad): exit" $? 1
  grep -q 'UNAVAILABLE' "$T/err" || { echo "FAIL bad search shape ($bad): no UNAVAILABLE"; fail=1; }
  grep -q Traceback "$T/err" && { echo "FAIL bad search shape ($bad): traceback"; fail=1; }
  cmp -s "$PR_WATCH_STATE" "$T/state.before" || { echo "FAIL bad search shape ($bad): state changed"; fail=1; }
done
echo '[{"repository":{"nameWithOwner":"o/r"},"number":7,"title":"Add x"}]' >"$T/search.json"
for bad in '{"statusCheckRollup":[{"conclusion":5}],"reviewDecision":""}' '{"statusCheckRollup":[5],"reviewDecision":""}' '{"statusCheckRollup":{},"reviewDecision":""}' '[]' '{"statusCheckRollup":[],"reviewDecision":5}'; do
  printf '%s\n' "$bad" >"$T/view-7.json"
  python3 "$S" >/dev/null 2>"$T/err"; chk "bad view shape ($bad): exit" $? 1
  grep -q 'UNAVAILABLE' "$T/err" || { echo "FAIL bad view shape ($bad): no UNAVAILABLE"; fail=1; }
  grep -q Traceback "$T/err" && { echo "FAIL bad view shape ($bad): traceback"; fail=1; }
  cmp -s "$PR_WATCH_STATE" "$T/state.before" || { echo "FAIL bad view shape ($bad): state changed"; fail=1; }
done
# deploy workflow preference: a standby workflow that never succeeds must not shadow the real deploy workflow,
# and an entry already recorded with the wrong workflow id recovers instead of flagging "not deployed" falsely
F2="$T/pw"; mkdir -p "$F2/bin"
cat >"$F2/bin/gh" <<'X'
#!/bin/sh
case "$1 $2" in
  "search prs") cat "$F2/search.json" ;;
  "pr view") case "$*" in *"--json state"*) printf '{"state":"MERGED","mergeCommit":{"oid":"222f423"},"baseRefName":"%s"}\n' "$(cat "$F2/base" 2>/dev/null || echo main)" ;; *) cat "$F2/view.json" ;; esac ;;
  "api repos/o/r") echo '{"default_branch":"main"}' ;;
  "api repos/o/r/actions/workflows") cat "$F2/wf.json" ;;
  "run list") case "$*" in *"--workflow 11"*) echo '[]' ;; *"--workflow 12"*) echo '[{"headSha":"222f423"}]' ;; *) echo '[{"headSha":"fff0000"}]' ;; esac ;;
  api*) case "$2" in */compare/*) cat "$F2/cmp.json" ;; esac ;;
esac
X
printf '#!/bin/sh\necho "$1" >>"$F2/sent"\n' >"$F2/bin/notify"
printf '#!/bin/sh\necho "$1" >>"$F2/flags"\n' >"$F2/bin/flag"
printf '#!/bin/sh\necho "$1" >>"$F2/digest"\n' >"$F2/bin/digest"
chmod +x "$F2/bin/"*
export F2 FAKE="$F2" PR_WATCH_NOTIFY="$F2/bin/notify" PR_WATCH_FLAG_CMD="$F2/bin/flag" PR_WATCH_DIGEST_CMD="$F2/bin/digest"
unset PR_WATCH_ASKS
pwstate() { PR_WATCH_STATE="$F2/st/pr-watch.json" PATH="$F2/bin:$PATH" python3 "$S"; }
echo '[{"repository":{"nameWithOwner":"o/r"},"number":7,"title":"Add x"}]' >"$F2/search.json"
echo '{"statusCheckRollup":[],"reviewDecision":""}' >"$F2/view.json"
echo '{"workflows":[{"id":11,"name":"Pages standby","path":".github/workflows/standby.yml","state":"active"},{"id":12,"name":"Deploy to GitHub Pages","path":".github/workflows/pages.yml","state":"active"}]}' >"$F2/wf.json"
echo '{"status":"identical"}' >"$F2/cmp.json"
rm -f "$F2/flags"; PR_WATCH_STATE="$F2/st/pr-watch.json" PATH="$F2/bin:$PATH" python3 "$S" >/dev/null
echo '[]' >"$F2/search.json"
pwstate >/dev/null; pwstate >/dev/null
[ -s "$F2/flags" ] && grep -q "not deployed" "$F2/flags" && { echo "FAIL standby workflow shadowed the deploy workflow"; fail=1; }
python3 - "$F2/st/pr-watch.json" >/dev/null <<'PY' || fail=1
import json,sys
d=json.load(open(sys.argv[1])).get("_deploy",{})
assert not any("o/r#7" in k for k in d), "deployed PR kept or flagged"
PY
# an entry already recorded with the standby workflow id recovers to the deploy workflow
printf '{"status":"behind"}' >"$F2/cmp.json"
rm -f "$F2/flags" "$F2/st/pr-watch.json"
echo '[]' >"$F2/search.json"
python3 - "$F2/st/pr-watch.json" <<'PY'
import json,time,sys
json.dump({"_deploy":{"o/r#8":{"sha":"9999999","title":"t","wf":11,"seen":0,"t":time.time()}}},open(sys.argv[1],"w"))
PY
pwstate >/dev/null
python3 - "$F2/st/pr-watch.json" >/dev/null <<'PY' || fail=1
import json,sys
e=json.load(open(sys.argv[1]))["_deploy"]["o/r#8"]
assert e["wf"] == 12, "recorded workflow id did not recover"
PY
[ -s "$F2/flags" ] && grep -q "not deployed" "$F2/flags" && { echo "FAIL wrong workflow id flagged not deployed"; fail=1; }
# all deploy-named workflows standby: no deploy workflow, so a merged PR is not tracked and never flagged;
# a recorded entry is kept unflagged until a live deploy workflow appears, then it recovers to that id
echo '{"workflows":[{"id":11,"name":"Pages standby","path":".github/workflows/standby.yml","state":"active"},{"id":13,"name":"Deploy site","path":".github/workflows/d.yml","state":"disabled_manually"}]}' >"$F2/wf.json"
echo '{"status":"behind"}' >"$F2/cmp.json"
rm -f "$F2/flags" "$F2/st/pr-watch.json"
echo '[{"repository":{"nameWithOwner":"o/r"},"number":7,"title":"Add x"}]' >"$F2/search.json"
pwstate >/dev/null
echo '[]' >"$F2/search.json"
pwstate >/dev/null; pwstate >/dev/null
[ -s "$F2/flags" ] && grep -q "not deployed" "$F2/flags" && { echo "FAIL all-standby repo tracked a standby workflow"; fail=1; }
python3 - "$F2/st/pr-watch.json" >/dev/null <<'PY' || fail=1
import json,sys
d=json.load(open(sys.argv[1])).get("_deploy",{})
assert "o/r#7" not in d, "merged PR tracked against a standby-only repo"
PY
python3 - "$F2/st/pr-watch.json" <<'PY'
import json,time,sys
json.dump({"_deploy":{"o/r#8":{"sha":"9999999","title":"t","wf":11,"seen":0,"t":time.time()}}},open(sys.argv[1],"w"))
PY
rm -f "$F2/flags"; pwstate >/dev/null; pwstate >/dev/null
[ -s "$F2/flags" ] && grep -q "not deployed" "$F2/flags" && { echo "FAIL recorded standby id flagged in an all-standby repo"; fail=1; }
python3 - "$F2/st/pr-watch.json" >/dev/null <<'PY' || fail=1
import json,sys
e=json.load(open(sys.argv[1])).get("_deploy",{}).get("o/r#8")
assert e and e["wf"] == 11, "recorded entry dropped or changed while no deploy workflow is live"
PY
echo '{"workflows":[{"id":11,"name":"Pages standby","path":".github/workflows/standby.yml","state":"active"},{"id":12,"name":"Deploy to GitHub Pages","path":".github/workflows/pages.yml","state":"active"}]}' >"$F2/wf.json"
pwstate >/dev/null
python3 - "$F2/st/pr-watch.json" >/dev/null <<'PY' || fail=1
import json,sys
e=json.load(open(sys.argv[1]))["_deploy"]["o/r#8"]
assert e["wf"] == 12, "recorded entry did not recover to the live deploy workflow"
PY
# a PR already red or already reviewed at first sight says so on its New line
rm -f "$F2/st/pr-watch.json" "$F2/digest"; echo '[]' >"$F2/search.json"; pwstate >/dev/null
echo '{"statusCheckRollup":[{"conclusion":"FAILURE"}],"reviewDecision":"CHANGES_REQUESTED"}' >"$F2/view.json"
echo '[{"repository":{"nameWithOwner":"o/r"},"number":7,"title":"Add x"}]' >"$F2/search.json"
pwstate >/dev/null
grep -q '^New PR o/r#7: Add x (checks red, review changes_requested)$' "$F2/digest" || { echo "FAIL new red PR: $(cat "$F2/digest")"; fail=1; }
# only a merge into the default branch is expected to deploy
echo '{"status":"diverged"}' >"$F2/cmp.json"; echo '{"statusCheckRollup":[],"reviewDecision":""}' >"$F2/view.json"
for case in feature-a:0 main:1; do
  echo "${case%:*}" >"$F2/base"; rm -f "$F2/st/pr-watch.json" "$F2/flags"
  echo '[{"repository":{"nameWithOwner":"o/r"},"number":7,"title":"Add x"}]' >"$F2/search.json"; pwstate >/dev/null
  echo '[]' >"$F2/search.json"; pwstate >/dev/null; pwstate >/dev/null
  got=0; [ -f "$F2/flags" ] && got=$(grep -c 'not deployed' "$F2/flags")
  [ "$got" = "${case#*:}" ] || { echo "FAIL merged into ${case%:*}: deploy flags: got '$got', want '${case#*:}'"; fail=1; }
done
rm -f "$F2/base"
# ASKS rows that do not name the merged repo: a bare #n or another repo's "name PR n" is not a match
python3 - "$S" <<'PY' || fail=1
import importlib.util, os, sys, tempfile
spec = importlib.util.spec_from_file_location("prwatch", sys.argv[1])
m = importlib.util.module_from_spec(spec)
spec.loader.exec_module(m)
def run(ref, body):
    f = tempfile.NamedTemporaryFile("w", delete=False, suffix=".md")
    f.write("| id | what | status |\n|---|---|---|\n| 5 | %s | open |\n" % body); f.close()
    m.ASKS = f.name
    try: return m.open_asks(ref)
    finally: os.unlink(f.name)
assert not run("fakeorg/r#7", "agent-skills PR 7")
assert not run("fakeorg/r#7", "push #7")
assert not run("fakeorg/r#7", "https://github.com/fakeorg/repo/pull/7")
assert not run("fakeorg/r#7", "[PR 7](https://github.com/fakeorg/repo/pull/7)")
assert run("fakeorg/r#7", "ship PR 7")[0].startswith("possible: ASKS")
assert run("fakeorg/r#7", "other PR 7")[0].startswith("possible: ASKS")
assert run("fakeorg/r#7", "follow up #7 in r")[0].startswith("ASKS")
for body in ("https://github.com/fakeorg/r/pull/7", "fakeorg/r's PR 7", "FAKEORG/R PR 7", "[PR 7](https://github.com/fakeorg/r/pull/7)"):
    assert run("fakeorg/r#7", body) and run("fakeorg/r#7", body)[0].startswith("ASKS"), (body, run("fakeorg/r#7", body))
assert run("fakeorg/claude-remote-session-skill#7", "https://github.com/fakeorg/claude-remote-session-skill/pull/7")[0].startswith("ASKS")
assert run("fakeorg/claude-remote-session-skill#7", "claude-remote-session-skill's PR 7")[0].startswith("ASKS")
PY
# remote PR titles cannot carry Unicode line separators or bidi controls into state or digest
rm -f "$F2/st/pr-watch.json" "$F2/digest"
python3 - "$F2/search.json" <<'PY'
import json,sys
json.dump([{"repository":{"nameWithOwner":"o/r"},"number":7,"title":"Fix\u2028forged\u202eEVIL"}], open(sys.argv[1],"w"))
PY
echo '{"statusCheckRollup":[],"reviewDecision":""}' >"$F2/view.json"
pwstate >/dev/null
python3 - "$F2/st/pr-watch.json" <<'PY' || fail=1
import json,sys
t=json.load(open(sys.argv[1]))["o/r#7"]["title"]
assert "\u2028" not in t and "\u202e" not in t, repr(t)
PY
echo '{"statusCheckRollup":[{"conclusion":"FAILURE"}],"reviewDecision":""}' >"$F2/view.json"
rm -f "$F2/digest"; pwstate >/dev/null
python3 - "$F2/digest" <<'PY' || fail=1
import sys
s=open(sys.argv[1], encoding="utf-8").read()
assert "\u2028" not in s and "\u202e" not in s, repr(s)
assert len(s.splitlines()) == 1, repr(s)
PY
[ $fail = 0 ] && echo "ok pr-watch"; exit $fail
