#!/usr/bin/env bash
# End-to-end test for scripts/crss.sh: real tmux on a private socket, fake HOME, fake claude.
set -uo pipefail
ROOT=$(cd "$(dirname "$0")/.." && pwd); C=$ROOT/scripts/crss.sh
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

cat >"$T/claude" <<'PY'
#!/usr/bin/env python3
import json, os, sys, threading, tty, uuid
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
        elif d[0] in "\r\n" and not paste:
            msg, buf, d = buf, "", d[1:]
            if msg == "/exit": os.remove(rec); sys.exit(0)
            if msg == "/clear": sid = str(uuid.uuid4()); w("idle"); continue  # handled in the TUI: a new session id, no turn
            if msg.startswith("/rename "):  # handled in the TUI: a title line (trimmed), no turn, status stays idle
                open(os.environ["HOME"] + "/.claude/projects/p/%s.jsonl" % sid, "a").write(json.dumps({"type": "custom-title", "customTitle": msg[8:].strip(), "sessionId": sid}, separators=(",", ":")) + "\n")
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
. "$(dirname "$0")/lib/check.sh"
wait_for() { local _; for _ in $(seq $(($1 * 5))); do eval "$2" && return 0; sleep 0.2; done; return 1; } # up to $1 seconds
st() { "$C" ls --json | jq -r --arg n "$1" '.[]|select(.name==$n)|.status'; }
sid() { "$C" ls --json | jq -r --arg n "$1" '.[]|select(.name==$n)|.sid'; }
idle() { wait_for 20 '[ "$(st '"$1"')" = idle ]'; }

test_unrelated_servers() (
    # Even inside the registry, an unmarked directory is outside cleanup's scope.
    registry=$T
    export TMUX_TMPDIR=$registry/run.foreign
    mkdir "$TMUX_TMPDIR" || return 1
    for name in "$unrelated" "$unrelated-old"; do
        tmux -L "$name" new-session -d -s unrelated || return 1
    done
    clean_stale_servers
    for name in "$unrelated" "$unrelated-old"; do
        tmux -L "$name" has-session -t unrelated || return 1
        tmux -L "$name" kill-server || return 1
    done
)
check "cleanup: unrelated servers with dead PID names survive" test_unrelated_servers

fixture_run() (
    start_run
    echo "$T $SOCK"
    for name in "$SOCK" "$SOCK-old"; do
        tmux -L "$name" new-session -dP -F '#{pid}' || exit 1
        [[ -S $T/tmux-$UID/$name ]] || exit 1
    done
    if [[ $1 == crash ]]; then kill -KILL "$BASHPID"; fi
)
test_run_cleanup() {
    local dir name server rc
    # Bash reports the intentional SIGKILL on stderr.
    { fixture_run "$1" >"$T/fixture"; rc=$?; } 2>"$T/fixture.err"
    if (( rc != 0 && rc != 137 )); then cat "$T/fixture.err" >&2; return 1; fi
    read -r dir name <"$T/fixture" || return 1
    if [[ $1 == crash ]]; then
        [[ $rc == 137 && -S $dir/tmux-$UID/$name && -S $dir/tmux-$UID/$name-old ]] || return 1
        clean_stale_servers
    else
        [[ $rc == 0 ]] || return 1
    fi
    [[ ! -e $dir && -f $T/.crss-owner ]] || return 1
    while read -r server; do
        [[ $server =~ ^[1-9][0-9]*$ ]] || return 1
        wait_for 5 '! kill -0 "$server" 2>/dev/null' || return 1
    done < <(tail -n +2 "$T/fixture")
}
check "cleanup: startup reclaims a SIGKILLed self-test and preserves the live run" test_run_cleanup crash
check "cleanup: normal EXIT removes both servers and socket files" test_run_cleanup normal

# 1. spawn, ls, send a multi-line file, restart keeps the session id
"$C" spawn a1 "$T/work" -- --foo >/dev/null
check "spawn: ls reports idle" idle a1
printf 'l1\nl2\nl3' >"$T/msg"
out=$("$C" send a1 --file "$T/msg")
check "send: receipt delivered" [ "$out" = delivered ]
"$C" send nosuch hi 2>/dev/null; check "send: unknown session refused with 2" [ $? = 2 ]
check "send: 3 lines arrive as one message" wait_for 5 '[ "$(tail -1 "$FAKE_LOG")" = "\"l1\\nl2\\nl3\"" ]'
idle a1; out=$("$C" send a1 run-shell); check "send: shell status counts as delivered" [ "$out" = delivered ]
out=$("$C" send a1 behind); check "send: queued behind a shell command" [ "$out" = "queued (session shell)" ]
check "bus mirror: a queued-behind send still gets a row" grep -qF "BUS|post|a1|behind|note|orch" "$BUSLOG"
S0=$(sid a1); P0=$(ls "$HOME/.claude/sessions")
idle a1
out=$("$C" restart a1)
check "restart: same sessionId, new pid" bash -c "[ \"\$(ls '$HOME/.claude/sessions')\" != '$P0' ] && [ \"\$(jq -r .sessionId '$HOME'/.claude/sessions/*.json)\" = '$S0' ] && [[ '$out' == *'sessionId=$S0'* ]]"

check "loop: pane reports the claude process, not bash" [ "$(tmux -L "$SOCK" display -p -t =ah_a1: '#{pane_current_command}')" != bash ]

# 2. killed tmux session comes back on the same session id with --resume; a1-x shares the prefix
"$C" spawn a1-x "$T/work" >/dev/null; idle a1-x
tmux -L "$SOCK" kill-session -t =ah_a1
"$C" send a1 hi 2>/dev/null; check "send: down session refused with 2" [ $? = 2 ]
check "tmux targets are exact: a1-x untouched" bash -c "! grep -qx '\"hi\"' '$FAKE_LOG'"
"$C" up >/dev/null
check "up: back up on same sid" idle a1
check "up: relaunched with --resume" grep -qF "\"--resume\", \"$S0\"" <(tail -1 "$FAKE_LOG.args")
check "up: sid unchanged" [ "$(sid a1)" = "$S0" ]

# 2b. a huge transcript on resume: one line pointing at a HANDOFF, then start as usual
BSID=$(cat /proc/sys/kernel/random/uuid)
printf 'DIR=%q\nSID=%s\nARGS=()\nENVS=()\n' "$T/work" "$BSID" >"$CRSS_STATE/big1.env"
truncate -s 60M "$HOME/.claude/projects/p/$BSID.jsonl"
out=$("$C" up big1)
check "up: a transcript over 50 MB prints the HANDOFF hint once" bash -c '[ "$(grep -c "transcript 60 MB: a HANDOFF + fresh session is cheaper" <<<"$1")" = 1 ]' _ "$out"
check "up: the big session still starts on the same sid" wait_for 20 '[ "$(st big1)" = idle ] && [ "$(sid big1)" = "'"$BSID"'" ]'
tmux -L "$SOCK" kill-session -t =ah_big1 2>/dev/null; rm -f "$HOME/.claude/projects/p/$BSID.jsonl" "$CRSS_STATE/big1.env"

# 3. reap
mkdir -p "$T/rem.git" && git -c init.defaultBranch=main init -q --bare "$T/rem.git"
git clone -q "$T/rem.git" "$T/repo" 2>/dev/null
git -C "$T/repo" checkout -q -b main && git -C "$T/repo" commit -q --allow-empty -m init && git -C "$T/repo" push -q origin main
wt() { echo "$HOME/.claude/worktrees/$1"; }
printf 'victim\n' >"$T/victim"; ln -s "$T/victim" "$HOME/.claude.json.crss"; chmod 600 "$HOME/.claude.json"
"$C" spawn r1 "$T/repo" --worktree >/dev/null; echo x >"$(wt r1)/untracked"
check "spawn: trust written for the main repo root" wait_for 10 "jq -e '.projects[\"$T/repo\"].hasTrustDialogAccepted' '$HOME/.claude.json' >/dev/null"
check "spawn: trust keeps .claude.json mode 600" [ "$(stat -c %a "$HOME/.claude.json")" = 600 ]
check "spawn: trust does not follow a pre-made temp symlink" [ "$(cat "$T/victim")" = victim ]
rm -f "$HOME/.claude.json.crss"
cp -p "$HOME/.claude.json" "$T/claude.json.good"
printf '[]\n' >"$HOME/.claude.json"
"$C" spawn tr1 "$T/work" >/dev/null; idle tr1
pane=$(tmux -L "$SOCK" capture-pane -p -S - -t "=ah_tr1:")
check "spawn: trust on a non-object config does not traceback" bash -c '! grep -q Traceback <<<"$1"' _ "$pane"
check "spawn: trust on a non-object config leaves it unchanged" [ "$(cat "$HOME/.claude.json")" = '[]' ]
cp -p "$T/claude.json.good" "$HOME/.claude.json"
"$C" reap tr1 --force >/dev/null
"$C" reap r1 >/dev/null
check "reap untracked: worktree kept, env kept so it can be reaped again" bash -c "[ -d '$(wt r1)' ] && [ -e '$CRSS_STATE/r1.env' ]"
rm -f "$(wt r1)/untracked"
"$C" reap r1 >/dev/null
check "reap kept worktree once clean: removed, env gone" bash -c "[ ! -d '$(wt r1)' ] && [ ! -e '$CRSS_STATE/r1.env' ]"
"$C" spawn r2 "$T/repo" --worktree >/dev/null; git -C "$(wt r2)" commit -q --allow-empty -m local
"$C" reap r2 >/dev/null
check "reap unpushed: worktree kept" [ -d "$(wt r2)" ]
"$C" spawn r3 "$T/repo" --worktree >/dev/null; git -C "$(wt r3)" commit -q --allow-empty -m pushed
git -C "$(wt r3)" push -q origin session/r3
echo 'art/' >>"$T/repo/.git/info/exclude"; mkdir "$(wt r3)/art"; echo result >"$(wt r3)/art/x"
"$C" reap r3 >/dev/null
check "reap pushed: worktree removed, branch kept" bash -c "[ ! -d '$(wt r3)' ] && git -C '$T/repo' rev-parse -q --verify session/r3 >/dev/null"
check "reap: ignored files archived first" grep -qx art/x <(tar -tzf "$HOME"/backups/reaped-worktree-ignored/r3-*.tgz)
check "reap: ignored-file archive is private" [ "$(stat -c %a "$HOME"/backups/reaped-worktree-ignored/r3-*.tgz)" = 600 ]
git -C "$T/repo" merge -q --no-ff -m merged session/r3
git -C "$T/repo" push -q origin main
"$C" spawn r3 "$T/repo" --worktree >/dev/null
check "spawn --worktree: reuses a branch already merged into origin/main" bash -c "[ -d '$(wt r3)' ] && [ \"\$(git -C '$(wt r3)' rev-parse --abbrev-ref HEAD)\" = session/r3 ]"
"$C" spawn r4 "$T/repo" --worktree >/dev/null; git -C "$(wt r4)" commit -q --allow-empty -m unmerged
"$C" reap r4 >/dev/null
out=$("$C" spawn r4 "$T/repo" --worktree 2>&1); rc=$?
check "spawn --worktree: an unmerged kept branch is refused with how to proceed" bash -c '[ "$1" = 1 ] && [[ $2 == *"unmerged commits"* && $2 == *"branch -D session/r4"* ]] && grep -qx REAPED=1 "$3/r4.env"' _ "$rc" "$out" "$CRSS_STATE"
"$C" spawn r5 "$T/repo" --worktree >/dev/null; echo keep >"$(wt r5)/keep"; "$C" reap r5 >/dev/null
"$C" spawn r5 "$T/repo" --worktree >/dev/null
check "spawn --worktree: reuses a kept worktree on a merged branch" bash -c "[ -f '$(wt r5)/keep' ] && [ -e '$CRSS_STATE/r5.env' ]"

