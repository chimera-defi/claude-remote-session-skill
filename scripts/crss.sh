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
CRSS_PINNED=${CRSS_PINNED:-$(dirname "$cfg")/pinned} # rows NAME|PREFIX* <tab> WHO <tab> WHEN <tab> WHY

helper() { local h; for h in "${SELF%/*}/$1" "${SELF%/*}/$1.py"; do [ ! -r "$h" ] || { echo "$h"; return 0; }; done; } # NAME: the script installed beside this one, or in the checkout
RECORDS=$(helper crss-records)
[ -n "$RECORDS" ] || { echo "crss: crss-records not found beside $SELF: run scripts/install.sh --apply" >&2; exit 1; }
records() { python3 "$RECORDS" "$@"; } # session records and transcripts

usage() {
  cat <<'H'
crss spawn NAME DIR [--model M] [--effort E] [--title T] [--worktree] [--code-mode] [--brief FILE] [--via-swarm [--lane L] [--wait]] [-- extra claude args]
crss spawn NAME DIR --via-swarm [--brief FILE] [--lane L] [--wait]   queue a swarm brief (source: caller; async unless --wait)
crss up [NAME...]                 start sessions that have an env file but no tmux session
crss compact-idle [NAME...]       compact a big idle session once, 50-57 min idle, while its cache is warm (crss up with no names does it; skips a typed draft; off: CRSS_NO_PRECOMPACT_SWEEP; knobs CRSS_PRECOMPACT_SWEEP_FROM/_TO/_TOKENS)
crss ls [NAME...] [--json]        NAME STATUS VERSION SID DIR TITLE (also ah_* sessions started by other tools); --json adds by (who spawned it); exit 2 for an unknown NAME
                                  STATUS parked: the turn is over, a background command it started still runs
crss ls --all [--hours N] [--tmp]   also transcripts no crss session has (Desktop app, plain claude) with a message in the last N (30) hours:
                                  - STATE AGE SID DIR TITLE [entrypoint, pid]; STATE ended | cut (stopped mid-turn) | live; --tmp adds headless and temp-dir runs
crss adopt SID NAME [DIR]         run such a transcript as crss session NAME (SID or its first 8+ characters); refused while a running claude has it or it was written to under 2 minutes ago
crss peek NAME [LINES]            header line (NAME STATUS TITLE) + last LINES (30) non-blank pane lines
crss suggest NAME [1|2|3] | --check | --push   up to three likely next replies, one per line (nothing is sent), from its last answer, or its screen when it has no Claude transcript; one small model call; off unless CRSS_SUGGEST=haiku or codex; --check: exit 0 when on
                                  --push: for an async Stop hook, sends the choices with $CRSS_SUGGEST_PUSH when a session you are talking to from the Claude app ends a turn; with no replies when there is nothing to answer
crss term [--run] [--cwd DIR] [--title T] [CMD...]   open a shell for the person to use, CMD typed in it (--run: also pressed Enter); prints its NAME (term-N) and the ssh line that opens it, and sends both with $CRSS_TERM_PUSH; crss peek NAME reads it
crss term --close NAME            close it
crss wait NAME... [--timeout S] [--notify MAILBOX]   until each is idle or parked (turn over, brief sent), on a dialog, or down; exit 0 all idle or parked, 1 timeout, 2 other; --notify posts one bus line per idle session
crss send NAME [--key K] [--now] (TEXT... | --file F)   paste + Enter; delivered | queued (0), UNVERIFIED (1), refused (2)
                                  NAME may be a title, a registry old name or an older dated name (x-1214 -> the one live x-1226)
crss resolve NAME                 print the live session NAME means (the same rules); exit 2 if none or several
                                  a session's routine message to a mailbox the watcher carries is held instead: left unread on the bus for the watcher's
                                  next wake ("held", 0). --now or CRSS_SEND_NOW=1 pastes; so do slash commands, BLOCKER/QUESTION/"?" and kickoffs
                                  --key: safe to retry until 0, even after a kill; one key is pasted once per session
crss restart (NAME... | --all) [--wait-idle]   /exit; the loop resumes the same session id
crss reap NAME|PATH [--force] [--unpin] [--why TEXT]   kill tmux, remove a clean pushed worktree, drop the env file (kept, marked reaped, while the worktree is kept: reap again later, or crss up NAME to resume); a NAME that is no crss session drops the swarm job when it is a swarm job id (--why, default operator: crss reap); PATH: a linked worktree's top folder made outside crss, archived and removed with its branch kept, and --force skips no check
crss pin [NAME|'PREFIX*' [--why TEXT]]   keep a session: reap, gc --reap, restart --all and a sent /clear leave it alone (idle compaction still runs); PREFIX* also covers later sessions; no NAME lists the pins ($CRSS_PINNED, default pinned beside crss.env)
crss unpin NAME|'PREFIX*'         drop that pin; crss reap NAME --unpin does both
crss gc [--reap --days N]         list down sessions with transcript age and worktree state; --reap removes only sessions whose transcript is older than N days (dirty or unpushed worktrees kept; the crss-up unit retries sessions crss reap marked but kept)
crss fable --uses [--since D] [--file F]   fable-usage.md rows since D (MM-DD or YYYY-MM-DD)
crss handoff show --section S [FILE]       print one section of a HANDOFF.md (default ./HANDOFF.md)
crss tasks --open [--owner X] [--limit N]   open rows from the launcher ledger TASKS.md
crss asks --open [--owner X] [--id N|6xx] [--limit N]   open asks from ASKS_OPEN.json
crss asks --overdue [--owner X] [--id N|6xx] [--limit N]   open asks past their next check, oldest first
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
CRSS_REMOTE_CONTROL=0 (crss.env): sessions crss starts from then on run without Remote Control, so they are not in the Claude app
CRSS_NAMES=auto|plain (spawn; default auto): Claude titles the session itself, or ah-NAME. Rename: crss send NAME "/rename T"
H
}
die() { echo "crss: $*" >&2; exit 1; }
readable_file() { # FILE: a regular file, /dev/null or an already-open fd (process substitution); never a FIFO, socket or device that can block or never end
  case $1 in /dev/stdin | /dev/null | /dev/fd/* | /proc/self/fd/*) return 0 ;; esac
  [ -f "$1" ]
}
tm() { $CRSS_TMUX "$@"; }
# showUntrackedFiles: with "no" in any config, status and worktree remove see new files as clean and delete them
git() { command git -c core.fsmonitor=false -c core.hooksPath=/dev/null -c log.showSignature=false -c status.showUntrackedFiles=normal "$@"; } # never run repo config hooks/helpers while scanning
valid_name() { [[ $1 =~ ^[a-z0-9][a-z0-9-]{0,199}$ ]]; }
envf() { echo "$CRSS_STATE/$1.env"; }
env_ok() { local f=$CRSS_STATE/$1.env; [ -f "$f" ] && [ ! -L "$f" ]; } # regular state files only: never source or edit through a symlink
state_file_ok() { [ ! -L "$1" ] && { [ ! -e "$1" ] || [ -f "$1" ]; }; } # a regular state file or none: never follow a symlink, FIFO or directory
has_tmux() { tm has-session -t "=ah_$1" 2>/dev/null; }
nosess_hint() { # " (did you mean: NAME?)": sessions that start with the typed name, else with it less its date (x-1214 -> x-1226); else nothing
  valid_name "$1" || return 0
  local n p out='' stem=${1%%-[0-9][0-9][0-9][0-9]*}
  for p in "$1*" "$stem" "$stem-*"; do
    while IFS= read -r n; do # ah_* sessions without an env file are sessions too; a symlinked state file is none
      # shellcheck disable=SC2053 # p is a pattern
      if [ "$n" != "$1" ] && [[ $n == $p && " $out " != *" $n "* ]] && valid_name "$n" && [ ! -L "$(envf "$n")" ]; then out+=" $n"; fi
    done < <(names; tm list-sessions -F '#S' 2>/dev/null | sed -n 's/^ah_//p')
    [[ $p == "$stem" || -z $out ]] || break
  done
  [ -z "$out" ] || printf ' (did you mean:%s?)' "$out"
}
resolve_name() { # NAME: the live session a seat name, registry old name, title or older dated name means; exit 1 if none or several
  local n=$1 s stem hit=() d re='^(.*)-([0-9]{4})[a-z]?$'
  [ -n "$n" ] || return 1
  if valid_name "$n"; then
    ! has_tmux "$n" || { echo "$n"; return 0; }
    s=$(mailbox_successor "$n" || true)
    if [ -n "$s" ] && valid_name "$s" && has_tmux "$s"; then echo "$s"; return 0; fi
  fi
  if valid_name "$n" && env_ok "$n" && ! grep -qs '^REAPED=' "$(envf "$n")"; then return 1; fi # a session that is only down keeps its mail
  mapfile -t hit < <(cmd_ls --json 2>/dev/null | jq -r --arg n "$n" '.[] | select(.name != "-" and .status != "down" and (.title | ascii_downcase) == ($n | ascii_downcase)) | .name')
  if [ ${#hit[@]} -ne 1 ]; then # an older dated name (x-1214, or bare x) means the one live x-MMDD
    valid_name "$n" || return 1
    stem=$n d=''; [[ ! $n =~ $re ]] || { stem=${BASH_REMATCH[1]}; d=${BASH_REMATCH[2]}; }
    if [ -n "$d" ]; then
      mapfile -t hit < <(tm list-sessions -F '#S' 2>/dev/null | sed -n 's/^ah_//p' | grep -xE "$stem-[0-9]{4}[a-z]?")
    else
      mapfile -t hit < <(tm list-sessions -F '#S' 2>/dev/null | sed -n 's/^ah_//p' | grep -xE "$stem(-[0-9]{4}[a-z]?)?")
    fi
    [ ${#hit[@]} -eq 1 ] || return 1
    # only forward in time: MMDD, wrapping at the new year
    if [ -n "$d" ] && [[ ${hit[0]} =~ $re ]]; then ((s = (10#${BASH_REMATCH[2]} - 10#$d + 1300) % 1300, s < 650)) || return 1; fi
  fi
  echo "${hit[0]}"
}
cmd_resolve() { # NAME: print the live session it means
  [ $# -eq 1 ] || die "usage: crss resolve NAME"
  resolve_name "$1" || { echo "crss: no such session: $1$(nosess_hint "$1")" >&2; return 2; }
}
pin_note() { # NAME: "pinned by WHO ..." when a pin covers it, else 1. A pin file that cannot be read covers every name
  local p who at why
  [ -e "$CRSS_PINNED" ] || return 1
  [ -f "$CRSS_PINNED" ] && [ -r "$CRSS_PINNED" ] || { echo "maybe pinned: cannot read $CRSS_PINNED"; return 0; }
  while IFS=$'\t' read -r p who at why; do
    # shellcheck disable=SC2053 # p may be PREFIX*
    if [[ $p =~ ^[a-z0-9] && $1 == $p ]]; then echo "pinned by ${who:-?} ${at:-}${why:+: $why} (crss unpin '$p')"; return 0; fi
  done <"$CRSS_PINNED"
  return 1
}
need() { valid_name "$1" || die "bad name: '$1'"; env_ok "$1" || die "no such session: $1$(nosess_hint "$1")"; }
known() { valid_name "$1" || { echo "crss: no such session: $1" >&2; return 2; }; env_ok "$1" || has_tmux "$1" || { echo "crss: no such session: $1$(nosess_hint "$1")" >&2; return 2; }; } # also ah_* sessions without an env file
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
  state_file_ok "$lk" || { echo "crss: $n: cannot open $lk" >&2; return 1; }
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
# when the transcript shows the turn is over (crss-records ended).
UUID='^[0-9a-f]{8}(-[0-9a-f]{4}){3}-[0-9a-f]{12}$'
declare -A TPATHS=() TTITLE=() BYNAMES=()
TPIDX=''
tpath_of() { # SID
  [ -n "$1" ] || return 0
  if [ -n "$TPIDX" ]; then printf '%s\n' "${TPATHS[$1]:-}"; return 0; fi
  transcript_of "$1"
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
    records index "$CRSS_STATE" "$@"
  )
}
status_of() { # NAME [record json] [status] [session id]
  local r st f
  r=${2-$(rec "$1")}; st=${3-$(jf "$r" status)}
  if [ "$st" = shell ]; then
    f=$(tpath_of "${4-$(jf "$r" sessionId)}")
    [ -z "$f" ] || ! records ended "$f" 2>/dev/null || st=parked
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
     | if .type == "queue-operation" and .operation == "enqueue" then .content // empty # taken while a turn runs
       else select(.type == "user" and .isMeta != true and .isSidechain != true) | (.message.content? // empty) end
     | if type == "string" then . elif type == "array" then ([.[] | select(.type == "text") | .text] | join("")) else empty end
     | ., (capture("^\\s*<pasted_content id=\"[^\"]*\">\n(?<t>.*)\n</pasted_content id=\"[^\"]*\">\\s*$"; "m") | .t) # a long paste is wrapped
    ] | ($m | rtrimstr("\n")) as $t | any(. == $m or . == $t)' 2>/dev/null) || return 1
  [ "$o" = true ]
}
new_title() { # FILE BYTES-BEFORE TITLE
  local o
  o=$(tail -c +$(($2 + 1)) "$1" | jq -rRn --arg t "$3" '[inputs | fromjson? | objects | select(.type == "custom-title" and ((.customTitle // "") | tostring) == $t)] | length > 0' 2>/dev/null) || return 1
  [ "$o" = true ]
}
# session title: from the transcript tail, else the spawn title
title_of() { # NAME [session id]; with or without an env file
  local SID='' TITLE='' f='' t=''
  if [ -f "$(envf "$1")" ]; then load "$1"; else SID=${2-$(field "$1" sessionId)}; fi
  [ -z "$SID" ] || f=$(tpath_of "$SID")
  [ ! -f "$f" ] || t=$(records title "$f" || true)
  t=${t:-$TITLE}; printf '%s\n' "${t//[[:cntrl:]]/ }"
}
flat() { printf '%s' "${1//[[:cntrl:]]/ }"; }
paste_lock() { # NAME CMD [ARG...]: run CMD with the per-session paste lock held
  # One paste+Enter per session at a time: two senders would otherwise submit both texts as one message
  local n=$1; shift
  if command -v flock >/dev/null 2>&1; then
    local lock="$CRSS_STATE/.$n.paste.lock"
    state_file_ok "$lock" || return 1
    ( umask 077; mkdir -p "$CRSS_STATE" ) || return 1
    ( umask 077; exec {lk}>>"$lock" || exit 1
      flock -w 60 "$lk" || exit 1
      "$@" )
  else
    "$@"
  fi
}
paste_buf() { # NAME FILE [CHECK ARG...]: caller holds paste_lock; 1 paste failed, 2 check failed after pasting, 3 pasted but Enter failed (text is in the box)
  tm load-buffer -b "crss-$BASHPID" "$2" && buf_enter "crss-$BASHPID" "$1" "${@:3}"
}
buf_enter() { # BUFFER NAME [CHECK ARG...]: paste a loaded tmux buffer and press Enter; returns as paste_buf
  tm paste-buffer -p -d -b "$1" -t "=ah_$2:" || return 1
  shift; sleep 0.3
  if [ $# -gt 1 ]; then "$2" "$1" "${@:3}" || return 2; fi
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
    ! box_is "$1" /compact || return 1 # left by a sweep since precompact looked: do not type onto it, a retry submits it first
    paste_buf "$1" "$2"
  fi
}
key_mark() { # NAME KEY STATE [SIZE] [TRANSCRIPT] [DIGEST]: on disk before the caller goes on
  local f=$CRSS_STATE/.$1.sent
  state_file_ok "$f" || return 1
  ( umask 077; printf '%s\t%s\t%s\t%s\t%s\n' "$2" "$3" "${4:-0}" "${5:--}" "${6:-}" >>"$f" ) && { sync -d "$f" 2>/dev/null || true; }
}
msg_digest() { cksum <"$1" | cut -d' ' -f1; } # FILE: content checksum kept on a key's delivered row
key_body_differs() { # NAME KEY FILE: 1 when the delivered row records a different body
  local row d
  row=$(key_row "$1" "$2"); [ -n "$row" ] || return 1
  d=$(cut -f5 <<<"$row"); [ -n "$d" ] || return 1
  [ "$d" = "$(msg_digest "$3")" ] && return 1
  return 0
}
key_row() { awk -F'\t' -v k="$2" '$1 "" == k "" { r = $0 } END { if (r != "") print r }' "$CRSS_STATE/.$1.sent" 2>/dev/null || true; } # NAME KEY: its last row
placeholder() { [[ $(tm capture-pane -p -t "=ah_$1:" 2>/dev/null | sed 's/\xc2\xa0/ /g' | grep '^❯' | tail -n1) =~ ^❯\ *(\[Pasted\ text\ #[0-9]+(\ \+[0-9]+\ lines)?\])\ *$ ]] && box_is "$1" "${BASH_REMATCH[1]}"; } # NAME: its box holds one long paste, shown folded
submit_keyed() { # NAME FILE KEY TRANSCRIPT: one paste per KEY however often it is killed and retried; caller holds paste_lock
  # Rows: pasting (the tmux buffer is loaded), pasted (Enter comes next), delivered (seen in the transcript). tmux deletes the
  # buffer in the same step that pastes it, so after a kill a buffer that is still there means the text was never pasted.
  # 5 already delivered, 6 already pasted but not seen delivered, 7 the key could not be recorded
  local f=$CRSS_STATE/.$1.sent b="crss-$1:$3" st='' sz='' tf='' last=''
  command -v flock >/dev/null 2>&1 || return 7 # without the lock two retries could both paste
  IFS=$'\t' read -r _ st sz tf _ < <(key_row "$1" "$3") || true
  if [ "$st" = delivered ]; then return 5; fi
  last=$(awk -F'\t' '$2 == "held" { next } $2 == "delivered" { d[$1 ""] = 1; next } { k = $1 ""; delete d[k] } END { if (k != "" && !(k in d)) print k }' "$f" 2>/dev/null) || true # the last key pasted, unless it was seen delivered
  if [ -n "$st" ] && [ "$st" != held ] && { [ "$st" = pasted ] || ! tm show-buffer -b "$b" >/dev/null 2>&1; }; then
    if [ "$tf" = - ]; then
      tf=$4
      if [ "$st" = held ]; then [ -z "$tf" ] || sz=$(wc -c <"$tf" 2>/dev/null || echo 0); else sz=0; fi
    fi
    if [ -n "$tf" ] && new_msg "$tf" "$sz" "$2"; then key_mark "$1" "$3" delivered 0 - "$(msg_digest "$2")"; return 5; fi
    if box_is "$1" "$(<"$2")" || { [ "$last" = "$3" ] && placeholder "$1"; }; then # killed before Enter
      key_mark "$1" "$3" pasted "$sz" "${tf:--}" || return 7
      tm send-keys -t "=ah_$1:" Enter || return 4
      return 0
    fi
    if [ "$st" = pasted ]; then return 6; fi
    box_is "$1" "" || return 6
  fi
  # another key's text may still be in the box, its sender killed before Enter: submit it first, or the two become one message
  if [ -n "$last" ] && [ "$last" != "$3" ] && ! tm show-buffer -b "crss-$1:$last" >/dev/null 2>&1 && ! box_is "$1" ""; then
    tm send-keys -t "=ah_$1:" Enter || return 1
    for _ in $(seq 10); do sleep 0.3; ! box_is "$1" "" || break; done
    box_is "$1" "" || return 1
  fi
  sz=0; [ -z "$4" ] || sz=$(wc -c <"$4") || sz=0
  if box_is "$1" /compact; then # as in submit_text
    [[ $(<"$2") == /compact ]] || return 1
    key_mark "$1" "$3" pasted "$sz" "$4" || return 7
    tm send-keys -t "=ah_$1:" Enter || return 4
    return 0
  fi
  tm load-buffer -b "$b" "$2" || return 1
  key_mark "$1" "$3" pasting "$sz" "$4" || return 7
  buf_enter "$b" "$1" key_mark "$3" pasted "$sz" "$4"
}

caller() { # who runs this: a given name, the caller's conversation id, or the systemd unit
  local by=${CRSS_BY:-${CLAUDE_CODE_SESSION_ID:-}}
  [ -n "$by" ] || { by=$(tail -n1 "${CRSS_CGROUP:-/proc/self/cgroup}" 2>/dev/null || true); by=${by##*/}; [[ $by == *.service ]] || by=; }
  printf '%s\n' "${by//[[:space:]]/ }" # printf: echo would eat a value like -n
}

