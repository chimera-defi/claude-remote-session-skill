#!/usr/bin/env bash
# crss: minimal Claude session manager. State: one env file per session in $CRSS_STATE.
# shellcheck disable=SC1090 # state and config files are sourced by design
set -euo pipefail
SELF=$(readlink -f "${BASH_SOURCE[0]}")
cfg=${CRSS_CONFIG:-$HOME/.config/crss/crss.env}
if [ -f "$cfg" ]; then . "$cfg"; fi
CRSS_STATE=${CRSS_STATE:-${XDG_STATE_HOME:-$HOME/.local/state}/crss}
CRSS_TMUX=${CRSS_TMUX:-env -u TMUX tmux} # one server: a caller inside another one must not make a second copy
CRSS_CLAUDE=${CRSS_CLAUDE:-claude}

usage() {
  cat <<'H'
crss spawn NAME DIR [--model M] [--effort E] [--title T] [--worktree] [--code-mode] [--brief FILE] [--via-swarm [--lane L] [--wait]] [-- extra claude args]
crss spawn NAME DIR --via-swarm [--brief FILE] [--lane L] [--wait]   queue a swarm brief (source: caller; async unless --wait)
crss up [NAME...]                 start sessions that have an env file but no tmux session
crss compact-idle [NAME...]       compact a big idle session once, 50-57 min idle, while its cache is warm (crss up with no names does it; skips a typed draft; off: CRSS_NO_PRECOMPACT_SWEEP; knobs CRSS_PRECOMPACT_SWEEP_FROM/_TO, CRSS_PRECOMPACT_TOKENS)
crss ls [NAME...] [--json]        NAME STATUS VERSION SID DIR TITLE (also ah_* sessions started by other tools); --json adds by (who spawned it); exit 2 for an unknown NAME
                                  STATUS parked: the turn is over, a background command it started still runs
crss ls --all [--hours N] [--tmp]   also transcripts no crss session has (Desktop app, plain claude) with a message in the last N (30) hours:
                                  - STATE AGE SID DIR TITLE [entrypoint, pid]; STATE ended | cut (stopped mid-turn) | live; --tmp adds headless and temp-dir runs
crss adopt SID NAME [DIR]         run such a transcript as crss session NAME (SID or its first 8+ characters); refused while a running claude has it or it was written to under 2 minutes ago
crss peek NAME [LINES]            header line (NAME STATUS TITLE) + last LINES (30) non-blank pane lines
crss wait NAME... [--timeout S] [--notify MAILBOX]   until each is idle or parked (turn over, brief sent), on a dialog, or down; exit 0 all idle or parked, 1 timeout, 2 other; --notify posts one bus line per idle session
crss send NAME (TEXT... | --file F)   paste + Enter; delivered | queued (0), UNVERIFIED (1), refused (2)
crss restart (NAME... | --all) [--wait-idle]   /exit; the loop resumes the same session id
crss reap NAME|PATH [--force] [--why TEXT]   kill tmux, remove a clean pushed worktree, drop the env file (kept, marked reaped, while the worktree is kept: reap again later, or crss up NAME to resume); a NAME that is no crss session drops the swarm job when it is a swarm job id (--why, default operator: crss reap); PATH: a linked worktree's top folder made outside crss, archived and removed with its branch kept, and --force skips no check
crss gc [--reap --days N]         list down sessions with transcript age and worktree state; --reap removes only sessions whose transcript is older than N days (dirty or unpushed worktrees kept; the crss-up unit retries sessions crss reap marked but kept)
crss fable --uses [--since D] [--file F]   fable-usage.md rows since D (MM-DD or YYYY-MM-DD)
crss handoff show --section S [FILE]       print one section of a HANDOFF.md (default ./HANDOFF.md)
crss tasks --open [--owner X] [--limit N]   open rows from the launcher ledger TASKS.md
crss asks --open [--owner X] [--id N|6xx] [--limit N]   open asks from ASKS_OPEN.json
crss asks --overdue [--owner X] [--limit N]             open asks past their next check, oldest first
crss asks --id N --all [--owner X]          every row with that id, open or closed
crss fleet --mine [--owner X] [--limit N]   open fleet tasks assigned to this session
crss repeats --desk P [--limit N]           repeated operator rules for a desk (P/K/S/F)
crss tool NAME                              rows of tool-index.md matching NAME
crss review BRANCH                 queue an rv-<id> swarm review brief for a checked-out branch ahead of base with a reviewable diff
crss lanes                                  lanes, caps and meters from routing.json and swarm METERS.md, one line per lane
crss lint-brief FILE                        run swarm lint-brief and card-lint --limits on a brief, print hits
crss notify add PREFIX [--to MAILBOX] | ls | rm PREFIX   swarm notify watches (landed_notify)
crss pulse [--json] [--lane LANE] [--hours HOURS]   swarm pulse, read-only
State in $CRSS_STATE/NAME.env; tmux session ah_NAME. Config: $CRSS_CONFIG (default
~/.config/crss/crss.env) may set CRSS_STATE, CRSS_DEFAULT_ARGS, CRSS_MODEL (spawn's model when none is named), CRSS_SPAWN_GAP (minimum seconds between local spawns; default 2). CRSS_NO_SYSTEMD=1 skips systemd-run.
--code-mode: Claude Code's experimental Code Mode; no Remote Control, so not in the app, and a restart resumes it only with Code Mode on
CRSS_NAMES=auto|plain (spawn; default auto): Claude titles the session itself, or ah-NAME. Rename: crss send NAME "/rename T"
H
}
die() { echo "crss: $*" >&2; exit 1; }
fifo_open() { # FILE: a named pipe that would block its reader open forever without a writer; already-open fds pass
  case $1 in /dev/stdin | /dev/fd/* | /proc/self/fd/*) return 1 ;; esac
  [ -p "$1" ]
}
tm() { $CRSS_TMUX "$@"; }
# showUntrackedFiles: with "no" in any config, status and worktree remove see new files as clean and delete them
git() { command git -c core.fsmonitor=false -c core.hooksPath=/dev/null -c log.showSignature=false -c status.showUntrackedFiles=normal "$@"; } # never run repo config hooks/helpers while scanning
valid_name() { [[ $1 =~ ^[a-z0-9][a-z0-9-]{0,199}$ ]]; }
envf() { echo "$CRSS_STATE/$1.env"; }
env_ok() { local f=$CRSS_STATE/$1.env; [ -f "$f" ] && [ ! -L "$f" ]; } # regular state files only: never source or edit through a symlink
nosess_hint() { # " (did you mean: NAME?)" when real session names start with the typed name; else nothing
  valid_name "$1" || return 0
  local f b n out=""
  for f in "$CRSS_STATE/$1"*.env; do [ -f "$f" ] && [ ! -L "$f" ] || continue; b=${f##*/}; out+=" ${b%.env}"; done
  while IFS= read -r n; do # ah_* sessions without an env file are sessions too
    n=${n#ah_}; valid_name "$n" || continue
    [ "$n" != "$1" ] || continue # the typed name itself is no hint
    case " $out " in *" $n "*) continue ;; esac
    if [ -L "$(envf "$n")" ]; then continue; fi # a symlinked state file is no session
    out+=" $n"
  done < <(tm list-sessions -F '#S' 2>/dev/null | grep "^ah_$1")
  if [ -n "$out" ]; then printf ' (did you mean:%s?)' "$out"; fi
}
need() { valid_name "$1" || die "bad name: '$1'"; env_ok "$1" || die "no such session: $1$(nosess_hint "$1")"; }
known() { valid_name "$1" || { echo "crss: no such session: $1" >&2; return 2; }; env_ok "$1" || tm has-session -t "=ah_$1" 2>/dev/null || { echo "crss: no such session: $1$(nosess_hint "$1")" >&2; return 2; }; } # also ah_* sessions without an env file
# One env file is edited by more than one crss at a time: the pane's sid poller rewrites SID= every
# minute while reap marks REAPED= and up clears it. A bare sed -i renames over whoever renamed last,
# so that edit is lost and the state file keeps the stale line. Every edit and removal runs under the
# session's state lock, and a lock or write failure is reported instead of being ignored.
sed_env() { # NAME sed-args...: sed -i on NAME.env under its state lock
  local n=$1; shift
  env_locked "$n" sed -i "$@" "$(envf "$n")" || return 1
  chmod 600 -- "$(envf "$n")" || true
}
rm_env() { # NAME file...: remove state files under the session's state lock
  local n=$1; shift
  env_locked "$n" rm -f -- "$@"
}
env_locked() { # NAME cmd...: run CMD with the session's state lock held; report a busy lock, never drop the edit
  local n=$1; shift
  local lk="$CRSS_STATE/.$n.env.lock"
  [ -d "$CRSS_STATE" ] || mkdir -p "$CRSS_STATE" 2>/dev/null
  ( umask 077; : >>"$lk" ) 2>/dev/null || { echo "crss: $n: cannot open $lk" >&2; return 1; }
  if command -v flock >/dev/null 2>&1; then
    ( flock -w 60 9 || { echo "crss: $n: state lock busy" >&2; exit 1; }; "$@" ) 9>>"$lk"
  else
    "$@"
  fi
}
load() { need "$1"; DIR='' WT='' SID='' BRIEF='' CODE_MODE='' NAMES='' TITLE='' BY='' REAPED=''; CMD=() ARGS=() ENVS=(); . "$(envf "$1")"; }
names() {
  if [ $# -gt 0 ]; then local n; for n; do valid_name "$n" || die "bad name: '$n'"; done; printf '%s\n' "$@"; return; fi
  local f b; for f in "$CRSS_STATE"/*.env; do
    [ -f "$f" ] && [ ! -L "$f" ] || continue
    b=${f##*/}; b=${b%.env}
    valid_name "$b" && printf '%s\n' "$b"
  done; return 0
}

