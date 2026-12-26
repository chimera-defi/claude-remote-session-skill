#!/usr/bin/env bash
# Input validation for crss and its compat names: no tmux server; a stub CRSS_TMUX.
set -uo pipefail
export CRSS_NO_BUS_MIRROR=1 # never post test sends to a real bus
# shellcheck disable=SC1090,SC1091
. "$(dirname "$0")/lib/no-live-model.sh"
ROOT=$(cd "$(dirname "$0")/.." && pwd); C=$ROOT/scripts/crss.sh
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
mkdir -p "$T/state" "$T/home" "$T/bin"
export HOME=$T/home CRSS_STATE=$T/state CRSS_CONFIG=$T/none CRSS_TMUX=true
F=0
# shellcheck disable=SC1090,SC1091
. "$(dirname "$0")/lib/check.sh"

printf 'DIR=/tmp\nSID=x\nARGS=()\n' >"$T/state/n.env"
printf 'touch "$HOME/pwned"\n' >"$T/victim.env"
: >"$T/empty"

out=$(timeout 10 "$C" peek ../victim 2>&1); check "peek: a path name is refused and not sourced" bash -c '[ "$1" = 2 ] && [ ! -e "$2/pwned" ] && [[ $3 == *"no such session"* ]]' _ "$?" "$T/home" "$out"
out=$(timeout 10 "$C" reap ../victim 2>&1); check "reap: a path name is refused and its file kept" bash -c '[ "$1" = 1 ] && [ -f "$2/victim.env" ] && [ ! -e "$3/pwned" ]' _ "$?" "$T" "$T/home"
for sub in ls wait send restart up compact-idle; do
  out=$(timeout 10 "$C" "$sub" ../victim 2>&1); rc=$?
  case $sub in ls | wait | send) want=2 ;; *) want=1 ;; esac
  check "$sub: a path name is refused without sourcing" bash -c '[ "$1" = "$2" ] && [ ! -e "$3/pwned" ]' _ "$rc" "$want" "$T/home"
done

out=$("$C" send n --file 2>&1); check "send: --file without a value is a refusal" [ "$?/$out" = "2/crss: send: --file needs a value" ]
out=$("$C" send n --expect-identity 2>&1); check "send: --expect-identity without a value is a refusal" [ "$?/$out" = "2/crss: send: --expect-identity needs a value" ]
out=$("$C" send n --file "$T" 2>&1); check "send: a directory as --file is a refusal" [ "$?/$out" = "2/crss: cannot read $T" ]
out=$("$C" send n 2>&1); check "send: no text is a usage refusal" [ "$?/$out" = "2/crss: usage: crss send NAME (TEXT... | --file F)" ]
out=$("$C" send n --file "$T/empty" 2>&1); check "send: an empty file is refused, not pasted as Enter" [ "$?/$out" = "2/crss: empty message; nothing sent" ]
out=$("$C" send n "" 2>&1); check "send: an empty string is refused" [ "$?/$out" = "2/crss: empty message; nothing sent" ]
out=$("$C" spawn n "$T" --brief "$T" 2>&1); check "spawn: a directory as --brief is refused" [ "$?/$out" = "1/crss: cannot read $T" ]

ln -s "$ROOT/scripts/crss-compat.sh" "$T/bin/new-session"
out=$(CRSS_BIN="$C" "$T/bin/new-session" work --alias 2>&1); check "new-session: a flag without its value is refused" [ "$?/$out" = "2/new-session: --alias needs a value" ]
out=$(CRSS_BIN="$C" "$T/bin/new-session" work --alias Foo --dry-run 2>&1); check "new-session: --alias with a value is still accepted" bash -c '[[ $1 == SESSION=ah_foo-* ]]' _ "$out"

mkdir -p "$T/home2/.claude/sessions"
printf '#!/bin/sh\ncase "$1" in has-session) exit 0 ;; list-sessions) echo ah_s ;; display-message) printf "%%s\\n" "$FAKE_PANE_PID" ;; *) exit 0 ;; esac\n' >"$T/tm"
chmod +x "$T/tm"
sleep 30 & PANE=$!
printf 'DIR=%q\nSID=00000000-0000-4000-8000-000000000001\nARGS=()\nENVS=()\n' "$T" >"$T/state/s.env"
printf '{"pid":%s,"sessionId":"x;touch %s/home2/pwned","status":"idle"}\n' "$PANE" "$T" >"$T/home2/.claude/sessions/$PANE.json"
HOME=$T/home2 CRSS_TMUX=$T/tm FAKE_PANE_PID=$PANE "$C" ls >/dev/null 2>&1
HOME=$T/home2 CRSS_TMUX=$T/tm FAKE_PANE_PID=$PANE "$C" ls >/dev/null 2>&1
check "sync_sid: a malformed session id is not written to the sourced env file" bash -c '[ ! -e "$1/pwned" ] && grep -qx "SID=00000000-0000-4000-8000-000000000001" "$2/state/s.env"' _ "$T/home2" "$T"

