#!/usr/bin/env bash
# A FIFO at a state or ledger path is refused instead of hanging the reader.
set -u
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
T=$(mktemp -d) || exit 1
trap 'rm -rf "$T"' EXIT
fail=0
check() { if "${@:2}"; then echo "PASS: $1"; else echo "FAIL: $1"; fail=1; fi; }
mkdir -p "$T/bin" "$T/st" "$T/led" "$T/home"
cat >"$T/bin/gh" <<'EOF'
#!/bin/sh
echo '[]'
EOF
chmod +x "$T/bin/gh"
mkfifo "$T/st/pr-watch.json"
timeout 3 env PATH="$T/bin:$PATH" PR_WATCH_STATE="$T/st/pr-watch.json" PR_WATCH_NOTIFY=/bin/true \
  PR_WATCH_DIGEST_CMD=/bin/true python3 "$ROOT/scripts/pr-watch.py" >"$T/o1" 2>&1
check "pr-watch: FIFO state refused" [ $? = 1 ]
mkfifo "$T/led/ASKS_OPEN.json"
timeout 3 env LAUNCHER_LEDGER="$T/led" CRSS_HOME="$T/home" python3 "$ROOT/scripts/crss-ledger.py" asks --open >"$T/o2" 2>&1
check "crss-ledger: FIFO asks refused" [ $? = 1 ]
timeout 3 env LAUNCHER_LEDGER="$T/led" WHOOWNS_SESSIONS="$T/sessions" python3 "$ROOT/scripts/whoowns" hello >"$T/o3" 2>&1
check "whoowns: FIFO asks refused" [ $? = 1 ]
timeout 3 env PATH="$T/bin:$PATH" CRSS_CONFIG=/dev/null CRSS_HOME="$T/home" LAUNCHER_LEDGER="$T/led" \
  COSTATE_LAND_READY="$T/none" python3 "$ROOT/scripts/costate" >"$T/o4" 2>&1
check "costate: FIFO asks refused" [ $? = 0 ]
exit $fail
