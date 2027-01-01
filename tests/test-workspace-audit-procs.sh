#!/usr/bin/env bash
# workspace-audit --procs against a fixture /proc: flags old idle orphans only, with owner from sid; pytest fan-out threshold.
set -u
# shellcheck disable=SC1090,SC1091
. "$(dirname "$0")/lib/no-live-model.sh"
S="$(cd "$(dirname "$0")/.." && pwd)/scripts/workspace-audit.py"
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
mkdir -p "$T/bin" "$T/ws" "$T/sess" "$T/p" "$T/bus/bin"; fail=0
printf '#!/bin/sh\ncase "${CRSS_AUDIT_CRSS_MODE:-}" in\n  empty) echo "[]" ;;\n  fail) exit 1 ;;\n  *) echo '"'"'[{"name":"foo","sid":"SID1","dir":"%s/ws/foo"}]'"'"' ;;\nesac\n' "$T" >"$T/bin/crss"; chmod +x "$T/bin/crss"
printf '#!/usr/bin/env python3\nimport os, sys\nopen(os.path.join(os.environ["CRSS_AUDIT_BUS_DIR"], "posts"), "a").write(" ".join(sys.argv[1:]) + "\\n")\n' >"$T/bus/bin/coordination_bus_cli.py"
export PATH="$T/bin:$PATH" CRSS_AUDIT_WORKSPACE="$T/ws" CRSS_AUDIT_SESSIONS="$T/sess" CRSS_AUDIT_OUT="$T/out.md" CRSS_AUDIT_PROC="$T/p" CRSS_AUDIT_CGROUP="$T/cg" CRSS_AUDIT_SAMPLE_S=0 CRSS_AUDIT_TEST_BUS="$T/bus"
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
# Reparented headless Chrome protected by live owner in leaf .scope cgroup.procs; dead/non-scope not protected; --headless=<any>.
mk 120 1 120000 2.1.345-0cb6427 /user.slice/session-ccd.scope x /home/youruser/.claude/remote/ccd-cli/2.1.345 --resume
mk 121 1 120000 chrome /user.slice/session-ccd.scope x /usr/bin/chrome --headless
mk 122 1 120000 server /user.slice/session-srv.scope x /home/youruser/.claude/remote/srv/1.0/server
mk 123 1 120000 chrome /user.slice/session-srv.scope x /usr/bin/chrome --headless
mk 124 1 120000 tmux /user.slice/session-tmux.scope x tmux new-session
mk 125 1 120000 chrome /user.slice/session-tmux.scope x /usr/bin/chrome --headless
mk 126 1 120000 claude /user.slice/session-dead.scope x claude
sed -i 's/ S / Z /' "$T/p/126/stat"
mk 127 1 120000 chrome /user.slice/session-dead.scope x /usr/bin/chrome --headless
mk 128 1 120000 chrome /user.slice/shared.slice x /usr/bin/chrome --headless
mk 129 1 120000 chrome /user.slice/a x /usr/bin/chrome --headless=custom
# Detached batch scope: sid on a live claude (argv, not crss ls) owns it; a sid nobody holds does not.
B=11111111-1111-4111-8111-111111111111
mk 130 1 120000 claude /user.slice/session-holder.scope x claude --session-id "$B"
mk 131 1 120000 chrome /user.slice/app.slice/batch-131.scope "$B" /usr/bin/chrome --headless
mk 132 1 120000 chrome /user.slice/app.slice/batch-132.scope 22222222-2222-4222-8222-222222222222 /usr/bin/chrome --headless
mk 133 1 120000 python3 /user.slice/a x $'python3\nFAKE \033[31m' -m http.server 16
mkdir -p "$T/cg/user.slice/session-ccd.scope" "$T/cg/user.slice/session-srv.scope" "$T/cg/user.slice/session-tmux.scope" "$T/cg/user.slice/session-dead.scope" "$T/cg/user.slice/shared.slice"
printf '120\n121\n' >"$T/cg/user.slice/session-ccd.scope/cgroup.procs"
printf '122\n123\n' >"$T/cg/user.slice/session-srv.scope/cgroup.procs"
printf '124\n125\n' >"$T/cg/user.slice/session-tmux.scope/cgroup.procs"
printf '126\n99999\n127\n' >"$T/cg/user.slice/session-dead.scope/cgroup.procs"
printf '120\n128\n' >"$T/cg/user.slice/shared.slice/cgroup.procs"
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
chk "ccd-cli scope protects reparented chrome" 'pid=121 ' 0
chk "srv scope protects reparented chrome" 'pid=123 ' 0
chk "tmux scope protects reparented chrome" 'pid=125 ' 0
chk "zombie owner in scope does not protect" 'orphan chrome pid=127 ' 1
chk "non-scope slice does not protect" 'orphan chrome pid=128 ' 1
chk "arbitrary --headless=<any> matched" 'orphan chrome pid=129 ' 1
chk "batch scope held by live claude" 'pid=131 ' 0
chk "batch scope with no live holder" 'orphan chrome pid=132 ' 1
chk "summary" 'procs: 13 orphans, pytest=0 (max 6)' 1
printf '%s\n' "$o" | grep -q $'\033' && { echo "FAIL orphan cmd control chars"; fail=1; }
chk "orphan cmd control chars become spaces" 'cmd=python3 FAKE  .31m' 1
chmod 600 "$T/p/116/environ"
[ -e "$T/out.md" ] && { echo "FAIL --procs wrote OUT"; fail=1; }
for i in 1 2 3 4 5 6; do mk 20$i 50 10 python3 /user.slice/a x python3 -m pytest tests; done
o=$(out); chk "6 pytest ok" 'pytest=6 (max 6)' 1
mk 207 50 10 pytest /user.slice/a x /usr/bin/pytest
o=$(out); chk "7 pytest flagged" 'pytest=7 (max 6)' 1
# A wrapper and its pytest child are one run; a parallel runner's children are each a run.
rm -rf "$T"/p/20[1-7]
for i in 1 2 3 4; do
  mk 40$i 50 10 timeout /user.slice/a x timeout 600 pytest -q
  mk 41$i 40$i 10 python3 /user.slice/a x python3 /usr/bin/pytest -q
