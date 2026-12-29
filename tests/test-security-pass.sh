#!/usr/bin/env bash
# Security regressions: rm-guard globs/wrappers, transcript sid traversal.
set -u
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
T=$(mktemp -d) || exit 1
trap 'kill "${SP:-}" 2>/dev/null || true; rm -rf "$T"' EXIT
fail=0
check() { if "${@:2}"; then echo "PASS: $1"; else echo "FAIL: $1"; fail=1; fi; }

check "tg-approve: bypass rm guard denies globs and wrappers" python3 -IB - "$ROOT" <<'PY'
import importlib.util, sys
spec = importlib.util.spec_from_file_location("tg", sys.argv[1] + "/hooks/tg-approve/__init__.py")
tg = importlib.util.module_from_spec(spec); spec.loader.exec_module(tg)
ev = dict(hook_event_name="PermissionRequest", session_id="demo", cwd="/work",
          permission_mode="bypassPermissions", tool_name="Bash", tool_input={})
for cmd in ("bash -O extglob -c '/bin/+([r])m -f x'", "/bin/r[^g-i] -f x", "/bin/r[[.m.]] -f x",
            "/bin/r'[a-\\z]' -f x", "find . -exec $(echo r)m -f x \\;", "find . -exec sh -c 'r$@m -f x' \\;",
            "su -c \"$(echo r)m -f x\"", "time -p $(echo r)m -f x", "coproc $(echo r)m -f x",
            "shopt -s expand_aliases\nalias x=$(printf r; printf m)\nx -rf .", "alias x=`echo rm`; x -rf .",
            "shopt -s expand_aliases\nalias x='true; $(printf r; printf m)'\nx -rf .",
            "shopt -s expand_aliases\nalias x='( $(printf r)m -f x )'\nx -rf .",
            "alias e='\"$(printf r; printf m)\"'", "alias a=$'\"$(printf r; printf m)\"'", 'alias "x=$(printf r; printf m)"',
            "alias b=\\\"$(printf r; printf m)\\\"", "alias c=\\'$(printf r; printf m)\\'", "alias d='true; \"$(printf r)m\" -f x'",
            "find . -name alias -exec $(printf r; printf m) {} \\;"):
    try:
        tg.prompt(dict(ev, tool_input={"command": cmd}))
    except ValueError:
        continue
    raise SystemExit("allowed: " + cmd)
tg.prompt(dict(ev, tool_input={"command": "echo make test"}))
for cmd in ("env ROOT=$(pwd) printenv ROOT", 'alias "$name"', 'alias python="$(command -v python3 2>/dev/null || command -v python)"',
            'alias root="cd $(git rev-parse --show-toplevel)"', "alias ll='ls -l'",
            'alias here="cd $(printf %q "$PWD")"', 'alias cat="$(command -v bat || echo cat)"',
            'alias x=\'git commit -m "foo; $(printf x)"\''):
    tg.prompt(dict(ev, tool_input={"command": cmd}))
PY

check "crss-records trust: a planted .git file does not get another repo trusted" python3 -IB - "$ROOT" <<'PY'
import json, os, subprocess, sys, tempfile
with tempfile.TemporaryDirectory() as t:
    t = os.path.realpath(t)
    def git(*a):
        subprocess.run(["git", "-c", "user.name=t", "-c", "user.email=t@t", *a], check=True, capture_output=True)
    def trusted(folder):
        with open(t + "/.claude.json", "w") as f:
            f.write("{}")
        subprocess.run([sys.executable, sys.argv[1] + "/scripts/crss-records.py", "trust", folder], check=True, env=dict(os.environ, HOME=t))
        with open(t + "/.claude.json") as f:
            return set(json.load(f)["projects"])
    git("init", "-q", t + "/repo")
    git("-C", t + "/repo", "commit", "-q", "--allow-empty", "-m", "x")
    git("-C", t + "/repo", "worktree", "add", "-q", t + "/wt")
    for d in ("/repo/sub", "/wt/sub", "/bad", "/repo "):
        os.mkdir(t + d)
    with open(t + "/wt/.git") as f, open(t + "/bad/.git", "w") as g, open(t + "/repo /.git", "w") as h:
        link = f.read()
        g.write(link)
        h.write(link)
    for d in ("/repo", "/repo/sub", "/wt", "/wt/sub"):
        assert trusted(t + d) == {t + d, t + "/repo"}, d
    for d in ("/bad", "/repo "):
        assert trusted(t + d) == {t + d}, d
PY