# 3b. reap by worktree path: worktrees made outside crss (a plain git worktree add)
mkdir -p "$T/plain"
git -c init.defaultBranch=main init -q "$T/plain"
printf 'base\n' >"$T/plain/f"
printf '.venv/\nnode_modules/\nart/\n' >"$T/plain/.gitignore"
git -C "$T/plain" add f .gitignore && git -C "$T/plain" commit -q -m init
git -C "$T/plain" worktree add -q -b p1 "$T/plain-1" main
"$C" reap "$T/plain-1" >/dev/null
check "reap path: clean merged worktree removed in a repo with no remote, branch kept" bash -c "[ ! -d '$T/plain-1' ] && git -C '$T/plain' rev-parse -q --verify p1 >/dev/null"
git -C "$T/repo" worktree add -q -b pw1 "$T/repo-wt1" main
"$C" reap "$T/repo-wt1" >/dev/null
check "reap path: clean merged worktree removed in a repo with a remote" bash -c "[ ! -d '$T/repo-wt1' ] && git -C '$T/repo' rev-parse -q --verify pw1 >/dev/null"
git -C "$T/plain" worktree add -q -b p2 "$T/plain-2" main
echo untracked >"$T/plain-2/untracked"
out=$("$C" reap "$T/plain-2")
check "reap path: untracked kept" bash -c '[ -d "$1" ] && [[ $2 == *": uncommitted or untracked files" ]]' _ "$T/plain-2" "$out"
printf 'dirty\n' >>"$T/plain-2/f"
out=$("$C" reap "$T/plain-2")
check "reap path: dirty kept" bash -c '[ -d "$1" ] && [[ $2 == *": uncommitted or untracked files" ]]' _ "$T/plain-2" "$out"
git -C "$T/plain-2" checkout -q -- f; rm -f "$T/plain-2/untracked"
"$C" reap "$T/plain-2" >/dev/null
check "reap path: removed once clean" [ ! -d "$T/plain-2" ]
git -C "$T/plain" worktree add -q -b p3 "$T/plain-3" main
git -C "$T/plain-3" commit -q --allow-empty -m local
out=$("$C" reap "$T/plain-3")
check "reap path: unmerged HEAD kept" bash -c '[ -d "$1" ] && [[ $2 == *"HEAD is not on main/master or a remote branch" ]]' _ "$T/plain-3" "$out"
git -C "$T/plain-3" checkout -q --detach main
"$C" reap "$T/plain-3" >/dev/null
check "reap path: detached HEAD at main removed" [ ! -d "$T/plain-3" ]
git -C "$T/plain" worktree add -q -b p4 "$T/plain-4" main
git -C "$T/plain" worktree lock "$T/plain-4"
out=$("$C" reap "$T/plain-4")
check "reap path: locked kept" bash -c '[ -d "$1" ] && [[ $2 == *": locked worktree" ]]' _ "$T/plain-4" "$out"
git -C "$T/plain" worktree unlock "$T/plain-4"
printf 'dirty\n' >>"$T/plain-4/f"
out=$("$C" reap "$T/plain-4" --force)
check "reap path: --force skips no check" bash -c '[ -d "$1" ] && [[ $2 == *": uncommitted or untracked files" ]]' _ "$T/plain-4" "$out"
git -C "$T/plain-4" checkout -q -- f
out=$("$C" reap "$T/plain")
check "reap path: main checkout kept" bash -c '[[ $1 == *": main checkout"* ]]' _ "$out"
git -C "$T/plain" worktree add -q -b p5 "$T/plain-5" main
printf 'WT=%q\n' "$T/plain-5" >"$CRSS_STATE/path-own.env"
out=$("$C" reap "$T/plain-5")
check "reap path: session-owned kept and names the session" bash -c '[ -d "$1" ] && [[ $2 == *"owned by session path-own; reap path-own" ]]' _ "$T/plain-5" "$out"
rm -f "$CRSS_STATE/path-own.env"
git -C "$T/plain" worktree add -q -b p6 "$T/plain-6" main
( cd "$T/plain-6" && exec sleep 300 ) &
cwdpid=$!
check "reap path: cwd process started" wait_for 10 "[ \"\$(readlink /proc/$cwdpid/cwd 2>/dev/null)\" = '$T/plain-6' ]"
out=$("$C" reap "$T/plain-6")
check "reap path: worktree with a process cwd kept" bash -c '[ -d "$1" ] && [[ $2 == *": in use as cwd by pid "* ]]' _ "$T/plain-6" "$out"
kill "$cwdpid" 2>/dev/null; wait "$cwdpid" 2>/dev/null
git -C "$T/plain" worktree add -q -b p7 "$T/plain-7" main
mkdir -p "$T/plain-7/art" "$T/plain-7/node_modules/x" "$T/plain-7/.venv/y"
echo result >"$T/plain-7/art/x"; echo m >"$T/plain-7/node_modules/x/m.js"; echo v >"$T/plain-7/.venv/y/v"
"$C" reap "$T/plain-7" >/dev/null
check "reap path: ignored files archived" grep -qx art/x <(tar -tzf "$HOME"/backups/reaped-worktree-ignored/plain-7-*.tgz)
check "reap path: rebuildable folders left out of the archive" bash -c '! tar -tzf "$1"/backups/reaped-worktree-ignored/plain-7-*.tgz | grep -E "^(node_modules|\.venv)/" >/dev/null' _ "$HOME"
for d in a b; do
  mkdir -p "$T/same-$d"; git -C "$T/plain" worktree add -q -b "same-$d" "$T/same-$d/wt" main
  mkdir "$T/same-$d/wt/art"; echo "$d" >"$T/same-$d/wt/art/$d"
  "$C" reap "$T/same-$d/wt" >/dev/null
done
check "reap path: folders of the same name keep separate archives" bash -c '[ "$(for f in "$1"/wt-*.tgz; do tar -tzf "$f"; done | sort | tr "\n" " ")" = "art/a art/b " ]' _ "$HOME/backups/reaped-worktree-ignored"
git -C "$T/plain" worktree add -q -b p8 "$T/plain-8" main
bad="$CRSS_STATE/path-bad.env"
kept8() { # NAME REASON
  out=$("$C" reap "$T/plain-8")
  check "reap path: $1" bash -c '[ -d "$1" ] && [[ $2 == "kept $1: "*"$3"* ]]' _ "$T/plain-8" "$out" "$2"
}
printf 'WT=%q\nARGS=(\n' "$T/plain-8" >"$bad"
kept8 "kept when an env file is broken" "cannot read the env file of session path-bad"
rm -f "$bad"; ln -s "$T/no-such-env" "$bad"
kept8 "kept when an env file is a dangling link" "cannot read the env file of session path-bad"
rm -f "$bad"; printf 'WT=%q\n' "$T/plain-8" >"$T/outside.env"; ln -s "$T/outside.env" "$bad"
kept8 "kept when a linked env file owns it" "session path-bad"
rm -f "$bad"
if [ "$(id -u)" != 0 ]; then # root reads any file
  printf 'WT=%q\n' "$T/plain-8" >"$bad"; chmod 000 "$bad"
  kept8 "kept when an env file cannot be read" "cannot read the env file of session path-bad"
  rm -f "$bad"
fi
printf 'WT=plain-8\n' >"$bad"
kept8 "kept when a session has a relative folder" "session path-bad has a relative folder"
rm -f "$bad"
git -C "$T/plain-8" bisect start -q >/dev/null 2>&1
kept8 "kept during a bisect" "git operation in progress (BISECT_LOG)"
git -C "$T/plain-8" bisect reset >/dev/null 2>&1
mkdir "$T/plain-8/art"; echo second >"$T/plain-8/art/x"
arc="$HOME/backups/reaped-worktree-ignored/plain-8-$(printf %s "$(readlink -f "$T/plain-8")" | cksum | cut -d' ' -f1)"
mkdir -p "$T/datebin"; printf '#!/bin/sh\necho 20260101T000000Z\n' >"$T/datebin/date"; chmod +x "$T/datebin/date"
echo first >"$arc-20260101T000000Z.tgz"
out=$(PATH="$T/datebin:$PATH" "$C" reap "$T/plain-8" 2>/dev/null)
check "reap path: kept rather than replace an archive of the same second" bash -c '[ -f "$1/art/x" ] && [ "$(cat "$2")" = first ]' _ "$T/plain-8" "$arc-20260101T000000Z.tgz"
"$C" reap "$T/plain-8" >/dev/null
check "reap path: removed once nothing holds it" [ ! -d "$T/plain-8" ]
mkdir -p "$T/subsrc"
git -c init.defaultBranch=main init -q "$T/subsrc"
git -C "$T/subsrc" commit -q --allow-empty -m base
git -C "$T/subsrc" tag base
mkdir -p "$T/super"
git -c init.defaultBranch=main init -q "$T/super"
git -C "$T/super" -c protocol.file.allow=always submodule add -q "$T/subsrc" sm
git -C "$T/super" commit -q -m "add submodule"
git -C "$T/super" worktree add -q -b s1 "$T/s1" main
git -C "$T/s1" -c protocol.file.allow=always submodule update --init --recursive >/dev/null 2>&1
"$C" reap "$T/s1" >/dev/null
check "reap path: clean submodule worktree removed" [ ! -d "$T/s1" ]
git -C "$T/super" config -f .gitmodules submodule.sm.ignore untracked
git -C "$T/super" add .gitmodules && git -C "$T/super" commit -q -m "ignore untracked in submodule"
git -C "$T/super" worktree add -q -b s2 "$T/s2" main
git -C "$T/s2" -c protocol.file.allow=always submodule update --init --recursive >/dev/null 2>&1
echo untracked >"$T/s2/sm/untracked"
out=$("$C" reap "$T/s2")
check "reap path: submodule with an untracked file kept" bash -c '[ -d "$1" ] && [[ $2 == *"submodule sm has work of its own"* ]]' _ "$T/s2" "$out"
check "reap path: submodule with an untracked file writes no archive" bash -c '! compgen -G "$1"/backups/reaped-worktree-ignored/s2-*.tgz >/dev/null' _ "$HOME"
git -C "$T/super" worktree add -q -b s3 "$T/s3" main
git -C "$T/s3" -c protocol.file.allow=always submodule update --init --recursive >/dev/null 2>&1
git -C "$T/s3/sm" for-each-ref --format='%(refname)' refs/remotes refs/tags | while IFS= read -r r; do git -C "$T/s3/sm" update-ref -d "$r"; done
out=$("$C" reap "$T/s3")
check "reap path: submodule with an unpushed commit kept" bash -c '[ -d "$1" ] && [[ $2 == *"submodule sm has work of its own"* ]]' _ "$T/s3" "$out"
check "reap path: submodule with an unpushed commit writes no archive" bash -c '! compgen -G "$1"/backups/reaped-worktree-ignored/s3-*.tgz >/dev/null' _ "$HOME"