done
o=$(out); chk "wrapper and child count once" 'pytest=4 (max 6)' 1
rm -rf "$T"/p/4[01][1-4]
mk 420 50 10 xargs /user.slice/a x xargs -P8 pytest
for i in 1 2 3 4 5 6 7 8; do mk 43$i 420 10 pytest /user.slice/a x /usr/bin/pytest; done
o=$(out); chk "parallel runner children each count" 'pytest=8 (max 6)' 1
rm -rf "$T"/p/420 "$T"/p/43[1-8]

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
import contextlib, io, json, os, runpy, signal, subprocess, sys
from pathlib import Path
from unittest.mock import patch

root = Path("/proc")
bus_dir = os.environ.pop("CRSS_AUDIT_TEST_BUS")
os.environ.update(CRSS_AUDIT_PROC=str(root), CRSS_AUDIT_SAMPLE_S="2", CRSS_AUDIT_REAP="0",
                  CRSS_AUDIT_CHROME_MIN="20")
children = {}
server = None
def spawn(name, *flags, sid=None, argv0=None, cwd=None):
    env = dict(os.environ, PYBIN=sys.executable)  # python3 on PATH may be a wrapper that drops argv[0]
    for key in ("DISPLAY", "WAYLAND_DISPLAY", "CLAUDE_CODE_SESSION_ID"): env.pop(key, None)
    if name in ("display", "display_idle", "disp_browser"): env["DISPLAY"] = ":1"
    if sid: env["CLAUDE_CODE_SESSION_ID"] = sid
    proc = subprocess.Popen(["bash", "-c", 'exec -a "$0" "$PYBIN" -c \'print("ready", flush=True); import time; time.sleep(120)\' "$@"',
                             argv0 or ("claude" if name == "session" else "chrome"), *flags], stdout=subprocess.PIPE, env=env, cwd=cwd)
    children[name] = proc
    assert proc.stdout.readline() == b"ready\n"
    return root / str(proc.pid)

