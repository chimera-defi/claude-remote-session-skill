#!/usr/bin/env bash
# crss send --key K: a send killed at any point and retried reaches the session once.
set -uo pipefail
# shellcheck disable=SC1091
# shellcheck source=tests/lib/crss-test-setup.sh
. "$(dirname "$0")/lib/crss-test-setup.sh"
export CRSS_NO_BUS_MIRROR=1
# tmux that counts pastes and hangs before or after the subcommand named in $T/stall ("before load-buffer")
cat >"$T/tm-stall" <<SH
#!/usr/bin/env bash
read -r when what 2>/dev/null <"$T/stall"
[ "\$1" != paste-buffer ] || echo x >>"$T/pastes"
hit() { [ "\$1 \$2" = "\$when \$what" ] && [ "\${*: -1}" != nohit ]; }
if hit before "\$1"; then touch "$T/hung"; sleep 60; fi
tmux -L "$SOCK" "\$@"; rc=\$?
if hit after "\$1"; then touch "$T/hung"; sleep 60; fi
exit \$rc
SH
chmod +x "$T/tm-stall"; export CRSS_TMUX=$T/tm-stall
pastes() { if [ -f "$T/pastes" ]; then wc -l <"$T/pastes"; else echo 0; fi; }
got() { grep -cxF "\"$1\"" "$FAKE_LOG"; } # MESSAGE: times the session took it as a turn
killed() { # STALL-WHEN SUBCOMMAND SEND-ARGS...: a send killed, children too, once tmux hangs there
  local pg
  rm -f "$T/hung" "$T/pastes"; echo "$1 $2" >"$T/stall"; shift 2
  setsid "$C" send "$@" >/dev/null 2>&1 & pg=$!
  wait_for 20 '[ -e "$T/hung" ]' || echo "no hang"
  kill -9 -- "-$pg"; wait "$pg" 2>/dev/null; rm -f "$T/stall"
}

"$C" spawn k1 "$T/work" >/dev/null; idle k1; "$C" send k1 first >/dev/null; idle k1 # the fake draws its box once it has read input
out=$("$C" send k1 --key j0 plain); check "key: a first send is delivered" [ "$?/$out" = 0/delivered ]
idle k1; rm -f "$T/pastes"
out=$("$C" send k1 --key j0 plain); check "key: the same key again returns 0 and pastes nothing" [ "$?/$out/$(pastes)" = "0/already delivered (key j0)/0" ]
out=$("$C" send k1 --key j0 different 2>&1); check "key: a new body under a delivered key is refused, not silently dropped" [ "$?/$out" = "2/crss: k1: key j0 already delivered a different message; nothing sent" ]

killed after paste-buffer k1 --key j1 msg-one
check "killed after the paste: nothing was submitted" [ "$(pastes)/$(got msg-one)" = 1/0 ]
out=$("$C" send k1 --key j1 msg-one); rc=$?
check "killed after the paste, retried: one paste, one turn" [ "$rc/$out/$(pastes)/$(got msg-one)" = 0/delivered/1/1 ]

idle k1; killed after send-keys k1 --key j2 msg-two
wait_for 5 '[ "$(got msg-two)" = 1 ]'; out=$("$C" send k1 --key j2 msg-two); rc=$?
check "killed after Enter, retried: seen in the transcript, not pasted again" [ "$rc/$out/$(pastes)/$(got msg-two)" = "0/already delivered (key j2)/1/1" ]

idle k1; killed before load-buffer k1 --key j3 msg-three
out=$("$C" send k1 --key j3 msg-three); rc=$?
check "killed before the paste, retried: it is pasted" [ "$rc/$out/$(pastes)/$(got msg-three)" = 0/delivered/1/1 ]

idle k1; killed before paste-buffer k1 --key j3b msg-loaded
out=$("$C" send k1 --key j3b msg-loaded); rc=$?
check "killed with the buffer loaded, retried: it is pasted" [ "$rc/$out/$(got msg-loaded)" = 0/delivered/1 ]

# another key's send comes before the retry
idle k1; killed after paste-buffer k1 --key 01 msg-stranded
printf 'j0\tdelivered\t0\t-\n' >>"$CRSS_STATE/.k1.sent" # an older send confirmed late does not hide it
out=$("$C" send k1 --key 1 msg-next); rc=$?; idle k1
check "a killed send's text is not joined to the next keyed message; key 1 is not key 01" [ "$rc/$(got msg-stranded)/$(got msg-next)" = 0/1/1 ]
out=$("$C" send k1 --key 01 msg-stranded); check "its own retry finds it delivered" [ "$?/$out" = "0/already delivered (key 01)" ]

# only the sender is killed (a caller's timeout): its paste finishes on its own, and the retry waits for it
idle k1; rm -f "$T/hung" "$T/pastes"; echo "before send-keys" >"$T/stall"; sed -i 's/sleep 60/sleep 3/' "$T/tm-stall"
"$C" send k1 --key j4 msg-four >/dev/null 2>&1 & p=$!
wait_for 20 '[ -e "$T/hung" ]'; kill -9 "$p"; wait "$p" 2>/dev/null; rm -f "$T/stall"
for _ in 1 2 3; do out=$("$C" send k1 --key j4 msg-four); rc=$?; [ "$rc" != 0 ] || break; sleep 1; done
check "sender killed, its paste still running: one paste, one turn" [ "$rc/$(pastes)/$(got msg-four)" = 0/1/1 ]

