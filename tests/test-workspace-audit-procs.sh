#!/usr/bin/env bash
# workspace-audit --procs against a fixture /proc: flags old idle orphans only, with owner from sid; pytest fan-out threshold.
set -u
S="$(cd "$(dirname "$0")/.." && pwd)/scripts/workspace-audit.py"
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
mkdir -p "$T/bin" "$T/ws" "$T/sess" "$T/p" "$T/bus/bin"; fail=0
printf '#!/bin/sh\necho '"'"'[{"name":"foo","sid":"SID1","dir":"%s/ws/foo"}]'"'"'\n' "$T" >"$T/bin/crss"; chmod +x "$T/bin/crss"
printf '#!/usr/bin/env python3\nimport os, sys\nopen(os.path.join(os.environ["CRSS_AUDIT_BUS_DIR"], "posts"), "a").write(" ".join(sys.argv[1:]) + "\\n")\n' >"$T/bus/bin/coordination_bus_cli.py"
export PATH="$T/bin:$PATH" CRSS_AUDIT_WORKSPACE="$T/ws" CRSS_AUDIT_SESSIONS="$T/sess" CRSS_AUDIT_OUT="$T/out.md" CRSS_AUDIT_PROC="$T/p" CRSS_AUDIT_SAMPLE_S=0 CRSS_AUDIT_TEST_BUS="$T/bus"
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
mk 114 1 120000 chrome /user.slice/a x /usr/bin/chrome --headless
printf 'DISPLAY=:1\0' >>"$T/p/114/environ"
mk 115 1 120000 chrome /user.slice/a x /usr/bin/chrome --headless
printf 'WAYLAND_DISPLAY=wayland-0\0' >>"$T/p/115/environ"
mk 116 1 120000 chrome /user.slice/a x /usr/bin/chrome --headless
chmod 000 "$T/p/116/environ"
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
chk "headless Chrome with DISPLAY still idle-reported" 'orphan chrome pid=114 ' 1
chk "headless Chrome with WAYLAND_DISPLAY still idle-reported" 'orphan chrome pid=115 ' 1
chk "headless Chrome with unreadable environ still idle-reported" 'orphan chrome pid=116 ' 1
chk "orphan under user@.service scope (real host cgroup)" 'pid=106 ' 1; chk "user unit .service leaf" 'pid=107 ' 0
chk "summary" 'procs: 8 orphans, pytest=0 (max 6)' 1
chmod 600 "$T/p/116/environ"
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
# Real sleepers and pidfds. Restrict enumeration to our children and simulate CPU,
# elapsed time and the parent above them, independent of the test runner's cgroup.
python3 - "$S" --procs --no-post <<'PY' || fail=1
import contextlib, io, os, runpy, signal, subprocess, sys
from pathlib import Path
from unittest.mock import patch

root = Path("/proc")
bus_dir = os.environ.pop("CRSS_AUDIT_TEST_BUS")
os.environ.update(CRSS_AUDIT_PROC=str(root), CRSS_AUDIT_SAMPLE_S="2", CRSS_AUDIT_REAP="0",
                  CRSS_AUDIT_CHROME_MIN="20")
children = {}
def spawn(name, *flags, sid=None):
    env = dict(os.environ)
    for key in ("DISPLAY", "WAYLAND_DISPLAY", "CLAUDE_CODE_SESSION_ID"): env.pop(key, None)
    if name in ("display", "display_idle"): env["DISPLAY"] = ":1"
    if sid: env["CLAUDE_CODE_SESSION_ID"] = sid
    proc = subprocess.Popen(["bash", "-c", 'exec -a "$0" python3 -c \'print("ready", flush=True); import time; time.sleep(120)\' "$@"',
                             "claude" if name == "session" else "chrome", *flags], stdout=subprocess.PIPE, env=env)
    children[name] = proc
    assert proc.stdout.readline() == b"ready\n"
    return root / str(proc.pid)

