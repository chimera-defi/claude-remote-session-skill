#!/usr/bin/env bash
# Stop hook, turn contract: edit turns need a "cleaned up:" line; scratch files and tmp branches are named (fixture transcripts).
set -u
shopt -s lastpipe  # chk must set fail in this shell
H="$(cd "$(dirname "$0")/.." && pwd)/hooks/guards/end-turn.py"
export END_TURN_CONFIG=/dev/null END_TURN_SESSION=
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
export CRSS_PROC_ROOT="$T/proc" CLAUDE_PID=10; mkdir -p "$T/proc/10"
echo "10 (claude) S 1 0" >"$T/proc/10/stat"; echo claude >"$T/proc/10/comm"; printf 'claude\0' >"$T/proc/10/cmdline"; : >"$T/proc/10/environ"
R="$T/repo"; mkdir "$R"; git -C "$R" init -q; git -C "$R" -c user.name=t -c user.email=t@t commit -q --allow-empty -m i
git -C "$R" branch wip-x; git -C "$R" branch feature/login
git -C "$R" switch -q -c wip-y; git -C "$R" -c user.name=t -c user.email=t@t commit -q --allow-empty -m y; git -C "$R" switch -q -
: >"$R/notes.tmp"; : >"$R/feedback-launcher-fans-out-lanes.md"; : >"$R/tmp-notes.md"; : >"$R/app.py"; : >"$R/old.py"; git -C "$R" add old.py; : >"$R/gone.tmp"; rm "$R/gone.tmp"
fail=0
U='{"type":"user","message":{"content":"go"}}'
TR='{"type":"user","message":{"content":[{"type":"tool_result","content":"ok"}]}}'
use() {
  printf '{"type":"assistant","message":{"content":[{"type":"tool_use","name":"%s","input":%s,"id":"%s"}]}}\n' \
    "$1" "$2" "${3:-tool}"
}
wrote() { # id create|update: the Write's tool_result row as Claude Code records it
  printf '{"type":"user","message":{"content":[{"type":"tool_result","tool_use_id":"%s"}]},"toolUseResult":{"type":"%s"}}\n' "$1" "$2"
}
result() {
  printf '{"type":"user","message":{"content":[{"type":"tool_result","tool_use_id":"%s","is_error":%s}]}}\n' \
    "$1" "$2"
}
chk() { # name want(block|quiet) substring-or-x [last message] ; transcript on stdin
  cat >"$T/t.jsonl"
  out=$(printf '{"session_id":"S1","cwd":"%s","transcript_path":"%s","last_assistant_message":"%s"}' "$R" "$T/t.jsonl" "${4:-All done.}" | python3 "$H")
  case "$2:$out" in
    block:*"${3:-}"*) ;;
    quiet:) ;;
    *) echo "FAIL $1: got '$out'"; fail=1 ;;
  esac
}
edit() { echo "$U"; use Edit '{"file_path":"/x/a.py"}'; echo "$TR"; }
{ echo "$U"; use Edit '{"file_path":"/x/a.py"}' e1; result e1 false; } | chk bullet-waiting-block block "cleaned up:" "Report:\n- PR 296 merged\n- Waiting on operator review of PR 300\nAll merged."
# A mismatched expectation must survive the pipeline and reach the script's exit.
if (edit | chk wrong-substring block "impossible expectation"; exit "$fail") >"$T/mismatch"; then
  echo "FAIL pipeline-status: chk lost a failure"
  fail=1
