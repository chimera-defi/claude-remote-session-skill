#!/usr/bin/env bash
# Unit tests for scripts/crss-compat.sh, the old command names, against a stub crss:
# no tmux, no sessions, no model. The stub logs its argv and answers `ls --json`.
set -uo pipefail
export CRSS_NO_BUS_MIRROR=1 # never post test sends to a real bus
# shellcheck disable=SC1090,SC1091
. "$(dirname "$0")/lib/no-live-model.sh"
ROOT=$(cd "$(dirname "$0")/.." && pwd)
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
mkdir -p "$T/home" "$T/bin" "$T/ws/proj"
export HOME=$T/home CRSS_WORKSPACE=$T/ws CRSS_CONFIG=$T/none CRSS_BIN=$T/crss STUB_DIR=$T
unset CLAUDE_SESSION_MODEL
cat >"$T/crss" <<'SH'
#!/bin/sh
printf '%s\n' "$*" >>"$STUB_DIR/calls"
base='{"name":"idl","status":"idle"},{"name":"prk","status":"parked"},{"name":"bsy","status":"busy"},{"name":"shl","status":"shell"},{"name":"wtg","status":"waiting"},{"name":"odd","status":"down"}'
case $1 in
  ls) if [ -f "$STUB_DIR/spawned" ]; then
        printf '[%s,{"name":"%s","status":"idle","dir":"%s/run"}]\n' "$base" "$(cat "$STUB_DIR/spawned")" "$STUB_DIR"
      else printf '[%s]\n' "$base"; fi ;;
  spawn) printf '%s' "$2" >"$STUB_DIR/spawned"
         while [ $# -gt 0 ]; do if [ "$1" = --brief ]; then cp "$2" "$STUB_DIR/brief-copy"; fi; shift; done ;;
esac
SH
chmod +x "$T/crss"
for x in new-session session-send session-handoff session-doctor session-preserve crss-old; do
  ln -s "$ROOT/scripts/crss-compat.sh" "$T/bin/$x"
done
F=0
# shellcheck disable=SC1090,SC1091
. "$(dirname "$0")/lib/check.sh"
last_call() { tail -n1 "$T/calls"; }

# session-handoff: every status maps to SAFE or a reason; both name forms resolve
for c in "ah_idl 0 ready: ah_idl SAFE" "ah-prk 0 ready: ah-prk SAFE" "ah_bsy 1 not ready: ah_bsy reason=busy" \
  "ah_shl 1 not ready: ah_shl reason=busy" "ah_wtg 1 not ready: ah_wtg reason=menu" "ah-odd 1 not ready: ah-odd reason=no-prompt"; do
  read -r s want msg <<<"$c"
  out=$("$T/bin/session-handoff" ready "$s" 2>&1)
  check "session-handoff ready $s: exit $want, '$msg'" [ "$?/$out" = "$want/$msg" ]
done
out=$("$T/bin/session-handoff" ready ah_nope 2>&1)
check "session-handoff: an unknown session is exit 2" [ "$?/$out" = "2/session-handoff: no such session: ah_nope" ]
out=$("$T/bin/session-handoff" send ah_idl 2>&1)
check "session-handoff: other subcommands are refused" [ "$?/$out" = "2/session-handoff: only 'session-handoff ready SESSION' is kept; use crss send" ]

# session-send: strips the ah_ / ah- prefix and passes the rest through
out=$("$T/bin/session-send" ah_idl hello there 2>&1)
check "session-send: forwards to crss send with the bare name" [ "$?/$(last_call)" = "0/send idl hello there" ]
out=$("$T/bin/session-send" 2>&1)
check "session-send: no session is a usage refusal" [ "$?/$out" = "2/session-send: usage: session-send SESSION (MSG | --file F)" ]

# session-doctor: reap passes through, scans are no-ops, the rest is retired
out=$("$T/bin/session-doctor" reap ah-idl --force 2>&1)
check "session-doctor reap: forwards to crss reap" [ "$?/$(last_call)" = "0/reap idl --force" ]
out=$("$T/bin/session-doctor" reap 2>&1)
check "session-doctor reap: no session is a usage refusal" [ "$?/$out" = "2/session-doctor: usage: session-doctor reap SESSION" ]
for sub in idle-report land-check; do
  out=$("$T/bin/session-doctor" "$sub" 2>&1)
  check "session-doctor $sub: exit 0 and silent" [ "$?/$out" = "0/" ]
done
out=$("$T/bin/session-doctor" status 2>&1)
check "session-doctor: a retired subcommand says what to use" [ "$?/$out" = "2/session-doctor: status is retired; use crss ls, crss reap or crss restart" ]

out=$("$T/bin/session-preserve" x 2>&1)
check "session-preserve: retired, exit 1" bash -c '[ "$1" = 1 ] && [[ $2 == "session-preserve is retired"* ]]' _ "$?" "$out"
out=$("$T/bin/crss-old" 2>&1)
check "an unknown install name is refused" bash -c '[ "$1" = 2 ] && [[ $2 == "crss-old: install as new-session"* ]]' _ "$?" "$out"

# new-session: tier picks the model; the spawn, the printed result and the starts log agree
spawn_model() { # TIER [env...] -> the args after "--" in the spawn call
  rm -f "$T/spawned"
  env "${@:2}" "$T/bin/new-session" proj workspace --alias Lane --tier "$1" >"$T/out" 2>&1 || return 1
  grep '^spawn ' "$T/calls" | tail -n1 | sed 's/.* -- //'
}
check "new-session --tier light: haiku" [ "$(spawn_model light)" = "--model haiku" ]
check "new-session --tier build: sonnet" [ "$(spawn_model build)" = "--model sonnet" ]
check "new-session --tier heavy: sonnet with an opus advisor" [ "$(spawn_model heavy)" = "--model sonnet --advisor claude-opus-5-5" ]
check "new-session: no tier is opus at medium effort" [ "$(spawn_model '')" = "--model claude-opus-5-5 --effort medium" ]
printf 'CRSS_MODEL=sonnet\n' >"$T/host-conf"
check "new-session: no tier takes CRSS_MODEL from the host config" [ "$(spawn_model '' CRSS_CONFIG="$T/host-conf")" = "--model sonnet" ]
check "new-session: CLAUDE_SESSION_MODEL overrides the tier" [ "$(spawn_model light CLAUDE_SESSION_MODEL=claude-opus-x)" = "--model claude-opus-x --effort medium" ]
n=$(cat "$T/spawned")
check "new-session: name is the lowercased alias with -MMDD-HHMM" bash -c '[[ $1 =~ ^lane-[0-9]{4}-[0-9]{4}$ ]]' _ "$n"
check "new-session: prints SESSION and RUNDIR from crss ls" [ "$(cat "$T/out")" = "SESSION=ah_$n"$'\n'"RUNDIR=$T/run" ]
check "new-session: the starts log names the session and rundir" grep -qF "session=ah_$n rundir=$T/run" "$HOME/.sessions/session-starts.log"
check "new-session: a folder outside git gets no --worktree" bash -c '! grep -qE "^spawn .* --worktree( |$)" "$1"' _ "$T/calls"

printf 'CRSS_SESSIONS=%q\n' "$T/elsewhere" >"$T/host-conf"; mkdir -p "$T/elsewhere"
logs=$(wc -l <"$HOME/.sessions/session-starts.log")
CRSS_CONFIG=$T/host-conf "$T/bin/new-session" moved sessions >/dev/null 2>&1
check "new-session: CRSS_SESSIONS moves the folder and the starts log" bash -c '[ -d "$1/moved" ] && grep -q "^spawn moved-[0-9-]* $1/moved" "$2" && grep -q "session=ah_moved-" "$1/session-starts.log"' _ "$T/elsewhere" "$T/calls"
check "new-session: with CRSS_SESSIONS nothing goes to ~/.sessions" [ "$(wc -l <"$HOME/.sessions/session-starts.log")/$(ls "$HOME/.sessions")" = "$logs/session-starts.log" ]

# new-session error paths: nothing is spawned
: >"$T/calls"
out=$("$T/bin/new-session" proj nowhere 2>&1)
check "new-session: a bad folder type is refused" [ "$?/$out" = "2/new-session: type must be workspace, sessions or auto" ]
out=$("$T/bin/new-session" missing workspace 2>&1)
check "new-session: a missing workspace folder is refused" [ "$?/$out" = "2/new-session: no such folder: $T/ws/missing" ]
out=$("$T/bin/new-session" proj --model x 2>&1)
check "new-session: a dropped flag points at crss spawn" [ "$?/$out" = "2/new-session: --model is not kept; use crss spawn" ]
out=$("$T/bin/new-session" 2>&1)
check "new-session: no folder is a usage refusal" bash -c '[ "$1" = 2 ] && [[ $2 == "new-session: usage: new-session FOLDER"* ]]' _ "$?" "$out"
out=$("$T/bin/new-session" "$(printf 'p%.0s' {1..188})" workspace 2>&1)
check "new-session: a name with no room for a -N suffix is refused" [ "$?/$out" = "2/new-session: name too long (max 195)" ]
check "new-session: refusals spawn nothing" bash -c '! grep -q "^spawn " "$1"' _ "$T/calls"

printf 'Task\n' >"$T/b2"
rm -f "$T/brief-copy"
"$T/bin/new-session" proj workspace --alias Lg --launcher 'id*' --task-file "$T/b2" >/dev/null 2>&1
check "new-session: a glob launcher that is no session gets no launcher line" bash -c '[ -f "$1" ] && ! grep -q "^Launcher:" "$1"' _ "$T/brief-copy"
rm -f "$T/brief-copy"
"$T/bin/new-session" proj workspace --alias Ld --launcher ah_odd --task-file "$T/b2" >/dev/null 2>&1
check "new-session: a down launcher gets no launcher line" bash -c '[ -f "$1" ] && ! grep -q "^Launcher:" "$1"' _ "$T/brief-copy"
rm -f "$T/brief-copy"
"$T/bin/new-session" proj workspace --alias Lr --launcher ah_idl --task-file "$T/b2" >/dev/null 2>&1
check "new-session: a launcher that is a session still gets the line" grep -q "^Launcher: ah_idl\." "$T/brief-copy"
rm -f "$T/brief-copy"
"$T/bin/new-session" proj workspace --alias Lw --launcher ah_wtg --task-file "$T/b2" >/dev/null 2>&1
check "new-session: a waiting launcher gets no launcher line" bash -c '[ -f "$1" ] && ! grep -q "^Launcher:" "$1"' _ "$T/brief-copy"

[ "$F" = 0 ] && { echo "test-crss-compat: PASS"; exit 0; }
echo "test-crss-compat: FAIL"; exit 1
