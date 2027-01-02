#!/usr/bin/env bash
# swarm-status-hint: one hint per session when a command greps STATUS.tsv by hand.
set -u
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
G="$ROOT/hooks/guards"
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
fail=0

run() { # name json expect-hint(0|1) [state]
  local name=$1 json=$2 want=$3 state=${4:-$T/state} out rc
  out=$(printf '%s' "$json" | XDG_STATE_HOME="$state" python3 "$G/swarm-status-hint.py" 2>"$T/err"); rc=$?
  local err; err=$(cat "$T/err")
  [ "$rc" -eq 0 ] || { echo "FAIL $name: rc=$rc"; fail=1; }
  [ -z "$err" ] || { echo "FAIL $name: stderr '$err'"; fail=1; }
  if [ "$want" = hint ]; then
    case "$out" in *"swarm status ID..."*) ;; *) echo "FAIL $name: no hint: $out"; fail=1 ;; esac
    case "$out" in *"swarm wait ID... --timeout S waits for it"*) ;; *) echo "FAIL $name: hint cut short: $out"; fail=1 ;; esac
  else
    [ -z "$out" ] || { echo "FAIL $name: unexpected output: $out"; fail=1; }
  fi
  case "$out$err" in *permissionDecision*) echo "FAIL $name: permissionDecision in output"; fail=1 ;; esac
  case "$out$err" in *'"decision"'*) echo "FAIL $name: decision in output"; fail=1 ;; esac
}

hintjson() { python3 -c 'import json,sys; print(json.dumps({"tool_name":"Bash","session_id":sys.argv[1],"tool_input":{"command":sys.argv[2]}}))' "$1" "$2"; }

# grep payload prints the hint, once per session
run grep-first "$(hintjson S1 'grep STATUS.tsv STATUS.tsv')" hint
run grep-second "$(hintjson S1 'grep STATUS.tsv x')" none
run other-session "$(hintjson S2 'tail -5 STATUS.tsv')" hint
run tail "$(hintjson S3 'tail -n 20 STATUS.tsv')" hint
run awk "$(hintjson S4 "awk '/foo/ STATUS.tsv")" hint
run cat "$(hintjson S5 'cat STATUS.tsv')" hint
run head "$(hintjson S6 'head -3 STATUS.tsv')" hint
run sed "$(hintjson S7 'sed -n 1,5p STATUS.tsv')" hint
run rg "$(hintjson S8 'rg verdict STATUS.tsv')" hint
run path "$(hintjson S9 'grep -n x /swarm/work/job/STATUS.tsv')" hint
run pipe "$(hintjson SA 'cat STATUS.tsv | grep verdict')" hint
run quoted-sep "$(hintjson SQ "grep \"x|y\" STATUS.tsv")" hint
run multi "$(hintjson SB 'cd x; grep foo STATUS.tsv')" hint
run mention-commit "$(hintjson SC 'git commit -m "STATUS.tsv"')" none
run mention-swarm "$(hintjson SD 'swarm status x')" none
run mention-echo "$(hintjson SE 'echo "grep STATUS.tsv"')" none
run mention-echo2 "$(hintjson SF 'echo grep STATUS.tsv')" none
run mention-quoted "$(hintjson SG "git commit -m 'see grep STATUS.tsv'")" none
run badjson '{"tool_name":"Bash",' none
run notbash "$(printf '{"tool_name":"Read","tool_input":{"path":"STATUS.tsv"}}')" none
run empty '' none
# Claude Code drops added context whose event name is missing
out=$(printf '%s' "$(hintjson SH 'tail STATUS.tsv')" | XDG_STATE_HOME="$T/state" python3 "$G/swarm-status-hint.py")
ev=$(printf '%s' "$out" | python3 -c 'import json,sys; print(json.load(sys.stdin)["hookSpecificOutput"].get("hookEventName"))')
[ "$ev" = PreToolUse ] || { echo "FAIL event name: $ev"; fail=1; }
# marker file is named by a hash of the session id
h=$(python3 -c 'import hashlib,sys; print(hashlib.sha256(sys.argv[1].encode()).hexdigest())' S1)
[ -f "$T/state/crss/swarm-status-hint/$h" ] || { echo "FAIL marker S1 missing"; fail=1; }
h2=$(python3 -c 'import hashlib,sys; print(hashlib.sha256(sys.argv[1].encode()).hexdigest())' S2)
[ -f "$T/state/crss/swarm-status-hint/$h2" ] || { echo "FAIL marker S2 missing"; fail=1; }
# a marker dir left permissive by an old version is tightened
mkdir -p "$T/loose/crss/swarm-status-hint"; chmod 755 "$T/loose/crss/swarm-status-hint"
run loose "$(hintjson SL 'grep STATUS.tsv x')" hint "$T/loose"
[ "$(stat -c %a "$T/loose/crss/swarm-status-hint")" = 700 ] || { echo "FAIL loose dir not tightened"; fail=1; }
# a marker file left permissive by an old version is tightened
mkdir -p "$T/old/crss/swarm-status-hint"; chmod 755 "$T/old/crss/swarm-status-hint"
ho=$(python3 -c 'import hashlib,sys; print(hashlib.sha256(sys.argv[1].encode()).hexdigest())' SO)
printf '1\n' > "$T/old/crss/swarm-status-hint/$ho"; chmod 644 "$T/old/crss/swarm-status-hint/$ho"
run oldmarker "$(hintjson SO 'grep STATUS.tsv x')" none "$T/old"
[ "$(stat -c %a "$T/old/crss/swarm-status-hint/$ho")" = 600 ] || { echo "FAIL old marker not tightened"; fail=1; }
# a symlinked marker dir is not followed
mkdir -p "$T/link/crss" "$T/link-target"; ln -s "$T/link-target" "$T/link/crss/swarm-status-hint"
run linked "$(hintjson SM 'grep STATUS.tsv x')" hint "$T/link"
[ -z "$(ls -A "$T/link-target")" ] || { echo "FAIL marker written through symlink"; fail=1; }
# unwritable marker dir still exits 0
mkdir "$T/ro"; chmod 000 "$T/ro"
out=$(printf '%s' "$(hintjson SZ 'grep STATUS.tsv x')" | XDG_STATE_HOME="$T/ro/sub" python3 "$G/swarm-status-hint.py" 2>"$T/err2"); rc=$?
[ "$rc" -eq 0 ] || { echo "FAIL unwritable rc=$rc"; fail=1; }
[ -s "$T/err2" ] && { echo "FAIL unwritable stderr"; fail=1; }
chmod 755 "$T/ro"

[ "$fail" -eq 0 ] && echo "test-swarm-status-hint: PASS" || echo "test-swarm-status-hint: FAIL"
exit "$fail"