fi
edit | chk edit-no-line block "cleaned up:"
{
  edit
  echo '{"type":"user","isMeta":true,"message":{"content":"reminder"}}'
} | chk edit-before-meta block "cleaned up:"
edit | chk edit-cleaned quiet x "Fixed.\ncleaned up: removed nothing"
edit | chk trailing-blanks quiet x "Fixed.\ncleaned up: none\n  \n"
edit | chk work-after-cleanup block "cleaned up:" "cleaned up: none\nMore work followed."
edit | chk edit-kept quiet x "Fixed.\nkept running: 123, demo"
edit | chk edit-waiting quiet x "Fixed.\nwaiting on operator"
edit | chk midtext-block block "cleaned up:" "I have not cleaned up yet, sorry."
edit | chk bullet-line quiet x "- cleaned up: nothing"
{ echo "$U"; use Read '{"file_path":"/x/a.py"}'; use Bash '{"command":"ls"}'; } | chk readonly quiet x
{ echo "$U"; } | chk notools quiet x
{ echo "$U"; use Edit '{"file_path":"/x/a.py"}'; echo "$U"; use Read '{"file_path":"/x"}'; } | chk earlier-turn quiet x
{ echo "$U"; use Bash '{"command":"sleep 9 &"}'; } | chk bg-amp block "cleaned up:"
{ echo "$U"; use Bash '{"command":"sleep 600 & echo $!"}'; } | chk bg-mid-command block "cleaned up:"
{ echo "$U"; use Bash '{"command":"rg -n \"crss spawn\" SKILL.md"}'; } | chk quoted-spawn quiet x
{ echo "$U"; use Bash "{\"command\":\"echo 'nohup agy codex exec setsid &'\"}"; } | chk quoted-words quiet x
{ echo "$U"; use Bash '{"command":"crss spawn demo ."}'; } | chk real-spawn block "cleaned up:"
{ echo "$U"; use Bash '{"command":"ls >& log; ls &> log; ls 2>&1"}'; } | chk redirects quiet x
{ echo "$U"; use Bash '{"command":"make && make test"}'; } | chk and-and quiet x
{ echo "$U"; use Bash '{"command":"x","run_in_background":true}'; } | chk bg-flag block "cleaned up:"
{ echo "$U"; use Agent '{"run_in_background":true}'; } | chk bg-agent block "cleaned up:"
{ echo "$U"; use Write "{\"file_path\":\"$R/notes.tmp\"}"; wrote tool create; } | chk scratch block "rm $R/notes.tmp" "ok\ncleaned up: none"
{ echo "$U"; use Write "{\"file_path\":\"$R/notes.tmp\"}"; wrote tool update; } | chk updated-scratch quiet x "ok\ncleaned up: none"
write_error() {
  echo "$U"
  use Write "{\"file_path\":\"$R/notes.tmp\"}" failed
  result failed true
}
write_error | chk failed-write quiet x "ok\ncleaned up: none"
write_error | chk failed-write-no-line quiet x
: >"$R/my notes.tmp"
{
  echo "$U"
  use Write "{\"file_path\":\"$R/my notes.tmp\"}"
  wrote tool create
} | chk quoted-rm block "rm '$R/my notes.tmp'" "ok\ncleaned up: none"
{ echo "$U"; use Write "{\"file_path\":\"$R/app.py\"}"; } | chk nonscratch quiet x "ok\ncleaned up: none"
{ echo "$U"; use Write "{\"file_path\":\"$R/feedback-launcher-fans-out-lanes.md\"}"; } | chk word-not-scratch quiet x "ok\ncleaned up: none"
{ echo "$U"; use Write "{\"file_path\":\"$R/tmp-notes.md\"}"; wrote tool create; } | chk prefix-scratch block "rm $R/tmp-notes.md" "ok\ncleaned up: none"
{ echo "$U"; use Write "{\"file_path\":\"$R/gone.tmp\"}"; } | chk removed quiet x "ok\ncleaned up: none"
X=/tmp/claude-; { echo "$U"; use Write "{\"file_path\":\"${X}1/s/a.tmp\"}"; } | chk scratchpad quiet x "ok\ncleaned up: none"
{ echo "$U"; use Bash '{"command":"git switch -c wip-x"}'; } | chk tmp-branch block "git -C $R branch -d wip-x" "ok\ncleaned up: none"
{
  echo "$U"
  use Bash '{"command":"echo \"git branch wip-x HEAD\""}'
} | chk echoed-branch quiet x
{
  echo "$U"
  use Bash '{"command":"git branch \"feature/login2\" wip-x"}'
} | chk quoted-branch-start-point quiet x
subdir="$R/sub dir"
mkdir "$subdir"
{
  echo "$U"
  use Bash '{"command":"git branch wip-x"}'
} | R="$subdir" chk quoted-dir block "git -C '$subdir' branch -d wip-x"
git -C "$R" branch 'wip-bang!'
{
  echo "$U"
  use Bash '{"command":"git branch wip-bang!"}'
} | chk quoted-branch-name block "branch -d 'wip-bang!'"
branch_error() {
  echo "$U"
  use Bash '{"command":"git branch wip-x"}' failed
  result failed true
}
branch_error | chk failed-branch quiet x
{
  branch_error
  use Bash '{"command":"git branch wip-y"}' created
  result created false
} | chk successful-branch block "branch -d wip-y"
{ echo "$U"; use Bash "{\"command\":\"git -C $R branch wip-x\"}"; } | chk branch-C block "branch -d wip-x" "ok\ncleaned up: none"
{ echo "$U"; use Bash "{\"command\":\"git -C \\\"$R\\\" branch wip-x\"}"; } | chk quoted-C-dir block "branch -d wip-x" "ok\ncleaned up: none"
{ echo "$U"; use Bash '{"command":"git checkout -b feature/login"}'; } | chk feature-branch quiet x "ok\ncleaned up: none"
{ echo "$U"; use Bash '{"command":"git branch -D wip-x"}'; } | chk delete-flag quiet x "ok\ncleaned up: none"
{ echo "$U"; use Bash '{"command":"git switch -c wip-gone"}'; } | chk branch-missing quiet x "ok\ncleaned up: none"
# review 12-14: unpushed work gets -d (refuses unmerged) and its count, never -D
{ echo "$U"; use Bash '{"command":"git checkout -b wip-y"}'; } | chk unpushed-branch block "branch -d wip-y (2 commits on no remote" "ok\ncleaned up: none"
out=$(printf '{"session_id":"S1","stop_hook_active":true,"transcript_path":"%s","last_assistant_message":"x"}' "$T/t.jsonl" | python3 "$H"); [ -z "$out" ] || { echo "FAIL refire: $out"; fail=1; }
{ echo "$U"; use Write "{\"file_path\":\"$R/notes.tmp\"}"; wrote tool create; } >"$T/t.jsonl"
out=$(printf '{"session_id":"S1","cwd":"%s","transcript_path":"%s","last_assistant_message":"x"}' "$R" "$T/t.jsonl" | python3 "$H")
case $out in *"cleaned up:"*"rm $R/notes.tmp"*) ;; *) echo "FAIL one-block: '$out'"; fail=1 ;; esac
[ "$(printf %s "$out" | wc -l)" = 0 ] || { echo "FAIL one-block: not one line"; fail=1; }
[ $fail = 0 ] && echo "test-turn-cleanup: PASS"; exit $fail
