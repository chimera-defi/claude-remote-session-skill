#!/usr/bin/env bash
# List idle crss sessions older than 2 h that no open ASKS.md or FLEET_TASKS.md row names.
# Prints one `crss reap NAME` line per candidate; never reaps.
# Env: LAUNCHER_LEDGER, CLAUDE_PROJECTS, REAP_IDLE_HOURS (default 2).
set -uo pipefail
LED=${LAUNCHER_LEDGER:-$HOME/.sessions/launcher-ledger}
PROJ=${CLAUDE_PROJECTS:-$HOME/.claude/projects}
HOURS=${REAP_IDLE_HOURS:-2}
[[ $HOURS =~ ^[0-9]{1,6}$ ]] || { echo "reap-idle-report: bad REAP_IDLE_HOURS: $HOURS" >&2; exit 2; }
HOURS=$((10#$HOURS)) # decimal: a leading zero (08) is not octal
T=$(mktemp -d) || exit 1
trap 'rm -rf "$T"' EXIT
open="$T/open-rows"
: >"$open"

inside_led() { # FILE: its realpath stays inside the ledger root, wherever that root is
  local lr rp
  lr=$(readlink -f -- "$LED" 2>/dev/null) || return 1
  rp=$(readlink -f -- "$1" 2>/dev/null) || return 1
  case $rp in "$lr" | "$lr"/*) return 0 ;; esac
  return 1
}

# Open ASKS rows: numeric table rows (leading pipe optional) not marked closed/archived/done/merged/etc.
if [ -e "$LED" ] || [ -L "$LED" ]; then
  { [ -d "$LED" ] && [ -x "$LED" ]; } || { echo "reap-idle-report: cannot read ledger $LED" >&2; exit 1; }
fi
if [ -e "$LED/ASKS.md" ] || [ -L "$LED/ASKS.md" ]; then
  { [ -f "$LED/ASKS.md" ] && [ -r "$LED/ASKS.md" ] && inside_led "$LED/ASKS.md"; } || { echo "reap-idle-report: cannot read $LED/ASKS.md" >&2; exit 1; }
  awk '
    function trim(s) { gsub(/^[ \t]+|[ \t]+$/, "", s); return s }
    /^[ \t]*\|/ || /^[ \t]*[0-9]+[a-z]?[ \t]*\|/ {
      raw = $0
      line = raw; sub(/^[ \t]*\|?[ \t]*/, "", line); sub(/[ \t]*\|[ \t]*$/, "", line)
      n = split(line, c, "|")
      if (tolower(trim(c[1])) == "id") {
        state_col = 0
        for (i = 2; i <= n; i++) if (tolower(trim(c[i])) ~ /^(state|status)$/) { state_col = i; break }
        next
      }
      if (trim(c[1]) !~ /^[0-9]+[a-z]?$/) next
      start = state_col ? state_col : 6
      st = ""
      for (i = start; i <= n; i++) {
        x = trim(c[i]); u = toupper(x)
        if (st == "" && x !~ /^[A-Za-z0-9]+(-[A-Za-z0-9]+)+$/ &&
            u ~ /^[^A-Z0-9]*(OPEN|PARTIAL|PARTLY|PENDING|BLOCKED|TODO|STILL DUE|WAITING|IN PROGRESS|DONE|CLOSED|VERIFIED|COMPLETED|DROPPED|DEDUP|SUPERSEDED|ARCHIVED|FOLDED|MERGED|SENT|DELIVERED|SPAWNED|REOPENED|RELAYED|REPORTED|RECORDED|SWEPT|NOT)([^A-Z0-9]|$)/) {
          st = u
        }
      }
      closed = (st != "" && st ~ /^[^A-Z0-9]*(DONE|CLOSED|VERIFIED|COMPLETED|DROPPED|DEDUP|SUPERSEDED|ARCHIVED|FOLDED|MERGED)([^A-Z0-9]|$)/)
      openish = (st != "" && st ~ /^[^A-Z0-9]*(OPEN|PARTIAL|PARTLY|PENDING|BLOCKED|TODO|STILL DUE|WAITING|IN PROGRESS|REOPENED|NOT)([^A-Z0-9]|$)/)
      if (!closed && !openish) {
        for (i = 4; i <= n; i++) if (trim(c[i]) ~ /^\[CLOSED/) closed = 1
      }
      if (!closed) print raw
    }
  ' "$LED/ASKS.md" >>"$open" || { echo "reap-idle-report: cannot read $LED/ASKS.md" >&2; exit 1; }
fi
if [ -e "$LED/FLEET_TASKS.md" ] || [ -L "$LED/FLEET_TASKS.md" ]; then
  { [ -f "$LED/FLEET_TASKS.md" ] && [ -r "$LED/FLEET_TASKS.md" ] && inside_led "$LED/FLEET_TASKS.md"; } || { echo "reap-idle-report: cannot read $LED/FLEET_TASKS.md" >&2; exit 1; }
  grep -E '^[[:space:]]*-[[:space:]]*\[ \]' "$LED/FLEET_TASKS.md" >>"$open"; rc=$?
  [ "$rc" -le 1 ] || { echo "reap-idle-report: cannot read $LED/FLEET_TASKS.md" >&2; exit 1; }
fi

json=$(timeout 120 crss ls --json) || { echo "reap-idle-report: crss ls --json failed or timed out" >&2; exit 1; }
if ! jq -e 'type == "array" and all(.[]; type == "object"
    and (.name | type) == "string"
    and (.status == null or (.status | type) == "string")
    and (.pinned == null or (.pinned | type) == "boolean")
    and (.dir == null or (.dir | type) == "string")
    and (.sid == null or ((.sid | type) == "string" and (.sid | contains("/") | not))))' >/dev/null 2>&1 <<<"$json"; then
  echo "reap-idle-report: crss ls --json did not return a JSON array of sessions" >&2
  exit 1
fi
rows=$(printf '%s' "$json" | jq -r '.[] | select(.status == "idle" and .pinned != true) | [.name, .dir, .sid] | @tsv') || {
  echo "reap-idle-report: crss ls --json rows could not be read" >&2; exit 1; }
now=$(date +%s)
while IFS=$'\t' read -r name dir sid; do
  if [ -z "$name" ] || [ "$name" = - ]; then continue; fi
  [[ $name =~ ^[a-z0-9][a-z0-9-]*$ ]] || continue
  slug=$(printf '%s' "$dir" | sed 's/[^A-Za-z0-9]/-/g')
  f="$PROJ/$slug/$sid.jsonl"
  [ -f "$f" ] || continue
  mt=$(stat -c %Y -- "$f" 2>/dev/null) || continue
  [ $((now - mt)) -gt $((HOURS * 3600)) ] || continue
  esc=$(printf '%s' "$name" | sed 's/[][\.^$*+?(){}|]/\\&/g')
  if grep -Eq "(^|[^A-Za-z0-9_-])${esc}([^A-Za-z0-9_-]|\$)" "$open"; then continue; fi
  printf 'crss reap %s\n' "$name"
done <<<"$rows" | sort
