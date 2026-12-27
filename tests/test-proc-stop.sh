#!/usr/bin/env bash
# Stop hook, process half: blocks on this session's own leftover servers/render workers/Chrome (fixture /proc tree).
set -u
# shellcheck disable=SC1090,SC1091
. "$(dirname "$0")/lib/no-live-model.sh"
H="$(cd "$(dirname "$0")/.." && pwd)/hooks/guards/end-turn.py"
export END_TURN_CONFIG=/dev/null END_TURN_SESSION=
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
export CRSS_PROC_ROOT="$T/proc" CLAUDE_PID=10; mkdir -p "$T/proc"
mk() { # pid ppid comm tag(me|other|-) argv...
  local d="$T/proc/$1" p=$2 c=$3 g=$4; shift 4; mkdir -p "$d"
  echo "$1 ($c) S $p 0" >"$d/stat"; echo "$c" >"$d/comm"; printf '%s\0' "$@" >"$d/cmdline"
  case $g in me) printf 'CLAUDE_CODE_SESSION_ID=S1\0' ;; other) printf 'CLAUDE_CODE_SESSION_ID=S2\0' ;; *) printf 'X=1\0' ;; esac >"$d/environ"
}
mk 10 1 claude me claude
fail=0
chk() { # name want(block|quiet) pid-substring [last message]
  out=$(printf '{"session_id":"S1","transcript_path":"%s","stop_hook_active":%s,"last_assistant_message":"%s"}' "$T/t.jsonl" "${ACTIVE:-false}" "${4:-done}" | python3 "$H")
  case "$2:$out" in
    block:*"${3:-}"*kill*) ;;
    quiet:) ;;
    *) echo "FAIL $1: got '$out'"; fail=1 ;;
  esac
}
: >"$T/t.jsonl"
mk 20 1 python3 me python3 -m http.server 8765;           chk orphan-http block 20
mk 4242 1 python3 me python3 -m http.server 8765; chk bullet-waiting-block block 4242 "Report:\n- Waiting on operator review of PR 300\nAll merged."; rm -rf "$T/proc/4242"
mk 20 1 python3 other python3 -m http.server 8765;        chk other-session quiet
mk 30 10 node me node /x/mcp-remote http://h;             mk 31 30 chrome me chrome --x; chk mcp-quiet quiet
mk 40 1 node me node render.js --workers 2;               mk 41 40 chrome - chrome --headless; chk node-chrome block 40
case $out in *41*) echo "FAIL chrome pid listed"; fail=1 ;; esac
mk 40 1 python3 me python3 train.py;                      mk 41 1 node me node server-ish.js; chk plain quiet
mk 50 1 python3 me python3 shot.py;                       mk 51 50 chrome - chrome --headless; chk py-chrome block 50
mk 51 50 chrome - chrome --type=renderer;                 chk helper-only quiet
mk 53 50 chrome-headless-shell me chrome-headless-shell --headless; chk shell-main block 53; rm -rf "$T/proc/53"
# live 12-14: `google-chrome --headless &` leaves Chrome main untagged with its shell gone; its `cat` helpers keep the tag
mk 60 1 chrome - "chrome --headless=new --no-first-run"; mk 61 60 cat me cat; chk orphan-chrome block 60  # one-string argv, as live Chrome shows it
mk 62 60 chrome - "chrome --type=renderer --lang=en";                          chk joined-helper-not-charged block 60
mk 61 60 cat other cat;                                   chk orphan-chrome-other quiet
mk 80 1 node me node x.js; mk 81 80 chrome other chrome --headless; chk foreign-chrome quiet; rm -rf "$T/proc/80" "$T/proc/81"
# a nested claude inherits our tag; its own shell is foreign: its Chrome is not ours to kill
mk 82 1 claude me claude --resume; mk 83 82 bash other bash; mk 84 83 chrome - chrome --headless; chk nested-claude-chrome quiet; rm -rf "$T/proc/82" "$T/proc/83" "$T/proc/84"
rm -rf "$T/proc/50" "$T/proc/51" "$T/proc/60" "$T/proc/61" "$T/proc/62"; mk 20 1 python3 me python3 -m http.server 8765
chk keep quiet x "The render is kept running on purpose until 06:00Z."
chk stopped-block block 20 "Done. I stopped the server; nothing is running."
chk keeping-block block 20 "Keeping the tests green."
# review 12-14: a sign-in ask split across text blocks keeps the session's server too
for x in "Please sign in." "I will resume after that."; do printf '{"type":"assistant","message":{"content":[{"type":"text","text":"%s"}]}}\n' "$x"; done >"$T/t.jsonl"
chk split-wait-quiet quiet x "I will resume after that."
: >"$T/t.jsonl"
ACTIVE=true chk refire quiet x
printf '{"message":{"content":[{"type":"tool_use","name":"mcp__claude-in-chrome__tabs_create_mcp"}]}}\n' >"$T/t.jsonl"
chk both block 20; case $out in *"close your Chrome tabs"*"20 python3"*) ;; *) echo "FAIL both: '$out'"; fail=1 ;; esac
[ "$(printf %s "$out" | wc -l)" = 0 ] || { echo "FAIL both: not one line"; fail=1; }
# review 12-14: a broken /proc scan must not cost the tab block (no /proc on macOS; races on live hosts)
for bad in nofs nocomm nocmdline; do
  case $bad in
    nofs) R=$T/none ;;
    nocomm) R=$T/proc; mk 30 10 node - node x.js; rm "$T/proc/30/comm" ;;
    nocmdline) R=$T/proc; mk 31 10 node me node render.js; rm "$T/proc/31/cmdline" ;;
  esac
  out=$(printf '{"session_id":"S1","transcript_path":"%s","stop_hook_active":false,"last_assistant_message":"done"}' "$T/t.jsonl" | CRSS_PROC_ROOT=$R python3 "$H")
  case $out in *"close your Chrome tabs"*) ;; *) echo "FAIL tabs-survive-$bad: '$out'"; fail=1 ;; esac
done
# A malformed /proc tree with a parent-pid cycle must not hang the walk.
rm -rf "$T/proc/20"; : >"$T/t.jsonl"
mk 70 71 python3 me python3 -m http.server 8766; mk 71 70 python3 me python3 -m http.server 8766
out=$(printf '{"session_id":"S1","transcript_path":"%s","stop_hook_active":false,"last_assistant_message":"done"}' "$T/t.jsonl" | CRSS_PROC_ROOT="$T/proc" CLAUDE_PID=10 timeout 2 python3 "$H"); rc=$?
case "$rc:$out" in 0:) ;; *) echo "FAIL pid-cycle: rc=$rc out='$out'"; fail=1 ;; esac
rm -rf "$T/proc/70" "$T/proc/71"
[ $fail = 0 ] && echo "test-proc-stop: PASS"; exit $fail