# A tab in a session record field must not shift ls --json columns; a tmux session name with shell syntax is skipped.
printf '{"pid":%s,"sessionId":"00000000-0000-4000-8000-000000000001","status":"idle","version":"v1\\tFAKE\\tX"}\n' "$PANE" >"$T/home2/.claude/sessions/$PANE.json"
out=$(HOME=$T/home2 CRSS_TMUX=$T/tm FAKE_PANE_PID=$PANE "$C" ls --json)
got=$(jq -c '[.[] | select(.name == "s")]' <<<"$out")
want='[{"name":"s","status":"idle","version":"v1 FAKE X","sid":"00000000-0000-4000-8000-000000000001","dir":"'"$T"'","by":"","title":"","pinned":false}]'
check "ls --json: a tab in a record field stays in its column" [ "$got" = "$want" ]
printf '#!/bin/sh\ncase "$1" in list-sessions) printf "%%s\\n" "ah_bad;touch%stouch";; has-session) exit 0 ;; display-message) printf "%%s\\n" "$FAKE_PANE_PID" ;; *) exit 0 ;; esac\n' "$T/pwn" >"$T/tm2"
chmod +x "$T/tm2"
out=$(HOME=$T/home2 CRSS_TMUX=$T/tm2 FAKE_PANE_PID=$PANE "$C" ls --json)
check "ls --json: a tmux session name with shell syntax is not listed" grep -qv 'bad;touch' <<<"$out"
kill "$PANE" 2>/dev/null || true

# A /rename to the title already on disk must not count as delivered without a new title line.
SH=$T/home3; SS=$T/state3; SW=$T/work3; TM=$T/tmstate
mkdir -p "$SH/.claude/sessions" "$SH/.claude/projects/p" "$SS" "$SW" "$TM"
sleep 60 & LP=$!
SID3=00000000-0000-4000-8000-000000000003
cat >"$T/tm3" <<'SH'
#!/bin/sh
case "$1" in
  has-session) exit 0 ;;
  display-message) printf '%s\n' "$FAKE_PANE_PID" ;;
  load-buffer) cat -- "$4" >"$TM_PENDING" ;;
  paste-buffer) cat "$TM_PENDING" >>"$TM_BOX"; rm -f "$TM_PENDING"; echo paste >>"$TM_LOG" ;;
  send-keys)
    case "$*" in
      *Enter*)
        if [ -f "$TM_FAIL_ENTER" ]; then exit 1; fi
        msg=$(cat "$TM_BOX" 2>/dev/null || true)
        [ -z "$msg" ] || printf '%s\n' "$msg" >>"$TM_SENT"
        : >"$TM_BOX"
        if [ -n "${TM_TRANSCRIPT:-}" ]; then
          jq -cn --arg m "$msg" '{type:"user",message:{content:$m}}' >>"$TM_TRANSCRIPT"
        fi ;;
    esac ;;
  capture-pane)
    if [ -s "$TM_BOX" ]; then printf '\342\235\257 %s\n\342\224\200\342\224\200\342\224\200\342\224\200\n' "$(cat "$TM_BOX")"
    else printf '\342\235\257 \n\342\224\200\342\224\200\342\224\200\342\224\200\n'; fi ;;
  *) exit 0 ;;
esac
SH
chmod +x "$T/tm3"
printf '{"pid":%s,"sessionId":"%s","status":"idle"}\n' "$LP" "$SID3" >"$SH/.claude/sessions/$LP.json"
printf 'DIR=%q\nSID=%s\nARGS=()\nENVS=()\n' "$SW" "$SID3" >"$SS/n.env"
cat >"$T/run3" <<SH
#!/bin/sh
HOME=$SH CRSS_STATE=$SS CRSS_CONFIG=$T/none CRSS_TMUX=$T/tm3 CRSS_NO_SYSTEMD=1 FAKE_PANE_PID=$LP TM_PENDING=$TM/pending TM_BOX=$TM/box TM_LOG=$TM/log TM_SENT=$TM/sent TM_FAIL_ENTER=$TM/fail-enter TM_TRANSCRIPT=\${TM_TRANSCRIPT-$SH/.claude/projects/p/$SID3.jsonl} exec "\$@"
SH
chmod +x "$T/run3"
tr3=$SH/.claude/projects/p/$SID3.jsonl
printf '{"type":"custom-title","customTitle":"Same","sessionId":"%s"}\n' "$SID3" >"$tr3"
out=$(env TM_TRANSCRIPT= timeout 15 "$T/run3" "$C" send n "/rename Same" 2>&1); rc=$?
check "send: /rename to the current title is not delivered without a new title line" [ "$rc/$out" = "1/UNVERIFIED: status stayed idle" ]

