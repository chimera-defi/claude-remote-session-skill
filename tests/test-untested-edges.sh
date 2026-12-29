#!/usr/bin/env bash
# Untested edges: a busy pin lock is refused, not reported pinned; a corrupt env file refuses instead of a raw bash error; owner-live sorts a unicode-digit name without crashing.
set -u
export CRSS_NO_BUS_MIRROR=1
ROOT=$(cd "$(dirname "$0")/.." && pwd); C=$ROOT/scripts/crss.sh
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
fail=0
ok() { [ "$1" = "$2" ] || { echo "FAIL $3: got '$1' want '$2'"; fail=1; }; }
has() { grep -qF -- "$2" <<<"$1" || { echo "FAIL $3: missing '$2'"; fail=1; }; }
mkdir -p "$T/home" "$T/state"
export HOME=$T/home CRSS_STATE=$T/state CRSS_CONFIG=$T/none CRSS_NO_SYSTEMD=1 CRSS_PINNED=$T/state/pinned

hold() { python3 -c "import fcntl,time,sys; f=open(sys.argv[1],'a+'); fcntl.flock(f,fcntl.LOCK_EX); time.sleep(15)" "$1" & }

hold "$CRSS_STATE/.pinned.lock"; sleep 1
out=$(timeout 20 "$C" pin 'zz-*' --why x 2>&1); rc=$?
ok "$rc" 3 "pin under a busy lock exits 3"
has "$out" "is locked" "pin under a busy lock says locked"
case $out in *"zz-*: pinned"*) echo "FAIL pin under lock reported pinned"; fail=1 ;; esac
wait

hold "$CRSS_STATE/.pinned.lock"; sleep 1
printf 'zz-*\tme\n' >"$CRSS_PINNED"
out=$(timeout 20 "$C" unpin 'zz-*' 2>&1); rc=$?
ok "$rc" 3 "unpin under a busy lock exits 3"
has "$out" "is locked" "unpin under a busy lock says locked"
grep -q '^zz-\*' "$CRSS_PINNED" || { echo "FAIL unpin under lock dropped the row"; fail=1; }
wait

printf 'DIR=/tmp\nSID=x\nthis is ( broken\n' >"$CRSS_STATE/bad.env"
out=$("$C" reap bad 2>&1); rc=$?
ok "$rc" 1 "reap a corrupt env refuses with exit 1"
has "$out" "bad env file" "reap a corrupt env says bad env file"
case $out in *"syntax error"*) echo "FAIL reap a corrupt env leaked a raw bash error"; fail=1 ;; esac
out=$("$C" handoff show --section X bad 2>&1); rc=$?
case $out in *"syntax error"*) echo "FAIL handoff show leaked a raw bash error"; fail=1 ;; esac
has "$out" "bad env file" "handoff show skips a corrupt env with a message"

out=$(python3 - "$ROOT/scripts/owner-live" <<'PY'
import importlib.machinery, importlib.util, sys
loader = importlib.machinery.SourceFileLoader("ol", sys.argv[1])
spec = importlib.util.spec_from_loader("ol", loader)
m = importlib.util.module_from_spec(spec); loader.exec_module(m)
print(m.resolve("sterling", ["sterling-²", "sterling-1226"]))
PY
); rc=$?
ok "$rc" 0 "owner-live sorts a unicode-digit name without crashing"
ok "$out" "sterling-1226" "owner-live picks the dated name"

[ "$fail" = 0 ] && { echo "test-untested-edges: PASS"; exit 0; }
echo "test-untested-edges: FAIL"; exit 1
