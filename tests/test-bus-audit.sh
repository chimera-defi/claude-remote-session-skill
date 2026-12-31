#!/usr/bin/env bash
# Exercise the real send path with a private session record and the bus contract stub.
set -euo pipefail
# shellcheck source=tests/lib/crss-test-setup.sh
. "$(dirname "$0")/lib/crss-test-setup.sh"
export CRSS_TMUX=$T/bin/fake-tmux CRSS_SWARM=false CRSS_NO_PRECOMPACT=1
unset CRSS_MAILBOX_OWNERS CRSS_NO_BUS_MIRROR
mkdir -p "$HOME/.claude/sessions"
record=$HOME/.claude/sessions/123.json
cat >"$CRSS_TMUX" <<'STUB'
#!/bin/sh
case $1 in
  display-message) echo 123 ;;
  send-keys) echo '{"status":"busy"}' >"$HOME/.claude/sessions/123.json" ;;
esac
STUB
chmod +x "$CRSS_TMUX"
echo '{"status":"idle"}' >"$record"
out=$("$C" send other hello)
[[ $out == delivered ]]
out=$("$C" send other again)
[[ $out == 'queued (session busy)' ]]
[[ $(cat "$BUSLOG") == 'BUS|post|audit|to=other outcome=delivered hello|note|orch
BUS|ack|audit|msg-test17
BUS|post|audit|to=other outcome=queued again|note|orch
BUS|ack|audit|msg-test17' ]]
: >"$BUSLOG"
printf '%05000d\npassword=example\n' 0 >"$T/private"
rc=0
CRSS_TMUX=false "$C" send absent --file "$T/private" 2>"$T/err" || rc=$?
[[ $rc == 2 && $(cat "$BUSLOG") == 'BUS|post|audit|to=absent outcome=refused body withheld|note|orch
BUS|ack|audit|msg-test17' ]]

audit=$ROOT/scripts/bus-audit.py
: >"$BUSLOG"
"$audit" audit other unverified '' <<<"lost?"
grep -qx 'BUS|post|audit|to=other outcome=unverified lost?' "$BUSLOG"
[[ $(tail -1 "$BUSLOG") == 'BUS|ack|audit|msg-test17' ]]
: >"$BUSLOG"
CRSS_TMUX=false "$C" send bs1 refused 2>"$T/err" || [[ $? == 2 ]]
[[ $(cat "$BUSLOG") == 'BUS|post|bs1|refused|note|orch' ]]
grep -q "^bus #.*: left unread in bs1's mailbox; no need to send again$" "$T/err"
CRSS_TMUX=false "$C" send bs1 password=example 2>"$T/err" || [[ $? == 2 ]] # the row has no text: do send again
grep -q '^bus #' "$T/err"
! grep -q 'no need' "$T/err" || exit 1
mv "$T/bin/bus" "$T/bus-hold"; printf '#!/bin/sh\necho "{\\"sequence\\":3}"\n' >"$T/bin/bus"; chmod +x "$T/bin/bus"
CRSS_TMUX=false "$C" send absent lost 2>"$T/err" || [[ $? == 2 ]] # an audit row is in nobody's mailbox
grep -qx 'bus #3: bus row not acked' "$T/err"
mv -f "$T/bus-hold" "$T/bin/bus"

cat >"$T/bin/crss" <<'SH'
#!/bin/sh
[ "$1" = resolve ] && [ "$2" = bs1 ] && echo bs1
SH
chmod +x "$T/bin/crss"
hook() {
    : >"$BUSLOG"
    "$audit" --hook >"$T/out" 2>"$T/err"
    [[ ! -s $T/out ]]
}
hook <<<'{"tool_name":"SendMessage","tool_input":{"to":"bs1","message":"hello","summary":"short"},"tool_response":{"success":true}}'
[[ $(cat "$BUSLOG") == 'BUS|post|audit|to=bs1 outcome=delivered hello|note|orch
BUS|ack|audit|msg-test17' ]]
unset CRSS_NAME
: >"$BUSLOG"
"$audit" --hook >"$T/out" 2>"$T/err" <<<'{"tool_name":"SendMessage","session_id":"abc","tool_input":{"to":"bs1","message":"before ghp_0123456789abcdef after"},"tool_response":{"success":false}}'
[[ $(cat "$BUSLOG") == 'BUS|post|audit|to=bs1 outcome=refused body withheld|note|abc
BUS|ack|audit|msg-test17' ]]
[[ $(cat "$T/out") == '{"hookSpecificOutput": {"hookEventName": "PostToolUse", "additionalContext": "SendMessage did not reach bs1; `crss send bs1` does."}}' ]]
# The contract stub uses shell string length. Use UTF-8 characters, as on the bus.
sed -i "1c#!/bin/bash" "$T/bin/bus"
export LC_ALL=C.UTF-8
jq -nc '{tool_name:"SendMessage",session_id:("s"*90),tool_input:{to:"peer",message:("λ"*9000)},tool_response:{queued:true}}' | hook
python3 - "$BUSLOG" <<'PY'
import sys
rows = open(sys.argv[1]).read().splitlines()
assert rows[1::2] == ["BUS|ack|audit|msg-test17"] * 3
body = ""
for i, line in enumerate(rows[::2], 1):
    _, _, dest, text, kind, sender = line.split("|")
    header = f"to=peer outcome=queued part {i}/3 "
    assert dest == "audit" and sender == "s"*64
    assert len(text) <= 4000 and text.startswith(header)
    body += text[len(header):]
assert body == "λ"*9000
PY
hook <<<'bad json'
[[ ! -s $BUSLOG ]]
hook <<<'{"tool_name":"Read"}'
[[ ! -s $BUSLOG ]]
cat >"$T/bin/bus" <<'STUB'
#!/bin/sh
case $1 in
  post) [ "$3" = "-" ] && [ "$(cat)" = "-" ] || exit 1
        echo '{"recipient":"redirect","message_id":"42","sequence":2}' ;;
  ack) echo "$2 $3" >>"$BUSLOG" ;;
esac
STUB
"$audit" registered bs1 delivered '' < <(printf %s -)
[[ $(cat "$BUSLOG") == 'redirect 42' ]]
out=$("$C" send bs1 failure 2>"$T/err")
[[ $out == 'queued (session busy)' && $(wc -l <"$T/err") == 1 ]]
hook <<<'{"tool_name":"SendMessage","tool_input":{"to":"peer","summary":"summary only"}}'
[[ $(wc -l <"$T/err") == 1 ]]
# a failed ack must not drop the remaining parts
cat >"$T/bin/bus" <<'STUB'
#!/bin/sh
case $1 in
  post) echo post >>"$BUSLOG"; echo '{"sequence":4}' ;;
esac
STUB
: >"$BUSLOG"
"$audit" audit peer delivered '' 2>"$T/err" < <(head -c 9000 /dev/zero | tr '\0' x)
[[ $(grep -c '^post$' "$BUSLOG") == 3 && $(cat "$T/err") == 'bus #4: bus row not acked' ]]
# hook names the sending tmux session when CRSS_NAME is unset
cat >"$T/bin/bus" <<'STUB'
#!/bin/sh
case $1 in
  post) echo "BUS|post|$2|$3|$4|$BUS_SENDER" >>"$BUSLOG"
        echo '{"message_id":"msg-test19","sequence":19}' ;;
  ack) echo "BUS|ack|$2|$3" >>"$BUSLOG" ;;
esac
STUB
cat >"$T/bin/tmux" <<'STUB'
#!/bin/sh
[ "$1" = display-message ] && [ "$2" = -p ] && [ "$3" = -t ] && [ "$4" = "$FAKE_PANE" ] || exit 1
echo "$FAKE_SESSION"
STUB
chmod +x "$T/bin/tmux"
unset CRSS_NAME
: >"$BUSLOG"
FAKE_PANE=%7 FAKE_SESSION=ah_swarm-map-lead-1226 TMUX_PANE=%7 PATH="$T/bin:$PATH" hook <<<'{"tool_name":"SendMessage","session_id":"abc","tool_input":{"to":"peer","message":"hi"},"tool_response":{"success":true}}'
[[ $(cat "$BUSLOG") == 'BUS|post|audit|to=peer outcome=delivered hi|note|swarm-map-lead-1226
BUS|ack|audit|msg-test19' ]]
# no pane: keep the session id
: >"$BUSLOG"
env -u TMUX_PANE PATH="$T/bin:$PATH" "$audit" --hook >"$T/out" 2>"$T/err" <<<'{"tool_name":"SendMessage","session_id":"abc","tool_input":{"to":"peer","message":"hi"},"tool_response":{"success":true}}'
[[ $(cat "$BUSLOG") == 'BUS|post|audit|to=peer outcome=delivered hi|note|abc
BUS|ack|audit|msg-test19' ]]
# tmux failing: keep the session id and do not fail the call
cat >"$T/bin/tmux" <<'STUB'
#!/bin/sh
exit 1
STUB
chmod +x "$T/bin/tmux"
: >"$BUSLOG"
FAKE_PANE=%7 TMUX_PANE=%7 PATH="$T/bin:$PATH" hook <<<'{"tool_name":"SendMessage","session_id":"abc","tool_input":{"to":"peer","message":"hi"},"tool_response":{"success":true}}'
[[ $(cat "$BUSLOG") == 'BUS|post|audit|to=peer outcome=delivered hi|note|abc
BUS|ack|audit|msg-test19' ]]
echo "PASS: bus audit"