# 4. old command names, as outside callers use them
mkdir -p "$T/bin" "$T/ws/proj"
for x in new-session session-send session-handoff session-doctor; do ln -s "$ROOT/scripts/crss-compat.sh" "$T/bin/$x"; done
export CRSS_BIN=$C CRSS_WORKSPACE=$T/ws
out=$("$T/bin/new-session" --dry-run proj workspace --alias My_Lane)
check "new-session --dry-run: tmux name with -MMDD-HHMM" grep -qE '^SESSION=ah_my-lane-[0-9]{4}-[0-9]{4}$' <<<"$out"
printf 'go\n' >"$T/brief"
out=$("$T/bin/new-session" proj workspace --alias lane --tier light --task-file "$T/brief" --launcher ah_a1); rm "$T/brief"
S=$(sed -n 's/^SESSION=//p' <<<"$out")
check "new-session: starts log names session and rundir" grep -qF "session=$S rundir=$T/ws/proj" "$HOME/.sessions/session-starts.log"
check "new-session: haiku, brief with launcher line" wait_for 10 "grep -qE '\"haiku\".*Launcher: ah_a1[.]' '$FAKE_LOG.args'"
idle "${S#ah_}"
out=$("$T/bin/session-handoff" ready "$S"); check "session-handoff ready: idle is SAFE" [ "$out" = "ready: $S SAFE" ]
out=$("$T/bin/session-send" "$S" hold-busy); check "session-send: tmux name accepted, delivered" [ "$out" = delivered ]
out=$("$T/bin/session-handoff" ready "$S"); check "session-handoff ready: busy gives reason=busy" grep -q 'reason=busy' <<<"$out"
tmux -L "$SOCK" send-keys -t "=$S:" release-busy Enter
# Replay the original minute even if the clock rolled over during the session checks.
printf '%s\n' '#!/bin/sh' '[ "$1" = +%m%d-%H%M ] && echo "$MINUTE" || exec /bin/date "$@"' >"$T/bin/date"
chmod +x "$T/bin/date"
out=$(MINUTE=${S##*lane-} PATH="$T/bin:$PATH" "$T/bin/new-session" --dry-run proj workspace --alias lane)
check "new-session: a taken name gets -2" [ "$out" = "SESSION=$S-2" ]
tmux -L "$SOCK" new-session -d -s ah_ext -x 80 -y 20 "$T/claude --session-id 00000000-0000-4000-8000-000000000000"
check "ls: a session started by another tool is listed" wait_for 10 '[ "$(st ext)" = idle ]'
out=$("$T/bin/session-send" ah_ext hi-ext); check "session-send: reaches a session with no env file" [ "$out" = delivered ]
"$C" restart ext >/dev/null 2>&1; check "restart: refuses a session with no env file" [ $? != 0 ]
idle "${S#ah_}"; "$T/bin/session-doctor" reap "$S" >/dev/null
check "session-doctor reap: session gone" [ ! -e "$CRSS_STATE/${S#ah_}.env" ]
# 5. naming: Claude titles by default, plain on request, --title only on the first launch; peek, wait, filters
export CRSS_POLL=1
sidf() { sed -n 's/^SID=//p' "$CRSS_STATE/$1.env"; }
argv() { grep -F "$(sidf "$1")" "$FAKE_LOG.args" | tail -1; }
argq() { jq -e "$2" <<<"$(argv "$1")" >/dev/null; } # NAME JQ-FILTER over the last argv claude got
tj() { "$C" ls --json | jq -r --arg n "$1" '.[]|select(.name==$n)|.title'; }
"$C" spawn n1 "$T/work" >/dev/null; idle n1
check "names auto: bare --remote-control then --session-id, no -n" argq n1 'index("--remote-control") as $i | .[$i+1]=="--session-id" and index("-n")==null'
check "names auto: env file says so" grep -qx NAMES=auto "$CRSS_STATE/n1.env"
CRSS_NAMES=plain "$C" spawn n2 "$T/work" >/dev/null; idle n2
check "names plain: ah-N flags" argq n2 'index("--remote-control") as $i | .[$i+1]=="ah-n2" and .[$i+2]=="-n" and .[$i+3]=="ah-n2"'
printf 'DIR=%q\nSID=%s\nARGS=()\nENVS=()\n' "$T/work" "$(cat /proc/sys/kernel/random/uuid)" >"$CRSS_STATE/n3.env"; "$C" up n3 >/dev/null; idle n3
check "env file without NAMES: ah-N flags" argq n3 'index("--remote-control") as $i | .[$i+1]=="ah-n3" and .[$i+2]=="-n" and .[$i+3]=="ah-n3"'
"$C" spawn n4 "$T/work" --title "Fix the thing" --effort high >/dev/null; idle n4
check "--title: first launch names the session" argq n4 'index("--remote-control") as $i | .[$i+1]=="Fix the thing" and .[$i+2]=="-n" and .[$i+3]=="Fix the thing" and (index("--effort") as $e | .[$e+1]=="high")'
"$C" send n4 hi >/dev/null; idle n4; "$C" restart n4 >/dev/null
check "--title: resume uses the bare flag" argq n4 'index("--remote-control") as $i | .[$i+1]=="--resume" and index("-n")==null'
check "ls title: falls back to the spawn title" [ "$(tj n4)" = "Fix the thing" ]
printf 'DIR=%q\nSID=%s\nTITLE=%q\n' "$T/work" "$(cat /proc/sys/kernel/random/uuid)" $'Bad\nTitle\tTab' >"$CRSS_STATE/tb.env"
check "ls title: a missing transcript sanitizes the fallback" bash -c '[ "$('"$C"' ls tb --json | jq length)" = 1 ] && [ "$('"$C"' ls tb --json | jq -r ".[0].title")" = "Bad Title Tab" ]'
check "ls: a fallback title stays on one plain row" [ "$(wc -l < <("$C" ls tb))" = 1 ]
rm -f "$CRSS_STATE/tb.env"
"$C" spawn cm1 "$T/work" --code-mode --title "Worker bee" >/dev/null; idle cm1
cmv() { grep -F "$(sidf "$1")" "$FAKE_LOG.cm" | tail -1 | cut -c1-1; } # NAME: CODE_MODE value the last launch saw
check "code-mode: no --remote-control, -n title, session id kept" argq cm1 'index("--remote-control")==null and (index("-n") as $i | .[$i+1]=="Worker bee") and index("--session-id")!=null'
check "code-mode: env var set, state file remembers" bash -c "[ \"\$(echo $(cmv cm1))\" = 1 ] && grep -qx CODE_MODE=1 '$CRSS_STATE/cm1.env'"
"$C" send cm1 hi >/dev/null; idle cm1; "$C" restart cm1 >/dev/null
check "code-mode: resume keeps it" wait_for 10 '[ "$(grep -cF "$(sidf cm1)" "$FAKE_LOG.cm")" -ge 2 ] && [ "$(cmv cm1)" = 1 ]'
check "code-mode: resume has no --remote-control" argq cm1 'index("--remote-control")==null and index("--resume")!=null and index("-n")==null'
check "code-mode: ls marks it" grep -qF "[code-mode]" <("$C" ls cm1)
check "no code-mode: a row listed after a code-mode one has no marker" [ -z "$("$C" ls | grep '^n1 ' | grep code-mode)" ]
"$C" spawn cm2 "$T/work" --code-mode >/dev/null; idle cm2
check "code-mode: no title still shows the placeholder" grep -qE ' - \[code-mode\]$' <("$C" ls cm2)
check "no code-mode: env var not set" bash -c "[ \"$(cmv n1)\" != 1 ] && [ -n \"$(cmv n1)\" ]"
S1=$(sidf n1); mkdir -p "$HOME/.claude/projects/p"
echo '{"type":"ai-title","aiTitle":"Tmux session naming schemes","sessionId":"'"$S1"'"}' >>"$HOME/.claude/projects/p/$S1.jsonl"
check "ls title: ai-title shows" [ "$(tj n1)" = "Tmux session naming schemes" ]
echo '{"type":"custom-title","customTitle":"Fleet naming study","sessionId":"'"$S1"'"}' >>"$HOME/.claude/projects/p/$S1.jsonl"
check "ls title: custom-title wins" [ "$(tj n1)" = "Fleet naming study" ]
out=$("$C" ls n1); check "ls NAME: one row, title last" bash -c "[ \"\$(wc -l <<<'$out')\" = 1 ] && [[ '$out' == n1\ *'Fleet naming study' ]]"
# 5b. BY: who started a session, as the NAME of a crss session, a transcript title, or the raw value
byj() { "$C" ls "$1" --json | jq -r '.[0].by'; }
CLAUDE_CODE_SESSION_ID=$S1 "$C" spawn by1 "$T/work" >/dev/null; idle by1
check "by: caller's conversation id that is a crss session shows its NAME" [ "$(byj by1)" = n1 ]
CRSS_BY=x "$C" spawn by2 "$T/work" >/dev/null; idle by2
check "by: CRSS_BY overrides" [ "$(byj by2)" = x ]
CRSS_BY=x CLAUDE_CODE_SESSION_ID=$S1 "$C" spawn by3 "$T/work" >/dev/null
check "by: CRSS_BY beats the conversation id" [ "$(byj by3)" = x ]
"$C" spawn by4 "$T/work" >/dev/null; idle by4
check "by: nothing recorded shows empty, no BY line" bash -c "[ -z \"\$('$C' ls by4 --json | jq -r '.[0].by')\" ] && ! grep -q ^BY= '$CRSS_STATE/by4.env'"
echo '{"type":"custom-title","customTitle":"Outside caller","sessionId":"zz-1"}' >"$HOME/.claude/projects/p/zz-1.jsonl"
CRSS_BY=zz-1 "$C" spawn by5 "$T/work" >/dev/null; idle by5
check "by: a transcript title when the id is not a crss session" [ "$(byj by5)" = "Outside caller" ]
echo '0::/user.slice/user-1.slice/app.slice/nightly-job.service' >"$T/cg"; CRSS_CGROUP=$T/cg "$C" spawn by6 "$T/work" >/dev/null
check "by: the systemd unit when a timer spawns it" [ "$(byj by6)" = nightly-job.service ]
echo '0::/user.slice/user-1.slice/session-7.scope' >"$T/cg"; CRSS_CGROUP=$T/cg "$C" spawn by7 "$T/work" >/dev/null
check "by: a login shell (a scope, not a unit) records nothing" bash -c "! grep -q ^BY= '$CRSS_STATE/by7.env'"
"$C" send by1 hi >/dev/null; idle by1; "$C" restart by1 >/dev/null
check "by: restart keeps it" [ "$(byj by1)" = n1 ]
out=$("$C" ls by1 by2); check "by: plain ls rows are unchanged (no caller column)" bash -c "[[ '$out' != *@* && '$out' != *$'\t'* ]]"
CRSS_BY=-n "$C" spawn by8 "$T/work" >/dev/null; check "by: a value that looks like an echo flag is shown as is" [ "$(byj by8)" = -n ]
tmux -L "$SOCK" new-session -d -s ah_pk -x 80 -y 20 "echo peekmark-xyz; sleep 600"
check "peek: header and pane text" wait_for 10 '[[ "$("$C" peek pk 5)" == "pk "*peekmark-xyz* ]]'
"$C" peek nosuch 2>/dev/null; check "peek: unknown session refused with 2" [ $? = 2 ]
out=$("$C" wait n1); check "wait: idle session returns 0" [ $? = 0 ]
check "wait: prints NAME STATUS" [ "$out" = "n1 idle" ]
cat >"$T/bin/bus" <<'SH'
#!/usr/bin/env bash
printf '%s\n' "$*" >>"$FAKE_LOG.bus"
SH
chmod +x "$T/bin/bus"; rm -f "$FAKE_LOG.bus"
PATH="$T/bin:$PATH" "$C" wait n1 --notify my-box >/dev/null; rc=$?
check "wait --notify: one bus line to the mailbox on idle" bash -c '[ "$1" = 0 ] && [ "$(wc -l <"$2")" = 1 ] && [ "$(sed -n 1p "$2")" = "post my-box n1 idle" ]' _ "$rc" "$FAKE_LOG.bus"
"$C" spawn w1 "$T/work" >/dev/null; "$C" wait w1 --timeout 30 >/dev/null
check "wait: after spawn, not before the session record exists" bash -c "grep -lq '$(sidf w1)' '$HOME'/.claude/sessions/*.json"
"$C" send w1 work >/dev/null; "$C" wait w1 --timeout 1 >/dev/null; check "wait: --timeout on a busy session exits 1" [ $? = 1 ]
out=$("$C" spawn --help); check "spawn --help: exit 0, not a bad-name error" [ $? = 0 ]
check "spawn --help: usage text" grep -q 'crss spawn NAME DIR' <<<"$out"
"$C" wait >/dev/null 2>&1; check "wait: no names is a usage error" [ $? = 2 ]
"$C" send w1 work >/dev/null; timeout 10 "$C" wait w1 --timeout 5m >/dev/null 2>&1
check "wait: a non-numeric --timeout is a usage error, not an endless poll" [ $? = 2 ]
echo brief >"$T/b"; "$C" spawn b1 "$T/work" --brief "$T/b" >/dev/null; idle b1
check "spawn: env file is private" [ "$(stat -c %a "$CRSS_STATE/b1.env")" = 600 ]
check "spawn: brief copy is private" [ "$(stat -c %a "$CRSS_STATE/b1.brief")" = 600 ]
printf '%s\n' '--definitely-not-a-flag' >"$T/b2"; "$C" spawn b2 "$T/work" --brief "$T/b2" >/dev/null; idle b2
check "spawn: a brief starting with - is a prompt, not an option" argq b2 'index("--") as $i | .[$i+1] == "--definitely-not-a-flag"'
mkdir -p "$T/bin"
cat >"$T/bin/swarm" <<'SH'
#!/usr/bin/env bash
printf '%s\n' "$*" >>"$FAKE_LOG.swarm"
case ${1:-} in
  add) cat >"$FAKE_LOG.brief"; echo "queued ${4:-}";;
  notify) echo "watch ${3:-} -> ${5:-}";;
  wait) echo "{\"id\":\"${2:-}\",\"state\":\"ok\"}";;
  ls) echo '[{"id":"sw9"}]';;
  peek) echo "peek ${2:-}";;
  send) echo "sent ${2:-} ${*:3}";;