# claude pid: the pane process or a descendant that has a session record
declare -A PCH=()
load_ptree() {
  local p k
  PCH=()
  while IFS=$'\t' read -r p k; do [ -n "$p" ] && PCH[$p]=$k; done < <(ps -eo pid=,ppid= 2>/dev/null | awk '{ch[$2]=ch[$2] " " $1} END{for (p in ch) print p "\t" ch[p]}')
}
declare -a _TMLIST=()
declare -A _TMSESS=() _TMPP=() _TMPATH=()
_TMSNAP=0
_load_tmsnap() { # one list-sessions + one list-panes per ls invocation
  local s win pane pid path
  _TMLIST=() _TMSESS=() _TMPP=() _TMPATH=()
  while IFS= read -r s; do
    [ -n "$s" ] || continue
    _TMLIST+=("$s"); _TMSESS[$s]=1
  done < <(tm list-sessions -F '#S' 2>/dev/null || true)
  while read -r s win pane pid path; do
    [ -n "$s" ] && [ "$win" = 1 ] && [ "$pane" = 1 ] && { _TMPP[$s]=$pid; _TMPATH[$s]=$path; }
  done < <(tm list-panes -a -F '#S #{window_active} #{pane_active} #{pane_pid} #{pane_current_path}' 2>/dev/null || true)
  _TMSNAP=1
}
cpid() {
  local pp c g kids
  # snapshots (_TMSNAP/PCH) are loaded only by short single-pass commands (ls, up,
  # compact-idle): wait/send/restart poll for minutes and must see a respawned claude
  if [ "$_TMSNAP" = 1 ] && [ -n "${_TMPP[ah_$1]:-}" ]; then pp=${_TMPP[ah_$1]:-}; else pp=$(tm display-message -p -t "=ah_$1:" '#{pane_pid}' 2>/dev/null) || return 0; fi
  [ -n "$pp" ] || return 0
  [ ! -f "$HOME/.claude/sessions/$pp.json" ] || { echo "$pp"; return 0; }
  if [ ${#PCH[@]} -gt 0 ]; then
    kids=${PCH[$pp]:-}
    for c in $kids; do
      if [ -f "$HOME/.claude/sessions/$c.json" ]; then echo "$c"; return 0; fi
    done
    for g in $kids; do
      for c in ${PCH[$g]:-}; do
        if [ -f "$HOME/.claude/sessions/$c.json" ]; then echo "$c"; return 0; fi
      done
    done
    return 0
  fi
  while read -r c; do
    [ -n "$c" ] || continue
    if [ -f "$HOME/.claude/sessions/$c.json" ]; then echo "$c"; return 0; fi
  done < <(ps -eo pid=,ppid= 2>/dev/null | awk -v pp="$pp" '{ch[$2]=ch[$2] " " $1} END{k=ch[pp]; n=split(k,a," "); for(i=1;i<=n;i++) print a[i]; for(i=1;i<=n;i++){m=split(ch[a[i]],b," "); for(j=1;j<=m;j++) print b[j]}}')
  return 0
}
rec() { local p; p=$(cpid "$1"); if [ -n "$p" ]; then cat "$HOME/.claude/sessions/$p.json" 2>/dev/null || true; fi; }
jf() { jq -r ".$2 // empty" <<<"$1" 2>/dev/null || true; } # RECORD-JSON KEY
field() { jf "$(rec "$1")" "$2"; }
working() { case $(field "$1" status) in busy | shell) return 0 ;; esac; return 1; } # shell: a shell command is running
safe_sid() { [[ $1 =~ ^[A-Za-z0-9._-]+$ ]]; }
transcript_of() { safe_sid "$1" || return 0; compgen -G "$HOME/.claude/projects/*/$1.jsonl" | head -1 || true; }
num_env() { # NAME VALUE: validated decimal value without leading zeros, or 2 with a message
  [[ $2 =~ ^[0-9]{1,9}$ ]] || { echo "crss: bad $1: $2" >&2; return 2; }
  printf '%s' "$((10#$2))"
}
# Claude's record says "shell" when a finished turn left a background command running (a waiter);
# a command inside a turn read "busy" on CLI 2.1.325. To be safe "shell" is only reported as "parked"
# when the transcript shows the turn is over: its last real message is an assistant one with
# stop_reason end_turn.
# a real message: not metadata, a sub-agent's (sidechain) message or a local command's lines
UUID='^[0-9a-f]{8}(-[0-9a-f]{4}){3}-[0-9a-f]{12}$'
REAL='def real_cond: (type == "object") and (.type == "assistant" or (.type == "user" and .isMeta != true)) and (.isSidechain != true) and (((.message.content? // null) | type == "string" and (startswith("<command-name>") or startswith("<local-command-stdout>"))) | not); def real: select(real_cond);'
declare -A TPATHS=() TTITLE=() BYNAMES=()
TPIDX=''
tpath_of() { # SID
  [ -n "$1" ] || return 0
  if [ -n "$TPIDX" ]; then printf '%s\n' "${TPATHS[$1]:-}"; return 0; fi
  transcript_of "$1"
}
title_for_sid() { # SID [fallback]
  local t='' f=${2:-}
  if [ -n "$1" ]; then t=${TTITLE[$1]:-}; fi
  if [ -z "$t" ]; then f=${f//[$'\t\n']/ }; t=${f//[[:cntrl:]]/ }; fi
  printf '%s\n' "$t"
}
index_paths() { # SID...
  local k s v
  TPATHS=(); TTITLE=(); BYNAMES=(); TPIDX=1
  [ $# -gt 0 ] || return 0
  while IFS=$'\x1f' read -r k s v; do
    case $k in
      P) TPATHS[$s]=$v ;;
      T) TTITLE[$s]=$v ;;
      B) BYNAMES[$s]=$v ;;
    esac
  done < <(
    python3 - "$HOME/.claude/projects" "$CRSS_STATE" "$@" <<'PY'
import json, os, re, sys
proj, state = sys.argv[1:3]
wanted = {s for s in sys.argv[3:] if s}  # paths and titles only for these; names for every env file
byname = {}
try:
    for name in sorted(os.listdir(state)):
        path = os.path.join(state, name)
        if not name.endswith(".env") or os.path.islink(path) or not os.path.isfile(path):
            continue
        try:
            with open(path, errors="replace") as fh:
                text = fh.read()
        except OSError:
            continue
        for line in text.splitlines():
            if line.startswith("SID=") and len(line) > 4:
                sid = line[4:]
                if sid not in byname:
                    byname[sid] = name[:-4]
except OSError:
    pass
for sid, name in byname.items():
    print("B\x1f" + sid + "\x1f" + name)
matches = {}
if wanted:
    names = {s + ".jsonl": s for s in wanted}
    try:
        dirs = sorted(os.listdir(proj))
    except OSError:
        dirs = []
    for d in dirs:
        p = os.path.join(proj, d)
        try:
            entries = os.listdir(p)
        except OSError:
            continue
        for e in entries:
            sid = names.get(e)
            if sid is not None and sid not in matches:
                matches[sid] = os.path.join(p, e)
for sid, path in matches.items():
    print("P\x1f" + sid + "\x1f" + path)

def tail_lines(path, n=400):
    try:
        with open(path, "rb") as fh:
            fh.seek(0, 2)
            pos = fh.tell()
            parts, seen = [], 0
            while pos > 0 and seen <= n:
                step = min(262144, pos)
                pos -= step
                fh.seek(pos)
                parts.append(fh.read(step))
                seen += parts[-1].count(b"\n")
    except OSError:
        return []
    lines = b"".join(reversed(parts)).split(b"\n")
    if lines and not lines[-1]:
        lines.pop()
    return lines[-n:]

def tostring(v):
    if isinstance(v, str):
        return v
    if v is True:
        return "true"
    if v is False:
        return "false"
    if v is None:
        return ""
    if isinstance(v, (int, float)):
        return str(v)
    return json.dumps(v, separators=(",", ":"))

def title_of(path):
    ct = at = None
    for raw in tail_lines(path):
        if not (raw.startswith(b'{"type":"custom-title"') or raw.startswith(b'{"type":"ai-title"')):
            continue
        try:
            obj = json.loads(raw.decode("utf-8"))
        except (ValueError, UnicodeDecodeError):
            continue
        if not isinstance(obj, dict):
            continue
        v = obj.get("customTitle")
        if v is not None and v is not False:
            ct = tostring(v)
        v = obj.get("aiTitle")
        if v is not None and v is not False:
            at = tostring(v)
    t = ct if ct is not None else (at if at is not None else "")
    return re.sub(r"[\x00-\x1f\x7f]", " ", t)

for sid, path in matches.items():
    t = title_of(path)
    if t:
        print("T\x1f" + sid + "\x1f" + t)
PY
  )
}
status_of() { # NAME [record json] [status] [session id]
  local r st f
  r=${2-$(rec "$1")}; st=${3-$(jf "$r" status)}
  if [ "$st" = shell ]; then
    f=$(tpath_of "${4-$(jf "$r" sessionId)}")
    # a half-written last line is dropped by fromjson?, so an older message could be read: stay shell
    [ -z "$f" ] || [ -n "$(tail -c1 "$f")" ] || [ "$(tail -n 200 "$f" | jq -rRn "$REAL"'[inputs | fromjson? | objects | real] | last | .message.stop_reason? // empty' 2>/dev/null || true)" != end_turn ] || st=parked
  fi
  echo "$st"
}
# /clear and in-TUI /resume change the session id; follow the live record
sync_sid() { # NAME [live session id, when the caller already has it]
  local s; load "$1"; s=${2-$(field "$1" sessionId)}
  if [[ $s =~ $UUID ]] && [ "$s" != "$SID" ]; then sed_env "$1" "s|^SID=.*|SID=$s|" || { echo "crss: $1: could not record session id $s" >&2; return 1; }; SID=$s; fi
}
# a local slash command (/mcp ...) starts no turn: confirm it from the transcript lines added after the
# paste (their <command-name> tag); print the first line of its <local-command-stdout>, if any
local_cmd() { # FILE BYTES-BEFORE /WORD
  local t o; t=$(tail -c +$(($2 + 1)) "$1" | jq -rRn '[inputs | fromjson? | objects | select(.type == "user" or .type == "system") | (.message.content? // .content?) | strings] | join("\n")' 2>/dev/null) || return 1
  [[ $t == *"<command-name>$3</command-name>"* ]] || return 1
  echo delivered
  [[ $t == *'<local-command-stdout>'* ]] || return 0
  o=${t#*<local-command-stdout>}; o=$(sed 's/\x1b\[[0-9;]*[A-Za-z]//g' <<<"${o%%</local-command-stdout>*}" | grep -m1 '[^[:space:]]' || true)
  o=${o//[[:cntrl:]]/ }
  [ -z "$o" ] || echo "  ${o:0:200}"
}
# new transcript lines after BYTES: confirm a fast turn that returned to idle, or a /rename to the same title
new_msg() { # FILE BYTES-BEFORE MESSAGE-FILE
  local o
  o=$(tail -c +$(($2 + 1)) "$1" | jq -rRn --rawfile m "$3" '
    [inputs | fromjson? | objects
     | select(.type == "user" and .isMeta != true and .isSidechain != true)
     | (.message.content? // empty)
     | if type == "string" then . elif type == "array" then ([.[] | select(.type == "text") | .text] | join("")) else empty end
    ] | ($m | rtrimstr("\n")) as $t | any(. == $m or . == $t)' 2>/dev/null) || return 1
  [ "$o" = true ]
}
new_title() { # FILE BYTES-BEFORE TITLE
  local o
  o=$(tail -c +$(($2 + 1)) "$1" | jq -rRn --arg t "$3" '[inputs | fromjson? | objects | select(.type == "custom-title" and ((.customTitle // "") | tostring) == $t)] | length > 0' 2>/dev/null) || return 1
  [ "$o" = true ]
}
# title from a transcript file: latest custom title, else latest AI title, else the fallback
title_file() { # FILE [FALLBACK]
  local t=${2:-} ls=''
  [ -f "$1" ] || { t=${t//[$'\t\n']/ }; printf '%s\n' "${t//[[:cntrl:]]/ }"; return 0; }
  ls=$(tail -n 400 "$1" | { grep -E '^\{"type":"(custom|ai)-title"' || true; } || true)
  [ -z "$ls" ] || t=$(jq -rRn '[inputs | fromjson?] | (map(.customTitle // empty) | last) // (map(.aiTitle // empty) | last) // empty' <<<"$ls" 2>/dev/null || true)
  t=${t:-${2:-}}; t=${t//[$'\t\n']/ }; printf '%s\n' "${t//[[:cntrl:]]/ }"
}
# session title: from the transcript tail, else the spawn title
title_of() { # NAME [session id]; with or without an env file
  local SID='' TITLE='' f=''
  if [ -f "$(envf "$1")" ]; then load "$1"; else SID=${2-$(field "$1" sessionId)}; fi
  if [ -n "$TPIDX" ]; then title_for_sid "$SID" "$TITLE"; return 0; fi
  [ -z "$SID" ] || f=$(tpath_of "$SID")
  title_file "$f" "$TITLE"
}
by_of() { # recorded caller: a crss session's NAME, else a transcript title, else the raw value
  local t; [ -n "$1" ] || return 0
  t=${BYNAMES[$1]:-}
  if [ -n "$t" ]; then printf '%s\n' "$t"; return 0; fi
  t=$(title_of - "$1"); printf '%s\n' "${t:-$1}"
}
flat() { local s=${1//$'\t'/ }; s=${s//$'\n'/ }; s=${s//$'\r'/ }; printf '%s' "${s//[[:cntrl:]]/ }"; }
paste_lock() { # NAME CMD [ARG...]: run CMD with the per-session paste lock held
  # One paste+Enter per session at a time: two senders would otherwise submit both texts as one message
  local n=$1; shift
  if command -v flock >/dev/null 2>&1; then
    ( umask 077; mkdir -p "$CRSS_STATE" ) || return 1
    ( umask 077; exec {lk}>>"$CRSS_STATE/.$n.paste.lock" || exit 1
      flock -w 60 "$lk" || exit 1
      "$@" )
  else
    "$@"
  fi
}
paste_buf() { # NAME FILE [CHECK ARG...]: caller holds paste_lock; 1 paste failed, 2 check failed after pasting, 3 pasted but Enter failed (text is in the box)
  tm load-buffer -b "crss-$BASHPID" "$2" && tm paste-buffer -p -d -b "crss-$BASHPID" -t "=ah_$1:" || return 1
  sleep 0.3
  if [ $# -gt 2 ]; then "$3" "$1" "${@:4}" || return 2; fi
  tm send-keys -t "=ah_$1:" Enter || return 3
}
paste_to() { # NAME FILE [CHECK ARG...]: with CHECK, Enter is pressed only if `CHECK NAME ARG...` passes after the paste
  # 1 paste failed, 2 check failed after pasting, 3 pasted but Enter failed (text is in the box).
  paste_lock "$1" paste_buf "$@"
}
submit_text() { # NAME FILE: submit the exact text already in the box, else paste FILE and submit; caller holds paste_lock
  if [[ $(<"$2") == *[![:space:]]* ]] && box_is "$1" "$(<"$2")"; then
    tm send-keys -t "=ah_$1:" Enter || return 4
  else
    paste_buf "$1" "$2"
  fi
}

# PID, session id and status of every running claude, from its session record (Desktop- and SDK-started too)
live() {
  # one python per scan, not one jq per record: a half-written record must not hide the rest
  python3 - "$HOME/.claude/sessions" <<'PY' |
import glob, json, os, sys
def fmt(v):
    if v is None: return ""
    if v is True: return "true"
    if v is False: return "false"
    return str(v)
for f in sorted(glob.glob(os.path.join(sys.argv[1], "*.json"))):
    try:
        with open(f) as fh: j = json.load(fh)
    except (OSError, ValueError):
        continue
    if not isinstance(j, dict): continue
    p = fmt(j.get("pid"))
    if not (p.isascii() and p.isdigit()): continue
    try: n = int(p)
    except ValueError: continue
    if n <= 0 or p != str(n): continue
    s = fmt(j.get("sessionId")).translate(str.maketrans("\t\n\r", "   "))
    st = ("?" if j.get("status") is None else fmt(j.get("status"))).translate(str.maketrans("\t\n\r", "   "))
    print("\t".join((p, s, st)))
PY
    while IFS=$'\t' read -r p s st; do if kill -0 "$p" 2>/dev/null; then printf '%s\t%s\t%s\n' "$p" "$s" "$st"; fi; done
}
# Transcripts no crss session has, newest first: SID STATE AGE-SECONDS PID:STATUS ENTRYPOINT DIR TITLE (tabs).
# live: a running claude has the id, or the last message is under 2 minutes old. ended: the last real
# message is an assistant turn that finished (status_of's rule). cut: anything else (a prompt or a tool
# call left unanswered). Age is the last message's, since the app appends metadata to old transcripts.
others() { # HOURS SHOW-TMP KNOWN-SIDS
  local f s p st t e d age now title='' projroot; declare -A lp=(); now=$(date +%s)
  while IFS=$'\t' read -r p s st; do lp[$s]=$p:$st; done < <(live)
  # depth 2 leaves out SID/subagents/*.jsonl; resolve the projects root once, never follow nested links
  projroot=$(readlink -f "$HOME/.claude/projects" 2>/dev/null || true)
  {
    { { [ -n "$projroot" ] && [ -d "$projroot" ] && find "$projroot" -mindepth 2 -maxdepth 2 -type f -name '*.jsonl' -mmin "-$(($1 * 60))" 2>/dev/null; } || true; } | while IFS= read -r f; do
      s=${f##*/}; s=${s%.jsonl}; [[ $s =~ $UUID && " $3 " != *" $s "* ]] || continue
      printf '\036%s\n' "$f"
      { tail -n 400 "$f" 2>/dev/null; printf '\n'; } | tac
    done
    printf '\036\n'
  } | jq -rRn "$REAL"'
    foreach inputs as $line (
      {f: null, n: 0, row: null, ctitle: null, atitle: null, out: null};
      if ($line | startswith("\u001e")) then
        .out = (if .f != null and .row != null then
          [(.f | gsub("[[:cntrl:]]"; " ")), .row[0], .row[1], .row[2], .row[3], ((.ctitle // .atitle // "") | gsub("[[:cntrl:]]"; " "))] | join("\t")
        else null end)
        | .f = ($line[1:]) | .n = 0 | .row = null | .ctitle = null | .atitle = null
      else
        .out = null | .n += 1
        | if ($line | (startswith("{\"type\":\"custom-title\"") or startswith("{\"type\":\"ai-title\""))) then
            (try ($line | fromjson) catch null) as $o
            | if ($o | type) == "object" then
                (if .ctitle == null and $o.customTitle != null and $o.customTitle != false then .ctitle = ($o.customTitle | tostring) else . end)
                | (if .atitle == null and $o.aiTitle != null and $o.aiTitle != false then .atitle = ($o.aiTitle | tostring) else . end)
              else . end
          else . end
        | if (.row == null and .n <= 200) then
            (try ($line | fromjson) catch null) as $o
            | if ($o | type) == "object" then
                if ($o | real_cond) then
                  .row = [
                    (if $o.type == "assistant" and ($o.message.stop_reason? // null) == "end_turn" then "ended" else "cut" end),
                    (($o.timestamp // "" | tostring | sub("\\.[0-9]+Z$"; "Z") | fromdateiso8601?) // 0),
                    ($o.entrypoint // "" | tostring | if . == "" then "-" else . end | gsub("[[:cntrl:]]"; " ")),
                    ($o.cwd // "" | tostring | if . == "" then "-" else . end | gsub("[[:cntrl:]]"; " "))
                  ]
                else . end
              else . end
          else . end
      end;
      .out // empty
    )' 2>/dev/null | while IFS=$'\t' read -r f st t e d title; do
    s=${f##*/}; s=${s%.jsonl}; [[ $s =~ $UUID ]] || continue
    if [[ $t =~ ^[0-9]{1,15}$ ]] && [ "$((10#$t))" != 0 ]; then :; else
      t=$(date -r "$f" +%s 2>/dev/null || true) # no timestamp on the message: the file's
    fi
    [[ $t =~ ^[0-9]{1,15}$ ]] || continue
    age=$((now - 10#$t)); [ "$age" -le $(($1 * 3600)) ] || continue
    p=${lp[$s]:-}; if [ -n "$p" ] || [ "$age" -lt 120 ]; then st=live; fi
    if [ -z "$2" ]; then # headless runs and temp folders are noise unless asked for
      [ "$e" != sdk-cli ] || continue
      case $d in /tmp | /tmp/* | /var/tmp/* | /private/tmp/* | */scratchpad | */scratchpad/*) continue ;; esac
    fi
    printf '%s\t%s\t%s\t%s\t%s\t%s\t%s\n' "$s" "$st" "$age" "${p:--}" "$e" "$d" "$title"
  done | sort -t$'\t' -k3,3n
}
caller() { # who runs this: a given name, the caller's conversation id, or the systemd unit
  local by=${CRSS_BY:-${CLAUDE_CODE_SESSION_ID:-}}
  [ -n "$by" ] || { by=$(tail -n1 "${CRSS_CGROUP:-/proc/self/cgroup}" 2>/dev/null || true); by=${by##*/}; [[ $by == *.service ]] || by=; }
  printf '%s\n' "${by//[[:space:]]/ }" # printf: echo would eat a value like -n
}

swarm_cli() { local sw=${CRSS_SWARM:-swarm}; command -v "$sw" >/dev/null 2>&1 || return 1; "$sw" "$@"; }
swarm_job() { # NAME: a swarm job when no crss session has that name
  [ -n "$1" ] || return 1
  local o
  o=$(swarm_cli ls --json 2>/dev/null) || return 1
  jq -e --arg n "$1" 'any(.[]; .id? == $n)' >/dev/null 2>&1 <<<"$o"
}
swarm_only() { # NAME...: none is a crss session and the first names a swarm job
  local a; for a; do known "$a" 2>/dev/null && return 1; done; swarm_job "$1"
}

spawn_via_swarm() { # NAME DIR LANE WAIT BRIEF [TASK...]
  local n=$1 dir=$2 lane=${3:-any} wait=$4 brief=$5 body src by
  shift 5
  command -v "${CRSS_SWARM:-swarm}" >/dev/null 2>&1 || die "via-swarm: swarm CLI not found (set CRSS_SWARM)"
  [[ $lane =~ ^[A-Za-z0-9._-]+$ ]] || die "bad lane: '$lane'" # it lands raw in the brief
  if [ -n "$brief" ]; then body=$(<"$brief"); elif [ $# -gt 0 ]; then body="$*"; else die "via-swarm: give --brief FILE or a task after --"; fi
  [ -n "$body" ] || die "via-swarm: empty task"
  by=$(caller)
  if [[ $by =~ $UUID ]]; then # a conversation id does not resolve to a mailbox; its session name does
    src=$(grep -lxF -- "SID=$by" "$CRSS_STATE"/*.env 2>/dev/null | head -n1 || true); src=${src##*/}; by=${src:-$by}; by=${by%.env}
  fi
  src=${by:-claude}; src=${src//[^A-Za-z0-9._-]/-}
  printf 'cwd: %s\nlane: %s\nsource: %s\n\n%s\n' "$dir" "$lane" "$src" "$body" | swarm_cli add /dev/stdin --id "$n" || die "via-swarm: swarm add failed for $n"
  if [ -n "$by" ]; then swarm_cli notify add "$n" --to "$by" >/dev/null || echo "crss: via-swarm: wake not registered for $n" >&2; else swarm_cli notify add "$n" >/dev/null || echo "crss: via-swarm: wake not registered for $n" >&2; fi
  if [ -n "$wait" ]; then swarm_cli wait "$n" --json; fi
}

has_model() { local a; for a; do case $a in --model | --model=*) return 0 ;; esac; done; return 1; }

spawn_pace() { # GAP: wait until GAP seconds after the last local spawn, then record this one
  local gap=$1 stamp="$CRSS_STATE/.spawn-last" last='' now delay tmp
  now=$(date +%s%N)
  [[ $now =~ ^[0-9]{1,19}$ ]] || return 0
  if [ "$gap" -gt 0 ] && [ -f "$stamp" ] && [ ! -L "$stamp" ]; then
    read -r last <"$stamp" || true
    if [[ ${last:-} =~ ^[0-9]{1,19}$ ]]; then
      delay=$((10#$last + gap * 1000000000 - now))
      # a stamp ahead of the clock (or too big a number) says nothing about the last spawn: do not wait on it
      if [ "$delay" -gt 0 ] && [ "$delay" -le $((gap * 1000000000)) ]; then
        sleep "$((delay / 1000000000)).$(printf '%09d' $((delay % 1000000000)))"
      fi
    fi
  fi
  now=$(date +%s%N)
  [[ $now =~ ^[0-9]{1,19}$ ]] || return 0
  tmp=$(mktemp "$CRSS_STATE/.spawn-last.XXXXXX") || die "cannot record spawn time"
  printf '%s\n' "$now" >"$tmp" && mv -fT -- "$tmp" "$stamp" || { rm -f -- "$tmp"; die "cannot record spawn time"; }
}

cmd_spawn() {
  local n=${1:-} dir=${2:-} model='' effort='' title='' wt='' brief='' cm='' via='' vwait='' lane='' extra=() args=() sid gap nm=${CRSS_NAMES:-auto}
  valid_name "$n" || die "bad name: '$n'"
  [ -d "$dir" ] || die "no such dir: $dir"
  shift 2
  while [ $# -gt 0 ]; do
    case $1 in --model | --effort | --title | --brief | --lane) [ $# -ge 2 ] || die "$1 needs a value" ;; esac
    case $1 in --model | --effort | --brief | --lane) [[ $2 != -* ]] || die "$1 needs a value" ;; esac
    case $1 in --model | --effort | --title | --lane) [ -n "$2" ] || die "$1 needs a value" ;; esac
    case $1 in
      --model) model=$2; shift 2 ;;
      --effort) effort=$2; shift 2 ;;
      --title) title=$2; shift 2 ;;
      --worktree) wt=1; shift ;;
      --code-mode) cm=1; shift ;;
      --brief) brief=$2; { [ -r "$brief" ] && [ ! -d "$brief" ] && ! fifo_open "$brief"; } || die "cannot read $brief"; shift 2 ;;
      --via-swarm) via=1; shift ;;
      --wait) vwait=1; shift ;;
      --lane) lane=$2; shift 2 ;;
      --) shift; extra=("$@"); break ;;
      *) die "unknown option: $1" ;;
    esac
  done
  case $nm in auto | plain) ;; *) die "CRSS_NAMES must be auto or plain, not '$nm'" ;; esac
  gap=$(num_env CRSS_SPAWN_GAP "${CRSS_SPAWN_GAP:-2}") || return 2
  [[ $title != -* ]] || die "--title cannot start with '-'" # claude would read it as an option
  if [ -n "$title" ]; then nm=auto; fi
  dir=$(cd -- "$dir" && pwd -P)
  if [ -z "$via" ] && { [ -n "$vwait" ] || [ -n "$lane" ]; }; then die "--lane and --wait need --via-swarm"; fi
  if [ -n "$via" ]; then
    spawn_via_swarm "$n" "$dir" "$lane" "$vwait" "$brief" "${extra[@]}"
    return 0
  fi
  ( umask 077; mkdir -p "$CRSS_STATE" )
  local lockfd
  if command -v flock >/dev/null 2>&1; then
    exec {lockfd}<"$CRSS_STATE" || die "cannot lock $CRSS_STATE"
    flock -x "$lockfd" || die "cannot lock $CRSS_STATE"
    SPAWN_LOCKFD=$lockfd
  fi
  if [ -e "$(envf "$n")" ] || [ -L "$(envf "$n")" ]; then
    { [ -n "$wt" ] && env_ok "$n" && grep -qs '^REAPED=' "$(envf "$n")" &&
      ! tm has-session -t "=ah_$n" 2>/dev/null; } || die "$n already exists"
  elif [[ $'\n'$(tm list-sessions -F '#S' 2>/dev/null || true)$'\n' == *$'\n'"ah_$n"$'\n'* ]]; then
    die "$n already exists (tmux ah_$n with no state file; cmd_up would adopt it and drop the brief)"
  fi
  if [ -n "$wt" ]; then
    local base=HEAD
    git -C "$dir" rev-parse --is-inside-work-tree >/dev/null 2>&1 || die "--worktree needs a git repository: $dir"
    git -C "$dir" rev-parse -q --verify origin/main >/dev/null && base=origin/main
    local wtp=$HOME/.claude/worktrees/$n
    mkdir -p "$HOME/.claude/worktrees"
    git -C "$dir" worktree prune
    if git -C "$dir" rev-parse -q --verify "session/$n" >/dev/null; then
      git -C "$dir" merge-base --is-ancestor "session/$n" "$base" ||
        die "branch session/$n exists (kept by an earlier reap) with unmerged commits; merge it or delete it (git -C $dir branch -D session/$n) before reusing the name"
      if [ -d "$wtp" ]; then
        [ "$(git -C "$wtp" rev-parse --abbrev-ref HEAD 2>/dev/null)" = "session/$n" ] ||
          die "worktree $wtp exists but is not on session/$n; move it aside first"
        [ "$(git -C "$wtp" rev-parse --path-format=absolute --git-common-dir 2>/dev/null)" = "$(git -C "$dir" rev-parse --path-format=absolute --git-common-dir)" ] ||
          die "worktree $wtp belongs to another repository; move it aside first"
      else
        [ ! -e "$wtp" ] || die "worktree $wtp already exists; move it aside first"
        git -C "$dir" worktree add -q "$wtp" "session/$n" ||
          die "cannot check session/$n out at $wtp; free the branch or move it aside first"
      fi
    else
      [ ! -e "$wtp" ] || die "worktree $wtp already exists; move it aside first"
      git -C "$dir" worktree add -q "$wtp" -b "session/$n" "$base"
    fi
    dir=$wtp; wt=$dir
  fi
  read -ra args <<<"${CRSS_DEFAULT_ARGS:-}"
  # one --model at most: after -- beats --model, beats CRSS_DEFAULT_ARGS, beats CRSS_MODEL
  if has_model "${extra[@]}"; then model=extra; elif [ -z "$model" ] && ! has_model "${args[@]}"; then model=${CRSS_MODEL:-}; fi
  if [ -n "$model" ]; then
    local prev=("${args[@]}") i; args=()
    for ((i = 0; i < ${#prev[@]}; i++)); do
      case ${prev[i]} in --model) i=$((i + 1)) ;; --model=*) ;; *) args+=("${prev[i]}") ;; esac
    done
    if ! has_model "${extra[@]}"; then args+=(--model "$model"); fi
  fi
  [ -n "$effort" ] && args+=(--effort "$effort")
  args+=("${extra[@]}")
  spawn_pace "$gap"
  sid=$(python3 -c 'import uuid;print(uuid.uuid4())')
  start_session "$n" "$dir" "$sid" "$nm" args "$wt" "$cm" "$title" "$brief"
}

start_session() {
  local n=$1 dir=$2 sid=$3 nm=$4 wt=${6:-} cm=${7:-} title=${8:-} brief=${9:-} by btmp='' envtmp=''
  local -n argv=$5
  by=$(caller)
  ( umask 077; mkdir -p "$CRSS_STATE" )
  if [ -n "$brief" ]; then
    btmp=$(mktemp "$CRSS_STATE/.$n.brief.XXXXXX")
    ( umask 077; cp -- "$brief" "$btmp" ) || { rm -f -- "$btmp"; die "cannot copy brief: $brief"; }
    chmod 600 -- "$btmp"
    env_locked "$n" mv -fT -- "$btmp" "$CRSS_STATE/$n.brief" || { rm -f -- "$btmp"; die "cannot store brief for $n"; }
    brief=$CRSS_STATE/$n.brief
  fi
  envtmp=$(mktemp "$CRSS_STATE/.$n.env.XXXXXX")
  (
    umask 077
    {
      echo "DIR=$(printf %q "$dir")"
      [ -n "$wt" ] && echo "WT=$(printf %q "$wt")"
      echo "SID=$sid"
      [ -z "$by" ] || echo "BY=$(printf %q "$by")"
      echo "ARGS=($([ ${#argv[@]} -gt 0 ] && printf '%q ' "${argv[@]}"))"
      echo "ENVS=()"
      [ "$nm" = auto ] && echo "NAMES=auto"
      [ -n "$cm" ] && echo "CODE_MODE=1"
      [ -n "$title" ] && echo "TITLE=$(printf %q "$title")"
      [ -n "$brief" ] && echo "BRIEF=$(printf %q "$brief")"
      :
    } >"$envtmp"
  ) || { rm -f -- "$envtmp"; die "cannot write state for $n"; }
  chmod 600 -- "$envtmp"
  env_locked "$n" mv -fT -- "$envtmp" "$(envf "$n")" || { rm -f -- "$envtmp"; die "cannot write state for $n"; }
  if [ -n "${SPAWN_LOCKFD:-}" ]; then exec {SPAWN_LOCKFD}>&-; unset SPAWN_LOCKFD; fi
  cmd_up "$n"
}

# Pre-accept the folder-trust dialog. A worktree's trust is keyed by its main repo root, and running
# claude processes rewrite ~/.claude.json, so write right before each launch and re-read until it holds.
trust() {
  python3 - "$HOME/.claude.json" "$1" <<'P'
import json, os, subprocess, sys, tempfile, time
p, d = sys.argv[1:]
keys = {d}
g = subprocess.run(["git", "-c", "core.fsmonitor=false", "-c", "core.hooksPath=/dev/null",
                    "-c", "log.showSignature=false",
                    "-C", d, "rev-parse", "--path-format=absolute", "--git-common-dir"],
                   capture_output=True, text=True, errors="replace").stdout.strip()
if g.endswith("/.git"):
    keys.add(os.path.dirname(g))
for _ in range(6):
    try:
        with open(p) as fh:
            j = json.load(fh)
        if not isinstance(j, dict):
            raise ValueError
        projs = j.setdefault("projects", {})
        if not isinstance(projs, dict):
            raise ValueError
        todo = []
        for k in keys:
            e = projs.get(k, {})
            if not isinstance(e, dict):
                raise ValueError
            if not e.get("hasTrustDialogAccepted"):
                todo.append(k)
    except (OSError, ValueError):  # missing, or caught mid-write: never overwrite what we can't read
        time.sleep(0.5)
        continue
    if not todo:
        sys.exit(0)
    for k in todo:
        projs.setdefault(k, {})["hasTrustDialogAccepted"] = True
    try:
        mode = os.stat(p).st_mode & 0o777
    except OSError:
        mode = 0o600
    fd, tmp = tempfile.mkstemp(prefix=".claude.json.crss.", dir=os.path.dirname(p) or ".")
    try:
        with os.fdopen(fd, "w") as f:
            json.dump(j, f, indent=2)
        os.chmod(tmp, mode)
        os.replace(tmp, p)
    except BaseException:
        os.unlink(tmp)
        raise
    time.sleep(0.5)
sys.exit(1)
P
}

# pid of a live claude holding session id SID under any tmux server (or none): a second copy on the
# same transcript forks the conversation. Session records name the id; kill -0 drops stale ones.
live_sid() { # SID [WT]: pid of a live claude with this session id, or one working inside WT (the recorded id can be old)
  python3 - "$HOME/.claude/sessions" "$1" "${2:-}" <<'PY'
import glob, json, os, re, sys
wt = os.path.realpath(sys.argv[3]) if sys.argv[3] else ""
def inside(d): return bool(wt) and isinstance(d, str) and (os.path.realpath(d) + "/").startswith(wt + "/")
for f in sorted(glob.glob(os.path.join(sys.argv[1], "*.json"))):
    if not os.path.isfile(f): continue
    try:
        with open(f) as fh: j = json.load(fh)
    except (OSError, ValueError):
        continue
    if not isinstance(j, dict) or not (j.get("sessionId") == sys.argv[2] or inside(j.get("cwd"))): continue
    p = j.get("pid")
    if isinstance(p, bool) or p is None: continue
    p = str(p)
    if not re.fullmatch(r"[0-9]+", p): continue
    try: pid = int(p)
    except ValueError: continue
    if pid <= 0 or p != str(pid): continue
    try:
        os.kill(pid, 0)
    except (OSError, OverflowError):  # OverflowError: a digit-string pid too large for a C long
        continue
    # a record left by an unclean stop may name a pid since reused: when it has procStart, it must match
    ps = j.get("procStart")
    if ps is not None and ps != "":
        try:
            with open(f"/proc/{p}/stat", errors="replace") as fh:
                rest = fh.read().rpartition(")")[2].split()
            st = rest[19] if len(rest) > 19 else ""
        except OSError:
            st = ""
        if st != str(ps): continue
    print(p)
    sys.exit(0)
PY
  return 0
}

# runs inside the pane
cmd_loop() {
  local n=$1 t0 a rc first live v PACE=() LOOP_PID=$$ poll=''
  set -m # claude gets its own foreground process group, so the pane reports "claude", not "bash"
  if command -v nice >/dev/null 2>&1; then PACE+=(nice -n 10); fi
  if command -v ionice >/dev/null 2>&1 && ionice -c3 true 2>/dev/null; then PACE+=(ionice -c3); fi
  for v in OMP_NUM_THREADS OPENBLAS_NUM_THREADS MKL_NUM_THREADS UV_CONCURRENT_BUILDS; do
    [ -n "${!v+x}" ] || export "$v"=2
  done
  while [ -f "$(envf "$n")" ]; do
    load "$n"; t0=$SECONDS
    [ -z "$REAPED" ] || break
    # claude for this id still runs outside this pane (another tmux server): wait, never start a twin
    if [ ${#CMD[@]} -eq 0 ] && live=$(live_sid "$SID") && [ -n "$live" ]; then
      echo "crss: $n: session $SID is live as pid $live outside this pane; not starting a second copy"
      sleep "${CRSS_PAUSE:-5}"; continue
    fi
    # follow an in-TUI /clear, so an exit soon after resumes the new conversation; cd /: reap keeps a folder in use as a cwd
    ( cd / && while sleep "${CRSS_SID_POLL:-60}" && kill -0 "$LOOP_PID" 2>/dev/null; do sync_sid "$n" || true; done ) </dev/null >/dev/null 2>&1 &
    poll=$!
    if [ ${#CMD[@]} -gt 0 ]; then
      rc=0; "${PACE[@]}" "${CMD[@]}" || rc=$?
    else
      trust "$DIR" || echo "crss: could not pre-trust $DIR; answer the trust dialog"
      first=1; if [ -n "$(transcript_of "$SID")" ]; then first=''; fi
      a=("${ARGS[@]}")
      # NAMES=auto: a bare --remote-control lets Claude title the session (-n would stop that). The
      # flag takes an optional value, so --resume or --session-id must follow it directly.
      if [ -n "$CODE_MODE" ]; then # under --remote-control the session starts without Code Mode; -n names it instead
        ENVS+=(CLAUDE_CODE_EXPERIMENTAL_CODE_MODE=1)
        if [ -n "$first" ] && [ -n "$TITLE" ]; then a+=(-n "$TITLE"); elif [ "$NAMES" != auto ]; then a+=(-n "ah-$n"); fi
      elif [ "$NAMES" != auto ]; then
        a+=(--remote-control "ah-$n" -n "ah-$n")
      elif [ -n "$first" ] && [ -n "$TITLE" ]; then
        a+=(--remote-control "$TITLE" -n "$TITLE")
      else
        a+=(--remote-control)
      fi
      # resume once the conversation has a transcript; until then start it under SID, with the brief
      if [ -z "$first" ]; then
        a+=(--resume "$SID")
        if [ -n "$BRIEF" ]; then sed_env "$n" '/^BRIEF=/d' || echo "crss: $n: could not clear BRIEF" >&2; rm -f -- "$BRIEF"; fi # brief is sent once
      else
        a+=(--session-id "$SID")
        if [ -n "$BRIEF" ]; then a+=(-- "$(cat -- "$BRIEF")"); fi
      fi
      # CRSS_CLAUDE may carry words
      rc=0
      # shellcheck disable=SC2086
      "${PACE[@]}" env "${ENVS[@]}" $CRSS_CLAUDE "${a[@]}" || rc=$?
    fi
    kill "$poll" 2>/dev/null || true
    wait "$poll" 2>/dev/null || true
    # back off only on a failing start (crash loop); /exit and restart come back in seconds
    if [ "$rc" -ne 0 ] && [ $((SECONDS - t0)) -lt 30 ]; then sleep "${CRSS_BACKOFF:-300}"; else sleep "${CRSS_PAUSE:-5}"; fi
  done
}

# resuming a huge transcript costs a large slice of the weekly quota: say so once, then carry on
big_transcript_note() { # SID
  local f bytes mb
  f=$(transcript_of "$1")
  [ -n "$f" ] || return 0
  bytes=$(wc -c <"$f")
  [ "$bytes" -gt $((50 * 1024 * 1024)) ] || return 0
  mb=$(((bytes + 524288) / 1048576))
  echo "transcript $mb MB: a HANDOFF + fresh session is cheaper"
}

cmd_up() {
  local n ns cmd scope=() p rc=0
  load_ptree
  # own scope: stopping a unit must not kill the shared tmux server
  if [ -z "${CRSS_NO_SYSTEMD:-}" ] && command -v systemd-run >/dev/null && [ -S "/run/user/$(id -u)/bus" ]; then
    scope=(systemd-run --user --scope --quiet --collect --)
  fi
  if [ $# -gt 0 ]; then local a; for a; do need "$a"; done; fi
  ns=$(names "$@") || return 1
  for n in $ns; do
    ( load "$n" ) || { echo "$n: bad env file, skipped" >&2; continue; }
    load "$n"
    if [ -n "$REAPED" ]; then # reaped, worktree kept: only an explicit up NAME brings it back
      [ $# -gt 0 ] || continue
      sed_env "$n" '/^REAPED=/d' || die "cannot unmark $n"
    fi
    if tm has-session -t "=ah_$n" 2>/dev/null; then sync_sid "$n"; continue; fi
    p=''
    if [ ${#CMD[@]} -eq 0 ]; then p=$(live_sid "$SID"); fi
    if [ -n "$p" ]; then
      echo "$n: not started, claude $p already runs session $SID outside tmux ah_$n" >&2; continue
    fi
    big_transcript_note "$SID"
    cmd="env CRSS_STATE=$(printf %q "$CRSS_STATE") ${CRSS_CONFIG:+CRSS_CONFIG=$(printf %q "$CRSS_CONFIG")} $(printf %q "$SELF") _loop $n"
    # shellcheck disable=SC2086
    # CRSS_TMUX may carry words (default: env -u TMUX tmux)
    if ! "${scope[@]}" $CRSS_TMUX new-session -d -s "ah_$n" -x 220 -y 50 -c "$DIR" "$cmd"; then
      tm has-session -t "=ah_$n" 2>/dev/null || { echo "$n: not started" >&2; rc=1; } # else another starter won
      continue
    fi
    echo "$n: started"
  done
  [ $# -gt 0 ] || cmd_compact_idle || true # the timer path: compact big sessions about to lose their cache
  return "$rc"
}

# A transcript no crss session has becomes one: an env file with its id, and cmd_loop resumes it.
cmd_adopt() { # SID NAME [DIR]
  local s=${1:-} n=${2:-} dir=${3:-} fs=() x args=()
  [ $# -le 3 ] || die "adopt: usage: crss adopt SID NAME [DIR]"
  [[ $s =~ ^[0-9a-f-]{8,36}$ ]] || die "adopt: SID is a session id or its first 8 or more characters"
  valid_name "$n" || die "bad name: '$n'"
  if [ -e "$(envf "$n")" ] || [ -L "$(envf "$n")" ] || tm has-session -t "=ah_$n" 2>/dev/null; then die "$n already exists"; fi
  mapfile -t fs < <(compgen -G "$HOME/.claude/projects/*/$s*.jsonl" || true)
  [ ${#fs[@]} -eq 1 ] || die "adopt: ${#fs[@]} transcripts match $s"
  s=$(basename "${fs[0]}" .jsonl)
  [[ $s =~ $UUID ]] || die "adopt: not a session id: '$s'" # it goes into an env file that is sourced
  x=$(grep -lxF "SID=$s" "$CRSS_STATE"/*.env 2>/dev/null | head -1 || true)
  [ -z "$x" ] || die "adopt: $s is already crss session $(basename "$x" .env)"
  x=$(live | awk -F'\t' -v s="$s" '$2 == s { printf "pid %s (%s) ", $1, $3 }')
  [ -z "$x" ] || die "adopt: $s is live in ${x% }; a second claude on one transcript would garble it. Stop that one first"
  # no session record yet (a headless run starting up) still shows as a file being written
  [ $(($(date +%s) - $(date -r "${fs[0]}" +%s))) -ge 120 ] || die "adopt: $s was written to under 2 minutes ago; something may still be running it"
  [ -n "$dir" ] || dir=$(tail -n 400 "${fs[0]}" | jq -rRn '[inputs | fromjson? | .cwd? // empty] | last // empty' 2>/dev/null || true)
  [ -d "$dir" ] || die "adopt: no such dir: '$dir' (give DIR)"
  dir=$(cd -- "$dir" && pwd -P)
  read -ra args <<<"${CRSS_DEFAULT_ARGS:-}"
  start_session "$n" "$dir" "$s" "${CRSS_NAMES:-auto}" args
  echo "$n: adopted $s in $dir (tmux ah_$n, resumed by session id); crss send $n TEXT reaches it"
}

cmd_ls() {
  local n r st v x json='' filt=() rows='' rc=0 a b c d e f g all='' hrs=30 tmp='' orows='' orig=("$@")
  local -a rn=() rst=() rv=() rsid=() rpath=() rdir=() rby=() rfall=() rmark=() rloose=() rrec=() qsids=()
  local i sid byraw fall mark rdirv
  while [ $# -gt 0 ]; do
    case $1 in
      --json) json=1 ;; --all) all=1 ;; --tmp) all=1 tmp=1 ;;
      --hours) all=1 hrs=${2:-}; [[ $hrs =~ ^[0-9]{1,9}$ ]] || die "ls: --hours needs a number"; hrs=$((10#$hrs)); shift ;;
      -*) die "ls: unknown option: $1" ;;
      *) filt+=("$1") ;;
    esac
    shift
  done
  [ -z "$all" ] || [ ${#filt[@]} -eq 0 ] || die "ls: --all takes no NAME"
  if [ ${#filt[@]} -gt 0 ] && swarm_only "${filt[@]}"; then swarm_cli ls "${orig[@]}"; return; fi
  want() { [ ${#filt[@]} -eq 0 ] || [[ " ${filt[*]} " == *" $1 "* ]]; }
  load_ptree # one ps for all rows' cpid lookups
  _load_tmsnap # one list-sessions + one list-panes for all rows
  for n in $(names); do
    want "$n" || continue
    ( load "$n" ) || { echo "$n: bad env file, skipped" >&2; continue; }
    load "$n"
    r=''
    if [ -n "${_TMSESS[ah_$n]:-}" ] || tm has-session -t "=ah_$n" 2>/dev/null; then
      r=$(rec "$n")
      st='' v='' x=''
      [ -z "$r" ] || IFS=$'\x1f' read -r st v x < <(jq -r '[((.status // "")|tostring), ((.version // "")|tostring), ((.sessionId // "")|tostring)] | map(gsub("[[:cntrl:]]"; " ")) | join("\u001f")' <<<"$r" 2>/dev/null || true)
      if [[ $x =~ $UUID ]] && [ "$x" != "$SID" ]; then sync_sid "$n" "$x"; SID=$x; fi
    else st=down v='' x=''; fi
    rn+=("$n"); rst+=("$st"); rv+=("$v"); rsid+=("$SID"); rpath+=("$SID"); rdir+=("$DIR"); rby+=("$BY"); rfall+=("$TITLE"); rmark+=("${CODE_MODE:+ [code-mode]}"); rloose+=(''); rrec+=("$r")
    [ -z "$SID" ] || qsids+=("$SID")
    [ -z "$BY" ] || qsids+=("$BY")
    [ -z "$x" ] || qsids+=("$x")
  done
  for s in "${_TMLIST[@]}"; do # no env file: send reaches it, restart and reap don't
    case $s in ah_*) n=${s#ah_} ;; *) continue ;; esac
    valid_name "$n" || continue
    [ -e "$(envf "$n")" ] && continue
    want "$n" || continue
    r=$(rec "$n")
    st='' v='' x=''
    [ -z "$r" ] || IFS=$'\x1f' read -r st v x < <(jq -r '[((.status // "")|tostring), ((.version // "")|tostring), ((.sessionId // "")|tostring)] | map(gsub("[[:cntrl:]]"; " ")) | join("\u001f")' <<<"$r" 2>/dev/null || true)
    rn+=("$n"); rst+=("$st"); rv+=("$v"); rsid+=("${x:--}"); rpath+=("$x"); rdir+=("${_TMPATH[ah_$n]:-$(tm display-message -p -t "=ah_$n:" '#{pane_current_path}')}"); rby+=(''); rfall+=(''); rmark+=(''); rloose+=('1'); rrec+=("$r")
    [ -z "$x" ] || qsids+=("$x")
  done
  index_paths ${qsids[@]+"${qsids[@]}"}
  for i in "${!rn[@]}"; do
    n=${rn[$i]} st=${rst[$i]} v=${rv[$i]} sid=${rsid[$i]} rdirv=${rdir[$i]} byraw=${rby[$i]} fall=${rfall[$i]} mark=${rmark[$i]}
    if [ "$st" = shell ]; then st=$(status_of "$n" "${rrec[$i]}" "$st" "${rpath[$i]}"); fi
    if [ -n "${rloose[$i]}" ]; then
      rows+="$n	$(flat "${st:-?}")	$(flat "${v:--}")	$(flat "$sid")	$(flat "$rdirv")	@	$(flat "$(title_for_sid "${rpath[$i]}" "")")"$'\n'
    else
      rows+="$n	$(flat "${st:-?}")	$(flat "${v:--}")	$(flat "$sid")	$(flat "$rdirv")	@$(flat "$(by_of "$byraw")")	$(flat "$(title_for_sid "$sid" "$fall")")	${mark}"$'\n'
    fi
  done
  [ -z "$all" ] || orows=$(others "$hrs" "$tmp" "$(cut -f4 <<<"$rows" | tr '\n' ' ')")
  if [ -n "$json" ]; then
    printf '%s' "$rows" | jq -R -s --rawfile o <(printf '%s' "$orows") '(split("\n")[:-1] | map(split("\t") | {name:.[0], status:.[1], version:.[2], sid:.[3], dir:.[4], by:.[5][1:], title:(.[6] // "")}))
      + ($o | split("\n") | map(select(. != "") | split("\t") | {name:"-", status:.[1], version:"-", sid:.[0], dir:.[5], by:"", title:(.[6] // ""), age:(.[2] | tonumber), entry:.[4], pid:(.[3] | split(":")[0] | tonumber? // null), proc:(.[3] | split(":")[1])}))'
  else
    printf '%s' "$rows" | while IFS=$'\t' read -r a b c d e _ f g; do [ "$f" != ' [code-mode]' ] || { g=$f; f=; }; printf '%-16s %-5s %-10s %.8s %s %s%s\n' "$a" "$b" "$c" "$d" "$e" "${f:--}" "$g"; done
    [ -z "$orows" ] || while IFS=$'\t' read -r a b c d e f g; do # version column holds the age; NAME - marks a row adopt can take
      if [ "$c" -lt 3600 ]; then c=$((c / 60))m; else c=$((c / 3600))h; fi
      [ "$d" = - ] || e+=", pid ${d/:/ }"; printf '%-16s %-5s %-10s %.8s %s %s [%s]\n' - "$b" "$c" "$a" "$f" "${g:--}" "$e"
    done <<<"$orows"
  fi
  for a in "${filt[@]}"; do { valid_name "$a" && env_ok "$a"; } || [[ $'\n'$rows == *$'\n'"$a"$'\t'* ]] || { echo "crss: no such session: $a$(nosess_hint "$a")" >&2; rc=2; }; done # a typo is not an empty fleet
  return "$rc"
}
cmd_peek() { # exit 2 when there is no such session
  local n=${1:-} k=${2:-30} st=down t
  [ $# -le 2 ] || { echo "crss: usage: crss peek NAME [LINES]" >&2; return 2; }
  [[ $k =~ ^[0-9]{1,7}$ ]] || { echo "crss: peek: LINES must be a non-negative number" >&2; return 2; }
  if swarm_only "$n"; then swarm_cli peek "$@"; return; fi
  known "$n" || return 2
  if tm has-session -t "=ah_$n" 2>/dev/null; then st=$(status_of "$n"); st=${st:-?}; fi
  t=$(title_of "$n"); echo "$n $(flat "$st") $(flat "${t:--}")"
  if [ "$st" != down ]; then tm capture-pane -p -S - -t "=ah_$n:" | { grep -v '^[[:space:]]*$' || true; } | tail -n "$k"; fi
}
# settled: tmux gone, a dialog open, or idle (or parked) on two polls in a row with the brief sent (its transcript exists)
cmd_wait() {
  local ns=() to=1800 t0=$SECONDS n st rc=0 left poll=${CRSS_POLL:-2} notify=''
  local -a sw=()
  declare -A idl=() last=() post=()
  while [ $# -gt 0 ]; do case $1 in
    --timeout) [ $# -ge 2 ] || { echo "crss: usage: crss wait NAME... [--timeout SECONDS] [--notify MAILBOX]" >&2; return 2; }; to=$2; sw+=(--timeout "$2"); shift 2 ;;
    --notify) { [ $# -ge 2 ] && [ -n "$2" ] && [[ $2 != -* ]]; } || { echo "crss: usage: crss wait NAME... [--timeout SECONDS] [--notify MAILBOX]" >&2; return 2; }; notify=$2; shift 2 ;;
    *) ns+=("$1"); sw+=("$1"); shift ;;
  esac; done
  if [ ${#ns[@]} -eq 0 ] || ! [[ $to =~ ^[0-9]{1,9}$ ]]; then echo "crss: usage: crss wait NAME... [--timeout SECONDS] [--notify MAILBOX]" >&2; return 2; fi
  to=$((10#$to))
  [[ $poll =~ ^[0-9]{1,6}(\.[0-9]{1,6})?$ ]] || { echo "crss: bad CRSS_POLL: $poll" >&2; return 2; }
  if swarm_only "${ns[@]}"; then
    swarm_cli wait "${sw[@]}" || rc=$?
    if [ -n "$notify" ] && [ "$rc" != 2 ]; then # 2 is swarm's timeout
      bus post "$notify" "${ns[*]} swarm wait rc=$rc" >/dev/null || echo "crss: wait: bus post failed for ${ns[*]}" >&2
    fi
    return $rc
  fi
  for n in "${ns[@]}"; do known "$n" || return 2; done # a misspelled name is not a session that went down
  sent() { ! grep -qs '^BRIEF=' "$(envf "$1")" || [ -n "$(transcript_of "$(field "$1" sessionId)")" ]; }
  while :; do
    left=0
    for n in "${ns[@]}"; do
      if ! tm has-session -t "=ah_$n" 2>/dev/null; then last[$n]=down; continue; fi
      st=$(status_of "$n"); last[$n]=${st:-?}
      if { [ "$st" = idle ] || [ "$st" = parked ]; } && sent "$n"; then
        idl[$n]=$((${idl[$n]:-0} + 1))
        if [ "${idl[$n]}" -ge 2 ] && [ -n "$notify" ] && [ -z "${post[$n]:-}" ]; then
          post[$n]=1
          if command -v bus >/dev/null 2>&1; then
            bus post "$notify" "$n $st" >/dev/null || echo "crss: wait: bus post failed for $n" >&2
          else
            echo "crss: wait: bus not found; cannot post $n $st to $notify" >&2
          fi
        fi
      else idl[$n]=0; fi
      if [ "$st" != waiting ] && [ "${idl[$n]}" -lt 2 ]; then left=1; fi
    done
    [ "$left" = 1 ] || break
    if [ $((SECONDS - t0)) -ge "$to" ]; then rc=1; break; fi
    sleep "$poll"
  done
  for n in "${ns[@]}"; do echo "$n $(flat "${last[$n]}")"; [[ ${last[$n]} == @(idle|parked) ]] || [ "$rc" = 1 ] || rc=2; done
  return $rc
}

# For a session id: "t<TAB>tok<TAB>ttl": last real message time (the app appends metadata to
# old transcripts; file mtime if none), the context its last answer used after the last compact, and that
# answer's cache TTL (5m when it only wrote 5-minute cache entries, else 1h).
idle_ctx() { # SESSION-ID
  local f t tok ttl
  f=$(transcript_of "$1"); [ -n "$f" ] || return 1
  IFS=$'\t' read -r t tok ttl < <(tail -n 400 "$f" | jq -rRn "$REAL"'[inputs | fromjson? | objects] as $l
    | ($l | (map(.subtype? == "compact_boundary") | rindex(true) // -1) as $b | .[$b + 1:] | map(select(.type == "assistant" and .isSidechain != true and (.message | objects | .usage | objects)) | .message.usage) | last // {}) as $u
    | [($l | map(real) | map((.timestamp // "") | tostring | sub("\\.[0-9]+Z$"; "Z") | fromdateiso8601? // empty) | last // 0),
       ((($u.input_tokens | numbers) // 0) + (($u.cache_read_input_tokens | numbers) // 0) + (($u.cache_creation_input_tokens | numbers) // 0)),
       (if (($u.cache_creation | objects | .ephemeral_5m_input_tokens | numbers) // 0) > 0 and (($u.cache_creation | objects | .ephemeral_1h_input_tokens | numbers) // 0) == 0 then "5m" else "1h" end)] | @tsv' 2>/dev/null) || return 1
  [ "${t:-0}" != 0 ] || t=$(date -r "$f" +%s)
  printf '%s\t%s\t%s\n' "$t" "${tok:-0}" "${ttl:-1h}"
}

# Once, shortly before the 1h cache expires, a big idle session is compacted while its cache is warm (reads
# cached, not full price). Run by cmd_up with no names. Knobs CRSS_PRECOMPACT_SWEEP_FROM (3000 s), _TO (3420),
# CRSS_PRECOMPACT_TOKENS; skips a pane whose input box is not empty (a draft would be sent with it); off with
# CRSS_NO_PRECOMPACT, CRSS_NO_PRECOMPACT_SWEEP or NAME in CRSS_PRECOMPACT_SKIP. Never waits.
box_is() { # NAME TEXT: the input box (from the last line starting with ❯ down to its closing ─ rule) holds exactly TEXT,
  # ignoring whitespace, NBSP and dim ESC[2m suggestion text; fails closed (no box, no rule, anything else)
  tm capture-pane -p -e -t "=ah_$1:" 2>/dev/null | sed -E $'s/\x1b\\[2m[^\x1b]*//g; s/\x1b\\[[0-9;]*m//g; s/\xc2\xa0/ /g' |
    want=$2 awk '/^❯/ { b = substr($0, length("❯") + 1); on = 1; ok = 0; next } on && /^─/ { on = 0; ok = 1 } on { b = b $0 }
      END { gsub(/[[:space:]]/, "", b); w = ENVIRON["want"]; gsub(/[[:space:]]/, "", w); exit !(ok && b == w) }'
}
cmd_compact_idle() { # [NAME...]
  local n ns f t tok ttl age from to min
  [ -z "${CRSS_NO_PRECOMPACT:-}${CRSS_NO_PRECOMPACT_SWEEP:-}" ] || return 0
  load_ptree
  from=$(num_env CRSS_PRECOMPACT_SWEEP_FROM "${CRSS_PRECOMPACT_SWEEP_FROM:-3000}") || return 2
  to=$(num_env CRSS_PRECOMPACT_SWEEP_TO "${CRSS_PRECOMPACT_SWEEP_TO:-3420}") || return 2
  min=$(num_env CRSS_PRECOMPACT_TOKENS "${CRSS_PRECOMPACT_TOKENS:-120000}") || return 2
  if [ $# -gt 0 ]; then local a; for a; do need "$a"; done; fi
  ns=$(names "$@") || return 1
  for n in $ns; do
    [[ " ${CRSS_PRECOMPACT_SKIP:-} " != *" $n "* ]] || continue
    if ! tm has-session -t "=ah_$n" 2>/dev/null || [ "$(status_of "$n")" != idle ]; then continue; fi
    IFS=$'\t' read -r t tok ttl < <(idle_ctx "$(jf "$(rec "$n")" sessionId)") || continue
    [[ $t =~ ^[0-9]{1,15}$ ]] || continue
    age=$(($(date +%s) - 10#$t))
    if [ "$age" -lt "$from" ] || [ "$age" -ge "$to" ]; then continue; fi
    if [ "$tok" -lt "$min" ] || [ "$ttl" = 5m ]; then continue; fi
    box_is "$n" "" || { echo "$n: not compacting: its input box is not empty"; continue; }
    echo "$n: idle $((age / 60))m with a ${tok}-token context: compacting before the cache expires"
    # Enter only if the box then holds just /compact: text typed (or sent) meanwhile must not be submitted with it
    f=$(mktemp) && printf /compact >"$f" &&
      { paste_to "$n" "$f" box_is /compact || echo "$n: /compact not sent (paste failed or the box held more; left as it is)"; }
    rm -f "$f"
  done
  return 0
}

# A session idle past the 1h cache TTL pays full price to rebuild its context on the next message, so a big
# one is compacted before the message goes in (references/troubleshooting.md#compact-or-recycle).
# Off with CRSS_NO_PRECOMPACT=1 or NAME in CRSS_PRECOMPACT_SKIP; CRSS_PRECOMPACT_IDLE (3600 s), _TOKENS (120000), _WAIT (900 s).
# Fail closed: a compact that does not finish refuses the send (exit 2).
precompact() { # NAME FILE-TO-SEND SESSION-ID
  local n=$1 f t tok sz=0 c idle=3600 min=120000 wait=900
  [ -z "${CRSS_NO_PRECOMPACT:-}" ] || return 0
  [[ " ${CRSS_PRECOMPACT_SKIP:-} " != *" $n "* ]] || return 0
  idle=$(num_env CRSS_PRECOMPACT_IDLE "${CRSS_PRECOMPACT_IDLE:-3600}") || return 2
  min=$(num_env CRSS_PRECOMPACT_TOKENS "${CRSS_PRECOMPACT_TOKENS:-120000}") || return 2
  wait=$(num_env CRSS_PRECOMPACT_WAIT "${CRSS_PRECOMPACT_WAIT:-900}") || return 2
  [[ $(<"$2") != /* ]] || return 0 # a slash command is not a task: /compact, /clear, /rename run as they are
  f=$(transcript_of "$3"); [ -n "$f" ] || return 0
  IFS=$'\t' read -r t tok _ < <(idle_ctx "$3") || return 0
  [[ $t =~ ^[0-9]{1,15}$ ]] || return 0
  [ $(($(date +%s) - 10#$t)) -ge "$idle" ] && [ "${tok:-0}" -ge "$min" ] || return 0
  echo "crss: $n idle $((($(date +%s) - 10#$t) / 60))m with a ${tok}-token context: compacting first" >&2
  sz=$(wc -c <"$f"); c=$(mktemp) || return 2; printf /compact >"$c"
  box_is "$n" "" || { rm -f -- "$c"; echo "crss: $n: input box is not empty; could not paste /compact; message not sent" >&2; return 2; }
  paste_to "$n" "$c" box_is /compact || { rm -f -- "$c"; echo "crss: $n: could not paste /compact; message not sent" >&2; return 2; }
  rm -f -- "$c"
  for _ in $(seq "$wait"); do
    t=$(tail -c +$((sz + 1)) "$f" | grep -c '"subtype":"compact_boundary"' || true)
    if [ "${t:-0}" -gt 0 ] && [ "$(status_of "$n")" = idle ]; then return 0; fi
    sleep 1
  done
  echo "crss: $n compact did not finish; message not sent (CRSS_NO_PRECOMPACT=1 skips it)" >&2; return 2
}

watcher_send() { # true when an ancestor is mailbox-watch: its wake must not become a new row for the mailbox it wakes
  local p=${PPID:-} a x
  for _ in 1 2 3 4; do
    [ -n "$p" ] && [ -r "/proc/$p/cmdline" ] || return 1
    mapfile -t -d '' a <"/proc/$p/cmdline" 2>/dev/null || return 1
    for x in "${a[@]:0:4}"; do # the program or module itself: a claude's brief may only mention the watcher
      case ${x##*/} in mailbox_watch | mailbox-watch | *.mailbox_watch | mailbox_watch.py | mailbox-watch.py) return 0 ;; esac
    done
    p=$(sed -n 's/^PPid:[[:space:]]*//p' "/proc/$p/status" 2>/dev/null || true)
  done
  return 1
}

mailbox_registered() { # NAME: a mailbox of this name is in the mailbox watcher's registry
  local f=${CRSS_MAILBOX_OWNERS:-$HOME/.config/agent-host/mailbox-owners.json}
  [ -r "$f" ] || return 1
  jq -e --arg n "$1" 'any(.mailboxes[]?; type == "object" and .mailbox == $n)' "$f" >/dev/null 2>&1
}

mailbox_successor() { # NAME: the successor named by the registry, if any (one entry, no chain)
  local f=${CRSS_MAILBOX_OWNERS:-$HOME/.config/agent-host/mailbox-owners.json}
  [ -r "$f" ] || return 1
  jq -er --arg n "$1" '
    (first(.mailboxes[]? | select(type == "object" and .mailbox? == $n) | (.successor? // .retired_to? // .replacement?) | select(type == "string" and length > 0))
     // (.aliases[$n]? | select(type == "string" and length > 0)))' "$f" 2>/dev/null
}

# Only registered mailboxes can receive an open row for later delivery.
bus_mirror() { # NAME MESSAGE-FILE [--file PATH] [OUTCOME]
  local s out route=audit helper=${SELF%/*}/bus-audit
  [ -z "${CRSS_NO_BUS_MIRROR:-}" ] && [[ ${3##*/} != mailbox-watch-* ]] && command -v bus >/dev/null 2>&1 || return 0
  [[ ! $(<"$2") =~ ^/[A-Za-z0-9:_-]+([[:space:]]|$) ]] && ! watcher_send || return 0
  mailbox_registered "$1" && route=registered
  s=${BUS_SENDER:-${CRSS_NAME:-$(caller)}}
  if [[ $s =~ $UUID ]]; then # a conversation id: the recipient replies to a session name
    out=$(grep -lxF -- "SID=$s" "$CRSS_STATE"/*.env 2>/dev/null | head -n1 || true); out=${out##*/}; s=${out:-$s}; s=${s%.env}
  fi
  [ -x "$helper" ] || helper=$helper.py
  BUS_SENDER=${s:-crss} python3 "$helper" "$route" "$1" "${4:-refused}" "$3" <"$2" >/dev/null || return 0
}

cmd_send() { # exit 0 delivered or queued, 1 UNVERIFIED, 2 refused
  local n=${1:-} argc=$# f='' before tmp want='' title0='' r s sid0 tf='' sz=0 cw='' rc=0 deadline orig=("$@")
  if swarm_only "$n"; then swarm_cli send "${orig[@]}"; return; fi
  [ $# -gt 0 ] || { known "$n"; return 2; }
  shift
  while [ $# -gt 0 ]; do
    case $1 in
      --file)
        [ $# -ge 2 ] || { echo "crss: send: --file needs a value" >&2; return 2; }
        f=$2; shift 2 ;;
      --expect-identity)
        [ $# -ge 2 ] || { echo "crss: send: --expect-identity needs a value" >&2; return 2; }
        shift 2 ;; # legacy callers
      *) break ;;
    esac
  done
  [ -n "$f" ] || [ $# -gt 0 ] || { echo "crss: usage: crss send NAME (TEXT... | --file F)" >&2; return 2; }
  [ -z "$f" ] || [ $# -eq 0 ] || { echo "crss: send: --file takes no TEXT" >&2; return 2; }
  # `send NAME --help` is a caller looking for usage, not a message: typing it would wake the session for nothing
  case "$argc:$*" in 2:--help | 2:-h) echo "crss: usage: crss send NAME (TEXT... | --file F); nothing sent" >&2; return 2 ;; esac
  [ -z "$f" ] || { [ -r "$f" ] && [ ! -d "$f" ] && ! fifo_open "$f"; } || { echo "crss: cannot read $f" >&2; return 2; }
  tmp=$(mktemp); trap 'rm -f "$tmp"' RETURN
  if [ -n "$f" ]; then cat -- "$f" >"$tmp" || { echo "crss: cannot read $f" >&2; return 2; }; else printf '%s' "$*" >"$tmp"; fi
  [ -s "$tmp" ] || { echo "crss: empty message; nothing sent" >&2; return 2; }
  if valid_name "$n" && { ! known "$n" 2>/dev/null || ! tm has-session -t "=ah_$n" 2>/dev/null; }; then
    s=$(mailbox_successor "$n" || true)
    if [ -n "$s" ] && known "$s" 2>/dev/null && tm has-session -t "=ah_$s" 2>/dev/null; then
      echo "crss: $n is retired, sent to $s" >&2
      n=$s
    fi
  fi
  known "$n" || { bus_mirror "$n" "$tmp" "$f"; return 2; }
  tm has-session -t "=ah_$n" 2>/dev/null || { bus_mirror "$n" "$tmp" "$f"; echo "crss: $n is down (crss up $n)" >&2; return 2; }
  r=$(rec "$n"); before=$(status_of "$n" "$r"); sid0=$(jf "$r" sessionId)
  # no record means claude is starting or backing off: the text would sit in the terminal for the next launch
  [ -n "$before" ] || { bus_mirror "$n" "$tmp" "$f"; echo "crss: $n has no live claude yet; retry shortly" >&2; return 2; }
  # a dialog is open: pasted text and Enter would answer it
  [ "$before" = waiting ] && { bus_mirror "$n" "$tmp" "$f"; echo "crss: $n is waiting on a dialog; look at the pane" >&2; return 2; }
  [ "$before" != idle ] || precompact "$n" "$tmp" "$sid0" || { bus_mirror "$n" "$tmp" "$f"; return 2; }
  tf=$(transcript_of "$sid0"); [ -z "$tf" ] || sz=$(wc -c <"$tf") # transcript size before the paste
  if [[ $(<"$tmp") =~ ^(/[A-Za-z0-9:_-]+)([[:space:]]|$) ]]; then cw=${BASH_REMATCH[1]}; fi
  # /rename T and /clear run inside the TUI and never make the session busy: confirm them by the
  # title (trimmed, as Claude stores it) or by the new session id
  if [[ $(<"$tmp") == '/rename '?* ]]; then
    want=$(<"$tmp"); want=${want#/rename }; want=${want#"${want%%[![:space:]]*}"}; want=${want%"${want##*[![:space:]]}"}
    title0=$(title_of "$n" "$sid0" 2>/dev/null || true)
  fi
  if paste_lock "$n" submit_text "$n" "$tmp"; then :; else
    rc=$?; bus_mirror "$n" "$tmp" "$f"
    if [ "$rc" -eq 1 ]; then echo "crss: $n: could not paste the message; nothing sent" >&2
    elif [ "$rc" -eq 4 ]; then echo "crss: $n: could not press Enter; message is in the input box, not sent" >&2
    else echo "crss: $n: pasted the message but could not press Enter; it is in the input box, not sent" >&2
    fi
    return 2
  fi
  acked() { bus_mirror "$n" "$tmp" "$f" "${1:-delivered}"; } # only once delivery is seen: an acked row is never re-delivered
  case $before in busy | shell) acked queued; echo "queued (session $before)"; return 0 ;; esac
  # title_of reads the env file's id, stale after an in-TUI /clear; a broken env file must not fail a send that already pasted
  follow() { [ ! -f "$(envf "$n")" ] || ! ( load "$n" ) 2>/dev/null || sync_sid "$n" "$1"; }
  follow "$sid0"
  deadline=$((SECONDS + 10)) # a fixed give-up time: 40 polls also cost the work each one does, which a loaded host doubles
  while [ "$SECONDS" -lt "$deadline" ]; do
    r=$(rec "$n"); s=$(jf "$r" sessionId)
    # a parked session already reads shell: it took the message once it stops being parked
    case $(if [ "$before" = parked ]; then status_of "$n" "$r"; else jf "$r" status; fi) in busy | shell) acked; echo delivered; return 0 ;; esac
    if [ -n "$s" ] && [ "$s" != "$sid0" ]; then follow "$s"; acked; echo delivered; return 0; fi
    if [ -n "$want" ] && [ "$(title_of "$n" "$s" 2>/dev/null || true)" = "$want" ] &&
      { [ "$title0" != "$want" ] || { [ -n "$tf" ] && new_title "$tf" "$sz" "$want"; }; }; then acked; echo delivered; return 0; fi
    [ -z "$cw" ] || [ -n "$tf" ] || tf=$(transcript_of "$s") # no transcript before the paste: a file found now is all new
    if [ -n "$tf" ]; then
      if [ -n "$cw" ] && local_cmd "$tf" "$sz" "$cw"; then acked; return 0; fi
      if new_msg "$tf" "$sz" "$tmp"; then acked; echo delivered; return 0; fi
    fi
    sleep 0.25
  done
  bus_mirror "$n" "$tmp" "$f" unverified
  echo "UNVERIFIED: status stayed $(flat "$before")"; return 1
}

restart1() { # NAME WAIT
  local n=$1 old p f k=0
  tm has-session -t "=ah_$n" 2>/dev/null || { ( cmd_up "$n" ); return; } # subshell: cmd_up's process snapshot would go stale here
  sync_sid "$n"
  [ -n "$(field "$n" status)" ] || { echo "$n: skipped, no live claude"; return 0; }
  [ "$(field "$n" status)" = waiting ] && { echo "$n: skipped, waiting on a dialog"; return 0; }
  if working "$n"; then
    [ -z "$2" ] && { p=$(flat "$(status_of "$n")"); echo "$n: skipped, ${p/shell/busy}"; return 0; }
    local bp=${CRSS_BUSY_POLL:-15}
    [[ $bp =~ ^[0-9]{1,6}(\.[0-9]{1,6})?$ ]] || { echo "crss: bad CRSS_BUSY_POLL: $bp" >&2; return 2; }
    for _ in $(seq 240); do working "$n" || break; if [ "$(status_of "$n")" = parked ]; then k=$((k + 1)); [ "$k" -lt 4 ] || break; else k=0; fi; sleep "$bp"; done
    [ "$(status_of "$n")" != parked ] || { echo "$n: skipped, parked: /exit would stop the background command it left running"; return 0; }
    working "$n" && { echo "$n: skipped, still busy after 1h"; return 0; }
  fi
  old=$(cpid "$n"); f=$(mktemp); printf /exit >"$f"
  box_is "$n" "" || { rm -f -- "$f"; echo "$n: skipped, input box is not empty"; return 0; }
  if paste_to "$n" "$f" box_is /exit; then :; else rm -f -- "$f"; echo "$n: could not send /exit" >&2; return 2; fi
  rm -f -- "$f"
  sleep 5
  if [[ $(tm capture-pane -p -t "=ah_$n:") == *'Exit and stop tasks'* ]]; then
    tm send-keys -t "=ah_$n:" Escape; echo "$n: skipped: has scheduled tasks"; return 0
  fi
  for _ in $(seq 60); do
    p=$(cpid "$n")
    if [ -n "$p" ] && [ "$p" != "$old" ] && [ "$(field "$n" sessionId)" = "$SID" ]; then
      echo "$n: $old -> $p version=$(flat "$(field "$n" version)") sessionId=$SID"; return 0
    fi
    sleep 1
  done
  echo "$n: restart not confirmed" >&2; return 1
}
cmd_restart() {
  local w='' ns=() a n rc=0
  for a in "$@"; do
    case $a in
      --wait-idle) w=1 ;;
      --all) mapfile -t ns < <(for n in $(names); do grep -qs '^REAPED=' "$(envf "$n")" || echo "$n"; done) ;;
      -*) die "restart: unknown option: $a" ;;
      *) ns+=("$a") ;;
    esac
  done
  for n in "${ns[@]}"; do need "$n"; done
  for n in "${ns[@]}"; do restart1 "$n" "$w" || rc=1; done
  return $rc
}

mark_reaped() { sed_env "$1" '$a REAPED=1' || { echo "crss: $1: could not mark REAPED" >&2; return 1; }; } # the timer's crss up skips a marked session, _loop ends on one
unmark_reaped() { sed_env "$1" '/^REAPED=/d' || { echo "crss: $1: could not unmark REAPED" >&2; return 1; }; }

# archive a worktree's ignored files, then remove the worktree without --force; its branch stays.
# PATH_FORM leaves out folders a rebuild restores.
archive_and_remove() { # WT NAME [PATH_FORM]
  local wt=$1 n=$2 pathform=${3:-} ig igk a sz tmp='' gd f sl sub s c cks held hadsubs=0
  # git worktree remove cannot remove a worktree with initialized submodules without --force; check
  # before archiving that none of them has work of its own, so a kept worktree never gains an archive
  sl=$(mktemp) || { echo "kept $wt: no temp file"; return 1; }
  git -C "$wt" submodule foreach --recursive --quiet 'printf "%s\0" "$displaypath"' >"$sl" 2>/dev/null || {
    # a submodule path with no .gitmodules entry fails the listing: go on only when no submodule folder holds anything
    : >"$sl"
    git -C "$wt" ls-files -s -z >"$sl" || { rm -f -- "$sl"; echo "kept $wt: could not list submodules"; return 1; }
    while IFS= read -r -d '' s; do
      [[ $s == 160000\ * ]] || continue
      sub=${s#*$'\t'}
      [ -e "$wt/$sub" ] || [ -L "$wt/$sub" ] || continue
      c=$(ls -A -- "$wt/$sub") && [ -z "$c" ] || { rm -f -- "$sl"; echo "kept $wt: could not list submodules, and $sub is not empty"; return 1; }
    done <"$sl"
    : >"$sl"
  }
  while IFS= read -r -d '' sub; do
    hadsubs=1
    s=$(git -C "$wt/$sub" status --porcelain --ignored) || { rm -f -- "$sl"; echo "kept $wt: could not check submodule $sub"; return 1; }
    if [ -n "$s" ]; then rm -f -- "$sl"; echo "kept $wt: submodule $sub has work of its own"; return 1; fi
    s=$(git -C "$wt/$sub" stash list) || { rm -f -- "$sl"; echo "kept $wt: could not check submodule $sub"; return 1; }
    if [ -n "$s" ]; then rm -f -- "$sl"; echo "kept $wt: submodule $sub has work of its own"; return 1; fi
    cks=$(git -C "$wt/$sub" rev-parse HEAD) || { rm -f -- "$sl"; echo "kept $wt: could not check submodule $sub"; return 1; }
    s=$(git -C "$wt/$sub" for-each-ref --format='%(objectname)' refs/heads) || { rm -f -- "$sl"; echo "kept $wt: could not check submodule $sub"; return 1; }
    cks+=$'\n'"$s"
    while IFS= read -r c; do
      [ -n "$c" ] || continue
      held=$(git -C "$wt/$sub" for-each-ref --contains "$c" --format='%(refname)' refs/remotes refs/tags) || { rm -f -- "$sl"; echo "kept $wt: could not check submodule $sub"; return 1; }
      if [ -z "$held" ]; then rm -f -- "$sl"; echo "kept $wt: submodule $sub has work of its own"; return 1; fi
    done <<<"$cks"
  done <"$sl"
  rm -f -- "$sl"
  # git worktree remove deletes ignored files (an artifacts/ folder was lost this way): archive them first
  ig=$(mktemp) || { echo "kept $wt: no temp file"; return 1; }
  git -C "$wt" ls-files -z -o -i --exclude-standard >"$ig" || { rm -f -- "$ig"; echo "kept $wt: could not list ignored files"; return 1; }
  if [ -n "$pathform" ] && [ -s "$ig" ]; then
    igk=$(mktemp) || { rm -f -- "$ig"; echo "kept $wt: no temp file"; return 1; }
    while IFS= read -r -d '' f; do
      case /$f/ in */\.venv/* | */node_modules/* | */__pycache__/* | */.pytest_cache/*) continue ;; esac
      printf '%s\0' "$f"
    done <"$ig" >"$igk"
    mv -f -- "$igk" "$ig" || { rm -f -- "$ig" "$igk"; echo "kept $wt: no temp file"; return 1; }
  fi
  if [ -s "$ig" ]; then
    sz=$(cd -- "$wt" && xargs -0 -a "$ig" stat -c %s -- | awk '{s+=$1} END {print s+0}') || sz=''
    a=$HOME/backups/reaped-worktree-ignored/$n-$(date -u +%Y%m%dT%H%M%SZ).tgz
    if [ -n "$sz" ] && [ "$sz" -le 2147483648 ] && mkdir -p -- "${a%/*}" &&
      tmp=$(mktemp "${a%/*}/.$n.XXXXXX.tgz") &&
      ( umask 077; tar -C "$wt" --null -T "$ig" -czf "$tmp" ) &&
      chmod 600 -- "$tmp" && ln -T -- "$tmp" "$a"; then # ln, not mv: never over another archive
      rm -f -- "$ig" "$tmp"; echo "archived ignored files to $a"
    else
      [ -z "$tmp" ] || rm -f -- "$tmp"
      rm -f -- "$ig"; echo "kept $wt: ignored files over 2 GB or not archived"; return 1
    fi
  fi
  rm -f -- "$ig"
  gd=$(git -C "$wt" rev-parse --path-format=absolute --git-common-dir) || { echo "kept $wt: could not find its repository"; return 1; }
  if [ "$hadsubs" = 1 ]; then
    s=$(git -C "$wt" status --porcelain --ignore-submodules=none) && [ -z "$s" ] || { echo "kept $wt: changed while it was archived"; return 1; } # --force skips git's own check
    git -C "$gd" worktree remove --force -- "$wt" || { echo "kept $wt: could not remove worktree"; return 1; }
  else
    git -C "$gd" worktree remove -- "$wt" || { echo "kept $wt: could not remove worktree"; return 1; }
  fi
  echo "removed $wt (branch kept)"
}

# the one way a session and its worktree go away (crss reap, crss gc); caller has run load.
# Returns 1 with a "kept" line, the env file still there and marked, when the worktree stays
reap_session() { # NAME
  local n=$1 p s base=''
  # stop the session before looking at its worktree: a running claude could still write files that the
  # removal deletes. The env file stays, marked so the timer does not restart it, until the worktree is
  # gone: a kept worktree must stay reapable
  sync_sid "$n"; p=$(cpid "$n")
  [ -n "$REAPED" ] || mark_reaped "$n" || { echo "kept $n: cannot write its state file"; return 1; }
  if [ -n "$WT" ] && [ -d "$WT" ]; then
    tm kill-session -t "=ah_$n" 2>/dev/null || true
    if [ -n "$p" ]; then
      for _ in $(seq 40); do kill -0 "$p" 2>/dev/null || break; sleep 0.25; done
      if kill -0 "$p" 2>/dev/null; then echo "kept $WT: claude $p is still running"; return 1; fi
    fi
    p=$(live_sid "$SID" "$WT") || { echo "kept $WT: could not look for a running claude"; return 1; }
    if [ -n "$p" ]; then echo "kept $WT: claude $p is still running"; return 1; fi
    s=$(git -C "$WT" status --porcelain) || { echo "kept $WT: git status failed"; return 1; }
    if [ -n "$s" ]; then echo "kept $WT: uncommitted or untracked files"; return 1; fi
    s=$(git -C "$WT" log HEAD --not --remotes --oneline) || { echo "kept $WT: git log failed"; return 1; }
    if [ -n "$s" ] && [ -n "$(git -C "$WT" remote 2>/dev/null)" ]; then
      echo "kept $WT: commits not on any remote"; return 1
    fi
    if [ -n "$s" ]; then # no remote: HEAD already in local main/master counts as landed
      if git -C "$WT" show-ref --verify --quiet refs/heads/main; then base=main
      elif git -C "$WT" show-ref --verify --quiet refs/heads/master; then base=master
      fi
      if [ -z "$base" ] || ! git -C "$WT" merge-base --is-ancestor HEAD "$base" 2>/dev/null; then
        echo "kept $WT: commits not on any remote"; return 1
      fi
    fi
    archive_and_remove "$WT" "$n" || return 1
  fi
  rm_env "$n" "$(envf "$n")" "$CRSS_STATE/$n.brief" || echo "crss: $n: could not remove its state files" >&2
  tm kill-session -t "=ah_$n" 2>/dev/null || true
}

# reap a linked worktree made outside crss, by its absolute top path. Every refusal is one
# "kept PATH: reason" line and a 0 exit, as for a session; --force skips no check.
reap_path() { # PATH
  local arg=$1 p top first='' cur='' found=0 locked=0 gd s head base safe=0 d c n f w line own
  p=$(readlink -f -- "$arg" 2>/dev/null) || { echo "kept $arg: cannot resolve path"; return 0; }
  [ -d "$p" ] || { echo "kept $p: not a directory"; return 0; }
  top=$(git -C "$p" rev-parse --show-toplevel 2>/dev/null) || { echo "kept $p: not a git worktree"; return 0; }
  top=$(readlink -f -- "$top") || top=''
  if [ "$top" != "$p" ]; then echo "kept $p: not the top of a worktree${top:+ (top is $top)}"; return 0; fi
  while IFS= read -r line; do
    case $line in
      'worktree '*)
        cur=$(readlink -f -- "${line#worktree }" 2>/dev/null) || cur=${line#worktree }
        [ -n "$first" ] || first=$cur
        if [ "$cur" = "$p" ]; then found=1; fi
        ;;
      'locked'*) if [ "$cur" = "$p" ]; then locked=1; fi ;;
    esac
  done < <(git -C "$p" worktree list --porcelain 2>/dev/null)
  [ "$found" = 1 ] || { echo "kept $p: not a linked worktree in git worktree list"; return 0; }
  [ "$p" != "$first" ] || { echo "kept $p: main checkout, not a linked worktree"; return 0; }
  # a crss session owns it in any state: hand it to the session form, which also marks and drops the env file.
  # An env file that does not load, or gives a relative folder, may be the owner's: keep the worktree
  for f in "$CRSS_STATE"/*.env; do
    [ -e "$f" ] || [ -L "$f" ] || continue
    n=${f##*/}; n=${n%.env}
    valid_name "$n" || continue
    own=$(load "$n" >/dev/null 2>&1 && printf 'ok\n%s\n%s\n' "$WT" "$DIR") || own=''
    [[ $own == ok* ]] || { echo "kept $p: cannot read the env file of session $n, which may own it"; return 0; }
    while IFS= read -r w; do
      case $w in
        '') ;;
        /*) if [ "$(readlink -f -- "$w" 2>/dev/null)" = "$p" ]; then echo "kept $p: owned by session $n; reap $n"; return 0; fi ;;
        *) echo "kept $p: session $n has a relative folder, $w, and may own it"; return 0 ;;
      esac
    done <<<"${own#ok}"
  done
  [ "$locked" = 0 ] || { echo "kept $p: locked worktree"; return 0; }
  gd=$(git -C "$p" rev-parse --path-format=absolute --git-dir 2>/dev/null) || { echo "kept $p: cannot find its git folder"; return 0; }
  for d in MERGE_HEAD CHERRY_PICK_HEAD REVERT_HEAD BISECT_LOG rebase-merge rebase-apply sequencer; do
    [ ! -e "$gd/$d" ] || { echo "kept $p: git operation in progress ($d)"; return 0; }
  done
  for d in /proc/[0-9]*; do
    c=$(readlink -- "$d/cwd" 2>/dev/null) || continue
    case $c in "$p" | "$p"/*) echo "kept $p: in use as cwd by pid ${d#/proc/}"; return 0 ;; esac
  done
  c=$(live_sid '' "$p") || { echo "kept $p: could not look for a running claude"; return 0; }
  [ -z "$c" ] || { echo "kept $p: claude $c is still running"; return 0; }
  s=$(git -C "$p" status --porcelain) || { echo "kept $p: git status failed"; return 0; }
  [ -z "$s" ] || { echo "kept $p: uncommitted or untracked files"; return 0; }
  head=$(git -C "$p" rev-parse HEAD 2>/dev/null) || { echo "kept $p: cannot read HEAD"; return 0; }
  base=''
  if git -C "$p" show-ref --verify --quiet refs/heads/main; then base=main
  elif git -C "$p" show-ref --verify --quiet refs/heads/master; then base=master
  fi
  if [ -n "$base" ] && git -C "$p" merge-base --is-ancestor "$head" "$base" 2>/dev/null; then safe=1; fi
  if [ "$safe" = 0 ] && [ -n "$(git -C "$p" for-each-ref --contains "$head" --format='%(refname)' refs/remotes 2>/dev/null)" ]; then safe=1; fi
  [ "$safe" = 1 ] || { echo "kept $p: HEAD is not on main/master or a remote branch"; return 0; }
  n=${p##*/}-$(printf %s "$p" | cksum | cut -d' ' -f1) # folders of the same name must not share an archive
  archive_and_remove "$p" "$n" path || true
}

cmd_reap() {
  local n=${1:-} force='' why='operator: crss reap'
  shift || true
  while [ $# -gt 0 ]; do
    case $1 in
      --force) force=1; shift ;;
      --why) [ $# -ge 2 ] && [ -n "$2" ] || die "reap: --why needs a value"; why=$2; shift 2 ;;
      -*) die "reap: unknown option: $1" ;;
      *) die "reap: unexpected argument: $1" ;;
    esac
  done
  [ -n "$n" ] || die "reap: usage: crss reap NAME|PATH [--force] [--why TEXT]"
  if [[ $n == /* ]]; then reap_path "$n"; return 0; fi
  if swarm_only "$n"; then swarm_cli reap "$n" --why "$why"; return; fi
  load "$n"
  if working "$n" && [ -z "$force" ]; then die "$n is busy (use --force)"; fi
  if reap_session "$n"; then echo "$n: reaped"; fi # kept is not an error: reap again later
}

transcript_age() { # SID
  local f m
  f=$(transcript_of "$1")
  [ -n "$f" ] || return 0
  m=$(date -r "$f" +%s 2>/dev/null) || return 0
  echo $(($(date +%s) - m))
}
age_text() { # SECONDS
  local s=${1:-}
  if [ -z "$s" ]; then echo '-'
  elif [ "$s" -lt 3600 ]; then echo "$((s / 60))m"
  elif [ "$s" -lt 86400 ]; then echo "$((s / 3600))h"
  else echo "$((s / 86400))d"; fi
}
worktree_state() { # WT
  local w=${1:-} s base=''
  [ -n "$w" ] || { echo 'no worktree'; return 0; }
  [ -d "$w" ] || { echo 'missing'; return 0; }
  git -C "$w" rev-parse --is-inside-work-tree >/dev/null 2>&1 || { echo 'not git'; return 0; }
  [ -z "$(git -C "$w" status --porcelain 2>/dev/null)" ] || { echo 'dirty'; return 0; }
  s=$(git -C "$w" log HEAD --not --remotes --oneline 2>/dev/null)
  if [ -n "$s" ]; then
    if [ -n "$(git -C "$w" remote 2>/dev/null)" ]; then echo 'unpushed'; return 0; fi
    if git -C "$w" show-ref --verify --quiet refs/heads/main; then base=main
    elif git -C "$w" show-ref --verify --quiet refs/heads/master; then base=master
    fi
    if [ -z "$base" ] || ! git -C "$w" merge-base --is-ancestor HEAD "$base" 2>/dev/null; then
      echo 'unpushed'; return 0
    fi
  fi
  echo 'clean'
}

# A down session is not garbage: crss up revives every unmarked state file with no tmux session. The crss-up
# unit calls gc after up, so there it reaps only sessions crss reap marked but kept, once past --days with a
# clean pushed worktree. Before up it would reap idle sessions a reboot stopped.
# Default is a listing; --reap needs --days N.
GC_MARKED=''
gc_unmark() { [ -z "$GC_MARKED" ] || unmark_reaped "$GC_MARKED" 2>/dev/null || true; GC_MARKED=''; }
cmd_gc() {
  local reap='' days='' n age ws live
  # an interrupt or a closed output pipe must not leave gc's own mark on a session it keeps
  trap gc_unmark EXIT; trap 'exit 130' HUP INT PIPE TERM
  while [ $# -gt 0 ]; do
    case $1 in
      --reap) reap=1; shift ;;
      --days) [ $# -ge 2 ] || die "gc: --days needs a number"; days=$2; shift 2 ;;
      --days=*) days=${1#*=}; shift ;;
      --force) die "gc: --force is not supported; gc keeps dirty or unpushed worktrees" ;;
      -*) die "gc: unknown option: $1" ;;
      *) die "gc: unexpected argument: $1" ;;
    esac
  done
  [ -z "$reap" ] || [ -n "$days" ] || die "gc: --reap needs --days N"
  [ -z "$days" ] || [[ $days =~ ^[0-9]{1,9}$ ]] || die "gc: bad --days: $days"
  for n in $(names); do
    [ "$(load "$n" >/dev/null 2>&1 && echo ok)" = ok ] || { echo "$n: bad env file, skipped" >&2; continue; }
    load "$n"
    tm has-session -t "=ah_$n" 2>/dev/null && continue # up: not garbage
    live=$(live_sid "$SID" "$WT")
    [ -z "$live" ] || continue # a claude outside tmux still owns it
    age=$(transcript_age "$SID")
    ws=$(worktree_state "$WT")
    if [ -z "$reap" ]; then
      printf '%-16s %-5s %-6s %s\n' "$n" down "$(age_text "$age")" "$ws"
      continue
    fi
    # transcript age is the only gate: a missing DIR may be an unmounted disk or a moved checkout
    if [ -z "$age" ]; then echo "$n: kept (no transcript, age unknown)"; continue; fi
    if [ "$age" -le $((10#$days * 86400)) ]; then
      echo "$n: kept (idle $(age_text "$age"), not over $days days)"
      continue
    fi
    case $ws in dirty | unpushed | 'not git') echo "$n: kept (worktree not removable): $ws"; continue ;; esac
    # the timer's crss up may be starting it right now. Mark first, then look again: a start after the mark
    # ends at once in _loop, one before it shows here. A session gc keeps gets its unmarked state back
    if [ -z "$REAPED" ]; then
      GC_MARKED=$n
      mark_reaped "$n" || { gc_unmark; echo "$n: kept (cannot write its state file)"; continue; }
      REAPED=1
    fi
    if tm has-session -t "=ah_$n" 2>/dev/null || [ -n "$(live_sid "$SID" "$WT")" ]; then
      gc_unmark; echo "$n: kept (started meanwhile)"; continue
    fi
    if reap_session "$n"; then GC_MARKED=''; echo "$n: reaped (idle $(age_text "$age"))"
    else gc_unmark; echo "$n: kept (worktree not removable)"; fi
  done
}


cmd_review() {
  local arg=${1:-} br='' top='' path='' base='' b='' mb='' ahead='' numstat='' summary='' reviewable=0 rid='' name='' brief='' out=''
  [ $# -eq 1 ] || die "review: usage: crss review BRANCH"
  [ -n "$arg" ] || die "review: usage: crss review BRANCH"
  top=$(git -C . rev-parse --show-toplevel 2>/dev/null) || die "review: not in a git repository"
  command -v "${CRSS_SWARM:-swarm}" >/dev/null 2>&1 || die "review: swarm CLI not found (set CRSS_SWARM)"
  if [ "$arg" = HEAD ]; then arg=$(git -C "$top" symbolic-ref -q --short HEAD) || die "review: HEAD is detached, name a branch"; fi
  if git -C "$top" show-ref --verify --quiet "refs/heads/$arg"; then br=$arg
  elif git -C "$top" show-ref --verify --quiet "refs/heads/session/$arg"; then br="session/$arg"
  elif git -C "$top" rev-parse --verify -q "$arg" >/dev/null 2>&1; then br=$arg
  else die "review: no such branch: $arg"; fi
  path=$(git -C "$top" worktree list --porcelain | awk -v want="branch refs/heads/$br" '
    /^worktree / { wt = substr($0, 10); next }
    /^$/ { wt = ""; next }
    $0 == want && !seen { print wt; seen = 1 }
  ')
  # the brief says "commits X..HEAD in this repo": HEAD there must be the branch, never the caller's checkout
  [ -n "$path" ] && [ -d "$path" ] || die "review: $br is not checked out (add a worktree for it first)"
  for b in origin/main origin/master main master; do
    if git -C "$top" rev-parse --verify -q "$b" >/dev/null 2>&1; then base=$b; break; fi
  done
  [ -n "$base" ] || base=HEAD
  ahead=$(git -C "$top" rev-list --count "$base..$br" 2>/dev/null || true)
  [ -n "$ahead" ] && [ "$ahead" -gt 0 ] || die "review: $br is not ahead of $base"
  mb=$(git -C "$top" merge-base "$base" "$br" 2>/dev/null || true)
  [ -n "$mb" ] || mb=$(git -C "$top" rev-parse "$base" 2>/dev/null || true)
  [ -n "$mb" ] || die "review: cannot find merge base of $br and $base"
  numstat=$(git -C "$top" diff -w --ignore-blank-lines --numstat "$mb..$br" 2>/dev/null || true)
  while IFS=$'\t' read -r a b _; do
    [ -n "${a:-}" ] || continue
    if [ "$a" != "0" ] || [ "${b:-0}" != "0" ]; then reviewable=1; break; fi
  done <<<"$numstat"
  if [ "$reviewable" -eq 0 ]; then
    summary=$(git -C "$top" diff -w --ignore-blank-lines --summary "$mb..$br" 2>/dev/null || true)
    [ -z "$summary" ] || reviewable=1
  fi
  [ "$reviewable" -eq 1 ] || die "review: $br has no reviewable diff against $base"
  name=$br
  if [[ $name == session/* ]]; then name=${name#session/}; else name=${name##*/}; name=${name%-swarm}; fi
  name=$(printf '%s' "$name" | tr '[:upper:]' '[:lower:]' | tr -c 'a-z0-9._-' '-')
  rid="rv-$name"
  brief=$(printf 'cwd: %s\nlane: any\nIndependent review of commits %s..HEAD in this repo. Read the diff and run the tests it touches. Fix real defects only (wrong logic, data loss, leaks); skip style and extra tests. End with: VERDICT: land | drop, one reason, and the commands you ran.' "$path" "${mb:0:10}")
  out=$(printf '%s\n' "$brief" | swarm_cli add /dev/stdin --id "$rid" 2>&1) || die "review: swarm add failed for $rid${out:+: $out}"
  printf '%s\n' "$rid"
}

cmd_lanes() {
  local routing=${CRSS_ROUTING:-${SWARM_ROUTING:-${XDG_CONFIG_HOME:-$HOME/.config}/crss/routing.json}}
  local meters=${CRSS_METERS:-$HOME/.sessions/launcher-ledger/swarm/METERS.md}
  [ $# -eq 0 ] || die "lanes: unexpected argument: $1"
  [ -r "$routing" ] || die "lanes: no routing file at $routing"
  python3 - "$routing" "$meters" <<'PY'
import json, sys
routing, meters = sys.argv[1], sys.argv[2]
try:
    lanes = json.load(open(routing))
    lanes = lanes.get("lanes", {}) if isinstance(lanes, dict) else None
    if not isinstance(lanes, dict): raise ValueError("lanes is not an object")
except (OSError, ValueError, RecursionError) as e:
    print(f"crss: lanes: cannot read {routing}: {e}", file=sys.stderr); sys.exit(1)
latest = {}
try:
    lines = open(meters, encoding="utf-8", errors="replace").read().splitlines()
except OSError:
    lines = []
for line in lines:
    s = line.strip()
    if not s or s.startswith("#"):
        continue
    lane, _, rest = s.partition(" ")
    latest[lane] = rest.strip() or "-"
for name, cfg in lanes.items():
    cap = cfg.get("cap", "-") if isinstance(cfg, dict) else "-"
    print(f"{name:<14} cap={str(cap):<3} meters={latest.get(name, '-')}")
PY
}
cmd_lint_brief() {
  local f=${1:-} cl rc=0
  [ $# -eq 1 ] || die "lint-brief: usage: crss lint-brief FILE"
  [ -r "$f" ] && [ ! -d "$f" ] && ! fifo_open "$f" || die "lint-brief: cannot read $f"
  command -v "${CRSS_SWARM:-swarm}" >/dev/null 2>&1 || die "lint-brief: swarm CLI not found (set CRSS_SWARM)"
  swarm_cli lint-brief "$f" || rc=$?
  if [ -n "${CRSS_CARD_LINT:-}" ]; then cl=$CRSS_CARD_LINT
  elif [ -r "$HOME/.claude/skills/card-audit/card-lint.py" ]; then cl=$HOME/.claude/skills/card-audit/card-lint.py
  else cl=$(command -v card-lint || true); fi
  if [ -n "$cl" ]; then
    if [ -x "$cl" ]; then "$cl" --limits "$f" || rc=1; else python3 "$cl" --limits "$f" || rc=1; fi
  else echo "crss: lint-brief: card-lint not found (set CRSS_CARD_LINT)" >&2; fi
  return "$rc"
}
cmd_notify() {
  command -v "${CRSS_SWARM:-swarm}" >/dev/null 2>&1 || die "notify: swarm CLI not found (set CRSS_SWARM)"
  swarm_cli notify "$@"
}

cmd_pulse() {
  command -v "${CRSS_SWARM:-swarm}" >/dev/null 2>&1 || die "pulse: swarm CLI not found (set CRSS_SWARM)"
  swarm_cli pulse "$@"
}

cmd_fable() {
  local uses=0 since='' file=''
  while [ $# -gt 0 ]; do
    case $1 in
      --uses) uses=1; shift ;;
      --since) [ $# -ge 2 ] || die "fable: --since needs a date"; since=$2; shift 2 ;;
      --since=*) since=${1#*=}; shift ;;
      --file) [ $# -ge 2 ] || die "fable: --file needs a path"; file=$2; shift 2 ;;
      --file=*) file=${1#*=}; shift ;;
      -h | --help) usage; return 0 ;;
      *) die "fable: unknown argument: $1" ;;
    esac
  done
  [ $uses -eq 1 ] || die "fable: usage: crss fable --uses [--since D] [--file F]"
  if [ -z "$file" ]; then # default fable-usage.md, else the only fable-*.md beside the config
    file=$(dirname "$cfg")/fable-usage.md
    if [ ! -f "$file" ]; then local -a alt=("$(dirname "$cfg")"/fable-*.md); [ "${#alt[@]}" -ne 1 ] || [ ! -f "${alt[0]}" ] || file=${alt[0]}; fi
  fi
  [ -f "$file" ] || die "fable: no ledger at $file"
  CRSS_NOW="${CRSS_NOW:-}" python3 - "$file" "$since" <<'PY'
import os, re, signal, sys
from datetime import date, datetime, timedelta, timezone
signal.signal(signal.SIGPIPE, signal.SIG_DFL)
path, since_s = sys.argv[1], sys.argv[2]
ref_s = os.environ.get("CRSS_NOW", "")
try:
    ref = date.fromisoformat(ref_s[:10]) if ref_s else datetime.now(timezone.utc).date()
except ValueError:
    print(f"crss: fable: bad CRSS_NOW: {ref_s}", file=sys.stderr)
    sys.exit(2)
def year_date(y, m, d):
    try:
        return date(y, m, d)
    except ValueError:
        return None
def infer(m, d):
    dt = year_date(ref.year, m, d)
    if dt is None:
        return None
    if dt > ref + timedelta(days=1):
        dt = year_date(ref.year - 1, m, d)
    return dt
def parse_since(s):
    if not s:
        return None
    m = re.fullmatch(r"(\d{4})-(\d{1,2})-(\d{1,2})", s.strip())
    if m:
        dt = year_date(int(m.group(1)), int(m.group(2)), int(m.group(3)))
    else:
        m = re.fullmatch(r"(\d{1,2})-(\d{1,2})", s.strip())
        dt = infer(int(m.group(1)), int(m.group(2))) if m else None
    if dt is None:
        print(f"crss: fable: bad date (want MM-DD or YYYY-MM-DD): {s}", file=sys.stderr)
        sys.exit(2)
    return dt
since = parse_since(since_s)
row_re = re.compile(r"^(?:\|\s*|[-*]\s+)?(?:(\d{4})-)?(\d{1,2})-(\d{1,2})(?=$|[T\s|])")
try:
    with open(path, encoding="utf-8", errors="replace") as f:
        lines = f.read().splitlines()
except OSError as e:
    print(f"crss: fable: cannot read {path}: {e.strerror or e}", file=sys.stderr)
    sys.exit(1)
base = os.path.basename(path)
for n, raw in enumerate(lines, 1):
    line = raw.strip()
    if not line:
        continue
    m = row_re.match(line)
    if not m:
        continue
    if m.group(1):
        dt = year_date(int(m.group(1)), int(m.group(2)), int(m.group(3)))
    else:
        dt = infer(int(m.group(2)), int(m.group(3)))
    if dt is None or (since and dt < since):
        continue
    body = line
    if body.startswith(("- ", "* ")):
        body = body[2:].lstrip()
    if body.startswith("|"):
        cells = [c.strip() for c in body.strip("|").split("|")]
        rest = " | ".join(cells[1:]) if len(cells) > 1 else ""
    else:
        _, _, rest = body.partition(" ")
        rest = rest.lstrip()
        if rest.startswith("|"):
            rest = rest.lstrip("|").lstrip()
    print(f"{base}:{n}\t{dt.isoformat()}\t{rest}")
PY
}

cmd_handoff() {
  [ "${1:-}" = show ] || die "handoff: usage: crss handoff show --section S [FILE]"
  shift
  local section='' file='' n=0 d=''
  while [ $# -gt 0 ]; do
    case $1 in
      --section) [ $# -ge 2 ] || die "handoff: --section needs a value"; section=$2; shift 2 ;;
      --section=*) section=${1#*=}; shift ;;
      -h | --help) usage; return 0 ;;
      -*) die "handoff: unknown option: $1" ;;
      *) [ $n -eq 0 ] || die "handoff: unexpected argument: $1"; file=$1; n=1; shift ;;
    esac
  done
  [ -n "$section" ] || die "handoff: usage: crss handoff show --section S [FILE]"
  [ -n "$file" ] || file=HANDOFF.md
  if [ ! -f "$file" ] && valid_name "$file" && env_ok "$file"; then
    load "$file"; d=$DIR
    [ -z "$d" ] || [ ! -f "$d/HANDOFF.md" ] || file="$d/HANDOFF.md"
  fi
  [ -f "$file" ] || die "handoff: no such file: $file"
  python3 - "$file" "$section" <<'PY'
import re, signal, sys
signal.signal(signal.SIGPIPE, signal.SIG_DFL)
path, want = sys.argv[1], sys.argv[2]
def norm(s):
    s = re.sub(r"^#+\s*", "", s.strip())
    return " ".join(s.lower().split())
target = norm(want)
try:
    with open(path, encoding="utf-8", errors="replace") as f:
        lines = f.read().splitlines()
except OSError as e:
    print(f"crss: handoff: cannot read {path}: {e.strerror or e}", file=sys.stderr)
    sys.exit(1)
heads = []
fence = False
for i, line in enumerate(lines):
    if line.lstrip().startswith("```"):
        fence = not fence
        continue
    if fence:
        continue
    m = re.match(r"^(#{1,6})\s+(.*?)\s*#*\s*$", line)
    if m:
        heads.append((i, len(m.group(1)), m.group(2).strip()))
hit = next((h for h in heads if norm(h[2]) == target), None)
if hit is None:
    hit = next((h for h in heads if target in norm(h[2])), None)
if hit is None:
    print(f"crss: handoff: no section matching {want!r} in {path}", file=sys.stderr)
    if heads:
        print("sections: " + ", ".join(h[2] for h in heads), file=sys.stderr)
    sys.exit(1)
start, level, _ = hit
end = next((h[0] for h in heads if h[0] > start and h[1] <= level), len(lines))
out = lines[start:end]
while out and not out[-1].strip():
    out.pop()
print("\n".join(out))
PY
}

c=${1:-help}; [ $# -gt 0 ] && shift
if [ "${1:-}" = -h ] || [ "${1:-}" = --help ]; then if [ "$c" != _loop ]; then usage; exit 0; fi; fi
ledger_helper() {
  local h
  if [ -n "${CRSS_LEDGER_HELPER:-}" ]; then [ -r "$CRSS_LEDGER_HELPER" ] || return 1; printf '%s\n' "$CRSS_LEDGER_HELPER"; return 0; fi
  for h in "$(dirname "$SELF")/crss-ledger" "$(dirname "$SELF")/crss-ledger.py"; do
    if [ -r "$h" ]; then printf '%s\n' "$h"; return 0; fi
  done
  return 1
}
case $c in
  spawn) cmd_spawn "$@" ;;
  _loop) cmd_loop "$@" ;;
  compact-idle) cmd_compact_idle "$@" ;;
  up) cmd_up "$@" ;;
  ls) cmd_ls "$@" ;;
  adopt) cmd_adopt "$@" ;;
  peek) cmd_peek "$@" ;;
  wait) cmd_wait "$@" ;;
  send) cmd_send "$@" ;;
  restart) cmd_restart "$@" ;;
  reap) cmd_reap "$@" ;;
  gc) cmd_gc "$@" ;;
  fable) cmd_fable "$@" ;;
  review) cmd_review "$@" ;;
  lanes) cmd_lanes "$@" ;;
  lint-brief) cmd_lint_brief "$@" ;;
  notify) cmd_notify "$@" ;;
  pulse) cmd_pulse "$@" ;;
  handoff) cmd_handoff "$@" ;;
  tasks | asks | fleet | repeats | tool)
    lhp=$(ledger_helper) || die "$c: crss-ledger helper not found beside $SELF (set CRSS_LEDGER_HELPER)"
    exec python3 "$lhp" "$c" "$@"
    ;;
  help | -h | --help) usage ;;
  *) usage >&2; exit 2 ;;
esac