def audit(*options, post=False, cool=frozenset(), crss_mode=""):
    phase = 0
    reused_final_reads = 0
    def advance(_):
        nonlocal phase
        phase += 1
    def read(path, mode):
        nonlocal reused_final_reads
        if path.name == "uptime": return io.BytesIO(f"{up + 1260} 0".encode())
        if path.name == "cgroup":
            if path.parent == service: return io.BytesIO(b"0::/render.service/child")
            if path.parent in (ccd_anc, ccd_reparented): return io.BytesIO(b"0::/user.slice/session-live-ccd.scope")
            return io.BytesIO(b"0::/app.slice/test.scope")
        if path.name == "cgroup.procs" and path.parent.name == "session-live-ccd.scope":
            return io.BytesIO(f"{ccd_anc.name}\n{ccd_reparented.name}\n".encode())
        if path.name == "comm" and path.parent == parent: return io.BytesIO(b"bash")
        if path.name == "cmdline" and path.parent == parent: return io.BytesIO(b"bash\0")
        if path.parent in anc_meta and path.name in ("comm", "cmdline"):
            idx = 0 if path.name == "comm" else 1
            return io.BytesIO(anc_meta[path.parent][idx])
        if path.name != "stat": return io.open(path, mode)
        fields = path.read_bytes().split()
        if path.parent in (parent, detached_sid, display_idle, ccd_reparented, *anc_meta, server): fields[3] = b"1"
        if path.parent in child_parent: fields[3] = child_parent[path.parent].name.encode()
        if path.parent == young: fields[21] = str(int((up + 1200)*clk)).encode()
        if path.parent in (display_idle, server):
            fields[21] = str(int((up - 740)*clk)).encode()
            fields[13] = b"0"
        elif path.parent in cool:
            fields[13] = b"0"
        else:
            fields[13] = str(clk * (min(phase, 1) if path.parent in (burst, browser, browser_deep, zygote, anc_changed) else phase)).encode()
        if path.parent == reused and phase == 2:
            reused_final_reads += 1
            if reused_final_reads > 1: fields[21] = str(int(fields[21]) + 1).encode()
        return io.BytesIO(b" ".join(fields))
    def cmdline(path):
        if path.name == "cmdline" and path.parent in anc_meta: return anc_meta[path.parent][1]
        if path.name == "environ" and path.parent == wiped: return b"\0chrome\0"  # Chrome wipes environ: no PATH, no DISPLAY
        data = original_bytes(path)
        if path in (changed / "cmdline", anc_changed / "cmdline") and phase == 2: return b"other\0"
        return data
    output = io.StringIO()
    argv = [sys.argv[1], "--procs", *(() if post else ("--no-post",)), *options]
    if crss_mode: os.environ["CRSS_AUDIT_CRSS_MODE"] = crss_mode
    else: os.environ.pop("CRSS_AUDIT_CRSS_MODE", None)
    if post: os.environ["CRSS_AUDIT_BUS_DIR"] = bus_dir
    else: os.environ.pop("CRSS_AUDIT_BUS_DIR", None)
    live_paths = [root / str(p.pid) for p in children.values() if p.poll() is None]
    with patch.object(Path, "iterdir", return_value=live_paths), patch("builtins.open", read), \
         patch.object(Path, "read_bytes", cmdline), patch("time.sleep", advance), \
         patch.object(sys, "argv", argv), contextlib.redirect_stdout(output):
        try: runpy.run_path(sys.argv[0], run_name="__main__")
        except SystemExit as exc: assert exc.code == 0
    return output.getvalue()