session_name() { # ID: the crss session that records this conversation id, else ID as given
  local f=''
  [[ ! $1 =~ $UUID ]] || f=$(grep -lxF -- "SID=$1" "$CRSS_STATE"/*.env 2>/dev/null | head -n1 || true)
  f=${f##*/}; f=${f%.env}; printf '%s\n' "${f:-$1}"
}

need_swarm() { command -v "${CRSS_SWARM:-swarm}" >/dev/null 2>&1 || die "$1: swarm CLI not found (set CRSS_SWARM)"; }
swarm_cli() { local sw=${CRSS_SWARM:-swarm}; command -v "$sw" >/dev/null 2>&1 || return 1; "$sw" "$@"; }
swarm_job() { # NAME: a swarm job when no crss session has that name
  [[ -n $1 && $1 != -* ]] || return 1 # an option is not a job name
  # megabytes of JSON: keep it out of bash, whose ${o//} takes minutes on it. -s: empty output is no job either
  swarm_cli ls --json 2>/dev/null | jq -se --arg n "$1" 'length == 1 and (.[0] | type == "array" and any(.[]; .id? == $n))' >/dev/null 2>&1 || return 1
}
swarm_only() { # NAME...: none is a crss session and the first names a swarm job
  local a; for a; do known "$a" 2>/dev/null && return 1; done; swarm_job "$1"
}
swarm_rows() { # JSON NAME...: ls rows for swarm jobs (swarm ls takes no names); 1: a crss session or no job among them, 2: some NAME is no job
  local json=$1 a o rc=0; shift
  for a; do known "$a" 2>/dev/null && return 1; done
  o=$(swarm_cli ls --json 2>/dev/null | jq -c '[.[] | select(.id | IN($ARGS.positional[]))]' --args "$@" 2>/dev/null) || return 1
  [ "${o:-[]}" != '[]' ] || return 1
  if [ -n "$json" ]; then printf '%s\n' "$o"
  else jq -r '.[] | "\(.id)  \(.state // "-")  swarm:\(.lane // "-")  \(.by // "-")"' <<<"$o"; fi || return 3 # a failed write; callers' || turns errexit off here
  for a; do jq -e --arg n "$a" 'any(.[]; .id == $n)' <<<"$o" >/dev/null || { echo "crss: no such session: $a" >&2; rc=2; }; done
  return "$rc"
}

