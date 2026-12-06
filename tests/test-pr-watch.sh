#!/usr/bin/env bash
# pr-watch against a fake gh and a fake notify: first run silent, red-turn notifies once, no change silent, gh failure.
set -u
S="$(cd "$(dirname "$0")/.." && pwd)/scripts/pr-watch.py"
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
mkdir -p "$T/bin"; fail=0
cat >"$T/bin/gh" <<'X'
#!/bin/sh
[ -f "$FAKE/down" ] && { echo "gh: boom" >&2; exit 4; }
case "$1 $2" in
  "search prs") cat "$FAKE/search.json" ;;
  "pr view") case "$*" in *state*) echo '{"state":"MERGED"}' ;; *) cat "$FAKE/view-$3.json" ;; esac ;;
esac
X
printf '#!/bin/sh\necho "$1" >>"$FAKE/sent"\n' >"$T/bin/notify"; chmod +x "$T/bin/"*
export FAKE="$T" PR_WATCH_STATE="$T/st/pr-watch.json" PR_WATCH_NOTIFY="$T/bin/notify" PATH="$T/bin:$PATH"
echo '[{"repository":{"nameWithOwner":"o/r"},"number":7,"title":"Add x"}]' >"$T/search.json"
echo '{"statusCheckRollup":[{"conclusion":"SUCCESS"}],"reviewDecision":""}' >"$T/view-7.json"
sent() { if [ -f "$T/sent" ]; then wc -l <"$T/sent"; else echo 0; fi; }
chk() { [ "$2" = "$3" ] || { echo "FAIL $1: got '$2', want '$3'"; fail=1; }; }
python3 "$S" >/dev/null; chk "first run exit" $? 0; chk "first run silent" "$(sent)" 0
[ -f "$PR_WATCH_STATE" ] || { echo "FAIL no state file"; fail=1; }
echo '{"statusCheckRollup":[{"conclusion":"FAILURE"}],"reviewDecision":""}' >"$T/view-7.json"
python3 "$S" >/dev/null; chk "red run exit" $? 0; chk "red notifies once" "$(sent)" 1
grep -q 'o/r#7 checks went red' "$T/sent" || { echo "FAIL red text"; fail=1; }
python3 "$S" >/dev/null; chk "no change silent" "$(sent)" 1
touch "$T/down"; cp "$PR_WATCH_STATE" "$T/state.before"
python3 "$S" 2>"$T/err" >/dev/null; chk "gh down exit" $? 1; chk "gh down silent" "$(sent)" 1
grep -q 'UNAVAILABLE.*boom' "$T/err" || { echo "FAIL no error text"; fail=1; }
cmp -s "$PR_WATCH_STATE" "$T/state.before" || { echo "FAIL state changed on failure"; fail=1; }
rm "$T/down"; echo '[]' >"$T/search.json"
python3 "$S" >/dev/null; chk "merged notifies" "$(sent)" 2
grep -q 'o/r#7 merged' "$T/sent" || { echo "FAIL merged text"; fail=1; }
[ $fail = 0 ] && echo "ok pr-watch"; exit $fail