# A fast session that records the message and returns idle is delivered, not UNVERIFIED (which invites a duplicate retry).
: >"$tr3"
rm -f "$TM"/box "$TM"/pending "$TM"/log "$TM"/sent
out=$(timeout 15 "$T/run3" "$C" send n "fast task" 2>&1); rc=$?
check "send: a message recorded in the transcript is delivered when the session is already idle" [ "$rc/$out" = "0/delivered" ]

# Enter failure leaves the text in the input box, not unsent: a retry must submit it, not paste it twice.
: >"$tr3"
rm -f "$TM"/box "$TM"/pending "$TM"/log "$TM"/sent; touch "$TM/fail-enter"
out=$("$T/run3" "$C" send n hello 2>&1); rc=$?
check "send: an Enter failure says the message is in the box, not that nothing was sent" bash -c '[ "$1" = 2 ] && [[ $2 == *"could not press Enter"* && $2 != *"nothing sent"* ]]' _ "$rc" "$out"
[ "$(cat "$TM/box")" = hello ] || { echo "FAIL send: Enter failure did not leave the message in the box"; F=1; }
rm -f "$TM/fail-enter"; : >"$TM/log"
out=$("$T/run3" "$C" send n hello 2>&1); rc=$?
check "send: a retry submits the text already in the box without pasting it twice" bash -c '[ "$1" = 0 ] && [ "$2" = delivered ] && [ "$(grep -c "^paste$" "$3")" = 0 ] && [ "$(cat "$4")" = hello ]' _ "$rc" "$out" "$TM/log" "$TM/sent"

# Two senders at once: each message is submitted by itself, never both in one.
: >"$tr3"
rm -f "$TM"/box "$TM"/pending "$TM"/log "$TM"/sent
"$T/run3" "$C" send n one >/dev/null 2>&1 & S1=$!
"$T/run3" "$C" send n two >/dev/null 2>&1 & S2=$!
wait "$S1" "$S2"
check "send: concurrent sends are not merged into one message" [ "$(sort "$TM/sent" | tr '\n' ,)" = "one,two," ]

# A retry of text already in the box must wait for the other sender's lock before pressing Enter.
if command -v flock >/dev/null 2>&1; then
  : >"$tr3"
  rm -f "$TM"/pending "$TM"/log "$TM"/sent; printf hello >"$TM/box"
  exec 8>>"$SS/.n.paste.lock"; flock 8
  "$T/run3" "$C" send n hello >/dev/null 2>&1 8>&- & S1=$!
  sleep 3
  early=$(cat "$TM/sent" 2>/dev/null || true)
  exec 8>&-
  wait "$S1"
  check "send: a retry of text already in the box waits for the paste lock" [ "$early/$(cat "$TM/sent")" = "/hello" ]
fi

# spawn over a tmux session that has no state file must refuse, not report success and drop the brief.
printf '#!/bin/sh\ncase "$1" in list-sessions) echo ah_taken ;; has-session) exit 0 ;; esac\n' >"$T/tm5"; chmod +x "$T/tm5"
out=$(HOME=$SH CRSS_STATE=$T/state5 CRSS_TMUX=$T/tm5 CRSS_NO_SYSTEMD=1 "$C" spawn taken "$SW" 2>&1); rc=$?
check "spawn: an existing tmux session without a state file is refused" bash -c '[ "$1" = 1 ] && [[ $2 == *"already exists"* ]] && [ ! -e "$3" ]' _ "$rc" "$out" "$T/state5/taken.env"

