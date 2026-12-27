#!/usr/bin/env bash
# End-to-end test, part 2: spawn/up, old names, parked/local commands, ls --all/adopt, twin guard, restart/up.
set -uo pipefail
# shellcheck disable=SC1091
# shellcheck source=tests/lib/crss-test-setup.sh
. "$(dirname "$0")/lib/crss-test-setup.sh"
# shellcheck disable=SC2154  # unrelated is assigned by the sourced setup
_test_unrelated_servers() (
    # Even inside the registry, an unmarked directory is outside cleanup's scope.
    registry=$T
    export TMUX_TMPDIR=$registry/run.foreign
    mkdir "$TMUX_TMPDIR" || return 1
    for name in "$unrelated" "$unrelated-old"; do
        tmux -L "$name" new-session -d -s unrelated || return 1
    done
    clean_stale_servers
    for name in "$unrelated" "$unrelated-old"; do
        tmux -L "$name" has-session -t unrelated || return 1
        tmux -L "$name" kill-server || return 1
    done
)
check "cleanup: unrelated servers with dead PID names survive" _test_unrelated_servers

fixture_run() (
    start_run
    echo "$T $SOCK"
    for name in "$SOCK" "$SOCK-old"; do
        tmux -L "$name" new-session -dP -F '#{pid}' || exit 1
        [[ -S $T/tmux-$UID/$name ]] || exit 1
    done
    if [[ $1 == crash ]]; then kill -KILL "$BASHPID"; fi
)
test_run_cleanup() {
    local dir name server rc
    # Bash reports the intentional SIGKILL on stderr.
    { fixture_run "$1" >"$T/fixture"; rc=$?; } 2>"$T/fixture.err"
    if (( rc != 0 && rc != 137 )); then cat "$T/fixture.err" >&2; return 1; fi
    read -r dir name <"$T/fixture" || return 1
    if [[ $1 == crash ]]; then
        [[ $rc == 137 && -S $dir/tmux-$UID/$name && -S $dir/tmux-$UID/$name-old ]] || return 1
        clean_stale_servers
    else
        [[ $rc == 0 ]] || return 1
    fi
    [[ ! -e $dir && -f $T/.crss-owner ]] || return 1
    while read -r server; do
        [[ $server =~ ^[1-9][0-9]*$ ]] || return 1
        wait_for 5 '! kill -0 "$server" 2>/dev/null' || return 1
    done < <(tail -n +2 "$T/fixture")
}
check "cleanup: startup reclaims a SIGKILLed self-test and preserves the live run" test_run_cleanup crash
check "cleanup: normal EXIT removes both servers and socket files" test_run_cleanup normal

# 1. spawn, ls, send a multi-line file, restart keeps the session id
"$C" spawn a1 "$T/work" -- --foo >/dev/null
check "spawn: ls reports idle" idle a1
printf 'l1\nl2\nl3' >"$T/msg"
out=$("$C" send a1 --file "$T/msg")
check "send: receipt delivered" [ "$out" = delivered ]
"$C" send nosuch hi 2>/dev/null; check "send: unknown session refused with 2" [ $? = 2 ]
check "send: 3 lines arrive as one message" wait_for 5 '[ "$(tail -1 "$FAKE_LOG")" = "\"l1\\nl2\\nl3\"" ]'
idle a1; out=$("$C" send a1 run-shell); check "send: shell status counts as delivered" [ "$out" = delivered ]
out=$("$C" send a1 behind); check "send: queued behind a shell command" [ "$out" = "queued (session shell)" ]
check "bus mirror: a queued-behind send still gets a row" grep -qF "BUS|post|a1|behind|note|orch" "$BUSLOG"
S0=$(sid a1); P0=$(ls "$HOME/.claude/sessions")
idle a1
out=$("$C" restart a1)
check "restart: same sessionId, new pid" bash -c "[ \"\$(ls '$HOME/.claude/sessions')\" != '$P0' ] && [ \"\$(jq -r .sessionId '$HOME'/.claude/sessions/*.json)\" = '$S0' ] && [[ '$out' == *'sessionId=$S0'* ]]"

check "loop: pane reports the claude process, not bash" [ "$(tmux -L "$SOCK" display -p -t =ah_a1: '#{pane_current_command}')" != bash ]