export HOME=$T/home CRSS_STATE=$T/state CRSS_CONFIG=$T/none CRSS_NO_SYSTEMD=1
mkdir -p "$HOME/.claude/projects/p" "$HOME/.claude/projects/-srv-demo" "$HOME/.claude/sessions" "$CRSS_STATE" "$T/bin"
printf '%s\n' '{"type":"custom-title","customTitle":"SECRET_TITLE"}' >"$HOME/secret.jsonl"
touch -d '5 days ago' "$HOME/secret.jsonl"
sleep 300 & SP=$!
printf '{"pid":%s,"sessionId":"../../../secret","status":"idle","version":"v"}\n' "$SP" >"$HOME/.claude/sessions/$SP.json"
cat >"$T/tmux-fake" <<EOF
#!/bin/sh
case "\$1" in
  has-session) exit 0 ;;
  list-sessions) echo ah_evil ;;
  display-message) case "\$*" in *pane_pid*) echo $SP ;; *pane_current_path*) echo /srv/demo ;; esac ;;
  *) exit 0 ;;
esac
EOF
chmod +x "$T/tmux-fake"
out=$(CRSS_TMUX="$T/tmux-fake" bash "$ROOT/scripts/crss.sh" ls)
check "crss ls: record sessionId cannot glob out of projects" bash -c '[ "$1" != *SECRET_TITLE* ]' _ "$out"
cat >"$T/bin/crss" <<'EOF'
#!/bin/sh
printf '%s\n' '[{"name":"evil","status":"idle","version":"-","sid":"../../../secret","dir":"/srv/demo","by":"","title":"x"}]'
EOF
chmod +x "$T/bin/crss"
out=$(PATH="$T/bin:$PATH" LAUNCHER_LEDGER="$T/ledger" python3 "$ROOT/scripts/rook-report.py" fleet)
check "rook-report: sid with traversal is not used as a transcript path" bash -c '[ "$1" != *5d* ] && [[ $1 == *evil* ]]' _ "$out"
cat >"$T/bin/crss" <<'EOF'
#!/bin/sh
printf '%s\n' '[{"name":"../secret","status":"idle","version":"-","sid":"x","dir":"/srv/demo","by":"","title":"x"}]'
EOF
chmod +x "$T/bin/crss"
printf '%s\n' '--model SECRET_MODEL' >"$T/secret.env"
out=$(PATH="$T/bin:$PATH" LAUNCHER_LEDGER="$T/ledger" python3 "$ROOT/scripts/rook-report.py" fleet)
check "rook-report: a session name with traversal is not used as an env path" bash -c '[ "$1" != *SECRET_MODEL* ] && [[ $1 == *UNAVAILABLE* ]]' _ "$out"
mkdir -p "$T/bin"
cat >"$T/bin/bus" <<'EOF'
#!/bin/sh
echo "BUS|$1|$2|$3|$4|$BUS_SENDER" >>"$BUSLOG"
case $1 in post) echo '{"sequence":1,"message_id":"m1"}' ;; esac
EOF
chmod +x "$T/bin/bus"
: >"$T/buslog"
PATH="$T/bin:$PATH" BUSLOG="$T/buslog" BUS_SENDER=x python3 "$ROOT/scripts/bus-audit.py" audit 'ghp_0123456789abcdefXYZ' refused '' </dev/null >/dev/null 2>&1 || true
check "bus-audit: a secret target name is withheld" bash -c '! grep -q ghp_ "$1" && grep -q "to=withheld outcome=refused body withheld" "$1"' _ "$T/buslog"
: >"$T/buslog"
printf hello | PATH="$T/bin:$PATH" BUSLOG="$T/buslog" BUS_SENDER=rules-check-owner-1226 python3 "$ROOT/scripts/bus-audit.py" registered hooks-parity-owner-1226 delivered '' >/dev/null 2>&1 || true
for n in agent_host_integration_review_1228 Agent-Host-Integration-Review-1228 9a6ea2bb-9d72-4add-94d6-34215bdb5737; do
  printf hello | PATH="$T/bin:$PATH" BUSLOG="$T/buslog" BUS_SENDER=x python3 "$ROOT/scripts/bus-audit.py" registered "$n" delivered '' >/dev/null 2>&1 || true
done
check "bus-audit: long names and ids are not read as keys" bash -c '[ "$(grep -c "|hello|" "$1")" = 4 ]' _ "$T/buslog"
check "bus-audit: a long dated session name keeps its own mailbox" grep -qF 'BUS|post|hooks-parity-owner-1226|hello|note|rules-check-owner-1226' "$T/buslog"
exit $fail
