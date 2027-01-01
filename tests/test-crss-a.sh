#!/usr/bin/env bash
# End-to-end test, part 1: naming/titles, BY, broken env.
set -uo pipefail
# shellcheck disable=SC1091
# shellcheck source=tests/lib/crss-test-setup.sh
. "$(dirname "$0")/lib/crss-test-setup.sh"
# 5. naming: Claude titles by default, plain on request, --title only on the first launch; peek, wait, filters
export CRSS_POLL=1
tj() { "$C" ls --json | jq -r --arg n "$1" '.[]|select(.name==$n)|.title'; }
"$C" spawn n1 "$T/work" >/dev/null; idle n1
check "names auto: bare --remote-control then --session-id, no -n" argq n1 'index("--remote-control") as $i | .[$i+1]=="--session-id" and index("-n")==null'
check "names auto: env file says so" grep -qx NAMES=auto "$CRSS_STATE/n1.env"
CRSS_NAMES=plain "$C" spawn n2 "$T/work" >/dev/null; idle n2
check "names plain: ah-N flags" argq n2 'index("--remote-control") as $i | .[$i+1]=="ah-n2" and .[$i+2]=="-n" and .[$i+3]=="ah-n2"'
printf 'DIR=%q\nSID=%s\nARGS=()\nENVS=()\n' "$T/work" "$(cat /proc/sys/kernel/random/uuid)" >"$CRSS_STATE/n3.env"; "$C" up n3 >/dev/null; idle n3
check "env file without NAMES: ah-N flags" argq n3 'index("--remote-control") as $i | .[$i+1]=="ah-n3" and .[$i+2]=="-n" and .[$i+3]=="ah-n3"'
"$C" spawn n4 "$T/work" --title "Fix the thing" --effort high >/dev/null; idle n4
check "--title: first launch names the session" argq n4 'index("--remote-control") as $i | .[$i+1]=="Fix the thing" and .[$i+2]=="-n" and .[$i+3]=="Fix the thing" and (index("--effort") as $e | .[$e+1]=="high")'
"$C" send n4 hi >/dev/null; idle n4; "$C" restart n4 >/dev/null
check "--title: resume uses the bare flag" argq n4 'index("--remote-control") as $i | .[$i+1]=="--resume" and index("-n")==null'
check "ls title: falls back to the spawn title" [ "$(tj n4)" = "Fix the thing" ]
printf 'DIR=%q\nSID=%s\nTITLE=%q\n' "$T/work" "$(cat /proc/sys/kernel/random/uuid)" $'Bad\nTitle\tTab' >"$CRSS_STATE/tb.env"
check "ls title: a missing transcript sanitizes the fallback" bash -c '[ "$('"$C"' ls tb --json | jq length)" = 1 ] && [ "$('"$C"' ls tb --json | jq -r ".[0].title")" = "Bad Title Tab" ]'
check "ls: a fallback title stays on one plain row" [ "$(wc -l < <("$C" ls tb))" = 1 ]
rm -f "$CRSS_STATE/tb.env"
"$C" spawn cm1 "$T/work" --code-mode --title "Worker bee" >/dev/null; idle cm1
cmv() { grep -F "$(sidf "$1")" "$FAKE_LOG.cm" | tail -1 | cut -c1-1; } # NAME: CODE_MODE value the last launch saw
check "code-mode: no --remote-control, -n title, session id kept" argq cm1 'index("--remote-control")==null and (index("-n") as $i | .[$i+1]=="Worker bee") and index("--session-id")!=null'
check "code-mode: env var set, state file remembers" bash -c "[ \"\$(echo $(cmv cm1))\" = 1 ] && grep -qx CODE_MODE=1 '$CRSS_STATE/cm1.env'"
"$C" send cm1 hi >/dev/null; idle cm1; "$C" restart cm1 >/dev/null
check "code-mode: resume keeps it" wait_for 10 '[ "$(grep -cF "$(sidf cm1)" "$FAKE_LOG.cm")" -ge 2 ] && [ "$(cmv cm1)" = 1 ]'
check "code-mode: resume has no --remote-control" argq cm1 'index("--remote-control")==null and index("--resume")!=null and index("-n")==null'
printf 'CRSS_REMOTE_CONTROL=0\n' >"$T/private.env"
CRSS_CONFIG=$T/private.env "$C" spawn rc1 "$T/work" --title "Quiet one" >/dev/null; idle rc1
check "CRSS_REMOTE_CONTROL=0: no --remote-control, -n title, session id kept" argq rc1 'index("--remote-control")==null and (index("-n") as $i | .[$i+1]=="Quiet one") and index("--session-id")!=null'
check "CRSS_REMOTE_CONTROL=0: does not switch Code Mode on" [ "$(cmv rc1)" != 1 ]
CRSS_CONFIG=$T/private.env CRSS_NAMES=plain "$C" spawn rc2 "$T/work" >/dev/null; idle rc2
check "CRSS_REMOTE_CONTROL=0: plain names keep ah-N" argq rc2 'index("--remote-control")==null and (index("-n") as $i | .[$i+1]=="ah-rc2")'
check "code-mode: ls marks it" grep -qF "[code-mode]" <("$C" ls cm1)
check "no code-mode: a row listed after a code-mode one has no marker" [ -z "$("$C" ls | grep '^n1 ' | grep code-mode)" ]
"$C" spawn cm2 "$T/work" --code-mode >/dev/null; idle cm2
check "code-mode: no title still shows the placeholder" grep -qE ' - \[code-mode\]$' <("$C" ls cm2)
check "no code-mode: env var not set" bash -c "[ \"$(cmv n1)\" != 1 ] && [ -n \"$(cmv n1)\" ]"
S1=$(sidf n1); mkdir -p "$HOME/.claude/projects/p"
echo '{"type":"ai-title","aiTitle":"Tmux session naming schemes","sessionId":"'"$S1"'"}' >>"$HOME/.claude/projects/p/$S1.jsonl"
check "ls title: ai-title shows" [ "$(tj n1)" = "Tmux session naming schemes" ]
echo '{"type":"custom-title","customTitle":"Fleet naming study","sessionId":"'"$S1"'"}' >>"$HOME/.claude/projects/p/$S1.jsonl"
check "ls title: custom-title wins" [ "$(tj n1)" = "Fleet naming study" ]
{ printf '%s\n' '{"type":"custom-title","customTitle":"Long memory"}'; for _ in $(seq 500); do printf '%s\n' '{"type":"user","message":{"content":"x"}}'; done; } >"$T/long.jsonl"
check "title: a custom title more than 400 lines back is still found" [ "$(python3 "$ROOT/scripts/crss-records.py" title "$T/long.jsonl")" = "Long memory" ]
out=$("$C" ls n1); check "ls NAME: one row, title last" bash -c "[ \"\$(wc -l <<<'$out')\" = 1 ] && [[ '$out' == n1\ *'Fleet naming study' ]]"
# 5b. BY: who started a session, as the NAME of a crss session, a transcript title, or the raw value
byj() { "$C" ls "$1" --json | jq -r '.[0].by'; }
CLAUDE_CODE_SESSION_ID=$S1 "$C" spawn by1 "$T/work" >/dev/null; idle by1
check "by: caller's conversation id that is a crss session shows its NAME" [ "$(byj by1)" = n1 ]
CRSS_BY=x "$C" spawn by2 "$T/work" >/dev/null; idle by2
check "by: CRSS_BY overrides" [ "$(byj by2)" = x ]
CRSS_BY=x CLAUDE_CODE_SESSION_ID=$S1 "$C" spawn by3 "$T/work" >/dev/null
check "by: CRSS_BY beats the conversation id" [ "$(byj by3)" = x ]
"$C" spawn by4 "$T/work" >/dev/null; idle by4
check "by: nothing recorded shows empty, no BY line" bash -c "[ -z \"\$('$C' ls by4 --json | jq -r '.[0].by')\" ] && ! grep -q ^BY= '$CRSS_STATE/by4.env'"
echo '{"type":"custom-title","customTitle":"Outside caller","sessionId":"zz-1"}' >"$HOME/.claude/projects/p/zz-1.jsonl"
CRSS_BY=zz-1 "$C" spawn by5 "$T/work" >/dev/null; idle by5
check "by: a transcript title when the id is not a crss session" [ "$(byj by5)" = "Outside caller" ]
echo '0::/user.slice/user-1.slice/app.slice/nightly-job.service' >"$T/cg"; CRSS_CGROUP=$T/cg "$C" spawn by6 "$T/work" >/dev/null
check "by: the systemd unit when a timer spawns it" [ "$(byj by6)" = nightly-job.service ]
echo '0::/user.slice/user-1.slice/session-7.scope' >"$T/cg"; CRSS_CGROUP=$T/cg "$C" spawn by7 "$T/work" >/dev/null
check "by: a login shell (a scope, not a unit) records nothing" bash -c "! grep -q ^BY= '$CRSS_STATE/by7.env'"
"$C" send by1 hi >/dev/null; idle by1; "$C" restart by1 >/dev/null
check "by: restart keeps it" [ "$(byj by1)" = n1 ]
out=$("$C" ls by1 by2); check "by: plain ls rows are unchanged (no caller column)" bash -c "[[ '$out' != *@* && '$out' != *$'\t'* ]]"
CRSS_BY=-n "$C" spawn by8 "$T/work" >/dev/null; check "by: a value that looks like an echo flag is shown as is" [ "$(byj by8)" = -n ]
tmux -L "$SOCK" new-session -d -s ah_pk -x 80 -y 20 "echo peekmark-xyz; sleep 600"
check "peek: header and pane text" wait_for 10 '[[ "$("$C" peek pk 5)" == "pk "*peekmark-xyz* ]]'
tmux -L "$SOCK" new-session -d -s ah_pkg -x 80 -y 20 "printf '\033[2mdim output\033[0m\n\033[39m❯ typed\033[0m\n\033[39m❯ \033[7ms\033[0;2muggested \033[0m\n\033[2m  wrapped\033[0m\n───\nafter\n'; sleep 600"
check "peek: a suggested reply is left out, typed and other dim text stay" wait_for 10 'o=$("$C" peek pkg 5); [[ $o == *"dim output"*"❯ typed"*after* && $o != *uggested* && $o != *wrapped* && $o != *$'"'\\033'"'* ]]'
# shellcheck disable=SC2059 # codes in the format
pane() { [ "$(printf "$1\n───\n" | python3 "$ROOT/scripts/crss-records.py" pane)" = "$(printf "$2\n───")" ]; }
check "pane: a wrapped suggestion goes, indented or recoloured" pane 'x\n❯ \033[2mrun\033[38;5;123m the\033[0m\n  \033[2mtests\033[0m' 'x\n❯ \n  '
check "pane: a colour that ends in 2 is not dim" pane '❯ \033[38;5;2mtyped\033[0m' '❯ typed'
check "pane: dim switched off in the same code" pane '❯ \033[2;22mtyped\033[0m' '❯ typed'
check "pane: typed text after a dim prompt stays" pane '\033[2m❯\033[0m typed' '❯ typed'
check "pane: a line dimmed from its prompt on stays" pane '\033[2m❯ typed\033[0m' '❯ typed'
check "pane: DCS, other escapes and C1 CSI are stripped" pane 'a\033P0;0;0qpayload\033\\b\033(Bc\0337d\302\23331me' 'abcde'
"$C" peek nosuch 2>/dev/null; check "peek: unknown session refused with 2" [ $? = 2 ]
out=$("$C" wait n1); check "wait: idle session returns 0" [ $? = 0 ]
check "wait: prints NAME STATUS" [ "$out" = "n1 idle" ]
cat >"$T/bin/bus" <<'SH'
#!/usr/bin/env bash
printf '%s\n' "$*" >>"$FAKE_LOG.bus"
SH
chmod +x "$T/bin/bus"; rm -f "$FAKE_LOG.bus"
PATH="$T/bin:$PATH" "$C" wait n1 --notify my-box >/dev/null; rc=$?
check "wait --notify: one bus line to the mailbox on idle" bash -c '[ "$1" = 0 ] && [ "$(wc -l <"$2")" = 1 ] && [ "$(sed -n 1p "$2")" = "post my-box n1 idle" ]' _ "$rc" "$FAKE_LOG.bus"
"$C" spawn w1 "$T/work" >/dev/null; "$C" wait w1 --timeout 30 >/dev/null
check "wait: after spawn, not before the session record exists" bash -c "grep -lq '$(sidf w1)' '$HOME'/.claude/sessions/*.json"
out=$("$C" send w1 --help 2>&1); rc=$?; check "send: a lone --help is usage, nothing typed" [ "$rc/${out##*; }" = "2/nothing sent" ]
"$C" send w1 --expect-identity x --help >/dev/null 2>&1; check "send: --help after a flag is text, and is typed" [ $? = 0 ]; idle w1
"$C" send w1 work >/dev/null; "$C" wait w1 --timeout 1 >/dev/null; check "wait: --timeout on a busy session exits 1" [ $? = 1 ]
out=$("$C" spawn --help); check "spawn --help: exit 0, not a bad-name error" [ $? = 0 ]
check "spawn --help: usage text" grep -q 'crss spawn NAME DIR' <<<"$out"
"$C" wait >/dev/null 2>&1; check "wait: no names is a usage error" [ $? = 2 ]
"$C" send w1 work >/dev/null; timeout 10 "$C" wait w1 --timeout 5m >/dev/null 2>&1
check "wait: a non-numeric --timeout is a usage error, not an endless poll" [ $? = 2 ]
echo brief >"$T/b"; "$C" spawn b1 "$T/work" --brief "$T/b" >/dev/null; idle b1
check "spawn: env file is private" [ "$(stat -c %a "$CRSS_STATE/b1.env")" = 600 ]
check "spawn: brief copy is private" [ "$(stat -c %a "$CRSS_STATE/b1.brief")" = 600 ]
printf '%s\n' '--definitely-not-a-flag' >"$T/b2"; "$C" spawn b2 "$T/work" --brief "$T/b2" >/dev/null; idle b2
check "spawn: a brief starting with - is a prompt, not an option" argq b2 'index("--") as $i | .[$i+1] == "--definitely-not-a-flag"'
mkdir -p "$T/bin"
cat >"$T/bin/swarm" <<'SH'
#!/usr/bin/env bash
printf '%s\n' "$*" >>"$FAKE_LOG.swarm"
case ${1:-} in
  add) cat >"$FAKE_LOG.brief"; echo "queued ${4:-}";;
  notify) echo "watch ${3:-} -> ${5:-}";;
  wait) echo "{\"id\":\"${2:-}\",\"state\":\"ok\"}";;
  ls) [ "$*" = "ls --json" ] || { echo "swarm: error: unrecognized arguments" >&2; exit 2; } # as the real one: no names
    echo '[{"id":"sw9","lane":"any","state":"queued","by":"wren-owner-1221"},{"id":"sw8","lane":"any","state":"ok","by":"x"}]';;
  peek) echo "peek ${2:-}";;
  send) echo "sent ${2:-} ${*:3}";;
  reap) echo "reaped ${2:-}";;
