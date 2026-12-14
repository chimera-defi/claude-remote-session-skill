#!/usr/bin/env bash
# pr-watch against a fake gh and a fake notify: first run silent, red-turn notifies once, no change silent, gh failure.
set -u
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
  "pr view") case "$*" in *"--json state"*) echo '{"state":"MERGED","mergeCommit":{"oid":"abc1234def"}}' ;; *) cat "$FAKE/view-$3.json" ;; esac ;;
  "api repos/o/r/actions/workflows") [ -f "$FAKE/wf" ] && echo '{"workflows":[{"id":5,"name":"Deploy site","path":".github/workflows/d.yml"}]}' || echo '{"workflows":[{"id":6,"name":"CI","path":"ci.yml"}]}' ;;
  "run list") echo '[{"headSha":"fff0000"}]' ;;
  api*) case "$2" in */compare/*) cat "$FAKE/cmp" ;; esac ;;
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
# blocker: a PR missing from search whose lookup fails, or is still open, keeps its entry and sends nothing
echo '[{"repository":{"nameWithOwner":"o/r"},"number":7,"title":"Add x"}]' >"$T/search.json"
python3 "$S" >/dev/null; n=$(dcalls)
echo '[]' >"$T/search.json"; touch "$T/viewdown"
python3 "$S" >/dev/null; chk "lookup fail silent" "$(dcalls)" "$n"
grep -q 'o/r#7' "$PR_WATCH_STATE" || { echo "FAIL lookup fail dropped entry"; fail=1; }
rm "$T/viewdown"; touch "$T/viewopen"
python3 "$S" >/dev/null; chk "still open silent" "$(dcalls)" "$n"
grep -q 'o/r#7' "$PR_WATCH_STATE" || { echo "FAIL still-open dropped entry"; fail=1; }
rm "$T/viewopen"
# blocker: a search that hits the cap is an error
python3 -c 'import json; print(json.dumps([{"repository":{"nameWithOwner":"o/r"},"number":i,"title":"t"} for i in range(200)]))' >"$T/search.json"
python3 "$S" >/dev/null 2>"$T/err"; chk "cap exit" $? 1; grep -q truncated "$T/err" || { echo "FAIL cap msg"; fail=1; }
# blocker: notify failure leaves state unwritten so the change resends
echo '[{"repository":{"nameWithOwner":"o/r"},"number":8,"title":"New"}]' >"$T/search.json"; echo '{"statusCheckRollup":[],"reviewDecision":""}' >"$T/view-8.json"
cp "$PR_WATCH_STATE" "$T/state.before"; n=$(dcalls)
printf '#!/bin/sh\nexit 1\n' >"$T/bin/notify-bad"; chmod +x "$T/bin/notify-bad"
PR_WATCH_DIGEST_CMD="$T/bin/notify-bad" python3 "$S" >/dev/null 2>&1; chk "digest fail exit" $? 1
cmp -s "$PR_WATCH_STATE" "$T/state.before" || { echo "FAIL state written after digest failure"; fail=1; }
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
X
rm "$PR_WATCH_STATE"; echo "[]" >"$T/search.json"; python3 "$S" >/dev/null
touch "$T/wf"; echo '{"status":"behind"}' >"$T/cmp"; rm -f "$T/flags"; n=$(dcalls)
merge7; chk "behind: digest got new+merge" "$(dcalls)" $((n+2)); chk "behind: phone silent" "$(sent)" 0; grep -q "^o/r#7 merged" "$T/flags" && { echo "FAIL merge msg in flags"; fail=1; }
grep -qF 'possible: ASKS A1 still open after o/r#7 merged (row names no repo)' "$T/flags" || { echo "FAIL possible flag"; fail=1; }
grep -qF 'ASKS A2 still open after o/r#7 merged' "$T/flags" && ! grep -q 'possible: ASKS A2' "$T/flags" || { echo "FAIL plain flag"; fail=1; }
grep -q 'A3' "$T/flags" && { echo "FAIL DONE row flagged"; fail=1; }
chk "first run: asks only, no deploy flag" "$(nflag)" 2; grep -q '_deploy' "$PR_WATCH_STATE" && grep -q abc1234def "$PR_WATCH_STATE" || { echo "FAIL no pending entry"; fail=1; }
python3 "$S" >/dev/null; chk "second run flags undeployed" "$(nflag)" 3
grep -qF 'o/r#7 merged abc1234 but not deployed (last deploy fff0000): Add x' "$T/flags" || { echo "FAIL deploy flag text"; fail=1; }
python3 "$S" >/dev/null; chk "then silent" "$(nflag)" 3
echo '{"status":"ahead"}' >"$T/cmp"; rm -f "$T/asks.md"; merge7; python3 "$S" >/dev/null; chk "ahead: no flag" "$(nflag)" 3
grep -q abc1234def "$PR_WATCH_STATE" && { echo "FAIL deployed entry kept"; fail=1; }
rm "$T/wf"; echo '{"status":"behind"}' >"$T/cmp"; merge7; python3 "$S" >/dev/null
grep -q abc1234def "$PR_WATCH_STATE" && { echo "FAIL entry without deploy workflow"; fail=1; }
chk "no workflow: no flag" "$(nflag)" 3
[ $fail = 0 ] && echo "ok pr-watch"; exit $fail
