#!/usr/bin/env bash
# workspace-audit --procs against a fixture /proc: flags old idle orphans only, with owner from sid; pytest fan-out threshold.
set -u
S="$(cd "$(dirname "$0")/.." && pwd)/scripts/workspace-audit.py"
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
mkdir -p "$T/bin" "$T/ws" "$T/sess" "$T/p"; fail=0
printf '#!/bin/sh\necho '"'"'[{"name":"foo","sid":"SID1","dir":"%s/ws/foo"}]'"'"'\n' "$T" >"$T/bin/crss"; chmod +x "$T/bin/crss"
export PATH="$T/bin:$PATH" CRSS_AUDIT_WORKSPACE="$T/ws" CRSS_AUDIT_SESSIONS="$T/sess" CRSS_AUDIT_OUT="$T/out.md" CRSS_AUDIT_PROC="$T/p" CRSS_AUDIT_SAMPLE_S=0
CLK=$(getconf CLK_TCK); echo "200000.0 0" >"$T/p/uptime"
# mk PID PPID AGE_S COMM CGROUP SID ARGV...   (NUL-joined argv)
mk() { local pid=$1 ppid=$2 age=$3 comm=$4 cg=$5 sid=$6; shift 6; mkdir -p "$T/p/$pid"
  echo "$pid ($comm) S $ppid 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 $(( (200000 - age) * CLK )) 0" >"$T/p/$pid/stat"
  echo "$comm" >"$T/p/$pid/comm"; echo "0::$cg" >"$T/p/$pid/cgroup"; printf '%s\0' "$@" >"$T/p/$pid/cmdline"
  printf 'CLAUDE_CODE_SESSION_ID=%s\0' "$sid" >"$T/p/$pid/environ"; }
mkdir -p "$T/p/1" "$T/p/50"; echo systemd >"$T/p/1/comm"; echo bash >"$T/p/50/comm"
mk 100 1 120000 python3 /user.slice/a SID1 python3 -m http.server 8765
mk 101 1 600 python3 /user.slice/a x python3 -m http.server 9
mk 102 1 120000 python3 /system.slice/x.service x python3 -m http.server 10
mk 103 50 120000 python3 /user.slice/a x python3 -m http.server 11
mk 104 1 120000 chrome /user.slice/a x "/usr/bin/chrome --type=renderer --headless --lang=en"
mk 105 1 120000 chrome /user.slice/a x "/usr/bin/chrome --headless"  # one-string argv, as live Chrome shows it
mk 110 1 120000 chrome /user.slice/a x /usr/bin/chrome --profile-directory=Default
mk 111 1 120000 chrome /user.slice/a x /usr/bin/chrome --user-data-dir=/tmp/--headless
mk 112 1 120000 chrome /user.slice/a x /usr/bin/chrome --headless=new
mk 113 1 120000 headless_shell /user.slice/a x /x/chrome-headless-shell/headless_shell --no-sandbox
A=@; U="/user.slice/user-1000.slice/user${A}1000.service"; mkdir -p "$T/p/1092"; echo systemd >"$T/p/1092/comm"
mk 106 1092 120000 python3 "$U/app.slice/tmux-spawn-x.scope" x python3 -m http.server 12
mk 107 1092 120000 python3 "$U/app.slice/foo.service" x python3 -m http.server 13
out() { python3 "$S" --procs --no-post; }
chk() { grep -q "$2" <<<"$o" && w=1 || w=0; [ "$w" = "$3" ] || { echo "FAIL $1"; fail=1; }; }
o=$(out)
chk "old orphan flagged with owner" 'orphan http.server pid=100 age=33h cpu=0.0% owner=foo' 1
chk "young orphan" 'pid=101 ' 0; chk "service cgroup" 'pid=102 ' 0; chk "non-orphan" 'pid=103 ' 0
chk "chrome renderer" 'pid=104 ' 0; chk "headless chrome main" 'orphan chrome pid=105 ' 1
chk "interactive Chrome" 'pid=110 ' 0
chk "headless text inside a path" 'pid=111 ' 0
chk "headless Chrome with mode" 'orphan chrome pid=112 ' 1
chk "Playwright headless_shell" 'orphan chrome pid=113 ' 1
chk "orphan under user@.service scope (real host cgroup)" 'pid=106 ' 1; chk "user unit .service leaf" 'pid=107 ' 0
chk "summary" 'procs: 5 orphans, pytest=0 (max 6)' 1
[ -e "$T/out.md" ] && { echo "FAIL --procs wrote OUT"; fail=1; }
for i in 1 2 3 4 5 6; do mk 20$i 50 10 python3 /user.slice/a x python3 -m pytest tests; done
o=$(out); chk "6 pytest ok" 'pytest=6 (max 6)' 1
mk 207 50 10 pytest /user.slice/a x /usr/bin/pytest
o=$(out); chk "7 pytest flagged" 'pytest=7 (max 6)' 1

# Change the fixture at the sampling boundary without racing a real sleep.
mk 108 1 120000 python3 /user.slice/a x python3 -m http.server 14
mk 109 1 120000 python3 /user.slice/a x python3 -m http.server 15
o=$(python3 - "$S" --procs --no-post <<'PY'
import os, runpy, sys
from pathlib import Path
from unittest.mock import patch

def between_samples(seconds):
    root = Path(os.environ["CRSS_AUDIT_PROC"])
    (root / "108/stat").unlink()
    stat = root / "109/stat"
    fields = stat.read_text().split()
    fields[21] = str(int(fields[21]) + 1)
    stat.write_text(" ".join(fields))

with patch("time.sleep", between_samples):
    runpy.run_path(sys.argv[1], run_name="__main__")
PY
)
chk "stable orphan survives resampling" 'pid=100 ' 1
chk "vanished PID" 'pid=108 ' 0
chk "recycled PID" 'pid=109 ' 0
[ $fail = 0 ] && echo "ok workspace-audit-procs"; exit $fail