# Enter is lost while the session is busy: the text stays in the box
idle k1; "$C" send k1 hold-busy >/dev/null; rm -f "$T/pastes"
printf '#!/bin/sh\n[ "$1" != send-keys ] || exit 0\nexec "%s" "$@"\n' "$T/tm-stall" >"$T/tm-noenter"; chmod +x "$T/tm-noenter"
out=$(CRSS_TMUX=$T/tm-noenter "$C" send k1 --key j5 msg-five); rc=$?
check "text left in the box of a busy session is UNVERIFIED, not queued" [ "$rc/$out/$(got msg-five)" = "1/UNVERIFIED: status stayed busy/0" ]
out=$("$C" send k1 --key j5 msg-five); rc=$?
check "text left in the box, retried: submitted without a second paste" [ "$rc/$out/$(pastes)/$(got msg-five)" = "0/queued (session busy)/1/1" ]

# pasted, but neither in the box nor in the transcript: never pasted again, never called delivered
printf 'j6\tpasted\t0\t-\n' >>"$CRSS_STATE/.k1.sent"; rm -f "$T/pastes"
out=$("$C" send k1 --key j6 msg-six); check "pasted and not seen: 1 with its own line" [ "$?/$out/$(pastes)" = "1/UNVERIFIED: already pasted (key j6), not pasted again/0" ]

# a session in the middle of a turn records the message as queued
TF=$(ls "$HOME"/.claude/projects/p/"$(sidf k1)".jsonl)
printf 'j7\tpasted\t%s\t%s\n' "$(wc -c <"$TF")" "$TF" >>"$CRSS_STATE/.k1.sent"
echo '{"type":"queue-operation","operation":"enqueue","content":"msg-seven"}' >>"$TF"
out=$("$C" send k1 --key j7 msg-seven); check "a queued message counts as delivered" [ "$?/$out" = "0/already delivered (key j7)" ]

printf 'j8\tpasted\t%s\t%s\n' "$(wc -c <"$TF")" "$TF" >>"$CRSS_STATE/.k1.sent"
echo '{"type":"queue-operation","operation":"enqueue","content":"<pasted_content id=\"49e9\">\nline a\nline b\n</pasted_content id=\"49e9\">"}' >>"$TF"
out=$("$C" send k1 --key j8 $'line a\nline b'); check "a long paste is recognised inside its wrapper" [ "$?/$out" = "0/already delivered (key j8)" ]

"$C" send k1 release-busy >/dev/null; idle k1; rm -f "$T/pastes"
"$C" send k1 msg-eight >/dev/null; idle k1; "$C" send k1 msg-eight >/dev/null
check "without --key the same text is sent each time" [ "$(pastes)/$(got msg-eight)" = 2/2 ]
out=$("$C" send k1 --key 'a b' hi 2>&1); check "a key with a space is refused" [ "$?" = 2 ]
out=$("$C" send k1 --key 2>&1); check "--key without a value is refused" [ "$?" = 2 ]
idle k1
d=$(printf '%s' msg-held | cksum | cut -d' ' -f1)
printf 'h1\theld\t0\t-\t%s\n' "$d" >>"$CRSS_STATE/.k1.sent"
out=$("$C" send k1 --key h1 --now msg-held); rc=$?
check "--now: a held key is pasted now, not left held" [ "$rc/$out/$(got msg-held)" = 0/delivered/1 ]
idle k1
printf '{"mailboxes":[{"mailbox":"k1"}]}\n' >"$T/owners-k1.json"
d=$(printf '%s' msg-held2 | cksum | cut -d' ' -f1)
printf 'h2\theld\t0\t-\t%s\n' "$d" >>"$CRSS_STATE/.k1.sent"
out=$(CLAUDE_CODE_SESSION_ID=x CRSS_MAILBOX_OWNERS=$T/owners-k1.json "$C" send k1 --key h2 --now msg-held2 2>&1); rc=$?
check "--now: a held routine key is pasted now too" [ "$rc/$out/$(got msg-held2)" = 0/delivered/1 ]
idle k1; "$C" send k1 same-text >/dev/null; idle k1
held=$(CLAUDE_CODE_SESSION_ID=x CRSS_MAILBOX_OWNERS=$T/owners-k1.json "$C" send k1 --key h5 same-text 2>&1)
out=$(CLAUDE_CODE_SESSION_ID=x CRSS_MAILBOX_OWNERS=$T/owners-k1.json "$C" send k1 --key h5 --now same-text 2>&1); rc=$?
check "--now: a held key whose text was already in the transcript is still pasted" [ "$held/$rc/$out/$(got same-text)" = "UNVERIFIED: held/0/delivered/2" ]
idle k1; "$C" send k1 msg-repeat >/dev/null; idle k1
d=$(printf '%s' msg-repeat | cksum | cut -d' ' -f1)
printf 'h4\theld\t0\t-\t%s\n' "$d" >>"$CRSS_STATE/.k1.sent"
out=$("$C" send k1 --key h4 --now msg-repeat); rc=$?
check "--now: a held key is pasted even if the same text was sent before" [ "$rc/$out/$(got msg-repeat)" = 0/delivered/2 ]
idle k1
printf '{"mailboxes":[]}\n' >"$T/owners-k1.json"
d=$(printf '%s' msg-held3 | cksum | cut -d' ' -f1)
printf 'h3\theld\t0\t-\t%s\n' "$d" >>"$CRSS_STATE/.k1.sent"
out=$(CLAUDE_CODE_SESSION_ID=x CRSS_MAILBOX_OWNERS=$T/owners-k1.json "$C" send k1 --key h3 msg-held3 2>&1); rc=$?
check "a held key the watcher cannot carry is pasted, not stuck held" [ "$rc/$out/$(got msg-held3)" = 0/delivered/1 ]
idle k1; "$C" reap k1 >/dev/null 2>&1; check "reap removes the key record" [ ! -e "$CRSS_STATE/.k1.sent" ]
exit $F