# 2. killed tmux session comes back on the same session id with --resume; a1-x shares the prefix
"$C" spawn a1-x "$T/work" >/dev/null; idle a1-x
tmux -L "$SOCK" kill-session -t =ah_a1
"$C" send a1 hi 2>/dev/null; check "send: down session refused with 2" [ $? = 2 ]
check "tmux targets are exact: a1-x untouched" bash -c "! grep -qx '\"hi\"' '$FAKE_LOG'"
"$C" up >/dev/null
check "up: back up on same sid" idle a1
check "up: relaunched with --resume" grep -qF "\"--resume\", \"$S0\"" <(tail -1 "$FAKE_LOG.args")
check "up: sid unchanged" [ "$(sid a1)" = "$S0" ]

# 2b. a huge transcript on resume: one line pointing at a HANDOFF, then start as usual
BSID=$(cat /proc/sys/kernel/random/uuid)
printf 'DIR=%q\nSID=%s\nARGS=()\nENVS=()\n' "$T/work" "$BSID" >"$CRSS_STATE/big1.env"
truncate -s 60M "$HOME/.claude/projects/p/$BSID.jsonl"
out=$("$C" up big1)
check "up: a transcript over 50 MB prints the HANDOFF hint once" bash -c '[ "$(grep -c "transcript 60 MB: a HANDOFF + fresh session is cheaper" <<<"$1")" = 1 ]' _ "$out"
check "up: the big session still starts on the same sid" wait_for 20 '[ "$(st big1)" = idle ] && [ "$(sid big1)" = "'"$BSID"'" ]'
tmux -L "$SOCK" kill-session -t =ah_big1 2>/dev/null; rm -f "$HOME/.claude/projects/p/$BSID.jsonl" "$CRSS_STATE/big1.env"