# Restart must never submit a typed draft: /exit is a command only when the input box held nothing else.
rm -f "$TM/box" "$TM/pending" "$TM/log" "$TM/sent" "$TM/fail-enter"; printf draft >"$TM/box"
out=$(timeout 8 "$T/run3" "$C" restart n 2>&1); rc=$?
check "restart: a typed draft is left unsubmitted and /exit is not pasted" bash -c '[ "$1" = 0 ] && [[ $2 == *"input box is not empty"* ]] && [ ! -s "$3" ] && [ "$(cat "$4")" = draft ]' _ "$rc" "$out" "$TM/sent" "$TM/box"

# Restart must report a failed /exit paste at once instead of waiting for a restart that never comes.
rm -f "$TM/box" "$TM/pending" "$TM/fail-enter"; touch "$TM/fail-enter"
out=$(timeout 5 "$T/run3" "$C" restart n 2>&1); rc=$?
check "restart: a failed /exit paste is refused promptly" bash -c '[ "$1" = 1 ] && [[ $2 == *"could not send /exit"* ]]' _ "$rc" "$out"
kill "$LP" 2>/dev/null || true

# Reap keeps the env file when it keeps a worktree, so the worktree can be reaped again after pushing.
R=$T/reap; RH=$R/home; RS=$R/state
mkdir -p "$RH" "$RS" "$R/work" "$R/cwd"
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@example.com GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@example.com
git -c init.defaultBranch=main init -q --bare "$R/rem.git"
git clone -q "$R/rem.git" "$R/repo" 2>/dev/null
git -C "$R/repo" checkout -q -b main && git -C "$R/repo" commit -q --allow-empty -m init && git -C "$R/repo" push -q origin main
reap3() { HOME=$RH CRSS_STATE=$RS CRSS_CONFIG=$T/none CRSS_TMUX=true CRSS_NO_SYSTEMD=1 "$C" reap "$@"; }
git -C "$R/repo" worktree add -q "$R/wt" -b session/r1
echo untracked >"$R/wt/file"
printf 'DIR=%q\nWT=%q\nSID=%s\nARGS=()\nENVS=()\n' "$R/repo" "$R/wt" "$SID3" >"$RS/r1.env"
out=$(reap3 r1 2>&1); rc=$?
check "reap: a kept worktree keeps the env file so it can be reaped again" bash -c '[ "$1" = 0 ] && [ -f "$2" ] && [ -d "$3" ] && [[ $4 == *": uncommitted or untracked files"* ]]' _ "$rc" "$RS/r1.env" "$R/wt" "$out"
check "reap: a kept worktree's session is marked so the timer does not restart it" bash -c 'grep -qx REAPED=1 "$1"' _ "$RS/r1.env"
rm -f "$R/wt/file"
git -C "$R/wt" commit -q --allow-empty -m unpushed && git -C "$R/wt" push -q origin session/r1
out=$(reap3 r1 2>&1); rc=$?
check "reap: the kept worktree is removed once its work is pushed" bash -c '[ "$1" = 0 ] && [ ! -d "$2" ] && [ ! -e "$3" ] && [[ $4 == *"removed "* ]]' _ "$rc" "$R/wt" "$RS/r1.env" "$out"

# status.showUntrackedFiles=no hides new files from status and from git worktree remove: they must still keep the worktree.
git -C "$R/repo" config status.showUntrackedFiles no
git -C "$R/repo" worktree add -q "$R/wtu" -b session/ru
echo work >"$R/wtu/new-file"
printf 'DIR=%q\nWT=%q\nSID=%s\nARGS=()\nENVS=()\n' "$R/repo" "$R/wtu" "$SID3" >"$RS/ru.env"
reap3 ru >/dev/null 2>&1
check "reap: untracked files survive status.showUntrackedFiles=no" [ -f "$R/wtu/new-file" ]
git -C "$R/repo" config --unset status.showUntrackedFiles

# A relative worktree path starting with - must not be read as a cd option; dash/space ignored names archive.
git -C "$R/repo" worktree add -q "$R/cwd/-wt" -b session/r2
printf '%s\n' 'ign/' >>"$R/repo/.git/info/exclude"
mkdir -p "$R/cwd/-wt/ign"; echo data >"$R/cwd/-wt/ign/-dash file"
printf 'DIR=%q\nWT=%q\nSID=%s\nARGS=()\nENVS=()\n' "$R/repo" "-wt" "$SID3" >"$RS/r2.env"
out=$(cd "$R/cwd" && reap3 r2 2>&1); rc=$?
check "reap: a leading-dash worktree path archives dash/space ignored files and is removed" bash -c '[ "$1" = 0 ] && [ ! -d "$2" ] && [ ! -e "$3" ] && o=$(tar -tzf "$4"/backups/reaped-worktree-ignored/r2-*.tgz) && grep -qx "ign/-dash file" <<<"$o"' _ "$rc" "$R/cwd/-wt" "$RS/r2.env" "$RH"

