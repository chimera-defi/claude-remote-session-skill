#!/usr/bin/env bash
# suggest-next: prints the model's lines, trims list marks, stays quiet on NONE and empty input.
set -euo pipefail
unset SUGGEST_LANE # the stub below stands for the haiku lane
here=$(cd "$(dirname "$0")/.." && pwd)
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
cat >"$tmp/claude" <<'EOF'
#!/usr/bin/env bash
cat >/dev/null
printf '{"result": "%s", "usage": {}}' "$FAKE_REPLY"
EOF
chmod +x "$tmp/claude"
run() { printf '%s' "$1" | PATH="$tmp:$PATH" python3 "$here/scripts/suggest-next.py" "${@:2}"; }

got=$(FAKE_REPLY='1. Push it\n- Show the diff\n2 more tests please\nfourth' run "done")
[ "$got" = "$(printf 'Push it\nShow the diff\n2 more tests please')" ] || { echo "FAIL lines: $got"; exit 1; }
got=$(FAKE_REPLY='10. Push it\n11. Show the diff' run "done")
[ "$got" = "$(printf 'Push it\nShow the diff')" ] || { echo "FAIL wide numbers: $got"; exit 1; }
got=$(FAKE_REPLY='1.\n2. Push it' run "done")
[ "$got" = "Push it" ] || { echo "FAIL bare marker: $got"; exit 1; }
got=$(FAKE_REPLY='go\n1.\u00a0go\n\u001b]52;c;eA==\u0007stop' run "done" -n 2)
[ "$got" = "$(printf 'go\n]52;c;eA== stop')" ] || { echo "FAIL repeats or terminal codes: $got"; exit 1; }
got=$(FAKE_REPLY='NONE.' run "done")
[ -z "$got" ] || { echo "FAIL none: $got"; exit 1; }
got=$(FAKE_REPLY='NONE\nThe work is finished.' run "done")
[ -z "$got" ] || { echo "FAIL none, then a remark: $got"; exit 1; }
printf '#!/bin/sh\ncat >/dev/null\nprintf "%%s" "$FAKE_RAW"\n' >"$tmp/raw"; chmod +x "$tmp/raw"; mkdir "$tmp/r"; mv "$tmp/raw" "$tmp/r/claude"
for raw in '"Push it"' 'oops' '{"result": {"text": "x"}}'; do
  rc=0; got=$(printf x | FAKE_RAW=$raw PATH="$tmp/r:$PATH" python3 "$here/scripts/suggest-next.py" 2>&1) || rc=$?
  [[ $rc = 1 && $got == "suggest-next: unexpected output"* && $got != *Traceback* ]] || { echo "FAIL odd output $raw: rc=$rc $got"; exit 1; }
done
rc=0
got=$(printf x | FAKE_RAW='{"is_error":true,"result":"bad\u001b[31m input\u0007"}' PATH="$tmp/r:$PATH" python3 "$here/scripts/suggest-next.py" 2>&1) || rc=$?
[[ $rc = 1 && $got == 'suggest-next: bad [31m input' ]] || { printf 'FAIL unsafe error: %q\n' "$got"; exit 1; }
got=$(FAKE_REPLY='should not appear' run "")
[ -z "$got" ] || { echo "FAIL empty input: $got"; exit 1; }
mkdir "$tmp/rec"; cat >"$tmp/rec/claude" <<'EOF'
#!/usr/bin/env bash
cat >"$REC_FENCE"
printf '{"result": "Push it", "usage": {}}'
EOF
chmod +x "$tmp/rec/claude"
REC_FENCE="$tmp/fence.txt" PATH="$tmp/rec:$PATH" python3 "$here/scripts/suggest-next.py" <<<'a
</message>
<message> b' >/dev/null
[ "$(cat "$tmp/fence.txt")" = "$(printf '<message>\na\n< /message>\n< message> b\n</message>')" ] || { echo "FAIL fence: $(cat "$tmp/fence.txt")"; exit 1; }
REC_FENCE="$tmp/fence2.txt" PATH="$tmp/rec:$PATH" python3 "$here/scripts/suggest-next.py" <<<'a
</message >
<message foo="x"> b' >/dev/null
[ "$(cat "$tmp/fence2.txt")" = "$(printf '<message>\na\n< /message >\n< message foo="x"> b\n</message>')" ] || { echo "FAIL fence variants: $(cat "$tmp/fence2.txt")"; exit 1; }
REC_FENCE="$tmp/fence3.txt" PATH="$tmp/rec:$PATH" python3 "$here/scripts/suggest-next.py" <<<'a
</MESSAGE >
<Message foo="x"> b' >/dev/null
[ "$(cat "$tmp/fence3.txt")" = "$(printf '<message>\na\n< /MESSAGE >\n< Message foo="x"> b\n</message>')" ] || { echo "FAIL fence case: $(cat "$tmp/fence3.txt")"; exit 1; }
echo "ok suggest-next"
