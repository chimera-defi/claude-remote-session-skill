#!/usr/bin/env bash
# A session's routine send to a watched mailbox is held as an unread bus row; urgent and first messages paste.
set -uo pipefail
# shellcheck disable=SC1091
# shellcheck source=tests/lib/crss-test-setup.sh
. "$(dirname "$0")/lib/crss-test-setup.sh"
unset CRSS_SEND_NOW CRSS_NO_BUS_MIRROR CRSS_MAILBOX_OWNERS
export CRSS_MAILBOX_PAUSED=$T/paused CRSS_NO_PRECOMPACT=1 CRSS_MAILBOX_CURSORS=$T/cursors.json
reg=$HOME/.config/agent-host/mailbox-owners.json
printf '%s\n' '{"ignore":["*crypto*"],"mailboxes":[{"mailbox":"a1","owner_session_prefix":"ah_a1"},{"mailbox":"c-crypto","owner_session_prefix":"ah_a1"},{"mailbox":"rl","owner_session_prefix":"ah_a1","relay":{"kinds":["alert"]}}]}' >"$reg"
got() { grep -cxF "\"$1\"" "$FAKE_LOG"; }
rows() { grep -c "^BUS|$1|" "$BUSLOG"; }
s() { CLAUDE_CODE_SESSION_ID=sender "$C" send "$@" 2>&1; }

"$C" spawn a1 "$T/work" >/dev/null; idle a1
out=$(s a1 kickoff); check "first message to a new session is pasted" [ "$out" != "${out#*delivered}" ]
idle a1; : >"$BUSLOG"

out=$(s a1 routine-one); rc=$?
check "routine send is held" [ "$rc/$out/$(got routine-one)" = "0/held: goes with the next wake/0" ]
check "held: one unread row with the full text and sender" [ "$(cat "$BUSLOG")" = "BUS|post|a1|direct: routine-one|note|orch" ]

n=0
for m in "BLOCKER: x" "QUESTION: y" "ready? " "/localx"; do
  n=$((n + 1)); idle a1; out=$(s a1 "$m")
  check "urgent $n is not held" [ "$out" = "${out#*held}" ]
done
idle a1; out=$(s a1 --now now-flag); idle a1; check "--now pastes" [ "$(got now-flag)" = 1 ]
out=$(CRSS_SEND_NOW=1 s a1 now-env); idle a1; check "CRSS_SEND_NOW=1 pastes" [ "$(got now-env)" = 1 ]
out=$("$C" send a1 from-timer 2>&1); idle a1; check "a sender with no session (timer, operator) pastes" [ "$(got from-timer)" = 1 ]
out=$(BUS_SENDER=a1 s a1 self-wake); idle a1; check "a session's send to itself pastes" [ "$(got self-wake)" = 1 ]

: >"$BUSLOG"; for _ in $(seq 2000); do printf 'word '; done >"$T/long"; echo end >>"$T/long"
out=$(s a1 --file "$T/long")
check "each part of a long held row is marked direct" [ "$(rows post)/$(grep -c "^BUS|post|a1|direct: .*part [1-3]/3 " "$BUSLOG")/$(rows ack)" = 3/3/0 ]
: >"$BUSLOG"; printf 'password=example-value\n' >"$T/secret"
out=$(s a1 --file "$T/secret"); check "a body the mirror withholds is pasted, not held" [ "$out" = "${out#*held}" ]
idle a1; : >"$T/paused"; mkdir -p "$T/p"; CRSS_MAILBOX_PAUSED=$T/p; : >"$T/p/a1"
out=$(s a1 while-paused); idle a1; check "a paused mailbox pastes" [ "$(got while-paused)" = 1 ]
rm -f "$T/p/a1"; mv "$reg" "$reg.on"; echo '{"mailboxes":[]}' >"$reg"
out=$(s a1 unregistered); idle a1; check "an unregistered target pastes" [ "$(got unregistered)" = 1 ]
mv "$reg.on" "$reg"

# a session the watcher carries without a registry entry
echo '{"unregistered":{"launcher":"x"},"mailboxes":[]}' >"$reg.imp"; mv "$reg" "$reg.on"; cp "$reg.imp" "$reg"
cur() { printf '{"implicit":["a1"],"mailboxes":{"a1":{"cursor":1%s}}}' "$1" >"$T/cursors.json"; }
cur ',"implicit_session":"ah_a1"'; : >"$BUSLOG"; out=$(s a1 implicit-held)
check "a watcher-implicit session is held" [ "$out/$(got implicit-held)/$(cat "$BUSLOG")" = "held: goes with the next wake/0/BUS|post|a1|direct: implicit-held|note|orch" ]
out=$(s a1 "implicit ready?"); idle a1; check "an urgent send to an implicit session pastes" [ "$(got "implicit ready?")" = 1 ]
cur ''; out=$(s a1 other-session); idle a1; check "the watcher reads it into another tmux session: pasted" [ "$(got other-session)" = 1 ]
cur ',"implicit_session":"ah_a1"'; echo '{"unregistered":{"launcher":"x"},"mailboxes":[],"aliases":{"a1":"gone"}}' >"$reg"
out=$(s a1 aliased); idle a1; check "an aliased name can be skipped by the watcher: pasted" [ "$(got aliased)" = 1 ]
echo '{"mailboxes":[]}' >"$reg"
out=$(s a1 no-template); idle a1; check "no unregistered template, so nothing is carried: pasted" [ "$(got no-template)" = 1 ]
mv "$reg.on" "$reg"; rm -f "$T/cursors.json"

: >"$BUSLOG"
out=$(s a1 --key k1 keyed); out2=$(s a1 --key k1 keyed)
check "a key retried while held leaves one row and no paste" [ "$out|$out2|$(rows post)/$(rows ack)/$(got keyed)" = "held: goes with the next wake|held: goes with the next wake|1/0/0" ]
out=$(s a1 --key k1 other-body 2>&1); rc=$?; check "a held key with a new body is refused" [ "$rc/$(rows post)" = 2/1 ]
out=$(s a1 --key k1 --now keyed); rc=$?
check "--now: a held key pastes now instead of holding it again" [ "$rc/${out##*$'\n'}/$(rows post)/$(rows ack)/$(got keyed)" = "0/delivered/2/1/1" ]

: >"$BUSLOG"
out=$(CRSS_NO_BUS_MIRROR=1 "$C" send a1 notice 2>&1); rc=$?
check "a swarm notice is held, unverified, with no second row" [ "$rc/$out/$(rows post)/$(got notice)" = "1/UNVERIFIED: held/0/0" ]

printf '#!/bin/sh\nexit 1\n' >"$T/bin/bus"
out=$(s a1 bus-down); idle a1; check "no row could be left: it is pasted" [ "$(got bus-down)" = 1 ]
cp "$T/bus-contract" "$T/bin/bus"
exit "$F"
