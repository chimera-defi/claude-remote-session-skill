#!/usr/bin/env bash
# State-file edits run under the session's state lock: an outside holder of .NAME.env.lock holds up the
# edit instead of racing ahead of it, and an edit that lands while another is queued keeps both changes.
set -uo pipefail
ROOT=$(cd "$(dirname "$0")/.." && pwd); C=$ROOT/scripts/crss.sh
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
mkdir -p "$T/state" "$T/home/.claude/sessions"
export HOME=$T/home CRSS_STATE=$T/state CRSS_CONFIG=$T/none CRSS_TMUX=true CRSS_NO_SYSTEMD=1
F=0
# shellcheck disable=SC1090,SC1091
. "$(dirname "$0")/lib/check.sh"
SS=$T/state
if ! command -v flock >/dev/null 2>&1; then echo "flock missing; skipped"; exit 0; fi

mk() { printf 'DIR=%q\nSID=11111111-1111-1111-1111-111111111111\nARGS=()\nENVS=()\nREAPED=1\n' "$T" >"$SS/s.env"; }

# 1. An edit waits for an outside holder of the state lock instead of racing ahead of it.
mk
: >>"$SS/.s.env.lock"
exec 9>>"$SS/.s.env.lock"; flock 9
"$C" up s >/dev/null 2>&1 9>&- & U=$!
sleep 1
done_early=0; kill -0 "$U" 2>/dev/null || done_early=1
check "up: a state edit waits for the session's state lock" [ "$done_early" = 0 ]
exec 9>&-
wait "$U"
check "up: REAPED cleared once the lock is free" bash -c '! grep -q ^REAPED= "$1/s.env"' _ "$SS"

# 2. While the holder edits the env file itself, the queued edit must not clobber it.
mk
: >>"$SS/.s.env.lock"
exec 9>>"$SS/.s.env.lock"; flock 9
"$C" up s >/dev/null 2>&1 9>&- & U=$!
sleep 0.3
sed -i "s|^SID=.*|SID=22222222-2222-2222-2222-222222222222|" "$SS/s.env"
exec 9>&-
wait "$U"
check "up: the holder's SID edit survives the queued unmark" grep -q "^SID=22222222-2222-2222-2222-222222222222$" "$SS/s.env"
check "up: REAPED cleared" bash -c '! grep -q ^REAPED= "$1/s.env"' _ "$SS"

# 3. A state lock that cannot be opened is reported, not silently dropped.
printf 'DIR=%q\nSID=11111111-1111-1111-1111-111111111111\nARGS=()\nENVS=()\n' "$T" >"$SS/s.env"
rm -f "$SS/.s.env.lock"; mkdir "$SS/.s.env.lock"
out=$("$C" reap s 2>&1); rc=$?
rmdir "$SS/.s.env.lock"
check "reap: an unusable state lock is reported as kept, not silently" bash -c '[[ $2 == *kept* && $2 == *cannot* ]] && ! grep -q ^REAPED= "$3/s.env"' _ "$rc" "$out" "$SS"

# 4. An explicit up that cannot start keeps the reaped mark.
mk
out=$(CRSS_TMUX=false "$C" up s 2>&1); rc=$?
check "up: a failed start keeps REAPED=1" bash -c '[ "$1" = 1 ] && [[ $2 == *"not started"* ]] && grep -qx REAPED=1 "$3/s.env"' _ "$rc" "$out" "$SS"

[ "$F" = 0 ] || exit 1