def audit(*options, post=False):
    phase = 0
    reused_final_reads = 0
    def advance(_):
        nonlocal phase
        phase += 1
    def read(path, mode):
        nonlocal reused_final_reads
        if path.name == "uptime": return io.BytesIO(f"{up + 1260} 0".encode())
        if path.name == "cgroup":
            return io.BytesIO(b"0::/render.service/child" if path.parent == service else b"0::/app.slice/test.scope")
        if path.name == "comm" and path.parent == parent: return io.BytesIO(b"bash")
        if path.name == "cmdline" and path.parent == parent: return io.BytesIO(b"bash\0")
        if path.parent in anc_meta and path.name in ("comm", "cmdline"):
            idx = 0 if path.name == "comm" else 1
            return io.BytesIO(anc_meta[path.parent][idx])
        if path.name != "stat": return io.open(path, mode)
        fields = path.read_bytes().split()
        if path.parent in (parent, detached_sid, display_idle, *anc_meta): fields[3] = b"1"
        if path.parent in child_parent: fields[3] = child_parent[path.parent].name.encode()
        if path.parent == young: fields[21] = str(int((up + 1200)*clk)).encode()
        if path.parent == display_idle:
            fields[21] = str(int((up - 740)*clk)).encode()
            fields[13] = b"0"
        else:
            fields[13] = str(clk * (min(phase, 1) if path.parent in (burst, browser) else phase)).encode()
        if path.parent == reused and phase == 2:
            reused_final_reads += 1
            if reused_final_reads > 1: fields[21] = str(int(fields[21]) + 1).encode()
        return io.BytesIO(b" ".join(fields))
    def cmdline(path):
        if path.name == "cmdline" and path.parent in anc_meta: return anc_meta[path.parent][1]
        data = original_bytes(path)
        if path == changed / "cmdline" and phase == 2: return b"other\0"
        return data
    output = io.StringIO()
    argv = [sys.argv[1], "--procs", *(() if post else ("--no-post",)), *options]
    if post: os.environ["CRSS_AUDIT_BUS_DIR"] = bus_dir
    else: os.environ.pop("CRSS_AUDIT_BUS_DIR", None)
    with patch.object(Path, "iterdir", return_value=paths), patch("builtins.open", read), \
         patch.object(Path, "read_bytes", cmdline), patch("time.sleep", advance), \
         patch.object(sys, "argv", argv), contextlib.redirect_stdout(output):
        try: runpy.run_path(sys.argv[0], run_name="__main__")
        except SystemExit as exc: assert exc.code == 0
    return output.getvalue()

try:
    gpu = ("--type=gpu-process", "--headless=new")
    old = spawn("gpu", *gpu)
    spawn("main", "--headless")
    browser = spawn("browser", "--headless")
    inherited = spawn("inherited", "--type=gpu-process")
    young = spawn("young", *gpu)
    service = spawn("service", *gpu)
    protected = spawn("protected", *gpu)
    session = spawn("session")
    burst = spawn("burst", *gpu)
    changed = spawn("changed", *gpu)
    reused = spawn("reused", *gpu)
    spawn("operator", "--user-data-dir=/profile", "--type=gpu-process")
    spawn("display", "--user-data-dir=/profile", *gpu)
    display_idle = spawn("display_idle", "--headless")
    detached_sid = spawn("detached_sid", *gpu, sid="SID1")
    ccd_anc = spawn("ccd_anc"); ccd_child = spawn("ccd_child", *gpu)
    srv_anc = spawn("srv_anc"); srv_child = spawn("srv_child", *gpu)
    agy_anc = spawn("agy_anc"); agy_child = spawn("agy_child", *gpu)
    codex_anc = spawn("codex_anc"); codex_child = spawn("codex_child", *gpu)
    devin_anc = spawn("devin_anc"); devin_child = spawn("devin_child", *gpu)
    tmux_anc = spawn("tmux_anc"); tmux_child = spawn("tmux_child", *gpu)
    anc_meta = {
        ccd_anc: (b"2.1.345-0cb6427", b"/home/agents/.claude/remote/ccd-cli/2.1.345-0cb6427fc088\0--resume\0"),
        srv_anc: (b"server", b"/home/agents/.claude/remote/srv/1.0/server\0"),
        agy_anc: (b"agy", b"agy\0-p\0"),
        codex_anc: (b"codex", b"codex\0exec\0"),
        devin_anc: (b"devin", b"devin\0-p\0"),
        tmux_anc: (b"tmux: server", b"tmux\0new-session\0"),
    }
    child_parent = {
        protected: session, inherited: browser,
        ccd_child: ccd_anc, srv_child: srv_anc, agy_child: agy_anc,
        codex_child: codex_anc, devin_child: devin_anc, tmux_child: tmux_anc,
    }
    paths = [root / str(p.pid) for p in children.values()]
    parent = root / str(os.getpid())
    original_bytes = Path.read_bytes
    clk = os.sysconf("SC_CLK_TCK")
    up = int((old / "stat").read_bytes().split()[21]) / clk
    out = audit()
    assert f"chrome-gpu pid={old.name} age=21m cpu=100.0%" in out and "procs: 6 orphans" in out, out
    assert f"orphan chrome pid={display_idle.name} age=1h cpu=0.0%" in out, out
    assert all(p.poll() is None for p in children.values())
    out = audit("--reap", post=True)
    assert f"skipped changed process pid={changed.name}" in out, out
    assert f"skipped changed process pid={reused.name}" in out, out
    posts = (Path(bus_dir) / "posts").read_text()
    assert f"kill {display_idle.name}" in posts, posts
    for skip_pid in (changed.name, reused.name, old.name):
        assert skip_pid not in posts, posts
    for name, proc in children.items():
        if name in ("gpu", "main", "inherited"):
            assert f"sent SIGTERM pid={proc.pid}" in out and proc.wait(timeout=3) == -signal.SIGTERM, out
        else:
            assert proc.poll() is None and (name in ("changed", "reused", "display_idle") or f"pid={proc.pid} " not in out), (name, out)
finally:
    for proc in children.values():
        if proc.poll() is None: proc.terminate()
        proc.wait()
PY
[ $fail = 0 ] && echo "ok workspace-audit-procs"; exit $fail