esac
SH
chmod +x "$T/bin/swarm"
SWARM=$T/bin/swarm; rm -f "$FAKE_LOG.swarm"
printf 'Do the thing and report back.\n' >"$T/brief-swarm"
printf 'cwd: %s\nlane: any\nsource: orch1\n\nDo the thing and report back.\n' "$(cd "$T/work" && pwd -P)" >"$T/brief.want"
out=$(CRSS_SWARM=$SWARM CRSS_BY=orch1 "$C" spawn sw1 "$T/work" --via-swarm --brief "$T/brief-swarm")
check "spawn --via-swarm: brief, source, wake and async add" bash -c '[[ $1 = "queued sw1" && ! -e "$2/sw1.env" ]] && cmp -s "$3" "$4" && ! grep -q "^wait " "$5" && [[ $(sed -n "1,2p" "$5") = $'"'"'add /dev/stdin --id sw1\nnotify add sw1 --to orch1'"'"' ]]' _ "$out" "$CRSS_STATE" "$FAKE_LOG.brief" "$T/brief.want" "$FAKE_LOG.swarm"
out=$(CRSS_SWARM=$SWARM CRSS_BY=orch1 "$C" spawn sw2 "$T/work" --via-swarm --lane deepseek --wait --brief "$T/brief-swarm")
check "spawn --via-swarm --wait and ls/peek/wait/send delegate to swarm" bash -c '[[ $1 == *"\"id\":\"sw2\""* ]] && grep -qx "wait sw2 --json" "$2" && grep -q "^lane: deepseek" "$3" && [[ $(CRSS_SWARM=$5 "$4" ls sw9) == *"\"id\":\"sw9\""* && $(CRSS_SWARM=$5 "$4" peek sw9 5) = "peek sw9" && $(CRSS_SWARM=$5 "$4" send sw9 hello there) = "sent sw9 hello there" && $(CRSS_SWARM=$5 "$4" wait sw9 --timeout 10) == *"\"id\":\"sw9\""* ]]' _ "$out" "$FAKE_LOG.swarm" "$FAKE_LOG.brief" "$C" "$SWARM"
uuid=0b9c1f2e-1111-4222-8333-944455556666; echo "SID=$uuid" >"$CRSS_STATE/orch9.env"; rm -f "$FAKE_LOG.swarm"
CRSS_SWARM=$SWARM CLAUDE_CODE_SESSION_ID=$uuid "$C" spawn sw3 "$T/work" --via-swarm --brief "$T/brief-swarm" >/dev/null
check "spawn --via-swarm: a conversation id is registered as its session name" bash -c 'grep -qx "notify add sw3 --to orch9" "$1" && grep -qx "source: orch9" "$2"' _ "$FAKE_LOG.swarm" "$FAKE_LOG.brief"
rm -f "$CRSS_STATE/orch9.env"
mkdir -p "$T/bin-sw"; printf '#!/bin/sh\necho "$*" >>"$FAKE_LOG.swbus"\n' >"$T/bin-sw/bus"; chmod +x "$T/bin-sw/bus"; rm -f "$FAKE_LOG.swbus"
PATH="$T/bin-sw:$PATH" CRSS_SWARM=$SWARM "$C" wait sw9 --notify my-box >/dev/null
check "wait --notify: a swarm job posts one bus line" grep -q "^post my-box sw9 " "$FAKE_LOG.swbus"
check "bus mirror: unregistered swarm recipient is not mirrored" bash -c '! grep -q "^BUS|post|sw9|" "$1"' _ "$BUSLOG"
"$C" wait b1 --timeout 3 >/dev/null; check "wait: idle before the brief landed is not done" [ $? = 1 ]
echo '{}' >"$HOME/.claude/projects/p/$(sidf b1).jsonl"; "$C" wait b1 --timeout 10 >/dev/null
check "wait: done once the brief has a transcript" [ $? = 0 ]
out=$("$C" spawn n5 "$T/work" --title 2>&1); check "spawn: a flag without its value is named" grep -q 'needs a value' <<<"$out"
out=$("$C" spawn n5 "$T/work" --title --x 2>&1); check "spawn: a title starting with - is refused" grep -q 'cannot start' <<<"$out"
"$C" ls --jsno >/dev/null 2>&1; check "ls: unknown option is an error" [ $? = 1 ]
echo '{"type":"ai-title","aiTit' >>"$HOME/.claude/projects/p/$S1.jsonl"
check "ls title: a half-written last line does not lose the title" [ "$(tj n1)" = "Fleet naming study" ]
idle n1; out=$("$C" send n1 "/rename Night shift"); check "send /rename: confirmed by the new title, status stays idle" [ "$out" = delivered ]
check "send /rename: ls shows the new title" [ "$(tj n1)" = "Night shift" ]
out=$("$C" send n1 "/rename   Padded shift  "); check "send /rename: a padded title is confirmed trimmed" [ "$out" = delivered ]
S1=$(sidf n1); out=$("$C" send n1 "/clear"); check "send /clear: confirmed by the new session id" [ "$out" = delivered ]
check "send /clear: the env file follows the new id" bash -c "[ '$(sidf n1)' != '$S1' ] && grep -lq '$(sidf n1)' '$HOME'/.claude/sessions/*.json"
S1=$(sidf n1); tmux -L "$SOCK" send-keys -t =ah_n1: /clear Enter; wait_for 5 '! grep -lq "$S1" "$HOME"/.claude/sessions/*.json'
out=$("$C" send n1 "/rename After clear"); check "send /rename: confirmed after a /clear crss did not see" [ "$out" = delivered ]
check "send /rename after /clear: ls shows the new title" [ "$(tj n1)" = "After clear" ]
# 5a. /clear then /exit or kill -9 before the next up timer: the env id follows the live record
relaunched() { [ "$(wc -l <"$FAKE_LOG.args")" -gt "$1" ] && grep -qF "\"--resume\", \"$2\"" <<<"$(tail -1 "$FAKE_LOG.args")"; }
"$C" spawn cb1 "$T/work" >/dev/null; idle cb1
old=$(sidf cb1)
tmux -L "$SOCK" send-keys -t =ah_cb1: old Enter
wait_for 5 "grep -qxF '\"old\"' '$FAKE_LOG'"
tmux -L "$SOCK" send-keys -t =ah_cb1: /clear Enter
check "sid poll: env id follows an in-TUI /clear before the next up" wait_for 10 "[ \"\$(sidf cb1)\" != '$old' ]"
new=$(sidf cb1); [ "$new" != "$old" ] || new=none
tmux -L "$SOCK" send-keys -t =ah_cb1: newwork Enter
wait_for 5 "[ -f '$HOME/.claude/projects/p/$new.jsonl' ]"
lines=$(wc -l <"$FAKE_LOG.args")
tmux -L "$SOCK" send-keys -t =ah_cb1: /exit Enter
check "sid poll: /exit relaunches with --resume on the new id" wait_for 20 "relaunched $lines $new"
idle cb1
pid=$(for f in "$HOME"/.claude/sessions/*.json; do p=$(jq -r --arg s "$new" 'select(.sessionId==$s)|.pid' "$f" 2>/dev/null); [ -n "$p" ] && kill -0 "$p" 2>/dev/null && echo "$p"; done | head -1)
old2=$(sidf cb1)
tmux -L "$SOCK" send-keys -t =ah_cb1: /clear Enter
check "sid poll: env id follows /clear after relaunch" wait_for 10 "[ \"\$(sidf cb1)\" != '$old2' ]"
new2=$(sidf cb1); [ "$new2" != "$old2" ] || new2=none
tmux -L "$SOCK" send-keys -t =ah_cb1: newwork2 Enter
wait_for 5 "[ -f '$HOME/.claude/projects/p/$new2.jsonl' ]"
lines=$(wc -l <"$FAKE_LOG.args")
kill -9 "$pid"
check "sid poll: kill -9 relaunches with --resume on the new id" wait_for 20 "relaunched $lines $new2"
out=$("$C" wait nosuch n1 --timeout 20 2>&1); check "wait: unknown session refused with 2, not reported down" [ "$?/$out" = "2/crss: no such session: nosuch" ]
out=$("$C" ls nosuch 2>&1); check "ls NAME: an unknown name is named, exit 2" [ "$?/$out" = "2/crss: no such session: nosuch" ]
out=$("$C" ls n1 nosuch 2>/dev/null); check "ls NAME...: known rows still print beside an unknown name" [ "$?/${out%% *}" = "2/n1" ]
check "ls --json NAME: an unknown name gives [] and exit 2" [ "$("$C" ls --json nosuch 2>/dev/null; echo $?)" = "[]
2" ]
printf '#!/bin/sh\ntouch "%s"\nexec "%s" "$@"\n' "$T/via-config" "$T/claude" >"$T/claude2"; chmod +x "$T/claude2"
echo "CRSS_CLAUDE=$T/claude2" >"$T/cfg2"; CRSS_CONFIG=$T/cfg2 "$C" spawn c1 "$T/work" >/dev/null; idle c1
check "up: the pane loop reads the caller's CRSS_CONFIG" [ -e "$T/via-config" ]
# 5b. CRSS_MODEL: the host default when a spawn names no model, and never a second --model
models() { jq -c '[range(length) as $i | if .[$i]=="--model" then .[$i+1] elif (.[$i]|startswith("--model=")) then .[$i] else empty end]' <<<"$(argv "$1")"; }
model_is() { idle "$1"; [ "$(models "$1")" = "$2" ]; } # NAME JSON-LIST
echo 'CRSS_MODEL=sonnet' >"$T/cfgm"
CRSS_CONFIG=$T/cfgm "$C" spawn m1 "$T/work" >/dev/null; check "CRSS_MODEL (crss.env): used without --model" model_is m1 '["sonnet"]'
CRSS_MODEL=sonnet "$C" spawn m2 "$T/work" --model opus >/dev/null; check "CRSS_MODEL: --model wins" model_is m2 '["opus"]'
CRSS_MODEL=sonnet "$C" spawn m3 "$T/work" -- --model haiku >/dev/null; check "CRSS_MODEL: --model after -- wins" model_is m3 '["haiku"]'
CRSS_MODEL=sonnet "$C" spawn m4 "$T/work" --model opus -- --model=haiku >/dev/null; check "--model twice: after -- wins, one flag" model_is m4 '["--model=haiku"]'
echo 'CRSS_DEFAULT_ARGS="--model fable --verbose"; CRSS_MODEL=sonnet' >"$T/cfgd"
CRSS_CONFIG=$T/cfgd "$C" spawn m5 "$T/work" >/dev/null; check "CRSS_DEFAULT_ARGS --model beats CRSS_MODEL" model_is m5 '["fable"]'
CRSS_CONFIG=$T/cfgd "$C" spawn m6 "$T/work" --model opus >/dev/null; check "--model replaces the CRSS_DEFAULT_ARGS one" model_is m6 '["opus"]'
check "--model replaces: other default args kept" argq m6 'index("--verbose")!=null'
ns() { local o; o=$("$T/bin/new-session" proj workspace --alias "$1" "${@:2}"); o=${o%%$'\n'*}; echo "${o#SESSION=ah_}"; }
n=$(ns ma); check "new-session untiered, no CRSS_MODEL: opus" model_is "$n" '["claude-opus-5-5"]'
n=$(CRSS_CONFIG=$T/cfgm ns mb); check "new-session untiered: CRSS_MODEL from crss.env" model_is "$n" '["sonnet"]'
check "new-session: no --effort for a non-opus default" argq "$n" 'index("--effort")==null'
n=$(CRSS_MODEL=sonnet CLAUDE_SESSION_MODEL=haiku ns mc); check "new-session: CLAUDE_SESSION_MODEL overrides CRSS_MODEL" model_is "$n" '["haiku"]'
n=$(CRSS_MODEL=opus ns md --tier heavy); check "new-session heavy: tier model kept" model_is "$n" '["sonnet"]'
check "new-session heavy: advisor unchanged" argq "$n" 'index("--advisor") as $i | .[$i+1]=="claude-opus-5-5"'
# 6. parked: a finished turn that left a background command running reads "shell" in Claude's record
st1() { "$C" ls "$1" | awk '{print $2}'; }
"$C" spawn p1 "$T/work" >/dev/null; idle p1; "$C" send p1 park >/dev/null
check "ls: a finished turn with a background command is parked, not shell" wait_for 10 '[ "$(st1 p1)" = parked ]'
out=$("$C" wait p1 --timeout 10); check "wait: a parked session is done, exit 0" [ "$?/$out" = "0/p1 parked" ]
out=$("$C" peek p1 1 | head -1); check "peek: shows parked" [ "${out%% -*}" = "p1 parked" ]
out=$("$T/bin/session-handoff" ready ah_p1); check "session-handoff ready: parked is SAFE" [ "$out" = "ready: ah_p1 SAFE" ]
out=$("$C" restart p1); check "restart: skips a parked session and says so" [ "$out" = "p1: skipped, parked" ]
t0=$SECONDS; out=$(CRSS_BUSY_POLL=1 "$C" restart p1 --wait-idle)
check "restart --wait-idle: gives up on a parked session in seconds and leaves it running" bash -c '[[ $1 == "p1: skipped, parked:"* ]] && [ "$2" -lt 30 ] && [ "$3" = parked ]' _ "$out" "$((SECONDS - t0))" "$(st1 p1)"
out=$("$C" send p1 midturn); check "send: a parked session that takes the message is delivered, not queued" [ "$out" = delivered ]
check "ls: a turn in progress is shell, not parked, whatever a finished sub-agent wrote" [ "$(st1 p1)" = shell ]
out=$("$C" wait p1 --timeout 3); check "wait: shell in a turn in progress is not done" [ "$?/$out" = "1/p1 shell" ]
# 7. local slash commands: confirmed from the transcript, which also shows the command's output
"$C" spawn l1 "$T/work" >/dev/null; idle l1
tp() { printf '%s\n' "$@" >>"$HOME/.claude/projects/p/$(sidf l1).jsonl"; }
tp "{}"
out=$("$C" send l1 "/local x"); rc=$?
check "send local command: delivered, exit 0" [ "$rc/${out%%$'\n'*}" = 0/delivered ]
check "send local command: stdout line shown, ANSI stripped, indented" [ "${out#*$'\n'}" = '  MCP server "x" not found' ]
out=$("$C" send l1 "/localsys x"); check "send local command: system/local_command shape confirms too" [ "$?/$out" = $'0/delivered\n  MCP server "x" not found' ]
tp '{"type":"user","message":{"content":"<command-name>/localnone</command-name>"}}'
out=$("$C" send l1 "/localnone here"); check "send slash command that leaves nothing new: an older identical command does not confirm, UNVERIFIED exit 1" [ "$?/$out" = "1/UNVERIFIED: status stayed idle" ]
out=$("$C" send l1 "/localother x"); check "send local command: another command's lines do not confirm" [ "$?/$out" = "1/UNVERIFIED: status stayed idle" ]
out=$("$C" send l1 "/localquiet y"); check "send local command without stdout: a single line" [ "$?/$out" = "0/delivered" ]
"$C" spawn l2 "$T/work" >/dev/null; idle l2; check "fixture: a session that never had a message has no transcript" [ ! -e "$HOME/.claude/projects/p/$(sidf l2).jsonl" ]
out=$("$C" send l2 "/local x"); check "send local command to a session with no transcript yet: confirmed from the new file" [ "$?/$out" = $'0/delivered\n  MCP server "x" not found' ]
"$C" send p1 park >/dev/null; wait_for 10 '[ "$(st1 p1)" = parked ]'
out=$("$C" send p1 "/local z"); check "send local command to a parked session: confirmed from the transcript with its output" [ "$?/$out" = $'0/delivered\n  MCP server "x" not found' ]
check "ls: a parked session stays parked after a local command" [ "$(st1 p1)" = parked ]
tq() { printf '%s\n' "$@" >>"$HOME/.claude/projects/p/$(sidf p1).jsonl"; }
tq '{"type":"user","isMeta":true,"message":{"content":"<local-command-caveat>x</local-command-caveat>"}}' '{"type":"user","message":{"content":"<command-name>/mcp</command-name>\n<command-args>y</command-args>"}}' '{"type":"user","message":{"content":"<local-command-stdout>nope</local-command-stdout>"}}'
check "ls: local-command lines after end_turn leave a parked session parked" [ "$(st1 p1)" = parked ]
"$C" spawn h1 "$T/work" >/dev/null; idle h1
"$C" send h1 park >/dev/null; wait_for 10 '[ "$(st1 h1)" = parked ]'
f=$(compgen -G "$HOME/.claude/projects/p/$(sidf h1).jsonl"); head -c -1 "$f" >"$f.x"; mv "$f.x" "$f"
check "ls: a transcript still being written (no final newline) is shell, not parked" [ "$(st1 h1)" = shell ]
echo 'garbage (' >>"$CRSS_STATE/n1.env"; out=$("$C" send n1 hi 2>/dev/null); check "send: a broken env file does not turn a delivered send into a refusal" [ "$?/$out" = 0/delivered ]
out=$("$C" ls n1 2>&1); check "ls NAME: a broken env file is not also called no such session" bash -c '[[ $1 == *"n1: bad env file, skipped"* && $1 != *"no such session"* ]]' _ "$out"
printf 'DIR=%s\nSID=11111111-1111-4111-8111-111111111111\nARGS=()\nENVS=()\n' "$T/work" >"$T/sym-source.env"
ln -s "$T/sym-source.env" "$CRSS_STATE/sym.env"
out=$("$C" ls sym 2>&1); rc=$?
check "ls NAME: a symlinked state file is no session, exit 2" [ "$rc/$out" = "2/crss: no such session: sym" ]
rm -f "$CRSS_STATE/sym.env" "$T/sym-source.env"
# 8. ls --all and adopt: transcripts no crss session has. Fixture folders are made-up paths outside any temp dir.
Q=$HOME/.claude/projects/q; X=-0000-4000-8000-000000000001; mkdir -p "$Q/e0000001$X/subagents"
tx() { # SID8 WHEN CWD ENTRYPOINT MESSAGE-JSON [FILE]: append one message
  jq -cn --arg t "$(date -u -d "$2" +%Y-%m-%dT%H:%M:%S.000Z)" --arg c "$3" --arg e "$4" --argjson m "$5" '{timestamp:$t, cwd:$c, entrypoint:$e} + $m' >>"${6:-$Q/$1$X.jsonl}"
}
END='{"type":"assistant","message":{"stop_reason":"end_turn","content":[{"type":"text","text":"done"}]}}'
USR='{"type":"user","message":{"content":"do the thing"}}'; TOOL='{"type":"assistant","message":{"stop_reason":"tool_use","content":[{"type":"tool_use"}]}}'
tx e0000001 '-3 hours' /srv/demo claude-desktop "$USR"; tx e0000001 '-2 hours' /srv/demo claude-desktop "$END"
printf '%s\n' '{"type":"custom-title","customTitle":"Desk chat"}' '{"type":"user","isMeta":true,"message":{"content":"note"}}' '{"type":"cost-state"}' >>"$Q/e0000001$X.jsonl"
tx x '-1 hours' /srv/sub cli "$END" "$Q/e0000001$X/subagents/agent-a1.jsonl"
tx c0000001 '-3 hours' /srv/demo cli "$END"; tx c0000001 '-3 hours' /srv/demo cli "$USR"; tx c0000002 '-3 hours' /srv/demo cli "$TOOL"
sleep 300 & LP=$!; true & DP=$!; wait "$DP"
tx a0000001 '-5 hours' /srv/demo claude-desktop "$END"; echo '{"pid":'"$LP"',"sessionId":"a0000001'"$X"'","status":"idle"}' >"$HOME/.claude/sessions/$LP.json"
tx d0000001 '-5 hours' /srv/demo cli "$END"; echo '{"pid":'"$DP"',"sessionId":"d0000001'"$X"'","status":"idle"}' >"$HOME/.claude/sessions/$DP.json"
tx a0000002 '-10 seconds' /srv/demo cli "$USR"; tx f0000001 '-40 hours' /srv/demo cli "$END"
tx b0000001 '-2 hours' /srv/demo/scratchpad/x cli "$END"; tx b0000002 '-2 hours' /tmp/x cli "$END"; tx b0000003 '-2 hours' /srv/demo sdk-cli "$END"
all() { "$C" ls --all "$@" 2>/dev/null | grep '^- '; }
row() { all "${@:2}" | awk -v s="$1" '$4 == s { print $2 }'; } # SID8 [ls options]: the STATE column
out=$(all)
check "ls --all: a finished turn is ended; age, folder, title and entrypoint shown" grep -qE '^- +ended +2h +e0000001 /srv/demo Desk chat \[claude-desktop\]$' <<<"$out"
check "ls --all: an unanswered prompt is cut" [ "$(row c0000001)" = cut ]
check "ls --all: a tool call with no result is cut" [ "$(row c0000002)" = cut ]
check "ls --all: a running claude that has the id makes it live, with its pid and status" grep -qE "^- +live +5h +a0000001 .*\[claude-desktop, pid $LP idle\]$" <<<"$out"
check "ls --all: a message under 2 minutes old is live" [ "$(row a0000002)" = live ]
check "ls --all: a record whose process is gone is not live" [ "$(row d0000001)" = ended ]
check "ls --all: sub-agent files, temp and scratchpad folders, headless runs and old transcripts are left out" bash -c '! grep -qE "/srv/sub|b000000[123]|f0000001" <<<"$1"' _ "$out"
check "ls --all --tmp: temp, scratchpad and headless rows show; sub-agent files never" [ "$(row b0000001 --tmp)$(row b0000002 --tmp)$(row b0000003 --tmp)$(all --tmp | grep -c /srv/sub)" = endedendedended0 ]
fresh_live_tmp() { tx b0000004 '-1 second' /tmp/x cli "$END"; tx b0000005 '-1 second' /srv/demo sdk-cli "$END"; }
live_tmp() { fresh_live_tmp; [ "$(row b0000004 --tmp)$(row b0000005 --tmp)" = "livelive" ]; }
check "ls --all: live temp and headless runs are left out until --tmp" wait_for 5 'live_tmp && [ -z "$(row b0000004)$(row b0000005)" ]'
check "ls --all --tmp: live temp and headless runs show" wait_for 5 live_tmp
check "ls --all --hours: a wider window shows the older one" [ "$(row f0000001 --hours 48)" = ended ]
check "ls --all: a crss session's transcript is not listed twice" [ -z "$(row "$(sidf p1 | cut -c1-8)" --tmp)" ]
check "ls: without --all there are no extra rows or keys" bash -c "[ \"\$('$C' ls 2>/dev/null | grep -c '^- ')\" = 0 ] && '$C' ls --json 2>/dev/null | jq -e 'all(.[]; has(\"age\") | not)' >/dev/null"
check "ls --all --json: same keys plus age, entry, pid, proc" bash -c "'$C' ls --all --json 2>/dev/null | jq -e '.[] | select(.sid == \"a0000001$X\") | .name == \"-\" and .status == \"live\" and .pid == $LP and .proc == \"idle\" and .entry == \"claude-desktop\" and .age > 17000' >/dev/null"
tx e0000002 '-2 hours' $'/srv/demo\ttab' $'cli\nnewline' "$END"
check "ls --all: a tab or newline in entrypoint/cwd stays in its column" bash -c "'$C' ls --all --json 2>/dev/null | jq -e '.[] | select(.sid == \"e0000002$X\") | .entry == \"cli newline\" and .dir == \"/srv/demo tab\" and (.age | type) == \"number\"' >/dev/null"
check "ls --all --hours 08: a leading zero is a plain number" [ "$(row e0000001 --hours 08)" = ended ]
tx e1000001 '-2 hours' /srv/demo cli "$END"
sleep 300 & TP=$!; echo '{"pid":'"$TP"',"sessionId":"e1000001'"$X"'","status":"idle\tEVIL"}' >"$HOME/.claude/sessions/$TP.json"
out=$("$C" ls --all --json 2>/dev/null)
check "ls --all --json: a tab in a record status stays in its column" bash -c "'$C' ls --all --json 2>/dev/null | jq -e '.[] | select(.sid == \"e1000001$X\") | .dir == \"/srv/demo\" and .entry == \"cli\" and .proc == \"idle EVIL\" and .pid == $TP' >/dev/null"
kill "$TP"; rm -f "$HOME/.claude/sessions/$TP.json"
echo '{"pid":'"$LP"',"sess' >"$HOME/.claude/sessions/0.json" # sorts first; stays for the adopt refusal below
check "ls --all: a half-written session record does not hide the ones after it" [ "$(row a0000001)" = live ]
mv "$HOME/.claude/projects" "$T/link.away"; out=$("$C" ls --all 2>/dev/null); rc=$?; mv "$T/link.away" "$HOME/.claude/projects" # the link itself: find takes a dangling one without error
check "ls --all: no projects folder still lists the crss sessions, exit as plain ls" bash -c '[ "$1" = "$("$3" ls >/dev/null 2>&1; echo $?)" ] && grep -q "^p1 " <<<"$2"' _ "$rc" "$out" "$C"
"$C" ls --all n1 >/dev/null 2>&1; check "ls --all NAME: refused" [ $? = 1 ]
"$C" ls --hours >/dev/null 2>&1; check "ls --hours without a number: refused" [ $? = 1 ]
check "ls --hours and --tmp imply --all" [ "$("$C" ls --hours 48 2>/dev/null | grep -c '^- .* f0000001 ')$("$C" ls --tmp 2>/dev/null | grep -c '^- .* b0000003 ')" = 11 ]
out=$("$C" adopt a0000001 ad0 2>&1); check "adopt: refused while a running claude has the id, pid named" bash -c '[ "$1" = 1 ] && [[ $2 == *"live in pid '"$LP"' (idle)"* ]] && [ ! -e "$CRSS_STATE/ad0.env" ]' _ "$?" "$out"
out=$("$C" adopt 99999999 ad0 2>&1); check "adopt: no such transcript" [ "$?/$out" = "1/crss: adopt: 0 transcripts match 99999999" ]
cp "$Q/c0000001$X.jsonl" "$Q/c0000001${X%1}2.jsonl"; out=$("$C" adopt c0000001 ad0 2>&1); check "adopt: an ambiguous prefix is refused" [ "$?/$out" = "1/crss: adopt: 2 transcripts match c0000001" ]
touch -c "$Q/e0000001$X.jsonl" # earlier ls checks can take longer than the two-minute window
out=$("$C" adopt e0000001 ad0 2>&1); check "adopt: a transcript written to in the last 2 minutes is refused" bash -c '[ "$1" = 1 ] && [[ $2 == *"under 2 minutes ago"* ]] && [ ! -e "$CRSS_STATE/ad0.env" ]' _ "$?" "$out"
touch -d '-10 minutes' "$Q/e0000001$X.jsonl"
BAD="$Q/bad00001-x;touch \$HOME\$(printf '\\057')pwned.jsonl"; tx x '-3 hours' "$T/work" cli "$END" "$BAD"; touch -d '-10 minutes' "$BAD"
out=$("$C" adopt bad00001 ad0 "$T/work" 2>&1); rc=$?; "$C" ls >/dev/null 2>&1; rm -f "$BAD"
check "adopt: a file name that is not a session id is refused and nothing runs from it" bash -c '[ "$1" = 1 ] && [[ $2 == *"not a session id"* ]] && [ ! -e "$CRSS_STATE/ad0.env" ] && [ ! -e "$HOME/pwned" ]' _ "$rc" "$out"
out=$("$C" adopt e0000001 ad0 2>&1); check "adopt: a folder that is gone is refused, DIR offered" bash -c '[ "$1" = 1 ] && [[ $2 == *"no such dir"*"give DIR"* ]] && [ ! -e "$CRSS_STATE/ad0.env" ]' _ "$?" "$out"
out=$(CRSS_BY=boss "$C" adopt e0000001 ad1 "$T/work"); check "adopt: says what it did" grep -qF "ad1: adopted e0000001$X in $(cd "$T/work" && pwd -P)" <<<"$out"
check "adopt: comes up as a crss session" idle ad1
check "adopt: resumes the same conversation id" argq ad1 'index("--remote-control") as $i | .[$i+1]=="--resume" and .[$i+2]=="e0000001'"$X"'"'
check "adopt: ls shows it by name with its title and caller, and no longer as a loose transcript" bash -c "[ \"\$('$C' ls ad1 --json | jq -r '.[0] | .title + \"/\" + .by')\" = 'Desk chat/boss' ] && [ -z \"$(row e0000001 --tmp)\" ]"
out=$("$C" adopt d0000001 ad1 2>&1); check "adopt: a taken NAME is refused" [ "$?/$out" = "1/crss: ad1 already exists" ]
out=$("$C" adopt e0000001 ad2 "$T/work" 2>&1); check "adopt: an id a crss session has is refused" [ "$?/$out" = "1/crss: adopt: e0000001$X is already crss session ad1" ]
# the fake claude starts a second transcript file for the id on its first message, so send comes after the id checks
out=$("$C" send ad1 hello-adopted); check "adopt: crss send reaches it" [ "$out" = delivered ]
tx ad000001 '-4 hours' "$T/work" cli "$END"; touch -d '-10 minutes' "$Q/ad000001$X.jsonl"; "$C" adopt "ad000001$X" ad3 >/dev/null
check "adopt: without DIR the transcript's own folder is used" grep -qxF "DIR=$(printf %q "$(cd "$T/work" && pwd -P)")" "$CRSS_STATE/ad3.env"
kill "$LP" 2>/dev/null
# 9. send compacts a big session that has been idle past the cache TTL first, and leaves fresh or small ones alone
export CRSS_PRECOMPACT_WAIT=10
"$C" spawn pc1 "$T/work" >/dev/null; idle pc1; "$C" send pc1 first >/dev/null; idle pc1
PF=$(compgen -G "$HOME/.claude/projects/*/$(sidf pc1).jsonl" | head -1)
bigline() { echo '{"type":"assistant","message":{"stop_reason":"end_turn","usage":{"input_tokens":5,"cache_read_input_tokens":'"$1"',"cache_creation_input_tokens":0}}}' >>"$PF"; }
ncompact() { if [ -f "$FAKE_LOG.compact" ]; then wc -l <"$FAKE_LOG.compact"; else echo 0; fi; }
bigline 200000; out=$("$C" send pc1 "fresh task" 2>&1); check "send: a big session idle under an hour is not compacted" [ "$(ncompact)" = 0 ]
idle pc1; touch -d '-2 hours' "$PF"; bigline 1000; touch -d '-2 hours' "$PF"; out=$("$C" send pc1 "small task" 2>&1); check "send: a small stale session is not compacted" [ "$(ncompact)" = 0 ]
idle pc1; bigline 200000; touch -d '-2 hours' "$PF"
out=$(CRSS_NO_PRECOMPACT=1 "$C" send pc1 "opted out" 2>&1); check "send: CRSS_NO_PRECOMPACT skips the compact" [ "$(ncompact)" = 0 ]
idle pc1; touch -d '-2 hours' "$PF"
out=$(CRSS_PRECOMPACT_SKIP="x pc1" "$C" send pc1 "listed" 2>&1); check "send: a name in CRSS_PRECOMPACT_SKIP skips the compact" [ "$(ncompact)" = 0 ]
idle pc1; touch -d '-2 hours' "$PF"
out=$("$C" send pc1 "real task" 2>&1); check "send: a big session idle over an hour is compacted, then the message goes in" bash -c '[ "$(wc -l <"$1.compact")" = 1 ] && [ "$(tail -1 "$1")" = "\"real task\"" ]' _ "$FAKE_LOG"
idle pc1; touch -d '-2 hours' "$PF"; out=$("$C" send pc1 /rename Still-works 2>&1); check "send: a slash command is not preceded by a compact" [ "$(ncompact)" = 1 ]
idle pc1; bigline 200000; echo '{"type":"system","subtype":"compact_boundary"}' >>"$PF"; touch -d '-2 hours' "$PF"; "$C" send pc1 "after compact" >/dev/null 2>&1
check "send: usage from before the last compact does not count" [ "$(ncompact)" = 1 ]
# 9b. the sweep (crss compact-idle, run by "crss up" with no names): once, 50-57 min idle, big, warm 1h cache
n0() { echo $(($(ncompact) - ${N0:-0})); }
setup() { idle pc1; bigline "${2:-200000}"; touch -d "-$1" "$PF"; N0=$(ncompact); }
sweep() { setup "$@"; out=$("$C" compact-idle pc1 2>&1); }
sweep '55 minutes'; check "sweep: a big session idle 55 min is compacted once" [ "$(n0)" = 1 ]
check "sweep: it says so" grep -q '^pc1: idle 55m with a 200005-token context: compacting before the cache expires$' <<<"$out"
sleep 1; touch -d '-56 minutes' "$PF"; "$C" compact-idle pc1 >/dev/null 2>&1; check "sweep: a second run after the compact does not compact again" [ "$(n0)" = 1 ]
sweep '30 minutes'; check "sweep: idle 30 min is left alone" [ "$(n0)" = 0 ]
sweep '2 hours'; check "sweep: idle 2 h is left to the send path" [ "$(n0)" = 0 ]
sweep '55 minutes' 1000; check "sweep: a small context is left alone" [ "$(n0)" = 0 ]
idle pc1; echo '{"type":"assistant","message":{"stop_reason":"end_turn","usage":{"input_tokens":5,"cache_read_input_tokens":0,"cache_creation_input_tokens":200000,"cache_creation":{"ephemeral_5m_input_tokens":200000,"ephemeral_1h_input_tokens":0}}}}' >>"$PF"; touch -d '-55 minutes' "$PF"
N0=$(ncompact); "$C" compact-idle pc1 >/dev/null 2>&1; check "sweep: a 5-minute cache TTL is left alone" [ "$(n0)" = 0 ]
setup '55 minutes'; tmux -L "$SOCK" send-keys -t =ah_pc1: -l 'half a thought'; wait_for 5 '[[ $(tmux -L "$SOCK" capture-pane -p -t =ah_pc1:) == *"half a"* ]]'
out=$("$C" compact-idle pc1 2>&1); check "sweep: a typed draft is left alone (not sent)" [ "$(n0)" = 0 ]
check "sweep: it says why" grep -q '^pc1: not compacting: its input box is not empty$' <<<"$out"
check "sweep: the draft was not submitted" bash -c '! grep -q "half a thought" "$1"' _ "$FAKE_LOG"
tmux -L "$SOCK" send-keys -t =ah_pc1: Enter; sleep 1
touch "$FAKE_LOG.noghost"; setup '55 minutes'; printf '\nsecond line' >"$T/nl"; tmux -L "$SOCK" load-buffer -b nl "$T/nl"; tmux -L "$SOCK" paste-buffer -p -d -b nl -t =ah_pc1:; sleep 1
"$C" compact-idle pc1 >/dev/null 2>&1; check "sweep: a draft on the second line of the box is left alone" [ "$(n0)" = 0 ]
tmux -L "$SOCK" send-keys -t =ah_pc1: Enter; sleep 1
setup '55 minutes'; "$C" compact-idle pc1 >/dev/null 2>&1; check "sweep: a plain empty box (no suggestion) is compacted" [ "$(n0)" = 1 ]; rm -f "$FAKE_LOG.noghost"
touch "$FAKE_LOG.late"; setup '55 minutes'; out=$("$C" compact-idle pc1 2>&1); rm -f "$FAKE_LOG.late"
check "sweep: text typed after the check is not sent with /compact" [ "$(n0)" = 0 ]
check "sweep: it says it did not send" grep -q '^pc1: /compact not sent' <<<"$out"
check "sweep: the mixed text was not submitted" bash -c '! grep -q "late" "$1"' _ "$FAKE_LOG"
tmux -L "$SOCK" send-keys -t =ah_pc1: Enter; sleep 1
setup '55 minutes'; CRSS_PRECOMPACT_SKIP="x pc1" "$C" compact-idle pc1 >/dev/null 2>&1; check "sweep: CRSS_PRECOMPACT_SKIP is honoured" [ "$(n0)" = 0 ]
CRSS_NO_PRECOMPACT_SWEEP=1 "$C" compact-idle pc1 >/dev/null 2>&1; check "sweep: CRSS_NO_PRECOMPACT_SWEEP is honoured" [ "$(n0)" = 0 ]
CRSS_NO_PRECOMPACT=1 "$C" compact-idle pc1 >/dev/null 2>&1; check "sweep: CRSS_NO_PRECOMPACT is honoured" [ "$(n0)" = 0 ]
"$C" up pc1 >/dev/null 2>&1; sleep 2; check "sweep: crss up NAME does not sweep" [ "$(n0)" = 0 ]
"$C" up >/dev/null 2>&1; check "sweep: crss up with no names does" wait_for 5 '[ "$(n0)" = 1 ]'
idle pc1; "$C" send pc1 park >/dev/null 2>&1; wait_for 10 '[ "$(st pc1)" != busy ]'; bigline 200000; touch -d '-55 minutes' "$PF"
N0=$(ncompact); "$C" compact-idle pc1 >/dev/null 2>&1; check "sweep: a parked session is left alone" [ "$(n0)" = 0 ]
# a busy session is not faked here: status_of reads busy only mid-turn, which the fake holds for 2 s
unset CRSS_PRECOMPACT_WAIT

# a caller inside another tmux server must not get its own copy: every command uses the default one.
# Here a private TMUX_TMPDIR holds both servers, and CRSS_TMUX is unset so the real default applies.
mkdir -p "$T/tm"
two() { env -u CRSS_TMUX TMUX_TMPDIR="$T/tm" CRSS_STATE="$T/state2" "$@"; }
dtm() { env -u TMUX TMUX_TMPDIR="$T/tm" tmux "$@"; }
dtm -L other new-session -d -s phone "sleep 600"
inside=$(dtm -L other display-message -p -t phone '#{socket_path},#{pid},0')
two TMUX="$inside" "$C" spawn two1 "$T/work" >/dev/null
check "two servers: a spawn from another server lands on the default one" dtm has-session -t =ah_two1
check "two servers: nothing is created on the caller's server" bash -c '! env -u TMUX TMUX_TMPDIR="$1" tmux -L other has-session -t =ah_two1 2>/dev/null' _ "$T/tm"
check "two servers: the timer's up starts no second copy" [ -z "$(two "$C" up)" ]
two TMUX="$inside" "$C" reap two1 --force >/dev/null
check "two servers: reap from another server closes the session" bash -c '! env -u TMUX TMUX_TMPDIR="$1" tmux has-session -t =ah_two1 2>/dev/null' _ "$T/tm"
# 12-02 incident: claude for a session id still alive under another tmux server must not get a twin
"$C" spawn tw1 "$T/work" >/dev/null; idle tw1; TWS=$(sid tw1)
OLDPID=$(basename "$(grep -l "$TWS" "$HOME"/.claude/sessions/*.json | head -1)" .json)
rm -f "$HOME/.claude/sessions/$OLDPID.json"
tmux -L "$SOCK" kill-session -t =ah_tw1; wait_for 5 '! kill -0 '"$OLDPID"' 2>/dev/null'
tmux -L "$SOCK" kill-server 2>/dev/null
tmux -L "$SOCK-old" new-session -d -s old "exec $T/claude --session-id $TWS"; wait_for 5 'grep -lq "$TWS" "$HOME"/.claude/sessions/*.json'; : >"$FAKE_LOG.args"
"$C" up tw1 2>/dev/null
check "twin guard: up skips a session whose claude lives under another tmux server" bash -c '! tmux -L "$1" has-session -t =ah_tw1 2>/dev/null && [ ! -s "$2.args" ]' _ "$SOCK" "$FAKE_LOG"
tmux -L "$SOCK-old" kill-server 2>/dev/null; rm -f "$HOME/.claude/sessions"/*.json
"$C" up tw1 >/dev/null
check "twin guard: once the old claude is gone, up starts it" wait_for 10 'tmux -L "$SOCK" has-session -t =ah_tw1 2>/dev/null && grep -q "$TWS" "$FAKE_LOG.args"'
# a record naming a live but reused pid (wrong procStart) blocks nothing
tmux -L "$SOCK" kill-session -t =ah_tw1; sleep 1; rm -f "$HOME/.claude/sessions"/*.json
sleep 300 & RP=$!; echo '{"pid":'"$RP"',"sessionId":"'"$TWS"'","procStart":"1"}' >"$HOME/.claude/sessions/$RP.json"
"$C" up tw1 >/dev/null
check "twin guard: a live pid with a wrong procStart does not block up" wait_for 10 'tmux -L "$SOCK" has-session -t =ah_tw1 2>/dev/null'
kill "$RP"; rm -f "$HOME/.claude/sessions/$RP.json"
# the loop waits while a foreign copy holds the id, then starts
"$C" spawn tw2 "$T/work" >/dev/null; idle tw2; TWS2=$(sid tw2)
rm -f "$HOME/.claude/sessions/$(basename "$(grep -l "$TWS2" "$HOME"/.claude/sessions/*.json | head -1)" .json).json"
tmux -L "$SOCK" kill-session -t =ah_tw2; sleep 1
tmux -L "$SOCK-old" new-session -d -s old2 "exec $T/claude --session-id $TWS2"; wait_for 5 'grep -lq "$TWS2" "$HOME"/.claude/sessions/*.json'; : >"$FAKE_LOG.args"
tmux -L "$SOCK" new-session -d -s ah_tw2 "$C _loop tw2"; sleep 4
check "twin guard: the loop starts no second copy of a live id" bash -c '[ ! -s "$1.args" ]' _ "$FAKE_LOG"
tmux -L "$SOCK-old" kill-server 2>/dev/null; rm -f "$HOME/.claude/sessions"/*.json
check "twin guard: the loop starts it once the old claude is gone" wait_for 15 'grep -q "$TWS2" "$FAKE_LOG.args"'
# 11. the send to bus mirror: one row per send, real bus CLI args, acked when it reached the pane
cp "$T/bus-contract" "$T/bin/bus" # the review section above put its own stub there
: >"$BUSLOG"
"$C" spawn bs1 "$T/work" >/dev/null; idle bs1
out=$("$C" send bs1 hello there 2>"$T/err"); check "bus mirror: receipt unchanged" [ "$out" = delivered ]
check "bus mirror: prints bus #SEQ on stderr" grep -qx "bus #17" "$T/err"
check "bus mirror: real bus post args and sender" grep -qE '^BUS\|post\|bs1\|hello there\|note\|orch$' "$BUSLOG"
check "bus mirror: row acked after paste so watcher won't re-wake" grep -qx "BUS|ack|bs1|msg-test17" "$BUSLOG"
printf '#!/bin/sh\n[ "$1" = send-keys ] && exit 0\nexec tmux -L %s "$@"\n' "$SOCK" >"$T/tmux-swallow"; chmod +x "$T/tmux-swallow"
idle bs1; : >"$T/swallow.bus"
out=$(BUSLOG=$T/swallow.bus CRSS_TMUX=$T/tmux-swallow "$C" send bs1 swallowed 2>/dev/null); rc=$?
check "bus mirror: an UNVERIFIED send posts the row open" bash -c '[ "$1" = 1 ] && grep -q "^BUS|post|bs1|swallowed|" "$2" && ! grep -q "^BUS|ack|" "$2"' _ "$rc" "$T/swallow.bus"
tmux -L "$SOCK" send-keys -t =ah_bs1: C-u
check "bus stub rejects unknown post flags like installed bus" bash -c '"$1" post bs1 hi note --idempotency-key k >/dev/null 2>&1; [ $? = 2 ]' _ "$T/bin/bus"
idle bs1
out=$("$C" send bs1 ready? 2>/dev/null); check "bus mirror: question kind" grep -qE '^BUS\|post\|bs1\|ready\?\|question\|orch$' "$BUSLOG"
idle bs1
printf 'l1\nl2\n' >"$T/msg2"
out=$("$C" send bs1 --file "$T/msg2" 2>/dev/null); check "bus mirror: --file posts the path and the text" grep -qF "BUS|post|bs1|$T/msg2: l1" "$BUSLOG"
idle bs1
big=$(head -c 5000 /dev/zero | tr '\0' x)
out=$("$C" send bs1 "$big" 2>/dev/null)
check "bus mirror: long text posts a capped summary" bash -c 'grep -qE "^BUS\|post\|bs1\|x{100}.* \[truncated\]" "$1" && awk -F"|" "\$1==\"BUS\" && \$2==\"post\" && length(\$4)>4000 {bad=1} END{exit bad}" "$1"' _ "$BUSLOG"
idle bs1
mkdir -p "$T/tmpd"; TMPDIR=$T/tmpd "$C" send bs1 tidy >/dev/null 2>&1
check "bus mirror: no temp files left behind" bash -c '[ -z "$(ls -A "$1")" ]' _ "$T/tmpd"
idle bs1
bsid=$(sed -n 's/^SID=//p' "$CRSS_STATE/bs1.env")
env -u CRSS_NAME CLAUDE_CODE_SESSION_ID="$bsid" "$C" send bs1 by-id >/dev/null 2>&1
check "bus mirror: a conversation id is sent as its session name" grep -qxF "BUS|post|bs1|by-id|note|bs1" "$BUSLOG"
idle bs1
mv "$T/bin/bus" "$T/bus-hold"; printf '#!/bin/sh\necho "{\\"sequence\\":3}"\n' >"$T/bin/bus"; chmod +x "$T/bin/bus"
"$C" send bs1 no-id >/dev/null 2>"$T/err"
check "bus mirror: a row without an id is reported as posted, not acked" bash -c 'grep -qx "bus #3" "$1" && grep -q "bus row not acked" "$1"' _ "$T/err"
mv -f "$T/bus-hold" "$T/bin/bus"
idle bs1
# slash commands and watcher wakes are not mirrored
"$C" spawn bs9 "$T/work" >/dev/null; idle bs9
mkdir -p "$HOME/.config/agent-host"; printf '%s\n' '{"mailboxes":[{"mailbox":"bs1","owner_session_prefix":"ah_bs1","launcher":"claude-launcher"},{"mailbox":"bs9","owner_session_prefix":"ah_bs9","launcher":"claude-launcher"}]}' >"$HOME/.config/agent-host/mailbox-owners.json"
tmux -L "$SOCK" kill-session -t =ah_bs9
n0=$(grep -c '^BUS|post|' "$BUSLOG")
out=$("$C" send bs9 "/compact" 2>/dev/null); rc=$?
check "bus mirror: slash commands are not mirrored" bash -c '[ "$2" = 2 ] && [ "$(grep -c "^BUS|post|" "$3")" = "$4" ]' _ "$out" "$rc" "$BUSLOG" "$n0"
n1=$(grep -c '^BUS|post|' "$BUSLOG")
printf 'wake\n' >"$T/mailbox-watch-test"
"$C" send bs1 --file "$T/mailbox-watch-test" >/dev/null 2>&1
check "bus mirror: watcher temp-file wake is not mirrored" bash -c '[ "$(grep -c "^BUS|post|" "$1")" = "$2" ]' _ "$BUSLOG" "$n1"
n1=$(grep -c '^BUS|post|' "$BUSLOG")
CRSS_NO_BUS_MIRROR=1 "$C" send bs1 optout >/dev/null 2>&1
check "bus mirror: CRSS_NO_BUS_MIRROR skips mirroring" bash -c '[ "$(grep -c "^BUS|post|" "$1")" = "$2" ]' _ "$BUSLOG" "$n1"
mkdir -p "$T/mods/agent_host"; printf 'import subprocess, sys\nsubprocess.run(sys.argv[1:])\n' >"$T/mods/agent_host/mailbox_watch.py"
PYTHONPATH="$T/mods" python3 -m agent_host.mailbox_watch "$C" send bs1 from-watcher >/dev/null 2>&1
check "bus mirror: a send by the watcher itself is not mirrored" bash -c '[ "$(grep -c "^BUS|post|" "$1")" = "$2" ]' _ "$BUSLOG" "$n1"
bash -c ': brief that names mailbox-watch and mailbox_watch; "$1" send bs1 from-prose; :' _ "$C" >/dev/null 2>&1
check "bus mirror: a parent that only mentions the watcher is mirrored" grep -qF "BUS|post|bs1|from-prose|note|orch" "$BUSLOG"
idle bs1
out=$("$C" send bs9 hi 2>/dev/null); rc=$?
check "bus mirror dead registered: refused, row posted unacked to original recipient" bash -c '[ "$2" = 2 ] && grep -qE "^BUS\|post\|bs9\|hi\|note\|orch$" "$3" && ! grep -q "^BUS|ack|bs9|" "$3"' _ "$out" "$rc" "$BUSLOG"
"$C" spawn bs8 "$T/work" >/dev/null; idle bs8
out=$("$C" send bs8 hi 2>/dev/null); rc=$?
check "bus mirror: unregistered mailbox is not mirrored" bash -c '[ "$2" = 0 ] && ! grep -q "^BUS|post|bs8|" "$1"' _ "$BUSLOG" "$rc"
rm -f "$HOME/.config/agent-host/mailbox-owners.json"
printf 'not json\n' >"$HOME/.config/agent-host/mailbox-owners.json"
n2=$(grep -c '^BUS|post|' "$BUSLOG")
out=$("$C" send bs1 malformed 2>/dev/null); rc=$?
check "bus mirror: malformed mailbox registry fails closed" bash -c '[ "$2" = 0 ] && [ "$(grep -c "^BUS|post|" "$3")" = "$4" ]' _ "$out" "$rc" "$BUSLOG" "$n2"
rm -f "$HOME/.config/agent-host/mailbox-owners.json"
# 12. restart with a down session first must still see the later ones restart
"$C" spawn rs1 "$T/work" >/dev/null; "$C" spawn rs2 "$T/work" >/dev/null; idle rs1; idle rs2
"$C" send rs2 hi >/dev/null; idle rs2 # the fake draws its input box only once it has read input
tmux -L "$SOCK" kill-session -t =ah_rs1
out=$("$C" restart rs1 rs2 2>&1); rc=$?
check "restart: a down session in the list does not fail the later ones" bash -c '[ "$1" = 0 ] && grep -qE "^rs2: [0-9]+ -> [0-9]+" <<<"$2"' _ "$rc" "$out"
# 13. up: a lost new-session race or one failed start must not leave the rest down
US=$T/state-up; mkdir -p "$US"
for n in ua ub uc; do printf 'DIR=%q\nSID=%s\nARGS=()\nENVS=()\n' "$T/work" "$(cat /proc/sys/kernel/random/uuid)" >"$US/$n.env"; done
upx() { local n; for n in ua ub uc; do tmux -L "$SOCK" kill-session -t "=ah_$n" 2>/dev/null; done; }
printf '#!/bin/sh\ncase "$1 $*" in new-session*"-s ah_ua "*) tmux -L %s new-session -d -s ah_ua "sleep 60";; esac\nexec tmux -L %s "$@"\n' "$SOCK" "$SOCK" >"$T/tmux-race"
printf '#!/bin/sh\ncase "$1 $*" in new-session*"-s ah_ua "*) exit 1;; esac\nexec tmux -L %s "$@"\n' "$SOCK" >"$T/tmux-fail"
chmod +x "$T/tmux-race" "$T/tmux-fail"
CRSS_STATE=$US CRSS_TMUX=$T/tmux-race "$C" up >/dev/null 2>&1; rc=$?
check "up: a session another starter made first does not stop the rest" bash -c '[ "$1" = 0 ] && for n in ua ub uc; do tmux -L "$2" has-session -t "=ah_$n" || exit 1; done' _ "$rc" "$SOCK"
upx
out=$(CRSS_STATE=$US CRSS_TMUX=$T/tmux-fail "$C" up 2>&1); rc=$?
check "up: a failed start is named, the rest start, exit 1" bash -c '[ "$1" = 1 ] && grep -qx "ua: not started" <<<"$2" && tmux -L "$3" has-session -t =ah_ub && tmux -L "$3" has-session -t =ah_uc' _ "$rc" "$out" "$SOCK"
upx
exit $F
