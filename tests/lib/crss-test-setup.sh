#!/usr/bin/env bash
# Shared setup for the split test-crss files: private tmux socket, fake HOME, fake claude, helpers.
set -uo pipefail
ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd); C=$ROOT/scripts/crss.sh
# Every run (including the cleanup fixtures) registers before starting tmux.
# Never search the caller's tmux directory, even for an apparently dead PID.
registry=${TMPDIR:-/tmp}/crss-test-$UID
mkdir -m 700 -- "$registry" 2>/dev/null || [[ -d $registry ]] || exit 1
[[ ! -L $registry && -O $registry && $(stat -c %a "$registry") == 700 ]] || exit 1
unrelated=crss-test-99999999  # deliberately impossible PID on Linux

clean_run() {
    local dir=$1 name=crss-test-$2 socket
    for socket in "$dir/tmux-$UID/"{"$name","$name-old"} \
                  "$dir/run.foreign/tmux-$UID/"{"$unrelated","$unrelated-old"} \
                  "$dir/tm/tmux-$UID/"{default,other}; do
        [[ -S $socket && ! -L $socket && ! -L ${socket%/*} ]] || continue
        tmux -S "$socket" kill-server 2>/dev/null
    done
    rm -rf -- "$dir"
}

clean_stale_servers() {
    local dir pid
    for dir in "$registry"/run.*; do
        [[ -d $dir && -O $dir && ! -L $dir && ! -L $dir/tm && ! -L $dir/run.foreign ]] || continue
        [[ -f $dir/.crss-owner && ! -L $dir/.crss-owner ]] || continue
        if ! read -r pid <"$dir/.crss-owner" || ! [[ $pid =~ ^[1-9][0-9]*$ ]]; then continue; fi
        kill -0 "$pid" 2>/dev/null && continue
        [[ -d /proc/$pid ]] && continue
        clean_run "$dir" "$pid"
    done
}

start_run() {
    owner=$BASHPID
    T=$(mktemp -d "$registry/run.XXXXXXXX") || exit 1
    trap 'clean_run "$T" "$owner"' EXIT
    echo "$owner" >"$T/.crss-owner" || exit 1
    export TMUX_TMPDIR=$T
    SOCK=crss-test-$owner
}
clean_stale_servers
start_run
# shellcheck disable=SC2034  # F is read by the sourcing test
F=0
export HOME=$T/home CRSS_STATE=$T/state CRSS_TMUX="tmux -L $SOCK" CRSS_CLAUDE=$T/claude CRSS_CONFIG=$T/none
export CRSS_BACKOFF=1 CRSS_PAUSE=1 CRSS_SPAWN_GAP=0 CRSS_SID_POLL=1 CRSS_NO_SYSTEMD=1 FAKE_LOG=$T/log TERM=xterm
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@example.com GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@example.com
unset CRSS_MODEL CLAUDE_SESSION_MODEL TMUX CLAUDE_CODE_SESSION_ID CRSS_BY CLAUDE_CODE_EXPERIMENTAL_CODE_MODE; export CRSS_CGROUP=/dev/null; mkdir -p "$HOME/.claude" "$T/work" "$T/proj"; echo '{}' >"$HOME/.claude.json"
ln -s "$T/proj" "$HOME/.claude/projects" # a symlink, as on a host that keeps transcripts elsewhere
unset BUS_SENDER; export CRSS_NAME=orch BUSLOG=$T/log.bus
mkdir -p "$T/bin" "$HOME/.config/agent-host"
printf '%s\n' '{"mailboxes":[{"mailbox":"a1","owner_session_prefix":"ah_a1","launcher":"claude-launcher"},{"mailbox":"bs1","owner_session_prefix":"ah_bs1","launcher":"claude-launcher"}]}' >"$HOME/.config/agent-host/mailbox-owners.json"
cat >"$T/bin/bus" <<'SH'
#!/bin/sh
# Same argument contract as the installed bus wrapper: post TO SUMMARY [KIND], unknown flags/extra args exit 2.
case ${1:-} in
  post)
    shift
    case ${1:-} in -*|'') echo "usage: bus post TO SUMMARY [KIND]" >&2; exit 2 ;; esac
    if [ $# -lt 2 ] || [ $# -gt 3 ] || [ -z "${BUS_SENDER:-}" ]; then echo "usage: bus post TO SUMMARY [KIND]" >&2; exit 2; fi
    if [ ${#2} -gt 4000 ]; then echo "summary ${#2} chars, max 4000" >&2; exit 2; fi
    printf 'BUS|post|%s|%s|%s|%s\n' "$1" "$2" "${3:-report}" "$BUS_SENDER" >>"$BUSLOG"
    printf '{"message_id":"msg-test17","sequence":17,"recipient":"%s","duplicate":false}\n' "$1" ;;
  ack)
    shift
    if [ $# -lt 2 ] || [ $# -gt 3 ]; then echo "usage: bus ack NAME MESSAGE_ID [note]" >&2; exit 2; fi
    printf 'BUS|ack|%s|%s\n' "$1" "$2" >>"$BUSLOG"
    printf '{"ok":true}\n' ;;
  *) echo "usage: bus post TO SUMMARY [KIND]" >&2; exit 2 ;;
esac
SH
chmod +x "$T/bin/bus"; cp "$T/bin/bus" "$T/bus-contract"
export PATH="$T/bin:$PATH"
: >"$BUSLOG"
mkdir -p "$T/ws/proj"
for x in new-session session-send session-handoff session-doctor; do ln -s "$ROOT/scripts/crss-compat.sh" "$T/bin/$x"; done
export CRSS_BIN=$C CRSS_WORKSPACE=$T/ws

cat >"$T/claude" <<'PY'
#!/usr/bin/env python3
import json, os, sys, threading, time, tty, uuid
a = sys.argv
sid = next(a[i + 1] for i, x in enumerate(a) if x in ("--session-id", "--resume"))
rec = os.environ["HOME"] + "/.claude/sessions/%d.json" % os.getpid()
def w(st):
    os.makedirs(os.path.dirname(rec), exist_ok=True)
    open(rec + ".t", "w").write(json.dumps({"pid": os.getpid(), "sessionId": sid, "status": st, "version": "fake"}))
    os.replace(rec + ".t", rec)
w("idle")
open(os.environ["FAKE_LOG"] + ".args", "a").write(json.dumps(a[1:]) + "\n")
open(os.environ["FAKE_LOG"] + ".cm", "a").write(os.environ.get("CLAUDE_CODE_EXPERIMENTAL_CODE_MODE", "-") + " " + json.dumps(a[1:]) + "\n")
sys.stdout.write("\x1b[?2004h"); sys.stdout.flush()  # enable bracketed paste, as the real TUI does
tty.setraw(0)
buf, paste, d = "", False, ""
while True:
    d += os.read(0, 4096).decode()
    while d:
        if d.startswith("\x1b[200~"): paste, d = True, d[6:]
        elif d.startswith("\x1b[201~"):  # $FAKE_LOG.late: someone types right after a paste lands
            paste, d = False, d[6:]
            if os.path.exists(os.environ["FAKE_LOG"] + ".late"): buf += "late"
            if os.path.exists(os.environ["FAKE_LOG"] + ".slow"): time.sleep(2)  # a loaded host: the paste is drawn late
        elif d[0] in "\r\n" and not paste:
            msg, buf, d = buf, "", d[1:]
            if msg == "/exit": os.remove(rec); os._exit(0)  # not sys.exit: it waits for a pending idle timer, which writes rec again
            if msg == "/clear": sid = str(uuid.uuid4()); w("idle"); continue  # handled in the TUI: a new session id, no turn
            if msg.startswith("/rename "):  # handled in the TUI: a title line (trimmed), no turn, status stays idle
                open(os.environ["HOME"] + "/.claude/projects/p/%s.jsonl" % sid, "a").write(json.dumps({"type": "custom-title", "customTitle": msg[8:].strip(), "sessionId": sid}, separators=(",", ":")) + "\n")
                continue
            if msg == "/compact" and os.path.exists(os.environ["FAKE_LOG"] + ".nocompact"):  # the compact fails: an error line, no boundary
                open(os.environ["HOME"] + "/.claude/projects/p/%s.jsonl" % sid, "a").write('{"type":"system","subtype":"local_command","content":"<local-command-stderr>Error during compaction: limit</local-command-stderr>"}\n')
                continue
            if msg == "/compact":  # handled in the TUI: a compact_boundary line, no turn
                open(os.environ["FAKE_LOG"] + ".compact", "a").write("x\n")
                open(os.environ["HOME"] + "/.claude/projects/p/%s.jsonl" % sid, "a").write(json.dumps({"type": "system", "subtype": "compact_boundary"}, separators=(",", ":")) + "\n")
                continue
            if msg.startswith("/local"):  # a local command: lines in the transcript, status unchanged (user shape, or system/local_command)
                tr = open(os.environ["HOME"] + "/.claude/projects/p/%s.jsonl" % sid, "a"); sysf = msg.startswith("/localsys")
                def line(c): return json.dumps({"type": "system", "subtype": "local_command", "content": c} if sysf else {"type": "user", "message": {"content": c}}) + "\n"
                if "none" in msg: tr.close(); continue  # a command that leaves nothing in the transcript
                if "other" in msg: tr.write(line("<command-name>/zzz</command-name>")); tr.close(); continue  # some other command's lines
                tr.write(line("<command-name>%s</command-name>\n<command-args>x</command-args>" % msg.split()[0]))
                if "quiet" not in msg: tr.write(line("<local-command-stdout>\n\x1b[1mMCP server \"x\" not found\x1b[22m\nsecond</local-command-stdout>"))
                tr.close(); continue
            open(os.environ["FAKE_LOG"], "a").write(json.dumps(msg) + "\n")
            os.makedirs(os.environ["HOME"] + "/.claude/projects/p", exist_ok=True)
            tr = open(os.environ["HOME"] + "/.claude/projects/p/%s.jsonl" % sid, "a")
            tr.write(json.dumps(msg) + "\n" + json.dumps({"type": "user", "message": {"content": msg}}) + "\n")
            if msg == "park":  # the turn ends and leaves a background command: status stays shell, as the real CLI reports it
                tr.write(json.dumps({"type": "assistant", "message": {"stop_reason": "end_turn"}}) + "\n" + json.dumps({"type": "user", "isMeta": True, "message": {"content": "note"}}) + "\n")
                tr.close(); w("shell"); continue
            if msg == "midturn":  # a turn in progress with a command running, and a sub-agent that has finished
                tr.write(json.dumps({"type": "assistant", "message": {"stop_reason": "tool_use"}}) + "\n" + json.dumps({"type": "assistant", "isSidechain": True, "message": {"stop_reason": "end_turn"}}) + "\n")
                tr.close(); w("shell"); continue
            tr.close()
            if msg == "hold-busy": w("busy"); continue  # stay busy until the handoff check releases us
            if msg == "release-busy": w("idle"); continue
            w("shell" if msg == "run-shell" else "busy"); threading.Timer(2, w, ["idle"]).start()
        else: buf, d = buf + ("\n" if d[0] == "\r" else d[0]), d[1:]
    os.write(1, ("\r\n\x1b[39m\u276f \xa0" + ("" if buf or os.path.exists(os.environ["FAKE_LOG"] + ".noghost") else "\x1b[2mghost text\x1b[22m") + buf.replace("\n", "\r\n") + "\r\n" + "\u2500" * 20).encode())  # the input box, as the TUI draws it
PY
chmod +x "$T/claude"

# shellcheck disable=SC1090,SC1091
# shellcheck source=check.sh
. "$(dirname "${BASH_SOURCE[0]}")/check.sh"
wait_for() { local _; for _ in $(seq $(($1 * 5))); do eval "$2" && return 0; sleep 0.2; done; return 1; } # up to $1 seconds
st() { "$C" ls --json | jq -r --arg n "$1" '.[]|select(.name==$n)|.status'; }
sid() { "$C" ls --json | jq -r --arg n "$1" '.[]|select(.name==$n)|.sid'; }
idle() { wait_for 20 '[ "$(st '"$1"')" = idle ]'; }
# helpers used by more than one part
sidf() { sed -n 's/^SID=//p' "$CRSS_STATE/$1.env"; }
argv() { grep -F "$(sidf "$1")" "$FAKE_LOG.args" | tail -1; }
argq() { jq -e "$2" <<<"$(argv "$1")" >/dev/null; } # NAME JQ-FILTER over the last argv claude got