# The session is stopped before its worktree is inspected: a file it writes until then keeps the worktree.
git -C "$R/repo" worktree add -q "$R/wt3" -b session/r3
printf 'DIR=%q\nWT=%q\nSID=%s\nARGS=()\nENVS=()\n' "$R/repo" "$R/wt3" "$SID3" >"$RS/r3.env"
printf '#!/bin/sh\necho "$1" >>"%s"\ncase $1 in kill-session) echo late >"%s/late" ;; has-session) exit 1 ;; esac\n' "$R/tmlog" "$R/wt3" >"$T/tm4"; chmod +x "$T/tm4"
HOME=$RH CRSS_STATE=$RS CRSS_CONFIG=$T/none CRSS_TMUX=$T/tm4 CRSS_NO_SYSTEMD=1 "$C" reap r3 --force >/dev/null 2>&1
check "reap: kills the session before checking its worktree, keeping what it wrote last" bash -c 'grep -qx kill-session "$1" && [ -f "$2/late" ] && [ -f "$3" ]' _ "$R/tmlog" "$R/wt3" "$RS/r3.env"
# No remote (the swarm repo): a clean worktree whose HEAD is already in local main is landed; an
# unmerged one is still kept, and a repo with a remote still keeps an unpushed worktree.
git -c init.defaultBranch=main init -q "$R/nr"
git -C "$R/nr" commit -q --allow-empty -m init
git -C "$R/nr" worktree add -q "$R/nrt" -b session/nr1 main
git -C "$R/nrt" commit -q --allow-empty -m merged
git -C "$R/nr" merge -q --ff-only session/nr1
printf 'DIR=%q\nWT=%q\nSID=%s\nARGS=()\nENVS=()\n' "$R/nr" "$R/nrt" "$SID3" >"$RS/nr1.env"
out=$(reap3 nr1 2>&1); rc=$?
check "reap: no-remote worktree merged into local main is removed" bash -c '[ "$1" = 0 ] && [ ! -d "$2" ] && [ ! -e "$3" ] && [[ $4 == *"removed "* ]]' _ "$rc" "$R/nrt" "$RS/nr1.env" "$out"
git -C "$R/nr" worktree add -q "$R/nrt2" -b session/nr2 main
git -C "$R/nrt2" commit -q --allow-empty -m unmerged
printf 'DIR=%q\nWT=%q\nSID=%s\nARGS=()\nENVS=()\n' "$R/nr" "$R/nrt2" "$SID3" >"$RS/nr2.env"
out=$(reap3 nr2 2>&1); rc=$?
check "reap: no-remote unmerged worktree is kept" bash -c '[ "$1" = 0 ] && [ -d "$2" ] && [ -e "$3" ] && [[ $4 == *"commits not on any remote"* ]]' _ "$rc" "$R/nrt2" "$RS/nr2.env" "$out"
git -C "$R/repo" worktree add -q "$R/wt5" -b session/r5 main
git -C "$R/wt5" commit -q --allow-empty -m r5-unpushed
printf 'DIR=%q\nWT=%q\nSID=%s\nARGS=()\nENVS=()\n' "$R/repo" "$R/wt5" "$SID3" >"$RS/r5.env"
out=$(reap3 r5 2>&1); rc=$?
check "reap: remote repo unpushed worktree is kept" bash -c '[ "$1" = 0 ] && [ -d "$2" ] && [ -e "$3" ] && [[ $4 == *"commits not on any remote"* ]]' _ "$rc" "$R/wt5" "$RS/r5.env" "$out"

up4() { : >"$R/tmlog"; HOME=$RH CRSS_STATE=$RS CRSS_CONFIG=$T/none CRSS_TMUX=$T/tm4 CRSS_NO_SYSTEMD=1 "$C" "$@" >/dev/null 2>&1; }
up4 up
check "up: the timer path leaves a reaped session down" bash -c '! grep -qx new-session "$1"' _ "$R/tmlog"
up4 restart --all
check "restart --all: leaves a reaped session down" bash -c '! grep -qx new-session "$1"' _ "$R/tmlog"
up4 up r3
check "up NAME: brings a reaped session back and clears the mark" bash -c 'grep -qx new-session "$1" && ! grep -q REAPED "$2"' _ "$R/tmlog" "$RS/r3.env"

exit $F