esac
SH
chmod +x "$T/bin/swarm"
SWARM=$T/bin/swarm; rm -f "$FAKE_LOG.swarm"
printf 'Do the thing and report back.\n' >"$T/brief-swarm"
printf 'cwd: %s\nlane: any\nsource: orch1\n\nDo the thing and report back.\n' "$(cd "$T/work" && pwd -P)" >"$T/brief.want"
out=$(CRSS_SWARM=$SWARM CRSS_BY=orch1 "$C" spawn sw1 "$T/work" --via-swarm --brief "$T/brief-swarm")
check "spawn --via-swarm: brief, source, wake and async add" bash -c '[[ $1 = "queued sw1" && ! -e "$2/sw1.env" ]] && cmp -s "$3" "$4" && ! grep -q "^wait " "$5" && [[ $(sed -n "1,2p" "$5") = $'"'"'add /dev/stdin --id sw1\nnotify add sw1 --to orch1'"'"' ]]' _ "$out" "$CRSS_STATE" "$FAKE_LOG.brief" "$T/brief.want" "$FAKE_LOG.swarm"
out=$(CRSS_SWARM=$SWARM CRSS_BY=orch1 "$C" spawn sw2 "$T/work" --via-swarm --lane deepseek --wait --brief "$T/brief-swarm")
check "spawn --via-swarm --wait and ls/peek/wait/send delegate to swarm" bash -c '[[ $1 == *"\"id\":\"sw2\""* ]] && grep -qx "wait sw2 --json" "$2" && grep -q "^lane: deepseek" "$3" && [[ $(CRSS_SWARM=$5 "$4" ls sw9) = "sw9  queued  swarm:any  wren-owner-1221" && $(CRSS_SWARM=$5 "$4" peek sw9 5) = "peek sw9" && $(CRSS_SWARM=$5 "$4" send sw9 hello there) = "sent sw9 hello there" && $(CRSS_SWARM=$5 "$4" wait sw9 --timeout 10) == *"\"id\":\"sw9\""* ]]' _ "$out" "$FAKE_LOG.swarm" "$FAKE_LOG.brief" "$C" "$SWARM"
for order in "--file $T/brief-swarm --expect-identity x --key k" "--expect-identity x --file $T/brief-swarm --key k"; do
  rm -f "$FAKE_LOG.swarm"
  # shellcheck disable=SC2086 # the two flag orders are fixed words with paths
  out=$(CRSS_SWARM=$SWARM "$C" send sw9 $order 2>&1); rc=$?
  check "send --key: a keyed send is not delegated to swarm ($order)" bash -c '[ "$1" = 2 ] && [ ! -s "$2" ] && [[ $3 == *"no such session"* ]]' _ "$rc" "$FAKE_LOG.swarm" "$out"