spawn_via_swarm() { # NAME DIR LANE WAIT BRIEF [TASK...]
  local n=$1 dir=$2 lane=${3:-any} wait=$4 brief=$5 body src by
  shift 5
  need_swarm via-swarm
  [[ $lane =~ ^[A-Za-z0-9._-]+$ ]] || die "bad lane: '$lane'" # it lands raw in the brief
  if [ -n "$brief" ]; then body=$(<"$brief"); elif [ $# -gt 0 ]; then body="$*"; else die "via-swarm: give --brief FILE or a task after --"; fi
  [ -n "$body" ] || die "via-swarm: empty task"
  by=$(session_name "$(caller)") # a conversation id does not resolve to a mailbox; its session name does
  src=${by:-claude}; src=${src//[^A-Za-z0-9._-]/-}
  printf 'cwd: %s\nlane: %s\nsource: %s\n\n%s\n' "$dir" "$lane" "$src" "$body" | swarm_cli add /dev/stdin --id "$n" || die "via-swarm: swarm add failed for $n"
  swarm_cli notify add "$n" ${by:+--to "$by"} >/dev/null || echo "crss: via-swarm: wake not registered for $n" >&2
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
      --brief) brief=$2; { [ -r "$brief" ] && readable_file "$brief"; } || die "cannot read $brief"; shift 2 ;;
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
      ! has_tmux "$n"; } || die "$n already exists"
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
        [ "$(git -C "$wtp" rev-parse HEAD)" = "$(git -C "$dir" rev-parse "$base")" ] ||
          [ -n "$(git -C "$wtp" status --porcelain 2>/dev/null)" ] ||
          git -C "$wtp" reset -q --hard "$base" || die "cannot move session/$n to $base"
      else
        [ ! -e "$wtp" ] || die "worktree $wtp already exists; move it aside first"
        git -C "$dir" worktree add -q -B "session/$n" "$wtp" "$base" ||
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

# pid of a live claude holding session id SID under any tmux server (or none): a second copy on the
# same transcript forks the conversation. Session records name the id; kill -0 drops stale ones.
live_sid() { records live-sid "$@"; } # SID [WT]: or of one working inside WT (the recorded id can be old)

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
      records trust "$DIR" || echo "crss: could not pre-trust $DIR; answer the trust dialog"
      first=1; if [ -n "$(transcript_of "$SID")" ]; then first=''; fi
      a=("${ARGS[@]}")
      # NAMES=auto: a bare --remote-control lets Claude title the session (-n would stop that). The
      # flag takes an optional value, so --resume or --session-id must follow it directly.
      # Under --remote-control a session starts without Code Mode, so there -n names it instead.
      if [ -n "$CODE_MODE" ]; then ENVS+=(CLAUDE_CODE_EXPERIMENTAL_CODE_MODE=1); fi
      if [ -n "$CODE_MODE" ] || [ "${CRSS_REMOTE_CONTROL:-1}" != 1 ]; then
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

own_scope() { # sets the caller's scope: stopping a unit must not kill the shared tmux server
  if [ -z "${CRSS_NO_SYSTEMD:-}" ] && command -v systemd-run >/dev/null && [ -S "/run/user/$(id -u)/bus" ]; then
    scope=(systemd-run --user --scope --quiet --collect --)
  fi
}
cmd_up() {
  local n ns cmd scope=() p rc=0 unmarked
  load_ptree
  own_scope
  if [ $# -gt 0 ]; then local a; for a; do need "$a"; done; fi
  ns=$(names "$@") || return 1
  for n in $ns; do
    ( load "$n" ) || { echo "$n: bad env file, skipped" >&2; continue; }
    load "$n"
    unmarked=0
    if [ -n "$REAPED" ]; then # reaped, worktree kept: only an explicit up NAME brings it back
      [ $# -gt 0 ] || continue
      sed_env "$n" '/^REAPED=/d' || die "cannot unmark $n"
      unmarked=1
    fi
    if has_tmux "$n"; then sync_sid "$n"; continue; fi
    p=''
    if [ ${#CMD[@]} -eq 0 ]; then p=$(live_sid "$SID"); fi
    if [ -n "$p" ]; then
      [ "$unmarked" = 0 ] || mark_reaped "$n" || echo "crss: $n: could not restore REAPED" >&2
      echo "$n: not started, claude $p already runs session $SID outside tmux ah_$n" >&2; continue
    fi
    big_transcript_note "$SID"
    cmd="env CRSS_STATE=$(printf %q "$CRSS_STATE") ${CRSS_CONFIG:+CRSS_CONFIG=$(printf %q "$CRSS_CONFIG")} $(printf %q "$SELF") _loop $n"
    # shellcheck disable=SC2086
    # CRSS_TMUX may carry words (default: env -u TMUX tmux)
    if ! "${scope[@]}" $CRSS_TMUX new-session -d -s "ah_$n" -x 220 -y 50 -c "$DIR" "$cmd"; then
      if has_tmux "$n"; then : # another starter won
      else
        [ "$unmarked" = 0 ] || mark_reaped "$n" || echo "crss: $n: could not restore REAPED" >&2
        echo "$n: not started" >&2; rc=1
      fi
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
  if [ -e "$(envf "$n")" ] || [ -L "$(envf "$n")" ] || has_tmux "$n"; then die "$n already exists"; fi
  mapfile -t fs < <(compgen -G "$HOME/.claude/projects/*/$s*.jsonl" || true)
  [ ${#fs[@]} -eq 1 ] || die "adopt: ${#fs[@]} transcripts match $s"
  s=$(basename "${fs[0]}" .jsonl)
  [[ $s =~ $UUID ]] || die "adopt: not a session id: '$s'" # it goes into an env file that is sourced
  x=$(session_name "$s")
  [ "$x" = "$s" ] || die "adopt: $s is already crss session $x"
  x=$(records live | awk -F'\t' -v s="$s" '$2 == s { printf "pid %s (%s) ", $1, $3 }')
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
  local n r st v x s json='' filt=() rows='' rc=0 a b c d e f g all='' hrs=30 tmp='' orows=''
  local by title mark pend=() qsids=() US=$'\x1f'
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
  if [ ${#filt[@]} -gt 0 ]; then
    swarm_rows "$json" "${filt[@]}" || rc=$?
    [ "$rc" = 1 ] || return "$rc"
    rc=0
  fi
  want() { [ ${#filt[@]} -eq 0 ] || [[ " ${filt[*]} " == *" $1 "* ]]; }
  load_ptree # one ps for all rows' cpid lookups
  _load_tmsnap # one list-sessions + one list-panes for all rows
  row() { # NAME DIR BY TITLE MARK: one row, its transcript path and titles still to be looked up; uses st v x SID
    [ -z "${SID:-$x}" ] || qsids+=("${SID:-$x}")
    [ -z "$3" ] || qsids+=("$3")
    local f l=''
    for f in "$1" "$st" "${v:--}" "${SID:-${x:--}}" "${@:2}"; do l+=${f//[[:cntrl:]]/ }$US; done
    pend+=("$l")
  }
  live_row() { # NAME: st v x from its live record
    st='' v='' x=''; r=$(rec "$1")
    [ -z "$r" ] || IFS=$US read -r st v x < <(jq -r '[((.status // "")|tostring), ((.version // "")|tostring), ((.sessionId // "")|tostring)] | map(gsub("[[:cntrl:]]"; " ")) | join("\u001f")' <<<"$r" 2>/dev/null || true)
  }
  for n in $(names); do
    want "$n" || continue
    ( load "$n" ) || { echo "$n: bad env file, skipped" >&2; continue; }
    load "$n"
    if [ -n "${_TMSESS[ah_$n]:-}" ]; then
      live_row "$n"
      if [[ $x =~ $UUID ]] && [ "$x" != "$SID" ]; then sync_sid "$n" "$x"; SID=$x; fi
    else st=down v='' x=''; fi
    mark=${CODE_MODE:+ [code-mode]}; ! pin_note "$n" >/dev/null || mark+=' [pinned]'
    row "$n" "$DIR" "$BY" "$TITLE" "$mark"
  done
  SID=''
  for s in "${_TMLIST[@]}"; do # no env file: send reaches it, restart and reap don't
    case $s in ah_*) n=${s#ah_} ;; *) continue ;; esac
    if ! valid_name "$n" || [ -e "$(envf "$n")" ] || ! want "$n"; then continue; fi
    live_row "$n"
    mark=''; ! pin_note "$n" >/dev/null || mark=' [pinned]'
    row "$n" "${_TMPATH[$s]:--}" '' '' "$mark"
  done
  index_paths "${qsids[@]}"
  for r in "${pend[@]}"; do
    IFS=$US read -r n st v x d by title mark <<<"$r"
    if [ "$st" = shell ]; then st=$(status_of "$n" '' "$st" "$x"); fi
    by=${BYNAMES[${by:--}]:-${TTITLE[${by:--}]:-$by}} # who spawned it: a crss session's NAME, else a transcript title, else the raw value
    rows+="$n	${st:-?}	$v	$x	$d	@$by	${TTITLE[$x]:-$title}	$mark"$'\n'
  done
  [ -z "$all" ] || orows=$(records others "$hrs" "$tmp" "$(cut -f4 <<<"$rows" | tr '\n' ' ')")
  if [ -n "$json" ]; then
    printf '%s' "$rows" | jq -R -s --rawfile o <(printf '%s' "$orows") '(split("\n")[:-1] | map(split("\t") | {name:.[0], status:.[1], version:.[2], sid:.[3], dir:.[4], by:.[5][1:], title:(.[6] // ""), pinned:((.[7] // "") | endswith("[pinned]"))}))
      + ($o | split("\n") | map(select(. != "") | split("\t") | {name:"-", status:.[1], version:"-", sid:.[0], dir:.[5], by:"", title:(.[6] // ""), age:(.[2] | tonumber), entry:.[4], pid:(.[3] | split(":")[0] | tonumber? // null), proc:(.[3] | split(":")[1])}))'
  else
    printf '%s' "${rows//$'\t'/$US}" | while IFS=$US read -r a b c d e _ f g; do printf '%-16s %-5s %-10s %.8s %s %s%s\n' "$a" "$b" "$c" "$d" "$e" "${f:--}" "$g"; done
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
  if [ -f "$(envf "$n")" ] && ! ( load "$n" ) 2>/dev/null; then die "$n: bad env file"; fi
  if has_tmux "$n"; then st=$(status_of "$n"); st=${st:-?}; fi
  t=$(title_of "$n"); echo "$n $(flat "$st") $(flat "${t:--}")"
  # -e keeps the colours, which tell Claude's suggested reply (dim) from something typed
  if [ "$st" != down ]; then tm capture-pane -p -e -S - -t "=ah_$n:" | records pane | { grep -v '^[[:space:]]*$' || true; } | tail -n "$k"; fi
}
# A plain shell for the person at the Mac or phone: what the Desktop app's Terminal panel does for its own sessions
cmd_term() {
  local dir=$PWD run='' title='' close='' n i cmd h host='' scope=() a='' b=''
  while [ $# -gt 0 ]; do case $1 in
    --run) run=1; shift ;;
    --cwd | --title | --close) [ $# -ge 2 ] && [ -n "$2" ] || die "term: $1 needs a value"
      case $1 in --cwd) dir=$2 ;; --title) title=$2 ;; *) close=$2 ;; esac; shift 2 ;;
    --) shift; break ;;
    -*) die "term: unknown option: $1" ;;
    *) break ;;
  esac; done
  if [ -n "$close" ]; then
    [ "$(tm show-options -qv -t "=ah_$close:" @crss_term 2>/dev/null)" = 1 ] || die "term: no open shell named $close"
    tm kill-session -t "=ah_$close" && echo "$close: closed"; return
  fi
  host=${CRSS_TERM_HOST:-"$(id -un)@$(hostname -f 2>/dev/null || hostname)"}
  [[ $host =~ ^[A-Za-z0-9._%+-]+@(\[[0-9A-Fa-f:.]+\]|[A-Za-z0-9._-]+)$ ]] || die "term: bad CRSS_TERM_HOST: $host"
  cmd=${1:-}; [ $# -lt 2 ] || { printf -v cmd '%q ' "$@"; cmd=${cmd% }; } # one argument is a shell line, several are words
  [[ $cmd != *[[:cntrl:]]* ]] || die 'term: CMD must be one line; put a longer script in a file'
  [ -z "$run" ] || [ -n "$cmd" ] || die 'term: --run needs a CMD'
  dir=$(cd "$dir" 2>/dev/null && pwd) || die "term: no such folder: $dir"
  own_scope
  for ((i = 1; ; i++)); do # new-session refuses a taken name, so two callers never share one
    n=term-$i; has_tmux "$n" && continue
    # shellcheck disable=SC2086
    "${scope[@]}" $CRSS_TMUX new-session -d -s "ah_$n" -x 100 -y 30 -c "$dir" 2>/dev/null && break
    has_tmux "$n" || die 'term: tmux could not open a shell'
  done
  tm set-option -t "=ah_$n:" @crss_term 1 || { tm kill-session -t "=ah_$n"; die 'term: tmux could not mark the shell'; }
  if [ -n "$cmd" ]; then
    for ((i = 0; i < 25; i++)); do # wait for the prompt: keys typed before it are drawn twice
      b=$(tm capture-pane -p -t "=ah_$n:" 2>/dev/null) || true; [ -z "${b//[[:space:]]/}" ] || [ "$a" != "$b" ] || break
      a=$b; sleep 0.2
    done
    tm send-keys -t "=ah_$n:" -l -- "$cmd" && { [ -z "$run" ] || tm send-keys -t "=ah_$n:" Enter; } || die "term: $n is open, but the command could not be typed"
  fi
  h="ssh -t $host tmux attach -t ah_$n"
  echo "$n"; echo "$h"
  [ -n "${CRSS_TERM_PUSH:-}" ] || return 0
  read -ra scope <<<"$CRSS_TERM_PUSH"
  [ ${#scope[@]} -gt 0 ] || { echo "crss: term: $n is open, but the push command is empty" >&2; return 1; }
  "${scope[@]}" "$n" "${title:-${cmd:-$n}}" "$h" >/dev/null || { echo "crss: term: $n is open, but ${scope[0]} did not send it" >&2; return 1; }
}
# settled: tmux gone, a dialog open, or idle (or parked) on two polls in a row with the brief sent (its transcript exists)
# suggest NAME [N]: likely next replies, for sessions where Claude Code draws none itself (Haiku, Codex)
cmd_suggest() { # nothing is sent: the caller picks one and uses crss send
  local n=${1:-} k=${2:-3} f='' msg h
  if [ "$*" = --push ]; then case ${CRSS_SUGGEST:-0} in haiku | codex) (suggest_push) >/dev/null 2>&1 || true ;; esac; return 0; fi
  if swarm_only "$n"; then echo "crss: $n is a swarm job: one run, no next reply to suggest" >&2; return 1; fi
  case ${CRSS_SUGGEST:-0} in
    haiku | codex) ;;
    0) echo "crss: suggest is off: set CRSS_SUGGEST=haiku (or codex) in $cfg" >&2; return 2 ;;
    *) echo "crss: bad CRSS_SUGGEST: $CRSS_SUGGEST (haiku, codex or 0)" >&2; return 2 ;;
  esac
  [ "$*" != --check ] || return 0
  h=$(helper suggest-next); [ -n "$h" ] || die "suggest-next not found beside $SELF: run scripts/install.sh --apply"
  [[ $# -ge 1 && $# -le 2 && $k =~ ^[123]$ ]] || { echo "crss: usage: crss suggest NAME [1|2|3] | --check" >&2; return 2; }
  known "$n" || return 2
  if env_ok "$n"; then load "$n"; else SID=$(field "$n" sessionId); fi
  f=$(transcript_of "$SID")
  if [ -n "$f" ]; then
    msg=$(records last "$f") || { echo "crss: $n is in the middle of a turn" >&2; return 1; }
  else # no Claude transcript (Codex, or a session another tool started): what its screen shows
    if ! has_tmux "$n"; then echo "crss: $n is down with nothing to read" >&2; return 1; fi
    msg=$(cmd_peek "$n" 60 | tail -n +2)
  fi
  python3 "$h" -n "$k" --lane "$CRSS_SUGGEST" <<<"$msg"
}
# suggest --push: a Stop hook (async) that sends reply choices for a session the operator is
# talking to from the Claude app, which draws no suggestion. Prints nothing and exits 0 whatever happens.
suggest_push() {
  local in n sid f msg h r=() stamp last
  [[ ${CRSS_SUGGEST_PUSH:-} == *[![:space:]]* ]] || return 0
  [ -n "${CRSS_SUGGEST_PUSH:-}" ] && [ -n "${TMUX_PANE:-}" ] && in=$(cat) && f=$(jf "$in" transcript_path) && [ -f "$f" ] || return 0
  sleep "${CRSS_SUGGEST_WAIT:-10}" # another Stop hook may send the turn on, or a reply may already be there
  n=$(tm display-message -p -t "$TMUX_PANE" '#S'); n=${n#ah_}
  sid=$(jf "$in" session_id) # a one-shot claude started inside the session has its own id
  valid_name "$n" && [ -n "$sid" ] && [ "$sid" = "$(field "$n" sessionId)" ] || return 0
  records open "$f" "${CRSS_SUGGEST_OPEN_MIN:-60}" || return 0
  msg=$(records last "$f") && [ -n "$msg" ] || return 0
  stamp=$CRSS_STATE/$n.suggested; state_file_ok "$stamp" || return 0
  last=$(tail -n 50 "$f" | grep '"type":"assistant"' | tail -n 1 | cksum)
  [ "$last" != "$(cat "$stamp" 2>/dev/null)" ] || return 0 # a turn that stopped twice
  ( umask 077; printf '%s\n' "$last" >"$stamp" ) || return 0
  h=$(helper suggest-next); mapfile -t r < <(python3 "$h" --lane "$CRSS_SUGGEST" <<<"$msg")
  [ "$last" = "$(cat "$stamp")" ] || return 0 # a later turn ended while the model wrote
  read -ra h <<<"$CRSS_SUGGEST_PUSH"; [ ${#h[@]} -gt 0 ] || return 0
  "${h[@]}" "$n" "${r[@]}" # no replies: the command clears what it showed for the last turn
}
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
      if ! has_tmux "$n"; then last[$n]=down; continue; fi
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
  local f; f=$(transcript_of "$1"); [ -n "$f" ] && records usage "$f" 2>/dev/null
}

# Once, shortly before the 1h cache expires, a big idle session is compacted while its cache is warm (reads
# cached, not full price). Run by cmd_up with no names. Knobs CRSS_PRECOMPACT_SWEEP_FROM (3000 s), _TO (3420),
# CRSS_PRECOMPACT_SWEEP_TOKENS (80000; CRSS_PRECOMPACT_TOKENS if only that is set); submits a /compact an earlier
# run left alone in the box, however long idle; skips a pane whose input box is not empty (a draft would be sent with it); off with
# CRSS_NO_PRECOMPACT, CRSS_NO_PRECOMPACT_SWEEP or NAME (or PREFIX*) in CRSS_PRECOMPACT_SKIP. A pin does not skip it. Never waits.
box_is() { # NAME TEXT: the input box (from the last line starting with ❯ down to its closing ─ rule) holds exactly TEXT,
  # ignoring whitespace, NBSP and dim ESC[2m suggestion text; fails closed (no box, no rule, anything else)
  tm capture-pane -p -e -t "=ah_$1:" 2>/dev/null | sed -E $'s/\x1b\\[2m[^\x1b]*//g; s/\x1b\\[[0-9;]*m//g; s/\xc2\xa0/ /g' |
    want=$2 awk '/^❯/ { b = substr($0, length("❯") + 1); on = 1; ok = 0; next } on && /^─/ { on = 0; ok = 1 } on { b = b $0 }
      END { gsub(/[[:space:]]/, "", b); w = ENVIRON["want"]; gsub(/[[:space:]]/, "", w); exit !(ok && b == w) }'
}
box_shows() { # NAME TEXT: box_is, given up to 10 s: a loaded host draws a paste late
  local end=$((SECONDS + 10))
  until box_is "$1" "$2"; do [ "$SECONDS" -lt "$end" ] || return 1; sleep 0.3; done
}
enter_if() { box_is "$1" "$2" && tm send-keys -t "=ah_$1:" Enter; } # NAME TEXT: caller holds paste_lock
paste_cmd() { # NAME /COMMAND: Enter only if the box then holds just it: text typed (or sent) meanwhile must not be submitted with it
  local f rc=0
  f=$(mktemp) && printf %s "$2" >"$f" || return 1
  paste_to "$1" "$f" box_shows "$2" || rc=$?
  rm -f -- "$f"; return "$rc"
}
skips() { # NAME: CRSS_PRECOMPACT_SKIP lists it, by name or PREFIX*
  local p; local -a a
  read -ra a <<<"${CRSS_PRECOMPACT_SKIP:-}"
  # shellcheck disable=SC2053 # unquoted: p may be PREFIX*
  for p in "${a[@]}"; do [[ $1 != $p ]] || return 0; done
  return 1
}
cmd_compact_idle() { # [NAME...]
  local n ns t tok ttl age from to min st
  [ -z "${CRSS_NO_PRECOMPACT:-}${CRSS_NO_PRECOMPACT_SWEEP:-}" ] || return 0
  load_ptree
  from=$(num_env CRSS_PRECOMPACT_SWEEP_FROM "${CRSS_PRECOMPACT_SWEEP_FROM:-3000}") || return 2
  to=$(num_env CRSS_PRECOMPACT_SWEEP_TO "${CRSS_PRECOMPACT_SWEEP_TO:-3420}") || return 2
  min=$(num_env CRSS_PRECOMPACT_SWEEP_TOKENS "${CRSS_PRECOMPACT_SWEEP_TOKENS:-${CRSS_PRECOMPACT_TOKENS:-80000}}") || return 2
  if [ $# -gt 0 ]; then local a; for a; do need "$a"; done; fi
  ns=$(names "$@") || return 1
  for n in $ns; do
    ! skips "$n" || continue
    has_tmux "$n" && st=$(status_of "$n") && [[ $st == @(idle|parked) ]] || continue
    IFS=$'\t' read -r t tok ttl < <(idle_ctx "$(jf "$(rec "$n")" sessionId)") || continue
    [[ $t =~ ^[0-9]{1,15}$ ]] || continue
    age=$(($(date +%s) - 10#$t))
    [ "$age" -ge "$from" ] || continue
    if box_is "$n" /compact; then
      if paste_lock "$n" enter_if "$n" /compact; then echo "$n: submitted the /compact left in its input box"
      else echo "$n: could not submit the /compact in its input box"; fi
      continue
    fi
    if [ "$age" -ge "$to" ] || [ "$st" != idle ]; then continue; fi
    if [ "$tok" -lt "$min" ] || [ "$ttl" = 5m ]; then continue; fi
    box_is "$n" "" || { echo "$n: not compacting: its input box is not empty"; continue; }
    echo "$n: idle $((age / 60))m with a ${tok}-token context: compacting before the cache expires"
    paste_cmd "$n" /compact || echo "$n: /compact not sent (paste failed or the box held more; left as it is)"
  done
  return 0
}

# A session idle past the 1h cache TTL pays full price to rebuild its context on the next message, so a big
# one is compacted before the message goes in (references/troubleshooting.md#compact-or-recycle).
# Off with CRSS_NO_PRECOMPACT=1 or NAME (or PREFIX*) in CRSS_PRECOMPACT_SKIP; CRSS_PRECOMPACT_IDLE (3600 s), _TOKENS (120000), _WAIT (900 s).
# Fail closed: a compact that does not finish refuses the send (exit 2).
precompact() { # NAME FILE-TO-SEND SESSION-ID
  local n=$1 f t tok sz=0 idle=3600 min=120000 wait=900
  [ -z "${CRSS_NO_PRECOMPACT:-}" ] || return 0
  ! skips "$n" || return 0
  idle=$(num_env CRSS_PRECOMPACT_IDLE "${CRSS_PRECOMPACT_IDLE:-3600}") || return 2
  min=$(num_env CRSS_PRECOMPACT_TOKENS "${CRSS_PRECOMPACT_TOKENS:-120000}") || return 2
  wait=$(num_env CRSS_PRECOMPACT_WAIT "${CRSS_PRECOMPACT_WAIT:-900}") || return 2
  [[ $(<"$2") != /* ]] || return 0 # a slash command is not a task: /compact, /clear, /rename run as they are
  f=$(transcript_of "$3"); [ -n "$f" ] || return 0
  IFS=$'\t' read -r t tok _ < <(idle_ctx "$3") || return 0
  [[ $t =~ ^[0-9]{1,15}$ ]] || return 0
  [ $(($(date +%s) - 10#$t)) -ge "$idle" ] && [ "${tok:-0}" -ge "$min" ] || return 0
  echo "crss: $n idle $((($(date +%s) - 10#$t) / 60))m with a ${tok}-token context: compacting first" >&2
  sz=$(wc -c <"$f")
  box_is "$n" "" || { echo "crss: $n: input box is not empty; could not paste /compact; message not sent" >&2; return 2; }
  paste_cmd "$n" /compact || { echo "crss: $n: could not paste /compact; message not sent" >&2; return 2; }
  compacted "$n" "$f" "$sz" "$wait"
}
unstick() { # NAME FILE-TO-SEND SESSION-ID: submit a /compact left alone in the box, whatever the knobs say: the message would be typed onto it
  local n=$1 f sz=0 wait
  [[ $(<"$2") != /compact ]] && box_is "$n" /compact || return 0
  wait=$(num_env CRSS_PRECOMPACT_WAIT "${CRSS_PRECOMPACT_WAIT:-900}") || return 2
  f=$(transcript_of "$3"); [ -z "$f" ] || sz=$(wc -c <"$f")
  echo "crss: $n: submitting the /compact left in its input box first" >&2
  paste_lock "$n" enter_if "$n" /compact || box_is "$n" "" || { echo "crss: $n: could not submit the /compact in its input box; message not sent" >&2; return 2; }
  if [ -n "$f" ]; then compacted "$n" "$f" "$sz" "$wait"; else box_shows "$n" ""; fi
}
compacted() { # NAME TRANSCRIPT BYTES-BEFORE SECONDS: wait for the compact to finish
  local n=$1 t
  for _ in $(seq "$4"); do # parked: idle but for a background command, which may run for hours
    t=$(tail -c +$(($3 + 1)) "$2")
    if [[ $t == *'"subtype":"compact_boundary"'* && $(status_of "$n") == @(idle|parked) ]]; then return 0; fi
    [[ $t != *'"content":"<local-command-stderr>'* ]] || break # it failed: no boundary will come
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
  [ -z "${key:-}" ] || [[ ${4:-} == delivered || ${4:-} == queued ]] || return 0 # with --key the sender retries: an open row would deliver it twice
  [ -z "${CRSS_NO_BUS_MIRROR:-}" ] && [[ ${3##*/} != mailbox-watch-* ]] && command -v bus >/dev/null 2>&1 || return 0
  [[ ! $(<"$2") =~ ^/[A-Za-z0-9:_-]+([[:space:]]|$) ]] && ! watcher_send || return 0
  mailbox_registered "$1" && route=registered
  s=$(session_name "${BUS_SENDER:-${CRSS_NAME:-$(caller)}}") # the recipient replies to a session name
  [ -x "$helper" ] || helper=$helper.py
  BUS_SENDER=${s:-crss} python3 "$helper" "$route" "$1" "${4:-refused}" "$3" <"$2" >/dev/null || return 0
}

# The mailbox watcher delivers an owner's unread bus rows in one message, so a routine send from a session (or a
# swarm notice, whose caller posted the row) waits there as the unacked mirror row instead of waking NAME now.
routine() { # NAME MESSAGE-FILE SESSION-ID [--file PATH]: true when the watcher can carry this message
  local t p f=${CRSS_MAILBOX_OWNERS:-$HOME/.config/agent-host/mailbox-owners.json}
  local c=${CRSS_MAILBOX_CURSORS:-$HOME/.local/state/agent-host-mailbox-watch/cursors.json}
  [ -n "${CLAUDE_CODE_SESSION_ID:-}${CRSS_NO_BUS_MIRROR:-}" ] || return 1 # a timer or the operator's terminal
  [[ ${4##*/} != mailbox-watch-* ]] && ! watcher_send || return 1
  t=$(<"$2"); t=${t%"${t##*[![:space:]]}"}
  [[ ! $t =~ ^(/[A-Za-z0-9:_-]+([[:space:]]|$)|BLOCKER|QUESTION) && $t != *'?' ]] || return 1
  [ -n "$(transcript_of "$3")" ] || return 1 # a new session's kickoff
  [ -n "${CRSS_NO_BUS_MIRROR:-}" ] || [ "$(session_name "${BUS_SENDER:-${CRSS_NAME:-$(caller)}}")" != "$1" ] || return 1 # a self-wake
  [ -r "$f" ] && [ ! -e "${CRSS_MAILBOX_PAUSED:-$HOME/.local/state/agent-host-mailbox-watch/paused}/$1" ] || return 1
  while IFS= read -r p; do # shellcheck disable=SC2053 # p is a pattern
    [[ $1 != $p ]] || return 1
  done < <(jq -r '.ignore[]?' "$f" 2>/dev/null)
  if mailbox_registered "$1"; then # a relay entry is woken for a few kinds only, a note not among them
    jq -e --arg n "$1" 'any(.mailboxes[]?; type == "object" and .mailbox == $n and (has("relay") | not))' "$f" >/dev/null 2>&1
  else # the watcher also carries the sessions it took on itself, while the registry has its "unregistered" template
    jq -e --arg n "$1" --slurpfile r "$f" '$r[0].unregistered and ($r[0].aliases[$n]? | not) and any(.implicit[]?; . == $n)
      and .mailboxes[$n].implicit_session == "ah_" + $n' "$c" >/dev/null 2>&1
  fi
}

hold() { # NAME MESSAGE-FILE [--file PATH]: caller holds paste_lock; 1 when no unacked row could be left
  local s out helper=${SELF%/*}/bus-audit posted=0 tf sz=0
  [ -z "${key:-}" ] || [[ $(key_row "$1" "$key") != *$'\theld\t'* ]] || return 0 # a retry leaves no second row
  if [ -z "${CRSS_NO_BUS_MIRROR:-}" ]; then
    command -v bus >/dev/null 2>&1 || return 1
    s=$(session_name "${BUS_SENDER:-${CRSS_NAME:-$(caller)}}")
    [ -x "$helper" ] || helper=$helper.py
    out=$(BUS_SENDER=${s:-crss} python3 "$helper" registered "$1" held "${3:-}" <"$2" 2>&1 >/dev/null) || return 1
    [[ $out == *'left unread'* && $out != *'not acked'* ]] || return 1
    posted=1
  fi
  if [ -n "${key:-}" ]; then
    tf=$(transcript_of "$(jf "$(rec "$1")" sessionId)")
    [ -z "$tf" ] || sz=$(wc -c <"$tf") || sz=0
    key_mark "$1" "$key" held "$sz" "${tf:--}" "$(msg_digest "$2")" || {
      [ "$posted" = 0 ] || return 3 # the row is already unread: do not paste it as well
      return 1
    }
  fi
}

owner_hint() { # NAME MESSAGE-FILE: one line when an open ask about this has another owner; the send goes on either way
  local s bin=${SELF%/*}/whoowns
  [ -x "$bin" ] && [[ ! $(<"$2") =~ ^/[A-Za-z0-9:_-]+([[:space:]]|$) ]] && ! watcher_send || return 0
  s=$(session_name "${BUS_SENDER:-${CRSS_NAME:-$(caller)}}")
  BUS_SENDER=$s CRSS_STATE=$CRSS_STATE timeout -k 1 3 "$bin" --hint "$1" <"$2" >&2 2>/dev/null || true
}

cmd_send() { # exit 0 delivered or queued, 1 UNVERIFIED, 2 refused
  local n=${1:-} argc=$# f='' key='' before tmp want='' title0='' r s sid0 tf='' sz=0 cw='' rc=0 deadline how kp=0 urgent=${CRSS_SEND_NOW:-} pf=("${@:2}")
  local -a sw=("$n")
  while [ ${#pf[@]} -gt 0 ]; do
    case ${pf[0]} in
      --key) kp=1; sw+=("${pf[@]:0:2}"); pf=("${pf[@]:2}") ;;
      --file|--expect-identity) sw+=("${pf[@]:0:2}"); pf=("${pf[@]:2}") ;;
      --now) pf=("${pf[@]:1}") ;;
      *) sw+=("${pf[@]}"); break ;;
    esac
  done
  if [ "$kp" = 0 ] && swarm_only "$n"; then
    swarm_cli send "${sw[@]}"; return # --now is ours, not swarm's
  fi
  [ $# -gt 0 ] || { known "$n"; return 2; }
  shift
  [ "${1:-}" != --now ] || { urgent=1; shift; }
  while [ $# -gt 0 ]; do
    case $1 in
      --file)
        [ $# -ge 2 ] || { echo "crss: send: --file needs a value" >&2; return 2; }
        f=$2; shift 2 ;;
      --key)
        [[ ${2:-} =~ ^[A-Za-z0-9._:-]{1,200}$ ]] || { echo "crss: send: --key needs a value of letters, digits and . _ : -" >&2; return 2; }
        key=$2; shift 2 ;;
      --expect-identity)
        [ $# -ge 2 ] || { echo "crss: send: --expect-identity needs a value" >&2; return 2; }
        shift 2 ;; # legacy callers
      --now) urgent=1; shift ;;
      *) break ;;
    esac
  done
  [ -n "$f" ] || [ $# -gt 0 ] || { echo "crss: usage: crss send NAME (TEXT... | --file F)" >&2; return 2; }
  [ -z "$f" ] || [ $# -eq 0 ] || { echo "crss: send: --file takes no TEXT" >&2; return 2; }
  # `send NAME --help` is a caller looking for usage, not a message: typing it would wake the session for nothing
  case "$argc:$*" in 2:--help | 2:-h) echo "crss: usage: crss send NAME (TEXT... | --file F); nothing sent" >&2; return 2 ;; esac
  [ -z "$f" ] || { [ -r "$f" ] && readable_file "$f"; } || { echo "crss: cannot read $f" >&2; return 2; }
  tmp=$(mktemp); trap 'rm -f "$tmp"' RETURN
  if [ -n "$f" ]; then cat -- "$f" >"$tmp" || { echo "crss: cannot read $f" >&2; return 2; }; else printf '%s' "$*" >"$tmp"; fi
  [ -s "$tmp" ] || { echo "crss: empty message; nothing sent" >&2; return 2; }
  if { ! valid_name "$n" || ! has_tmux "$n"; } && s=$(resolve_name "$n"); then
    if [ "$s" = "$(mailbox_successor "$n" || true)" ]; then echo "crss: $n is retired, sent to $s" >&2
    else echo "crss: $n is $s now, sent there" >&2; fi
    n=$s
  fi
  known "$n" || { bus_mirror "$n" "$tmp" "$f"; return 2; }
  if [ -n "$key" ] && [[ $(key_row "$n" "$key") == *$'\tdelivered\t'* ]]; then
    if key_body_differs "$n" "$key" "$tmp"; then
      echo "crss: $n: key $key already delivered a different message; nothing sent" >&2; return 2
    fi
    echo "already delivered (key $key)"; return 0
  fi
  if [[ $(<"$tmp") =~ ^/(clear|reset|new)([[:space:]]|$) ]] && s=$(pin_note "$n"); then echo "crss: $n: /${BASH_REMATCH[1]} not sent: $s" >&2; return 2; fi
  has_tmux "$n" || { bus_mirror "$n" "$tmp" "$f"; echo "crss: $n is down (crss up $n)" >&2; return 2; }
  r=$(rec "$n"); before=$(status_of "$n" "$r"); sid0=$(jf "$r" sessionId)
  # no record means claude is starting or backing off: the text would sit in the terminal for the next launch
  [ -n "$before" ] || { bus_mirror "$n" "$tmp" "$f"; echo "crss: $n has no live claude yet; retry shortly" >&2; return 2; }
  if [ -n "$key" ] && [[ $(key_row "$n" "$key") == *$'\theld\t'* ]] && key_body_differs "$n" "$key" "$tmp"; then
    echo "crss: $n: key $key already holds a different message; nothing sent" >&2; return 2
  fi
  if { [ "$urgent" != 1 ] && [ -n "$key" ] && [[ $(key_row "$n" "$key") == *$'\theld\t'* ]] && routine "$n" "$tmp" "$sid0" "$f"; } ||
    { [ "$urgent" != 1 ] && { [ -z "$key" ] || [ -z "$(key_row "$n" "$key")" ]; } && routine "$n" "$tmp" "$sid0" "$f"; }; then
    rc=0; paste_lock "$n" hold "$n" "$tmp" "$f" || rc=$?
    if [ "$rc" -eq 0 ] || [ "$rc" -eq 3 ]; then
      [ "$rc" -ne 3 ] || echo "crss: $n: key $key could not be recorded; this held row will not be de-duplicated" >&2
      # a caller that posted its own row must not ack it: this exit keeps it unread
      [ -z "${CRSS_NO_BUS_MIRROR:-}" ] || { echo "UNVERIFIED: held"; return 1; }
      echo "held: goes with the next wake"; return 0
    fi
  fi
  # a dialog is open: pasted text and Enter would answer it
  [ "$before" = waiting ] && { bus_mirror "$n" "$tmp" "$f"; echo "crss: $n is waiting on a dialog; look at the pane" >&2; return 2; }
  # a retried key may have its text in the box already, which compaction would refuse
  if [[ $before == @(idle|parked) ]] && { [ -z "$key" ] || [ -z "$(key_row "$n" "$key")" ]; }; then
    unstick "$n" "$tmp" "$sid0" || { bus_mirror "$n" "$tmp" "$f"; return 2; }
  fi
  [ "$before" != idle ] || { [ -n "$key" ] && [ -n "$(key_row "$n" "$key")" ]; } || precompact "$n" "$tmp" "$sid0" || { bus_mirror "$n" "$tmp" "$f"; return 2; }
  tf=$(transcript_of "$sid0"); [ -z "$tf" ] || sz=$(wc -c <"$tf") # transcript size before the paste
  if [[ $(<"$tmp") =~ ^(/[A-Za-z0-9:_-]+)([[:space:]]|$) ]]; then cw=${BASH_REMATCH[1]}; fi
  # /rename T and /clear run inside the TUI and never make the session busy: confirm them by the
  # title (trimmed, as Claude stores it) or by the new session id
  if [[ $(<"$tmp") == '/rename '?* ]]; then
    want=$(<"$tmp"); want=${want#/rename }; want=${want#"${want%%[![:space:]]*}"}; want=${want%"${want##*[![:space:]]}"}
    title0=$(title_of "$n" "$sid0" 2>/dev/null || true)
  fi
  how=(submit_text "$n" "$tmp"); [ -z "$key" ] || how=(submit_keyed "$n" "$tmp" "$key" "$tf")
  if paste_lock "$n" "${how[@]}"; then :; else
    rc=$?
    if [ "$rc" -eq 5 ]; then
      if key_body_differs "$n" "$key" "$tmp"; then
        echo "crss: $n: key $key already delivered a different message; nothing sent" >&2; return 2
      fi
      echo "already delivered (key $key)"; return 0
    fi
    if [ "$rc" -eq 6 ]; then echo "UNVERIFIED: already pasted (key $key), not pasted again"; return 1; fi
    bus_mirror "$n" "$tmp" "$f"
    if [ "$rc" -eq 1 ]; then echo "crss: $n: could not paste the message; nothing sent" >&2
    elif [ "$rc" -eq 7 ]; then echo "crss: $n: could not record the key (it needs flock and a writable state folder); not sent" >&2
    elif [ "$rc" -eq 4 ]; then echo "crss: $n: could not press Enter; message is in the input box, not sent" >&2
    else echo "crss: $n: pasted the message but could not press Enter; it is in the input box, not sent" >&2
    fi
    return 2
  fi
  [ -z "$key" ] || { IFS=$'\t' read -r _ _ sz tf _ < <(key_row "$n" "$key") || true; [ "$tf" != - ] || tf=''; } # as measured under the lock
  acked() { [ -z "$key" ] || key_mark "$n" "$key" delivered 0 - "$(msg_digest "$tmp")" || true; bus_mirror "$n" "$tmp" "$f" "${1:-delivered}"; owner_hint "$n" "$tmp"; } # only once delivery is seen: an acked row is never re-delivered
  [ -n "$key" ] || case $before in busy | shell) acked queued; echo "queued (session $before)"; return 0 ;; esac
  # title_of reads the env file's id, stale after an in-TUI /clear; a broken env file must not fail a send that already pasted
  follow() { [ ! -f "$(envf "$n")" ] || ! ( load "$n" ) 2>/dev/null || sync_sid "$n" "$1"; }
  follow "$sid0"
  deadline=$((SECONDS + 10)) # a fixed give-up time: 40 polls also cost the work each one does, which a loaded host doubles
  while [ "$SECONDS" -lt "$deadline" ]; do
    r=$(rec "$n"); s=$(jf "$r" sessionId)
    # a parked session already reads shell: it took the message once it stops being parked
    # with a key only the message itself counts: a session can be busy with something else while the text sits in the box
    [ -n "$key" ] || case $(if [ "$before" = parked ]; then status_of "$n" "$r"; else jf "$r" status; fi) in busy | shell) acked; echo delivered; return 0 ;; esac
    if [ -n "$s" ] && [ "$s" != "$sid0" ]; then
      follow "$s"
      [ -n "$key" ] && [ -z "$cw" ] || { acked; echo delivered; return 0; }
      sid0=$s tf=$(transcript_of "$s") sz=0 # a new conversation does not show that the message arrived
    fi
    if [ -n "$want" ] && [ "$(title_of "$n" "$s" 2>/dev/null || true)" = "$want" ] &&
      { [ "$title0" != "$want" ] || { [ -n "$tf" ] && new_title "$tf" "$sz" "$want"; }; }; then acked; echo delivered; return 0; fi
    [ -z "$cw$key" ] || [ -n "$tf" ] || tf=$(transcript_of "$s") # no transcript before the paste: a file found now is all new
    if [ -n "$tf" ]; then
      if [ -n "$cw" ] && local_cmd "$tf" "$sz" "$cw"; then acked; return 0; fi
      if new_msg "$tf" "$sz" "$tmp"; then
        case $before in busy | shell) acked queued; echo "queued (session $before)" ;; *) acked; echo delivered ;; esac
        return 0
      fi
    fi
    sleep 0.25
  done
  bus_mirror "$n" "$tmp" "$f" unverified
  echo "UNVERIFIED: status stayed $(flat "$before")"; return 1
}

restart1() { # NAME WAIT
  local n=$1 old p k=0
  has_tmux "$n" || { ( cmd_up "$n" ); return; } # subshell: cmd_up's process snapshot would go stale here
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
  old=$(cpid "$n")
  box_is "$n" "" || { echo "$n: skipped, input box is not empty"; return 0; }
  paste_cmd "$n" /exit || { echo "$n: could not send /exit" >&2; return 2; }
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
  local w='' ns=() a n p rc=0
  for a in "$@"; do
    case $a in
      --wait-idle) w=1 ;;
      --all) mapfile -t ns < <(for n in $(names); do
          if grep -qs '^REAPED=' "$(envf "$n")"; then continue; fi
          if p=$(pin_note "$n"); then echo "$n: skipped, $p" >&2; else echo "$n"; fi
        done) ;;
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

kept() { echo "kept $1: $2"; return 1; } # WHAT REASON: the one line a refusal prints
in_trunk() { # WT REV: REV is in the repository's local main (or, without one, master)
  local b
  for b in main master; do
    git -C "$1" show-ref --verify --quiet "refs/heads/$b" || continue
    git -C "$1" merge-base --is-ancestor "$2" "$b" 2>/dev/null; return
  done
  return 1
}
review_branch() { # WT: its branch names a review job, whose kept branch makes a clean worktree safe to remove
  local b
  b=$(git -C "$1" symbolic-ref -q --short HEAD 2>/dev/null) || return 1
  case ${b##*/} in rv-*) return 0 ;; esac
  return 1
}
unpushed() { # WT: HEAD has commits no remote holds (without a remote: not in local main/master); 2 git log failed
  local s
  s=$(git -C "$1" log HEAD --not --remotes --oneline) || return 2
  [ -n "$s" ] || return 1
  [ -n "$(git -C "$1" remote 2>/dev/null)" ] || ! in_trunk "$1" HEAD
}
# archive a worktree's ignored files, then remove the worktree without --force; its branch stays.
# PATH_FORM leaves out folders a rebuild restores.
archive_and_remove() { # WT NAME [PATH_FORM]
  local td rc=0
  td=$(mktemp -d) || kept "$1" 'no temp file' || return 1
  remove_worktree "$td" "$@" || rc=$?
  rm -rf -- "$td"; return "$rc"
}
submodules_clean() { # WT LIST-FILE: fill LIST-FILE with initialized submodules (NUL-ended); 1 with a kept line when one has work of its own
  local wt=$1 sl=$2 sub s c cks held
  git -C "$wt" submodule foreach --recursive --quiet 'printf "%s\0" "$displaypath"' >"$sl" 2>/dev/null || {
    # a submodule path with no .gitmodules entry fails the listing: go on only when no submodule folder holds anything
    git -C "$wt" ls-files -s -z >"$sl" || kept "$wt" 'could not list submodules' || return 1
    while IFS= read -r -d '' s; do
      [[ $s == 160000\ * ]] || continue
      sub=${s#*$'\t'}
      [ -e "$wt/$sub" ] || [ -L "$wt/$sub" ] || continue
      c=$(ls -A -- "$wt/$sub") && [ -z "$c" ] || kept "$wt" "could not list submodules, and $sub is not empty" || return 1
    done <"$sl"
    : >"$sl"
  }
  while IFS= read -r -d '' sub; do
    s=$(git -C "$wt/$sub" status --porcelain --ignored && git -C "$wt/$sub" stash list) &&
      cks=$(git -C "$wt/$sub" rev-parse HEAD && git -C "$wt/$sub" for-each-ref --format='%(objectname)' refs/heads) ||
      kept "$wt" "could not check submodule $sub" || return 1
    [ -z "$s" ] || kept "$wt" "submodule $sub has work of its own" || return 1
    while IFS= read -r c; do
      held=$(git -C "$wt/$sub" for-each-ref --contains "$c" --format='%(refname)' refs/remotes refs/tags) || kept "$wt" "could not check submodule $sub" || return 1
      [ -n "$held" ] || kept "$wt" "submodule $sub has work of its own" || return 1
    done <<<"$cks"
  done <"$sl"
}
remove_worktree() { # TEMP-DIR WT NAME [PATH_FORM]: archive_and_remove's body
  local td=$1 wt=$2 n=$3 ig=$1/ignored a sz tmp='' gd f s rmflags=()
  # git worktree remove cannot remove a worktree with initialized submodules without --force; check
  # before archiving that none of them has work of its own, so a kept worktree never gains an archive
  submodules_clean "$wt" "$td/subs" || return 1
  # git worktree remove deletes ignored files (an artifacts/ folder was lost this way): archive them first
  git -C "$wt" ls-files -z -o -i --exclude-standard >"$ig" || kept "$wt" 'could not list ignored files' || return 1
  if [ -n "${4:-}" ]; then
    while IFS= read -r -d '' f; do
      case /$f/ in */\.venv/* | */node_modules/* | */__pycache__/* | */.pytest_cache/*) continue ;; esac
      printf '%s\0' "$f"
    done <"$ig" >"$ig.kept" && mv -f -- "$ig.kept" "$ig" || kept "$wt" 'no temp file' || return 1
  fi
  if [ -s "$ig" ]; then
    sz=$(cd -- "$wt" && xargs -0 -a "$ig" stat -c %s -- | awk '{s+=$1} END {print s+0}') || sz=''
    a=$HOME/backups/reaped-worktree-ignored/$n-$(date -u +%Y%m%dT%H%M%SZ).tgz
    if [ -n "$sz" ] && [ "$sz" -le 2147483648 ] && mkdir -p -- "${a%/*}" &&
      tmp=$(mktemp "${a%/*}/.$n.XXXXXX.tgz") &&
      ( umask 077; tar -C "$wt" --null -T "$ig" -czf "$tmp" ) &&
      chmod 600 -- "$tmp" && ln -T -- "$tmp" "$a"; then # ln, not mv: never over another archive
      rm -f -- "$tmp"; echo "archived ignored files to $a"
    else
      [ -z "$tmp" ] || rm -f -- "$tmp"
      kept "$wt" 'ignored files over 2 GB or not archived' || return 1
    fi
  fi
  gd=$(git -C "$wt" rev-parse --path-format=absolute --git-common-dir) || kept "$wt" 'could not find its repository' || return 1
  if [ -s "$td/subs" ]; then
    s=$(git -C "$wt" status --porcelain --ignore-submodules=none) && [ -z "$s" ] || kept "$wt" 'changed while it was archived' || return 1 # --force skips git's own check
    rmflags=(--force)
  fi
  git -C "$gd" worktree remove "${rmflags[@]}" -- "$wt" || kept "$wt" 'could not remove worktree' || return 1
  echo "removed $wt (branch kept)"
}

# the one way a session and its worktree go away (crss reap, crss gc); caller has run load.
# Returns 1 with a "kept" line, the env file still there and marked, when the worktree stays
reap_session() { # NAME
  local n=$1 p s
  # stop the session before looking at its worktree: a running claude could still write files that the
  # removal deletes. The env file stays, marked so the timer does not restart it, until the worktree is
  # gone: a kept worktree must stay reapable
  sync_sid "$n"; p=$(cpid "$n")
  [ -n "$REAPED" ] || mark_reaped "$n" || kept "$n" 'cannot write its state file' || return 1
  if [ -n "$WT" ] && [ -d "$WT" ]; then
    tm kill-session -t "=ah_$n" 2>/dev/null || true
    if [ -n "$p" ]; then
      for _ in $(seq 40); do kill -0 "$p" 2>/dev/null || break; sleep 0.25; done
      ! kill -0 "$p" 2>/dev/null || kept "$WT" "claude $p is still running" || return 1
    fi
    p=$(live_sid "$SID" "$WT") || kept "$WT" 'could not look for a running claude' || return 1
    [ -z "$p" ] || kept "$WT" "claude $p is still running" || return 1
    s=$(git -C "$WT" status --porcelain) || kept "$WT" 'git status failed' || return 1
    [ -z "$s" ] || kept "$WT" 'uncommitted or untracked files' || return 1
    s=0; unpushed "$WT" || s=$?
    case $s in
      0) kept "$WT" 'commits not on any remote' || return 1 ;;
      2) kept "$WT" 'git log failed' || return 1 ;;
    esac
    archive_and_remove "$WT" "$n" || return 1
  fi
  rm_env "$n" "$(envf "$n")" "$CRSS_STATE/$n.brief" "$CRSS_STATE/$n.suggested" "$CRSS_STATE/.$n.sent" || echo "crss: $n: could not remove its state files" >&2
  tm kill-session -t "=ah_$n" 2>/dev/null || true
}

# reap a linked worktree made outside crss, by its absolute top path. Every refusal is one
# "kept PATH: reason" line (cmd_reap exits 0, as for a session); --force skips no check.
reap_path() { # PATH
  local arg=$1 p top first='' cur='' found=0 locked=0 gd s head safe=0 d c n f w line own
  p=$(readlink -f -- "$arg" 2>/dev/null) || kept "$arg" "cannot resolve path" || return 1
  [ -d "$p" ] || kept "$p" "not a directory" || return 1
  top=$(git -C "$p" rev-parse --show-toplevel 2>/dev/null) || kept "$p" "not a git worktree" || return 1
  top=$(readlink -f -- "$top") || top=''
  if [ "$top" != "$p" ]; then kept "$p" "not the top of a worktree${top:+ (top is $top)}"; return; fi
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
  [ "$found" = 1 ] || kept "$p" "not a linked worktree in git worktree list" || return 1
  [ "$p" != "$first" ] || kept "$p" "main checkout, not a linked worktree" || return 1
  # a crss session owns it in any state: hand it to the session form, which also marks and drops the env file.
  # An env file that does not load, or gives a relative folder, may be the owner's: keep the worktree
  for f in "$CRSS_STATE"/*.env; do
    [ -e "$f" ] || [ -L "$f" ] || continue
    n=${f##*/}; n=${n%.env}
    valid_name "$n" || continue
    own=$(load "$n" >/dev/null 2>&1 && printf 'ok\n%s\n%s\n' "$WT" "$DIR") || own=''
    [[ $own == ok* ]] || kept "$p" "cannot read the env file of session $n, which may own it" || return 1
    while IFS= read -r w; do
      case $w in
        '') ;;
        /*) if [ "$(readlink -f -- "$w" 2>/dev/null)" = "$p" ]; then kept "$p" "owned by session $n; reap $n"; return; fi ;;
        *) kept "$p" "session $n has a relative folder, $w, and may own it"; return ;;
      esac
    done <<<"${own#ok}"
  done
  [ "$locked" = 0 ] || kept "$p" "locked worktree" || return 1
  gd=$(git -C "$p" rev-parse --path-format=absolute --git-dir 2>/dev/null) || kept "$p" "cannot find its git folder" || return 1
  for d in MERGE_HEAD CHERRY_PICK_HEAD REVERT_HEAD BISECT_LOG rebase-merge rebase-apply sequencer; do
    [ ! -e "$gd/$d" ] || kept "$p" "git operation in progress ($d)" || return 1
  done
  for d in /proc/[0-9]*; do
    c=$(readlink -- "$d/cwd" 2>/dev/null) || continue
    case $c in "$p" | "$p"/*) kept "$p" "in use as cwd by pid ${d#/proc/}"; return ;; esac
  done
  c=$(live_sid '' "$p") || kept "$p" "could not look for a running claude" || return 1
  [ -z "$c" ] || kept "$p" "claude $c is still running" || return 1
  s=$(git -C "$p" status --porcelain) || kept "$p" "git status failed" || return 1
  [ -z "$s" ] || kept "$p" "uncommitted or untracked files" || return 1
  head=$(git -C "$p" rev-parse HEAD 2>/dev/null) || kept "$p" "cannot read HEAD" || return 1
  if in_trunk "$p" "$head"; then safe=1; fi
  if [ "$safe" = 0 ] && [ -n "$(git -C "$p" for-each-ref --contains "$head" --format='%(refname)' refs/remotes 2>/dev/null)" ]; then safe=1; fi
  # A finished review job's worktree is clean and has no running claude; its branch is kept below, so
  # local-only review commits stay reachable and the folder can go without a manual cleanup.
  if [ "$safe" = 0 ] && review_branch "$p"; then safe=1; fi
  [ "$safe" = 1 ] || kept "$p" "HEAD is not on main/master or a remote branch" || return 1
  n=${p##*/}-$(printf %s "$p" | cksum | cut -d' ' -f1) # folders of the same name must not share an archive
  archive_and_remove "$p" "$n" path
}

pin_edit() { # NAME [ROW]: under one lock, drop NAME's own row and add ROW; 1 when it had none
  mkdir -p "$(dirname "$CRSS_PINNED")" "$CRSS_STATE"
  state_file_ok "$CRSS_STATE/.pinned.lock" || { echo "crss: pin: $CRSS_STATE/.pinned.lock is not a regular file" >&2; return 2; }
  ( flock -w 10 9 || { echo "crss: pin: $CRSS_PINNED is locked" >&2; exit 3; }
    had=1; t=$(mktemp "$CRSS_PINNED.XXXXXX") || exit 2
    [ ! -e "$CRSS_PINNED" ] || awk -F'\t' -v n="$1" '$1 != n' "$CRSS_PINNED" >"$t" || { rm -f -- "$t"; exit 2; }
    [ ! -e "$CRSS_PINNED" ] || cmp -s -- "$t" "$CRSS_PINNED" || had=0
    [ -z "${2:-}" ] || printf '%s\n' "$2" >>"$t"
    mv -f -- "$t" "$CRSS_PINNED" || exit 2
    exit $had ) 9>"$CRSS_STATE/.pinned.lock"
}
pin_name() { valid_name "${1%\*}" || die "bad name: '$1'"; }
cmd_pin() {
  local n='' why='' who
  while [ $# -gt 0 ]; do
    case $1 in
      --why) [ $# -ge 2 ] || die "pin: --why needs a value"; why=$2; shift 2 ;;
      -*) die "pin: unknown option: $1" ;;
      *) [ -z "$n" ] || die "pin: unexpected argument: $1"; n=$1; shift ;;
    esac
  done
  if [ -z "$n" ]; then [ ! -e "$CRSS_PINNED" ] || cat -- "$CRSS_PINNED"; return; fi
  pin_name "$n"
  [[ $n == *\* ]] || known "$n" || return 2
  who=$(session_name "${CRSS_NAME:-$(caller)}")
  rc=0; pin_edit "$n" "$n"$'\t'"$(flat "${who:-${USER:-unknown}}")"$'\t'"$(date '+%F %H:%M %Z')"$'\t'"$(flat "$why")" || rc=$?
  if [ "$rc" -eq 3 ]; then exit 3; fi
  [ "$rc" -le 1 ] || die "pin: could not write $CRSS_PINNED"
  echo "$n: pinned"
}
cmd_unpin() {
  local rc=0 p
  [ $# -eq 1 ] || die "unpin: usage: crss unpin NAME|'PREFIX*'"
  pin_name "$1"; pin_edit "$1" || rc=$?
  [ "$rc" -eq 3 ] && exit 3
  [ $rc -ne 0 ] || echo "$1: unpinned"
  [ $rc -le 1 ] || die "unpin: could not write $CRSS_PINNED"
  if p=$(pin_note "$1"); then echo "crss: $1: still $p" >&2; return 1; fi
  [ $rc -eq 0 ] || die "$1 is not pinned"
}

cmd_reap() {
  case ${1:-} in -*) die "reap: unknown option: $1" ;; esac # before it is taken as a NAME and looked up
  local n=${1:-} force='' unpin='' p why='operator: crss reap'
  shift || true
  while [ $# -gt 0 ]; do
    case $1 in
      --force) force=1; shift ;;
      --unpin) unpin=1; shift ;;
      --why) [ $# -ge 2 ] && [ -n "$2" ] || die "reap: --why needs a value"; why=$2; shift 2 ;;
      -*) die "reap: unknown option: $1" ;;
      *) die "reap: unexpected argument: $1" ;;
    esac
  done
  [ -n "$n" ] || die "reap: usage: crss reap NAME|PATH [--force] [--unpin] [--why TEXT]"
  if [[ $n == /* ]]; then reap_path "$n" || true; return 0; fi
  if swarm_only "$n"; then swarm_cli reap "$n" --why "$why"; return; fi
  need "$n"
  ( load "$n" ) 2>/dev/null || die "$n: bad env file, nothing reaped"
  load "$n"
  if [ -z "$unpin" ] && p=$(pin_note "$n"); then die "$n: not reaped: $p, or crss reap $n --unpin"; fi # --force does not skip it
  if working "$n" && [ -z "$force" ]; then die "$n is busy (use --force)"; fi
  reap_session "$n" || return 0 # kept is not an error: reap again later
  echo "$n: reaped"
  if [ -n "$unpin" ] && [ -e "$CRSS_PINNED" ]; then rc=0; pin_edit "$n" || rc=$?; if [ "$rc" -eq 3 ]; then exit 3; fi; [ "$rc" -le 1 ] || die "reap: could not write $CRSS_PINNED"; fi # only now; a PREFIX* row stays for its other sessions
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
  local w=${1:-}
  [ -n "$w" ] || { echo 'no worktree'; return 0; }
  [ -d "$w" ] || { echo 'missing'; return 0; }
  git -C "$w" rev-parse --is-inside-work-tree >/dev/null 2>&1 || { echo 'not git'; return 0; }
  [ -z "$(git -C "$w" status --porcelain 2>/dev/null)" ] || { echo 'dirty'; return 0; }
  if unpushed "$w" 2>/dev/null; then echo 'unpushed'; return 0; fi
  echo 'clean'
}

# A down session is not garbage: crss up revives every unmarked state file with no tmux session. The crss-up
# unit calls gc after up, so there it reaps only sessions crss reap marked but kept, once past --days with a
# clean pushed worktree. Before up it would reap idle sessions a reboot stopped.
# Default is a listing; --reap needs --days N.
GC_MARKED=''
gc_unmark() { [ -z "$GC_MARKED" ] || unmark_reaped "$GC_MARKED" 2>/dev/null || true; GC_MARKED=''; }
cmd_gc() {
  local reap='' days='' n age ws live p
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
    has_tmux "$n" && continue # up: not garbage
    live=$(live_sid "$SID" "$WT")
    [ -z "$live" ] || continue # a claude outside tmux still owns it
    age=$(transcript_age "$SID")
    ws=$(worktree_state "$WT"); p=$(pin_note "$n") || p=''
    if [ -z "$reap" ]; then
      printf '%-16s %-5s %-6s %s\n' "$n" down "$(age_text "$age")" "$ws${p:+ [pinned]}"
      continue
    fi
    if [ -n "$p" ]; then echo "$n: kept ($p)"; continue; fi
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
    if has_tmux "$n" || [ -n "$(live_sid "$SID" "$WT")" ]; then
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
  need_swarm review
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

cmd_lint_brief() {
  local f=${1:-} cl rc=0
  [ $# -eq 1 ] || die "lint-brief: usage: crss lint-brief FILE"
  [ -r "$f" ] && readable_file "$f" || die "lint-brief: cannot read $f"
  need_swarm lint-brief
  swarm_cli lint-brief "$f" || rc=$?
  if [ -n "${CRSS_CARD_LINT:-}" ]; then cl=$CRSS_CARD_LINT
  elif [ -r "$HOME/.claude/skills/card-audit/card-lint.py" ]; then cl=$HOME/.claude/skills/card-audit/card-lint.py
  else cl=$(command -v card-lint || true); fi
  if [ -n "$cl" ]; then
    if [ -x "$cl" ]; then "$cl" --limits "$f" || rc=1; else python3 "$cl" --limits "$f" || rc=1; fi
  else echo "crss: lint-brief: card-lint not found (set CRSS_CARD_LINT)" >&2; fi
  return "$rc"
}

c=${1:-help}; [ $# -gt 0 ] && shift
if [ "${1:-}" = -h ] || [ "${1:-}" = --help ]; then if [ "$c" != _loop ]; then usage; exit 0; fi; fi
case $c in
  spawn) cmd_spawn "$@" ;;
  _loop) cmd_loop "$@" ;;
  compact-idle) cmd_compact_idle "$@" ;;
  up) cmd_up "$@" ;;
  ls) cmd_ls "$@" ;;
  adopt) cmd_adopt "$@" ;;
  peek) cmd_peek "$@" ;;
  suggest) cmd_suggest "$@" ;;
  term) cmd_term "$@" ;;
  wait) cmd_wait "$@" ;;
  send) cmd_send "$@" ;;
  resolve) cmd_resolve "$@" ;;
  restart) cmd_restart "$@" ;;
  reap) cmd_reap "$@" ;;
  gc) cmd_gc "$@" ;;
  pin) cmd_pin "$@" ;;
  unpin) cmd_unpin "$@" ;;
  review) cmd_review "$@" ;;
  lint-brief) cmd_lint_brief "$@" ;;
  notify | pulse) need_swarm "$c"; swarm_cli "$c" "$@" ;;
  tasks | asks | fleet | repeats | tool | lanes | fable | handoff)
    lhp=${CRSS_LEDGER_HELPER:-$(helper crss-ledger)}; [ -r "$lhp" ] || die "$c: crss-ledger helper not found beside $SELF (set CRSS_LEDGER_HELPER)"
     # handoff show: a session name, before or after --section S, stands for the HANDOFF.md in its folder
     if [ "$c" = handoff ]; then
       roots=""
       for ((i = 2; i <= $#; i++)); do
         a=${!i}
         if [ "$a" = --section ]; then i=$((i + 1)); continue; fi
         if [ -f "$a" ] || ! valid_name "$a" || ! env_ok "$a"; then continue; fi
         ( load "$a" ) 2>/dev/null || { echo "crss: $a: bad env file, skipped" >&2; continue; }
         load "$a"; [ -z "$DIR" ] || [ ! -f "$DIR/HANDOFF.md" ] || { roots="$roots:$DIR"; set -- "${@:1:i-1}" "$DIR/HANDOFF.md" "${@:i+1}"; }
       done
       [ -z "$roots" ] || export CRSS_LEDGER_ROOTS="${CRSS_LEDGER_ROOTS:+$CRSS_LEDGER_ROOTS}$roots"
     fi
    CRSS_CONFIG=$cfg; export "${!CRSS_@}" "${!SWARM_@}" # settings made in crss.env reach the helper too
    exec python3 "$lhp" "$c" "$@"
    ;;
  help | -h | --help) usage ;;
  *) usage >&2; exit 2 ;;
esac