# 4. old command names, as outside callers use them
out=$("$T/bin/new-session" --dry-run proj workspace --alias My_Lane)
check "new-session --dry-run: tmux name with -MMDD-HHMM" grep -qE '^SESSION=ah_my-lane-[0-9]{4}-[0-9]{4}$' <<<"$out"
printf 'go\n' >"$T/brief"
out=$("$T/bin/new-session" proj workspace --alias lane --tier light --task-file "$T/brief" --launcher ah_a1); rm "$T/brief"
S=$(sed -n 's/^SESSION=//p' <<<"$out")
check "new-session: starts log names session and rundir" grep -qF "session=$S rundir=$T/ws/proj" "$HOME/.sessions/session-starts.log"
check "new-session: haiku, brief with launcher line" wait_for 10 "grep -qE '\"haiku\".*Launcher: ah_a1[.]' '$FAKE_LOG.args'"
idle "${S#ah_}"
out=$("$T/bin/session-handoff" ready "$S"); check "session-handoff ready: idle is SAFE" [ "$out" = "ready: $S SAFE" ]
out=$("$T/bin/session-send" "$S" hold-busy); check "session-send: tmux name accepted, delivered" [ "$out" = delivered ]
out=$("$T/bin/session-handoff" ready "$S"); check "session-handoff ready: busy gives reason=busy" grep -q 'reason=busy' <<<"$out"
tmux -L "$SOCK" send-keys -t "=$S:" release-busy Enter
# Replay the original minute even if the clock rolled over during the session checks.
printf '%s\n' '#!/bin/sh' '[ "$1" = +%m%d-%H%M ] && echo "$MINUTE" || exec /bin/date "$@"' >"$T/bin/date"
chmod +x "$T/bin/date"
out=$(MINUTE=${S##*lane-} PATH="$T/bin:$PATH" "$T/bin/new-session" --dry-run proj workspace --alias lane)
check "new-session: a taken name gets -2" [ "$out" = "SESSION=$S-2" ]
tmux -L "$SOCK" new-session -d -s ah_ext -x 80 -y 20 "$T/claude --session-id 00000000-0000-4000-8000-000000000000"
check "ls: a session started by another tool is listed" wait_for 10 '[ "$(st ext)" = idle ]'
out=$("$T/bin/session-send" ah_ext hi-ext); check "session-send: reaches a session with no env file" [ "$out" = delivered ]
"$C" restart ext >/dev/null 2>&1; check "restart: refuses a session with no env file" [ $? != 0 ]
idle "${S#ah_}"; "$T/bin/session-doctor" reap "$S" >/dev/null
check "session-doctor reap: session gone" [ ! -e "$CRSS_STATE/${S#ah_}.env" ]
# 6. parked: a finished turn that left a background command running reads "shell" in Claude's record
st1() { "$C" ls "$1" | awk '{print $2}'; }
"$C" spawn p1 "$T/work" >/dev/null; idle p1; "$C" send p1 park >/dev/null
check "ls: a finished turn with a background command is parked, not shell" wait_for 10 '[ "$(st1 p1)" = parked ]'
out=$("$C" wait p1 --timeout 10); check "wait: a parked session is done, exit 0" [ "$?/$out" = "0/p1 parked" ]
out=$("$C" peek p1 1 | head -1); check "peek: shows parked" [ "${out%% -*}" = "p1 parked" ]
out=$("$T/bin/session-handoff" ready ah_p1); check "session-handoff ready: parked is SAFE" [ "$out" = "ready: ah_p1 SAFE" ]
out=$("$C" restart p1); check "restart: skips a parked session and says so" [ "$out" = "p1: skipped, parked" ]
t0=$SECONDS; out=$(CRSS_BUSY_POLL=1 "$C" restart p1 --wait-idle)
check "restart --wait-idle: gives up on a parked session in seconds and leaves it running" bash -c '[[ $1 == "p1: skipped, parked:"* ]] && [ "$2" -lt 30 ] && [ "$3" = parked ]' _ "$out" "$((SECONDS - t0))" "$(st1 p1)"
out=$("$C" send p1 midturn); check "send: a parked session that takes the message is delivered, not queued" [ "$out" = delivered ]
check "ls: a turn in progress is shell, not parked, whatever a finished sub-agent wrote" [ "$(st1 p1)" = shell ]
out=$("$C" wait p1 --timeout 3); check "wait: shell in a turn in progress is not done" [ "$?/$out" = "1/p1 shell" ]
# 7. local slash commands: confirmed from the transcript, which also shows the command's output
"$C" spawn l1 "$T/work" >/dev/null; idle l1
tp() { printf '%s\n' "$@" >>"$HOME/.claude/projects/p/$(sidf l1).jsonl"; }
tp "{}"
out=$("$C" send l1 "/local x"); rc=$?
check "send local command: delivered, exit 0" [ "$rc/${out%%$'\n'*}" = 0/delivered ]
check "send local command: stdout line shown, ANSI stripped, indented" [ "${out#*$'\n'}" = '  MCP server "x" not found' ]
out=$("$C" send l1 "/localsys x"); check "send local command: system/local_command shape confirms too" [ "$?/$out" = $'0/delivered\n  MCP server "x" not found' ]
tp '{"type":"user","message":{"content":"<command-name>/localnone</command-name>"}}'
out=$("$C" send l1 "/localnone here"); check "send slash command that leaves nothing new: an older identical command does not confirm, UNVERIFIED exit 1" [ "$?/$out" = "1/UNVERIFIED: status stayed idle" ]
out=$("$C" send l1 "/localother x"); check "send local command: another command's lines do not confirm" [ "$?/$out" = "1/UNVERIFIED: status stayed idle" ]
out=$("$C" send l1 "/localquiet y"); check "send local command without stdout: a single line" [ "$?/$out" = "0/delivered" ]
"$C" spawn l2 "$T/work" >/dev/null; idle l2; check "fixture: a session that never had a message has no transcript" [ ! -e "$HOME/.claude/projects/p/$(sidf l2).jsonl" ]
out=$("$C" send l2 "/local x"); check "send local command to a session with no transcript yet: confirmed from the new file" [ "$?/$out" = $'0/delivered\n  MCP server "x" not found' ]
"$C" send p1 park >/dev/null; wait_for 10 '[ "$(st1 p1)" = parked ]'
out=$("$C" send p1 "/local z"); check "send local command to a parked session: confirmed from the transcript with its output" [ "$?/$out" = $'0/delivered\n  MCP server "x" not found' ]
check "ls: a parked session stays parked after a local command" [ "$(st1 p1)" = parked ]
tq() { printf '%s\n' "$@" >>"$HOME/.claude/projects/p/$(sidf p1).jsonl"; }
tq '{"type":"user","isMeta":true,"message":{"content":"<local-command-caveat>x</local-command-caveat>"}}' '{"type":"user","message":{"content":"<command-name>/mcp</command-name>\n<command-args>y</command-args>"}}' '{"type":"user","message":{"content":"<local-command-stdout>nope</local-command-stdout>"}}'
check "ls: local-command lines after end_turn leave a parked session parked" [ "$(st1 p1)" = parked ]
"$C" spawn h1 "$T/work" >/dev/null; idle h1
"$C" send h1 park >/dev/null; wait_for 10 '[ "$(st1 h1)" = parked ]'
f=$(compgen -G "$HOME/.claude/projects/p/$(sidf h1).jsonl"); head -c -1 "$f" >"$f.x"; mv "$f.x" "$f"
check "ls: a transcript still being written (no final newline) is shell, not parked" [ "$(st1 h1)" = shell ]
printf 'DIR=%s\nSID=11111111-1111-4111-8111-111111111111\nARGS=()\nENVS=()\n' "$T/work" >"$T/sym-source.env"
ln -s "$T/sym-source.env" "$CRSS_STATE/sym.env"
out=$("$C" ls sym 2>&1); rc=$?
check "ls NAME: a symlinked state file is no session, exit 2" [ "$rc/$out" = "2/crss: no such session: sym" ]
rm -f "$CRSS_STATE/sym.env" "$T/sym-source.env"
# 8. ls --all and adopt: transcripts no crss session has. Fixture folders are made-up paths outside any temp dir.
Q=$HOME/.claude/projects/q; X=-0000-4000-8000-000000000001; mkdir -p "$Q/e0000001$X/subagents"
tx() { # SID8 WHEN CWD ENTRYPOINT MESSAGE-JSON [FILE]: append one message
  jq -cn --arg t "$(date -u -d "$2" +%Y-%m-%dT%H:%M:%S.000Z)" --arg c "$3" --arg e "$4" --argjson m "$5" '{timestamp:$t, cwd:$c, entrypoint:$e} + $m' >>"${6:-$Q/$1$X.jsonl}"
}
END='{"type":"assistant","message":{"stop_reason":"end_turn","content":[{"type":"text","text":"done"}]}}'
USR='{"type":"user","message":{"content":"do the thing"}}'; TOOL='{"type":"assistant","message":{"stop_reason":"tool_use","content":[{"type":"tool_use"}]}}'
tx e0000001 '-3 hours' /srv/demo claude-desktop "$USR"; tx e0000001 '-2 hours' /srv/demo claude-desktop "$END"
printf '%s\n' '{"type":"custom-title","customTitle":"Desk chat"}' '{"type":"user","isMeta":true,"message":{"content":"note"}}' '{"type":"cost-state"}' >>"$Q/e0000001$X.jsonl"
tx x '-1 hours' /srv/sub cli "$END" "$Q/e0000001$X/subagents/agent-a1.jsonl"
tx c0000001 '-3 hours' /srv/demo cli "$END"; tx c0000001 '-3 hours' /srv/demo cli "$USR"; tx c0000002 '-3 hours' /srv/demo cli "$TOOL"
sleep 300 & LP=$!; true & DP=$!; wait "$DP"
tx a0000001 '-5 hours' /srv/demo claude-desktop "$END"; echo '{"pid":'"$LP"',"sessionId":"a0000001'"$X"'","status":"idle"}' >"$HOME/.claude/sessions/$LP.json"
tx d0000001 '-5 hours' /srv/demo cli "$END"; echo '{"pid":'"$DP"',"sessionId":"d0000001'"$X"'","status":"idle"}' >"$HOME/.claude/sessions/$DP.json"
tx a0000002 '-10 seconds' /srv/demo cli "$USR"; tx f0000001 '-40 hours' /srv/demo cli "$END"
tx b0000001 '-2 hours' /srv/demo/scratchpad/x cli "$END"; tx b0000002 '-2 hours' /tmp/x cli "$END"; tx b0000003 '-2 hours' /srv/demo sdk-cli "$END"
all() { "$C" ls --all "$@" 2>/dev/null | grep '^- '; }
row() { all "${@:2}" | awk -v s="$1" '$4 == s { print $2 }'; } # SID8 [ls options]: the STATE column
out=$(all)
check "ls --all: a finished turn is ended; age, folder, title and entrypoint shown" grep -qE '^- +ended +2h +e0000001 /srv/demo Desk chat \[claude-desktop\]$' <<<"$out"
check "ls --all: an unanswered prompt is cut" [ "$(row c0000001)" = cut ]
check "ls --all: a tool call with no result is cut" [ "$(row c0000002)" = cut ]
check "ls --all: a running claude that has the id makes it live, with its pid and status" grep -qE "^- +live +5h +a0000001 .*\[claude-desktop, pid $LP idle\]$" <<<"$out"
check "ls --all: a message under 2 minutes old is live" [ "$(row a0000002)" = live ]
check "ls --all: a record whose process is gone is not live" [ "$(row d0000001)" = ended ]
check "ls --all: sub-agent files, temp and scratchpad folders, headless runs and old transcripts are left out" bash -c '! grep -qE "/srv/sub|b000000[123]|f0000001" <<<"$1"' _ "$out"
check "ls --all --tmp: temp, scratchpad and headless rows show; sub-agent files never" [ "$(row b0000001 --tmp)$(row b0000002 --tmp)$(row b0000003 --tmp)$(all --tmp | grep -c /srv/sub)" = endedendedended0 ]
fresh_live_tmp() { tx b0000004 '-1 second' /tmp/x cli "$END"; tx b0000005 '-1 second' /srv/demo sdk-cli "$END"; }
live_tmp() { fresh_live_tmp; [ "$(row b0000004 --tmp)$(row b0000005 --tmp)" = "livelive" ]; }
check "ls --all: live temp and headless runs are left out until --tmp" wait_for 5 'live_tmp && [ -z "$(row b0000004)$(row b0000005)" ]'
check "ls --all --tmp: live temp and headless runs show" wait_for 5 live_tmp
check "ls --all --hours: a wider window shows the older one" [ "$(row f0000001 --hours 48)" = ended ]
check "ls --all: a crss session's transcript is not listed twice" [ -z "$(row "$(sidf p1 | cut -c1-8)" --tmp)" ]
check "ls: without --all there are no extra rows or keys" bash -c "[ \"\$('$C' ls 2>/dev/null | grep -c '^- ')\" = 0 ] && '$C' ls --json 2>/dev/null | jq -e 'all(.[]; has(\"age\") | not)' >/dev/null"
check "ls --all --json: same keys plus age, entry, pid, proc" bash -c "'$C' ls --all --json 2>/dev/null | jq -e '.[] | select(.sid == \"a0000001$X\") | .name == \"-\" and .status == \"live\" and .pid == $LP and .proc == \"idle\" and .entry == \"claude-desktop\" and .age > 17000' >/dev/null"
tx e0000002 '-2 hours' $'/srv/demo\ttab' $'cli\nnewline' "$END"
check "ls --all: a tab or newline in entrypoint/cwd stays in its column" bash -c "'$C' ls --all --json 2>/dev/null | jq -e '.[] | select(.sid == \"e0000002$X\") | .entry == \"cli newline\" and .dir == \"/srv/demo tab\" and (.age | type) == \"number\"' >/dev/null"
check "ls --all --hours 08: a leading zero is a plain number" [ "$(row e0000001 --hours 08)" = ended ]
tx e1000001 '-2 hours' /srv/demo cli "$END"
sleep 300 & TP=$!; echo '{"pid":'"$TP"',"sessionId":"e1000001'"$X"'","status":"idle\tEVIL"}' >"$HOME/.claude/sessions/$TP.json"
out=$("$C" ls --all --json 2>/dev/null)
check "ls --all --json: a tab in a record status stays in its column" bash -c "'$C' ls --all --json 2>/dev/null | jq -e '.[] | select(.sid == \"e1000001$X\") | .dir == \"/srv/demo\" and .entry == \"cli\" and .proc == \"idle EVIL\" and .pid == $TP' >/dev/null"
kill "$TP"; rm -f "$HOME/.claude/sessions/$TP.json"
echo '{"pid":'"$LP"',"sess' >"$HOME/.claude/sessions/0.json" # sorts first; stays for the adopt refusal below
check "ls --all: a half-written session record does not hide the ones after it" [ "$(row a0000001)" = live ]
mv "$HOME/.claude/projects" "$T/link.away"; out=$("$C" ls --all 2>/dev/null); rc=$?; mv "$T/link.away" "$HOME/.claude/projects" # the link itself: find takes a dangling one without error
check "ls --all: no projects folder still lists the crss sessions, exit as plain ls" bash -c '[ "$1" = "$("$3" ls >/dev/null 2>&1; echo $?)" ] && grep -q "^p1 " <<<"$2"' _ "$rc" "$out" "$C"
"$C" ls --all n1 >/dev/null 2>&1; check "ls --all NAME: refused" [ $? = 1 ]
"$C" ls --hours >/dev/null 2>&1; check "ls --hours without a number: refused" [ $? = 1 ]
check "ls --hours and --tmp imply --all" [ "$("$C" ls --hours 48 2>/dev/null | grep -c '^- .* f0000001 ')$("$C" ls --tmp 2>/dev/null | grep -c '^- .* b0000003 ')" = 11 ]
out=$("$C" adopt a0000001 ad0 2>&1); check "adopt: refused while a running claude has the id, pid named" bash -c '[ "$1" = 1 ] && [[ $2 == *"live in pid '"$LP"' (idle)"* ]] && [ ! -e "$CRSS_STATE/ad0.env" ]' _ "$?" "$out"
out=$("$C" adopt 99999999 ad0 2>&1); check "adopt: no such transcript" [ "$?/$out" = "1/crss: adopt: 0 transcripts match 99999999" ]
cp "$Q/c0000001$X.jsonl" "$Q/c0000001${X%1}2.jsonl"; out=$("$C" adopt c0000001 ad0 2>&1); check "adopt: an ambiguous prefix is refused" [ "$?/$out" = "1/crss: adopt: 2 transcripts match c0000001" ]
touch -c "$Q/e0000001$X.jsonl" # earlier ls checks can take longer than the two-minute window
out=$("$C" adopt e0000001 ad0 2>&1); check "adopt: a transcript written to in the last 2 minutes is refused" bash -c '[ "$1" = 1 ] && [[ $2 == *"under 2 minutes ago"* ]] && [ ! -e "$CRSS_STATE/ad0.env" ]' _ "$?" "$out"
touch -d '-10 minutes' "$Q/e0000001$X.jsonl"
BAD="$Q/bad00001-x;touch \$HOME\$(printf '\\057')pwned.jsonl"; tx x '-3 hours' "$T/work" cli "$END" "$BAD"; touch -d '-10 minutes' "$BAD"
out=$("$C" adopt bad00001 ad0 "$T/work" 2>&1); rc=$?; "$C" ls >/dev/null 2>&1; rm -f "$BAD"
check "adopt: a file name that is not a session id is refused and nothing runs from it" bash -c '[ "$1" = 1 ] && [[ $2 == *"not a session id"* ]] && [ ! -e "$CRSS_STATE/ad0.env" ] && [ ! -e "$HOME/pwned" ]' _ "$rc" "$out"
out=$("$C" adopt e0000001 ad0 2>&1); check "adopt: a folder that is gone is refused, DIR offered" bash -c '[ "$1" = 1 ] && [[ $2 == *"no such dir"*"give DIR"* ]] && [ ! -e "$CRSS_STATE/ad0.env" ]' _ "$?" "$out"
out=$(CRSS_BY=boss "$C" adopt e0000001 ad1 "$T/work"); check "adopt: says what it did" grep -qF "ad1: adopted e0000001$X in $(cd "$T/work" && pwd -P)" <<<"$out"
check "adopt: comes up as a crss session" idle ad1
check "adopt: resumes the same conversation id" argq ad1 'index("--remote-control") as $i | .[$i+1]=="--resume" and .[$i+2]=="e0000001'"$X"'"'
check "adopt: ls shows it by name with its title and caller, and no longer as a loose transcript" bash -c "[ \"\$('$C' ls ad1 --json | jq -r '.[0] | .title + \"/\" + .by')\" = 'Desk chat/boss' ] && [ -z \"$(row e0000001 --tmp)\" ]"
out=$("$C" adopt d0000001 ad1 2>&1); check "adopt: a taken NAME is refused" [ "$?/$out" = "1/crss: ad1 already exists" ]
out=$("$C" adopt e0000001 ad2 "$T/work" 2>&1); check "adopt: an id a crss session has is refused" [ "$?/$out" = "1/crss: adopt: e0000001$X is already crss session ad1" ]
# the fake claude starts a second transcript file for the id on its first message, so send comes after the id checks
out=$("$C" send ad1 hello-adopted); check "adopt: crss send reaches it" [ "$out" = delivered ]
tx ad000001 '-4 hours' "$T/work" cli "$END"; touch -d '-10 minutes' "$Q/ad000001$X.jsonl"; "$C" adopt "ad000001$X" ad3 >/dev/null
check "adopt: without DIR the transcript's own folder is used" grep -qxF "DIR=$(printf %q "$(cd "$T/work" && pwd -P)")" "$CRSS_STATE/ad3.env"
kill "$LP" 2>/dev/null
# a caller inside another tmux server must not get its own copy: every command uses the default one.
# Here a private TMUX_TMPDIR holds both servers, and CRSS_TMUX is unset so the real default applies.
mkdir -p "$T/tm"
two() { env -u CRSS_TMUX TMUX_TMPDIR="$T/tm" CRSS_STATE="$T/state2" "$@"; }
dtm() { env -u TMUX TMUX_TMPDIR="$T/tm" tmux "$@"; }
dtm -L other new-session -d -s phone "sleep 600"
inside=$(dtm -L other display-message -p -t phone '#{socket_path},#{pid},0')
two TMUX="$inside" "$C" spawn two1 "$T/work" >/dev/null
check "two servers: a spawn from another server lands on the default one" dtm has-session -t =ah_two1
check "two servers: nothing is created on the caller's server" bash -c '! env -u TMUX TMUX_TMPDIR="$1" tmux -L other has-session -t =ah_two1 2>/dev/null' _ "$T/tm"
check "two servers: the timer's up starts no second copy" [ -z "$(two "$C" up)" ]
two TMUX="$inside" "$C" reap two1 --force >/dev/null
check "two servers: reap from another server closes the session" bash -c '! env -u TMUX TMUX_TMPDIR="$1" tmux has-session -t =ah_two1 2>/dev/null' _ "$T/tm"
# 12-02 incident: claude for a session id still alive under another tmux server must not get a twin
"$C" spawn tw1 "$T/work" >/dev/null; idle tw1; TWS=$(sid tw1)
OLDPID=$(basename "$(grep -l "$TWS" "$HOME"/.claude/sessions/*.json | head -1)" .json)
rm -f "$HOME/.claude/sessions/$OLDPID.json"
tmux -L "$SOCK" kill-session -t =ah_tw1; wait_for 5 '! kill -0 '"$OLDPID"' 2>/dev/null'
tmux -L "$SOCK" kill-server 2>/dev/null
tmux -L "$SOCK-old" new-session -d -s old "exec $T/claude --session-id $TWS"; wait_for 5 'grep -lq "$TWS" "$HOME"/.claude/sessions/*.json'; : >"$FAKE_LOG.args"
"$C" up tw1 2>/dev/null
check "twin guard: up skips a session whose claude lives under another tmux server" bash -c '! tmux -L "$1" has-session -t =ah_tw1 2>/dev/null && [ ! -s "$2.args" ]' _ "$SOCK" "$FAKE_LOG"
tmux -L "$SOCK-old" kill-server 2>/dev/null; rm -f "$HOME/.claude/sessions"/*.json
"$C" up tw1 >/dev/null
check "twin guard: once the old claude is gone, up starts it" wait_for 10 'tmux -L "$SOCK" has-session -t =ah_tw1 2>/dev/null && grep -q "$TWS" "$FAKE_LOG.args"'
# a record naming a live but reused pid (wrong procStart) blocks nothing
tmux -L "$SOCK" kill-session -t =ah_tw1; sleep 1; rm -f "$HOME/.claude/sessions"/*.json
sleep 300 & RP=$!; echo '{"pid":'"$RP"',"sessionId":"'"$TWS"'","procStart":"1"}' >"$HOME/.claude/sessions/$RP.json"
check "live: a record naming a live but reused pid (wrong procStart) is not listed" bash -c '! grep -q "$2" <<<"$(python3 "$1" live)"' _ "$ROOT/scripts/crss-records.py" "$TWS"
"$C" up tw1 >/dev/null
check "twin guard: a live pid with a wrong procStart does not block up" wait_for 10 'tmux -L "$SOCK" has-session -t =ah_tw1 2>/dev/null'
kill "$RP"; rm -f "$HOME/.claude/sessions/$RP.json"
# the loop waits while a foreign copy holds the id, then starts
"$C" spawn tw2 "$T/work" >/dev/null; idle tw2; TWS2=$(sid tw2)
rm -f "$HOME/.claude/sessions/$(basename "$(grep -l "$TWS2" "$HOME"/.claude/sessions/*.json | head -1)" .json).json"
tmux -L "$SOCK" kill-session -t =ah_tw2; sleep 1
tmux -L "$SOCK-old" new-session -d -s old2 "exec $T/claude --session-id $TWS2"; wait_for 5 'grep -lq "$TWS2" "$HOME"/.claude/sessions/*.json'; : >"$FAKE_LOG.args"
tmux -L "$SOCK" new-session -d -s ah_tw2 "$C _loop tw2"; sleep 4
check "twin guard: the loop starts no second copy of a live id" bash -c '[ ! -s "$1.args" ]' _ "$FAKE_LOG"
tmux -L "$SOCK-old" kill-server 2>/dev/null; rm -f "$HOME/.claude/sessions"/*.json
check "twin guard: the loop starts it once the old claude is gone" wait_for 15 'grep -q "$TWS2" "$FAKE_LOG.args"'
# 12. restart with a down session first must still see the later ones restart
"$C" spawn rs1 "$T/work" >/dev/null; "$C" spawn rs2 "$T/work" >/dev/null; idle rs1; idle rs2
"$C" send rs2 hi >/dev/null; idle rs2 # the fake draws its input box only once it has read input
tmux -L "$SOCK" kill-session -t =ah_rs1
out=$("$C" restart rs1 rs2 2>&1); rc=$?
check "restart: a down session in the list does not fail the later ones" bash -c '[ "$1" = 0 ] && grep -qE "^rs2: [0-9]+ -> [0-9]+" <<<"$2"' _ "$rc" "$out"
# 13. up: a lost new-session race or one failed start must not leave the rest down
US=$T/state-up; mkdir -p "$US"
for n in ua ub uc; do printf 'DIR=%q\nSID=%s\nARGS=()\nENVS=()\n' "$T/work" "$(cat /proc/sys/kernel/random/uuid)" >"$US/$n.env"; done
upx() { local n; for n in ua ub uc; do tmux -L "$SOCK" kill-session -t "=ah_$n" 2>/dev/null; done; }
printf '#!/bin/sh\ncase "$1 $*" in new-session*"-s ah_ua "*) tmux -L %s new-session -d -s ah_ua "sleep 60";; esac\nexec tmux -L %s "$@"\n' "$SOCK" "$SOCK" >"$T/tmux-race"
printf '#!/bin/sh\ncase "$1 $*" in new-session*"-s ah_ua "*) exit 1;; esac\nexec tmux -L %s "$@"\n' "$SOCK" >"$T/tmux-fail"
chmod +x "$T/tmux-race" "$T/tmux-fail"
CRSS_STATE=$US CRSS_TMUX=$T/tmux-race "$C" up >/dev/null 2>&1; rc=$?
check "up: a session another starter made first does not stop the rest" bash -c '[ "$1" = 0 ] && for n in ua ub uc; do tmux -L "$2" has-session -t "=ah_$n" || exit 1; done' _ "$rc" "$SOCK"
upx
out=$(CRSS_STATE=$US CRSS_TMUX=$T/tmux-fail "$C" up 2>&1); rc=$?
check "up: a failed start is named, the rest start, exit 1" bash -c '[ "$1" = 1 ] && grep -qx "ua: not started" <<<"$2" && tmux -L "$3" has-session -t =ah_ub && tmux -L "$3" has-session -t =ah_uc' _ "$rc" "$out" "$SOCK"
upx
exit $F