done
uuid=0b9c1f2e-1111-4222-8333-944455556666; echo "SID=$uuid" >"$CRSS_STATE/orch9.env"; rm -f "$FAKE_LOG.swarm"
CRSS_SWARM=$SWARM CLAUDE_CODE_SESSION_ID=$uuid "$C" spawn sw3 "$T/work" --via-swarm --brief "$T/brief-swarm" >/dev/null
out=$(CRSS_SWARM=$SWARM "$C" reap sw9 --why 'operator: done')
check "reap: a swarm job drops through swarm reap" bash -c '[[ $1 = "reaped sw9" ]] && grep -qx "reap sw9 --why operator: done" "$2"' _ "$out" "$FAKE_LOG.swarm"
out=$(CRSS_SWARM=$SWARM "$C" ls wren-owner-1221 2>&1); rc=$?
check "swarm_job: a name only in by is not a swarm job" bash -c '[ "$1" = 2 ] && grep -q "no such session" <<<"$2"' _ "$rc" "$out"
out=$(CRSS_SWARM=$SWARM "$C" ls sw9 zz-nope --json 2>"$T/ls.err"); rc=$?
check "ls: a swarm job prints its own row only, and an unknown name beside it is named" bash -c '[ "$1" = 2 ] && [ "$(jq -r "map(.id) | join(\",\")" <<<"$2")" = sw9 ] && grep -q "no such session: zz-nope" "$3"' _ "$rc" "$out" "$T/ls.err"
out=$(CRSS_SWARM=$SWARM "$C" suggest sw9 2>&1); rc=$?
check "suggest: a swarm job has none, and swarm is not asked for any" bash -c '[ "$1" = 1 ] && [[ $2 == "crss: sw9 is a swarm job"* ]] && ! grep -q suggest "$3"' _ "$rc" "$out" "$FAKE_LOG.swarm"
CRSS_SWARM=$SWARM "$C" ls sw9 --json >/dev/full 2>/dev/null; rc=$?; CRSS_SWARM=$SWARM "$C" ls sw9 >/dev/full 2>/dev/null
check "ls: a failed write of a swarm job's row is not exit 0" [ "$rc/$?" = 3/3 ]
check "spawn --via-swarm: a conversation id is registered as its session name" bash -c 'grep -qx "notify add sw3 --to orch9" "$1" && grep -qx "source: orch9" "$2"' _ "$FAKE_LOG.swarm" "$FAKE_LOG.brief"
out=$(CRSS_SWARM=$SWARM CRSS_BY=orch1 "$C" spawn sw4 "$T/work" --via-swarm -- inline task after --)
check "spawn --via-swarm: task after -- becomes the brief body" bash -c '[[ $1 == queued* ]] && grep -qx "inline task after --" "$2" && ! grep -q "^source: $" "$2"' _ "$out" "$FAKE_LOG.brief"
rm -f "$CRSS_STATE/orch9.env"
mkdir -p "$T/bin-sw"; printf '#!/bin/sh\necho "$*" >>"$FAKE_LOG.swbus"\n' >"$T/bin-sw/bus"; chmod +x "$T/bin-sw/bus"; rm -f "$FAKE_LOG.swbus"
PATH="$T/bin-sw:$PATH" CRSS_SWARM=$SWARM "$C" wait sw9 --notify my-box >/dev/null
check "wait --notify: a swarm job posts one bus line" grep -q "^post my-box sw9 " "$FAKE_LOG.swbus"
check "bus mirror: unregistered swarm recipient is not mirrored" bash -c '! grep -q "^BUS|post|sw9|" "$1"' _ "$BUSLOG"
"$C" wait b1 --timeout 3 >/dev/null; check "wait: idle before the brief landed is not done" [ $? = 1 ]
echo '{}' >"$HOME/.claude/projects/p/$(sidf b1).jsonl"; "$C" wait b1 --timeout 10 >/dev/null
check "wait: done once the brief has a transcript" [ $? = 0 ]
out=$("$C" spawn n5 "$T/work" --title 2>&1); check "spawn: a flag without its value is named" grep -q 'needs a value' <<<"$out"
out=$("$C" spawn n5 "$T/work" --title --x 2>&1); check "spawn: a title starting with - is refused" grep -q 'cannot start' <<<"$out"
"$C" ls --jsno >/dev/null 2>&1; check "ls: unknown option is an error" [ $? = 1 ]
echo '{"type":"ai-title","aiTit' >>"$HOME/.claude/projects/p/$S1.jsonl"
check "ls title: a half-written last line does not lose the title" [ "$(tj n1)" = "Fleet naming study" ]
idle n1; out=$("$C" send n1 "/rename Night shift"); check "send /rename: confirmed by the new title, status stays idle" [ "$out" = delivered ]
check "send /rename: ls shows the new title" [ "$(tj n1)" = "Night shift" ]
out=$("$C" send n1 "/rename   Padded shift  "); check "send /rename: a padded title is confirmed trimmed" [ "$out" = delivered ]
S1=$(sidf n1); out=$("$C" send n1 "/clear"); check "send /clear: confirmed by the new session id" [ "$out" = delivered ]
check "send /clear: the env file follows the new id" bash -c "[ '$(sidf n1)' != '$S1' ] && grep -lq '$(sidf n1)' '$HOME'/.claude/sessions/*.json"
S1=$(sidf n1); tmux -L "$SOCK" send-keys -t =ah_n1: /clear Enter; wait_for 5 '! grep -lq "$S1" "$HOME"/.claude/sessions/*.json'
out=$("$C" send n1 "/rename After clear"); check "send /rename: confirmed after a /clear crss did not see" [ "$out" = delivered ]
check "send /rename after /clear: ls shows the new title" [ "$(tj n1)" = "After clear" ]
# 5a. /clear then /exit or kill -9 before the next up timer: the env id follows the live record
relaunched() { [ "$(wc -l <"$FAKE_LOG.args")" -gt "$1" ] && grep -qF "\"--resume\", \"$2\"" <<<"$(tail -1 "$FAKE_LOG.args")"; }
"$C" spawn cb1 "$T/work" >/dev/null; idle cb1
old=$(sidf cb1)
tmux -L "$SOCK" send-keys -t =ah_cb1: old Enter
wait_for 5 "grep -qxF '\"old\"' '$FAKE_LOG'"
tmux -L "$SOCK" send-keys -t =ah_cb1: /clear Enter
check "sid poll: env id follows an in-TUI /clear before the next up" wait_for 10 "[ \"\$(sidf cb1)\" != '$old' ]"
new=$(sidf cb1); [ "$new" != "$old" ] || new=none
tmux -L "$SOCK" send-keys -t =ah_cb1: newwork Enter
wait_for 5 "[ -f '$HOME/.claude/projects/p/$new.jsonl' ]"
lines=$(wc -l <"$FAKE_LOG.args")
tmux -L "$SOCK" send-keys -t =ah_cb1: /exit Enter
check "sid poll: /exit relaunches with --resume on the new id" wait_for 20 "relaunched $lines $new"
idle cb1
pid=$(for f in "$HOME"/.claude/sessions/*.json; do p=$(jq -r --arg s "$new" 'select(.sessionId==$s)|.pid' "$f" 2>/dev/null); [ -n "$p" ] && kill -0 "$p" 2>/dev/null && echo "$p"; done | head -1)
old2=$(sidf cb1)
tmux -L "$SOCK" send-keys -t =ah_cb1: /clear Enter
check "sid poll: env id follows /clear after relaunch" wait_for 10 "[ \"\$(sidf cb1)\" != '$old2' ]"
new2=$(sidf cb1); [ "$new2" != "$old2" ] || new2=none
tmux -L "$SOCK" send-keys -t =ah_cb1: newwork2 Enter
wait_for 5 "[ -f '$HOME/.claude/projects/p/$new2.jsonl' ]"
lines=$(wc -l <"$FAKE_LOG.args")
kill -9 "$pid"
check "sid poll: kill -9 relaunches with --resume on the new id" wait_for 20 "relaunched $lines $new2"
out=$("$C" wait nosuch n1 --timeout 20 2>&1); check "wait: unknown session refused with 2, not reported down" [ "$?/$out" = "2/crss: no such session: nosuch" ]
out=$("$C" ls nosuch 2>&1); check "ls NAME: an unknown name is named, exit 2" [ "$?/$out" = "2/crss: no such session: nosuch" ]
out=$("$C" ls n1 nosuch 2>/dev/null); check "ls NAME...: known rows still print beside an unknown name" [ "$?/${out%% *}" = "2/n1" ]
check "ls --json NAME: an unknown name gives [] and exit 2" [ "$("$C" ls --json nosuch 2>/dev/null; echo $?)" = "[]
2" ]
printf '#!/bin/sh\ntouch "%s"\nexec "%s" "$@"\n' "$T/via-config" "$T/claude" >"$T/claude2"; chmod +x "$T/claude2"
echo "CRSS_CLAUDE=$T/claude2" >"$T/cfg2"; CRSS_CONFIG=$T/cfg2 "$C" spawn c1 "$T/work" >/dev/null; idle c1
check "up: the pane loop reads the caller's CRSS_CONFIG" [ -e "$T/via-config" ]
# 5b. CRSS_MODEL: the host default when a spawn names no model, and never a second --model
models() { jq -c '[range(length) as $i | if .[$i]=="--model" then .[$i+1] elif (.[$i]|startswith("--model=")) then .[$i] else empty end]' <<<"$(argv "$1")"; }
model_is() { idle "$1"; [ "$(models "$1")" = "$2" ]; } # NAME JSON-LIST
echo 'CRSS_MODEL=sonnet' >"$T/cfgm"
CRSS_CONFIG=$T/cfgm "$C" spawn m1 "$T/work" >/dev/null; check "CRSS_MODEL (crss.env): used without --model" model_is m1 '["sonnet"]'
CRSS_MODEL=sonnet "$C" spawn m2 "$T/work" --model opus >/dev/null; check "CRSS_MODEL: --model wins" model_is m2 '["opus"]'
CRSS_MODEL=sonnet "$C" spawn m3 "$T/work" -- --model haiku >/dev/null; check "CRSS_MODEL: --model after -- wins" model_is m3 '["haiku"]'
CRSS_MODEL=sonnet "$C" spawn m4 "$T/work" --model opus -- --model=haiku >/dev/null; check "--model twice: after -- wins, one flag" model_is m4 '["--model=haiku"]'
echo 'CRSS_DEFAULT_ARGS="--model fable --verbose"; CRSS_MODEL=sonnet' >"$T/cfgd"
CRSS_CONFIG=$T/cfgd "$C" spawn m5 "$T/work" >/dev/null; check "CRSS_DEFAULT_ARGS --model beats CRSS_MODEL" model_is m5 '["fable"]'
CRSS_CONFIG=$T/cfgd "$C" spawn m6 "$T/work" --model opus >/dev/null; check "--model replaces the CRSS_DEFAULT_ARGS one" model_is m6 '["opus"]'
check "--model replaces: other default args kept" argq m6 'index("--verbose")!=null'
ns() { local o; o=$("$T/bin/new-session" proj workspace --alias "$1" "${@:2}"); o=${o%%$'\n'*}; echo "${o#SESSION=ah_}"; }
n=$(ns ma); check "new-session untiered, no CRSS_MODEL: opus" model_is "$n" '["claude-opus-5-5"]'
n=$(CRSS_CONFIG=$T/cfgm ns mb); check "new-session untiered: CRSS_MODEL from crss.env" model_is "$n" '["sonnet"]'
check "new-session: no --effort for a non-opus default" argq "$n" 'index("--effort")==null'
n=$(CRSS_MODEL=sonnet CLAUDE_SESSION_MODEL=haiku ns mc); check "new-session: CLAUDE_SESSION_MODEL overrides CRSS_MODEL" model_is "$n" '["haiku"]'
n=$(CRSS_MODEL=opus ns md --tier heavy); check "new-session heavy: tier model kept" model_is "$n" '["sonnet"]'
check "new-session heavy: advisor unchanged" argq "$n" 'index("--advisor") as $i | .[$i+1]=="claude-opus-5-5"'
echo 'garbage (' >>"$CRSS_STATE/n1.env"; out=$("$C" send n1 hi 2>/dev/null); check "send: a broken env file does not turn a delivered send into a refusal" [ "$?/$out" = 0/delivered ]
out=$("$C" ls n1 2>&1); check "ls NAME: a broken env file is not also called no such session" bash -c '[[ $1 == *"n1: bad env file, skipped"* && $1 != *"no such session"* ]]' _ "$out"
exit $F