try:
    ws = Path(os.environ["CRSS_AUDIT_WORKSPACE"])
    sessdir = ws / "foo"; sessdir.mkdir(parents=True, exist_ok=True)
    tool_dir = ws / "toolbox"; tool_dir.mkdir(parents=True, exist_ok=True)
    config = ws / "config"; config.mkdir(parents=True, exist_ok=True)
    os.environ["CRSS_HOME"] = str(config)
    (config / "tool-index.md").write_text(f"| t | {tool_dir}/tool.py | human | example |\n")
    gpu = ("--type=gpu-process", "--headless=new")
    old = spawn("gpu", *gpu)
    owned_cwd = spawn("owned_cwd", "--headless", cwd=sessdir)
    owned_tool = spawn("owned_tool", "--headless", cwd=tool_dir)
    spawn("main", "--headless")
    browser = spawn("browser", "--headless")
    inherited = spawn("inherited", "--type=gpu-process")
    browser_deep = spawn("browser_deep", "--headless")
    zygote = spawn("zygote", "--type=zygote")
    gpu_deep = spawn("gpu_deep", *gpu)
    anc_changed = spawn("anc_changed", "--headless")
    anc_changed_gpu = spawn("anc_changed_gpu", *gpu)
    cool = spawn("cool", *gpu)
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
    wiped = spawn("wiped", "--headless")
    disp_browser = spawn("disp_browser", "--headless"); disp_child = spawn("disp_child", *gpu)
    detached_sid = spawn("detached_sid", *gpu, sid="SID1")
    ccd_anc = spawn("ccd_anc"); ccd_child = spawn("ccd_child", *gpu)
    ccd_reparented = spawn("ccd_reparented", *gpu)
    srv_anc = spawn("srv_anc"); srv_child = spawn("srv_child", *gpu)
    agy_anc = spawn("agy_anc"); agy_child = spawn("agy_child", *gpu)
    codex_anc = spawn("codex_anc"); codex_child = spawn("codex_child", *gpu)
    devin_anc = spawn("devin_anc"); devin_child = spawn("devin_child", *gpu)
    tmux_anc = spawn("tmux_anc"); tmux_child = spawn("tmux_child", *gpu)
    anc_meta = {
        ccd_anc: (b"2.1.345-0cb6427", b"/home/youruser/.claude/remote/ccd-cli/2.1.345-0cb6427fc088\0--resume\0"),
        srv_anc: (b"server", b"/home/youruser/.claude/remote/srv/1.0/server\0"),
        agy_anc: (b"agy", b"agy\0-p\0"),
        codex_anc: (b"codex", b"codex\0exec\0"),
        devin_anc: (b"devin", b"devin\0-p\0"),
        tmux_anc: (b"tmux: server", b"tmux\0new-session\0"),
    }
    child_parent = {
        protected: session, inherited: browser, disp_child: disp_browser,
        zygote: browser_deep, gpu_deep: zygote, anc_changed_gpu: anc_changed,
        ccd_child: ccd_anc, srv_child: srv_anc, agy_child: agy_anc,
        codex_child: codex_anc, devin_child: devin_anc, tmux_child: tmux_anc,
    }
    parent = root / str(os.getpid())
    original_bytes = Path.read_bytes
    clk = os.sysconf("SC_CLK_TCK")
    up = int((old / "stat").read_bytes().split()[21]) / clk
    out = audit()
    assert f"chrome-gpu pid={old.name} age=21m cpu=100.0%" in out, out
    assert f"orphan chrome pid={display_idle.name} age=33m cpu=0.0%" in out, out
    assert f"pid={ccd_reparented.name} " not in out, out
    assert f"pid={owned_cwd.name} " not in out, out
    assert any(f"pid={owned_tool.name} " in line and "owner=human" in line for line in out.splitlines()), out
    assert all(p.poll() is None for p in children.values())

    # Failed or empty crss ls skips reap and leaves every process alive.
    for bad_mode in ("empty", "fail"):
        out = audit("--reap", crss_mode=bad_mode)
        assert "skipped reap" in out, out
        assert all(p.poll() is None for p in children.values())

    # --reap kills each flagged chrome/chrome-gpu by recorded PID, targets the
    # unowned headless Chrome ancestor for a gpu child, and skips changed PIDs.
    # Younger than CRSS_AUDIT_CHROME_MIN (ages are 33m here): idle but not eligible, so nothing is signalled.
    os.environ["CRSS_AUDIT_CHROME_MIN"] = "60"
    out = audit("--reap")
    assert "SIGTERM" not in out and all(p.poll() is None for p in children.values()), out
    os.environ["CRSS_AUDIT_CHROME_MIN"] = "20"
    out = audit("--reap", post=True)
    assert f"skipped changed process pid={changed.name}" in out, out
    assert f"skipped changed process pid={reused.name}" in out, out
    assert f"skipped changed process pid={anc_changed_gpu.name}" in out, out
    assert f"sent SIGTERM pid={old.name} age=21m kind=chrome-gpu" in out, out
    assert f"target={browser.name} pid={inherited.name}" in out, out
    assert f"target={browser_deep.name} pid={gpu_deep.name}" in out, out
    assert f"sent SIGTERM pid={wiped.name} age=21m kind=chrome" in out, out  # wiped environ: DISPLAY not evaluable, other guards decide
    assert f"pid={owned_cwd.name} " not in out, out
    assert children["owned_cwd"].poll() is None and children["owned_tool"].poll() is None, out
    # DISPLAY set or younger than CRSS_AUDIT_CHROME_MIN: reported, never reaped.
    assert f"pid={display_idle.name} age=33m kind=chrome" not in out, out
    assert f"pid={disp_child.name} age" not in out and f"target={disp_browser.name}" not in out, out  # DISPLAY on the target only: survives
    killed = ("gpu", "main", "browser", "browser_deep", "cool", "burst", "wiped")
    for name, proc in children.items():
        if name in killed:
            assert proc.wait(timeout=3) == -signal.SIGTERM, (name, out)
        else:
            assert proc.poll() is None, (name, out)
    out = audit("--reap")
    for name, proc in children.items():
        if name not in killed:
            assert proc.poll() is None, (name, out)

    # CRSS_AUDIT_REAP=1 is the same opt-in; other kinds (servers) are never killed.
    env_gpu = spawn("env_gpu", *gpu)
    server = spawn("server", "-m", "http.server", argv0="python3")
    out = audit()
    assert f"orphan http.server pid={server.name}" in out, out
    assert children["env_gpu"].poll() is None and children["server"].poll() is None, out
    os.environ["CRSS_AUDIT_REAP"] = "1"
    out = audit()
    assert children["env_gpu"].wait(timeout=3) == -signal.SIGTERM, out
    assert children["server"].poll() is None, out
finally:
    for proc in children.values():
        if proc.poll() is None: proc.terminate()
        proc.wait()
PY
[ $fail = 0 ] && echo "ok workspace-audit-procs"; exit $fail
