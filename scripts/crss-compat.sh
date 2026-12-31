#!/usr/bin/env bash
# Old crss command names, kept only for callers outside this repo. Installed as symlinks named
# new-session, session-send, session-handoff, session-doctor and session-preserve; each translates
# the argv those callers use.
# Everything else should call crss directly.
set -euo pipefail
CRSS=${CRSS_BIN:-$(dirname "$(readlink -f "$0")")/crss}
[ -x "$CRSS" ] || CRSS=$CRSS.sh
die() { echo "$(basename "$0"): $*" >&2; exit 2; }
git() { command git -c core.fsmonitor=false -c core.hooksPath=/dev/null -c log.showSignature=false "$@"; } # never run repo config hooks/helpers while scanning
setting() { # VAR: its value from crss.env, else the environment
  # shellcheck disable=SC1090 # crss.env is sourced by design
  (c=${CRSS_CONFIG:-$HOME/.config/crss/crss.env}; if [ -f "$c" ]; then . "$c" >/dev/null; fi; printf %s "${!1:-}")
}
base() { local n=$1; case $n in ah_*) n=${n#ah_} ;; ah-*) n=${n#ah-} ;; esac; echo "$n"; } # tmux ah_NAME or phone ah-NAME -> NAME
ls_json() { # print crss ls --json after checking it is a session array
  local j; j=$("$CRSS" ls --json) || die "crss ls --json failed"
  jq -e 'type == "array" and all(.[]; type == "object" and (.name | type) == "string")' >/dev/null 2>&1 <<<"$j"     || die "crss ls --json did not return a session array"
  printf '%s' "$j"
}
ls_field() { # NAME status|dir; one-name `crss ls NAME` is ~15x faster than the full list, so try it first
  local j; j=$("$CRSS" ls "$1" --json 2>/dev/null) && jq -e 'type == "array" and all(.[]; type == "object" and (.name | type) == "string")' >/dev/null 2>&1 <<<"$j" || j=$(ls_json) || exit 2
  jq -r --arg n "$1" --arg f "$2" '.[] | select(.name == $n) | .[$f]' <<<"$j"
}
clean_name() { # NAME -> a crss session name
  local x=$1; x=${x,,}; x=${x//[^a-z0-9-]/-}
  while [[ $x == -* ]]; do x=${x#-}; done
  while [[ $x == *- ]]; do x=${x%-}; done
  printf '%s' "$x"
}

new_session() { # FOLDER [workspace|sessions|auto] [--alias A] [--tier T] [--task-type T] [--task-file F] [--dry-run]
  local dry='' folder='' type=auto alias='' tier='' brief='' launcher='' dir base name n0 k=1 taken m wt=() b=() rows lstat npos=0
  while [ $# -gt 0 ]; do
    case $1 in
      --alias | --tier | --task-type | --task-file | --launcher | --tier-reason)
        [ $# -ge 2 ] && [[ $2 != -* ]] || die "$1 needs a value" ;;
    esac
    case $1 in
      --dry-run) dry=1; shift ;;
      --alias) alias=$2; shift 2 ;;
      --tier | --task-type) tier=$2; shift 2 ;;
      --task-file) brief=$2; shift 2 ;;
      --launcher) launcher=$2; shift 2 ;;
      --tier-reason) shift 2 ;;
      -*) die "$1 is not kept; use crss spawn" ;;
      *) npos=$((npos + 1))
         case $npos in
           1) folder=$1 ;;
           2) type=$1 ;;
           *) die "too many positional arguments: $1 (usage: new-session FOLDER [workspace|sessions|auto] [options])" ;;
         esac
         shift ;;
    esac
  done
  [ -n "$folder" ] || die "usage: new-session FOLDER [workspace|sessions|auto] [--alias A] [--task-file F]"
  readable_file() { case $1 in /dev/stdin | /dev/null | /dev/fd/* | /proc/self/fd/*) return 0 ;; esac; [ -f "$1" ]; }
  [ -z "$brief" ] || { [ -r "$brief" ] && readable_file "$brief"; } || die "--task-file cannot be read: $brief"
  case "/$folder/" in *"/../"*|*"/./"*) die "folder escapes its root: $folder" ;; esac
  [[ $folder != /* ]] || die "folder escapes its root: $folder"
  local wb sb ws ss base
  wb=$(setting CRSS_WORKSPACE); wb=${wb:-$HOME/workspace}; ws=$wb/$folder
  sb=$(setting CRSS_SESSIONS); sb=${sb:-$HOME/.sessions}; ss=$sb/$folder
  case $type in
    workspace) dir=$ws; base=$wb ;;
    sessions) dir=$ss; base=$sb ;;
    auto) if [ -d "$ws" ]; then dir=$ws; base=$wb; else dir=$ss; base=$sb; fi ;;
    *) die "type must be workspace, sessions or auto" ;;
  esac
  name=$(clean_name "${alias:-$folder}")
  [ -n "$name" ] || name=$(clean_name "$folder")
  [ -n "$name" ] || name=session
  name=$name-$(date +%m%d-%H%M); n0=$name
  [ ${#name} -le 195 ] || die "name too long (max 195)" # spawn takes 200; leave room for a -N suffix
  rows=$(ls_json)
  taken=$'\n'$(jq -r '.[].name' <<<"$rows")$'\n' # add -2, -3 if live, down or kept as a branch
  while [[ $taken == *$'\n'$name$'\n'* ]] || git -C "$dir" rev-parse -q --verify "session/$name" >/dev/null 2>&1; do
    k=$((k + 1)); name=$n0-$k
  done
  if [ -n "$dry" ]; then echo "SESSION=ah_$name"; return; fi
  if [ "$dir" = "$ss" ]; then mkdir -p "$dir"; else [ -d "$dir" ] || die "no such folder: $dir"; fi
  local root
  root=$(cd -- "$base" && pwd -P) || die "no such folder: $dir"
  dir=$(cd -- "$dir" && pwd -P) || die "no such folder: $dir"
  case $dir in "$root" | "$root"/*) ;; *) die "folder escapes $root: $folder" ;; esac
  case $tier in
    light | review | mechanical) m=(--model haiku) ;;
    standard | build) m=(--model sonnet) ;;
    heavy | research) m=(--model sonnet --advisor claude-opus-5-5) ;;
    *) # the host's CRSS_MODEL (crss.env, else the environment) when set
      def=$(setting CRSS_MODEL)
      m=(--model "${def:-claude-opus-5-5}"); if [[ ${m[1]} == *opus* ]]; then m+=(--effort medium); fi ;;
  esac
  if [ -n "${CLAUDE_SESSION_MODEL:-}" ]; then
    m=(--model "$CLAUDE_SESSION_MODEL"); [[ $CLAUDE_SESSION_MODEL == *opus* ]] && m+=(--effort medium)
  fi
  git -C "$dir" rev-parse --is-inside-work-tree >/dev/null 2>&1 && wt=(--worktree)
  # a launcher that is a live session gets reports back; any other says how in the brief
  lb=$(base "$launcher")
  lstat=$(jq -r --arg n "$lb" '[.[] | select(.name == $n) | .status | strings] | .[0] // ""' <<<"$rows")
  if [ -n "$brief" ] && [ -n "$launcher" ] && [ -n "$lstat" ] && [ "$lstat" != down ] && [ "$lstat" != waiting ]; then
    t=$(mktemp); trap 'rm -f "$t"' EXIT; { printf 'Launcher: %s. Send questions and your final report with: session-send %s --file F\n\n' "$launcher" "$launcher"; cat -- "$brief"; } >"$t"; brief=$t
  fi
  if [ -n "$brief" ]; then b=(--brief "$brief"); fi
  local err tries=0
  while :; do
    tries=$((tries + 1))
    if err=$("$CRSS" spawn "$name" "$dir" "${wt[@]}" "${b[@]}" -- "${m[@]}" 2>&1 >/dev/null); then break; fi # spawn keeps its own copy of the brief
    if [[ $err != *"already exists"* ]] || [ "$tries" -ge 20 ]; then
      [ -z "$err" ] || printf '%s\n' "$err" >&2
      return 1
    fi
    k=$((k + 1)); name=$n0-$k
    taken=$'\n'$(ls_json | jq -r '.[].name')$'\n' || return 1
    while [[ $taken == *$'\n'$name$'\n'* ]] || git -C "$dir" rev-parse -q --verify "session/$name" >/dev/null 2>&1; do
      k=$((k + 1)); name=$n0-$k
    done
  done
  dir=$(ls_field "$name" dir)
  mkdir -p "$sb"
  python3 - "$sb/session-starts.log" "[$(date -u +%FT%TZ)] session=ah_$name rundir=$dir" <<'PY'
import errno, os, sys
path, line = sys.argv[1], sys.argv[2] + "\n"
flags = os.O_WRONLY | os.O_APPEND | os.O_CREAT | os.O_NOFOLLOW
try:
    try:
        fd = os.open(path, flags, 0o600)
    except OSError as e:
        if e.errno != errno.ELOOP: raise
        os.unlink(path)
        fd = os.open(path, flags, 0o600)
    with os.fdopen(fd, "a") as f:
        f.write(line)
except OSError as e:
    print(f"new-session: cannot write {path}: {e}", file=sys.stderr)
    sys.exit(1)
PY
  echo "SESSION=ah_$name"; echo "RUNDIR=$dir"
}

case $(basename "$0") in
  new-session) new_session "$@" ;;
  session-send)
    [ $# -gt 0 ] || die "usage: session-send SESSION (MSG | --file F)"
    n=$(base "$1"); shift; exec "$CRSS" send "$n" "$@" ;;
  session-handoff) # outside callers poll this: exit 0 = safe to paste, else "reason=..."
    if [ "${1:-}" != ready ] || [ -z "${2:-}" ]; then die "only 'session-handoff ready SESSION' is kept; use crss send"; fi
    st=$(ls_field "$(base "$2")" status) || exit 2
    case $st in
      idle | parked) echo "ready: $2 SAFE"; exit 0 ;; # parked: turn over, a background command still runs; a paste starts a turn
      '') die "no such session: $2" ;;
      busy | shell) r=busy ;;
      waiting) r=menu ;;
      *) r=no-prompt ;;
    esac
    echo "not ready: $2 reason=$r"; exit 1 ;;
  session-doctor)
    case ${1:-} in
      reap) [ -n "${2:-}" ] || die "usage: session-doctor reap SESSION"; n=$(base "$2"); shift 2; exec "$CRSS" reap "$n" "$@" ;;
      idle-report | land-check) exit 0 ;; # no idle scan any more: a caller's reaper then finds no candidates
      *) die "${1:-} is retired; use crss ls, crss reap or crss restart" ;;
    esac ;;
  session-preserve) echo "session-preserve is retired: crss reap keeps any worktree with unpushed or uncommitted work"; exit 1 ;;
  *) die "install as new-session, session-send, session-handoff, session-doctor or session-preserve" ;;
esac
