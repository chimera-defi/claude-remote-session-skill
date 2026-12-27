#!/usr/bin/env bash
# Guard speed: a hostile near-miss command per fixed guard must stay under the 2 s limit.
set -u
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
G="$ROOT/hooks/guards"
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
fail=0
within() { # name guard json
  local name=$1 script=$2 json=$3 rc
  rc=$(printf '%s' "$json" | timeout 2 python3 "$G/$script" >/dev/null 2>&1; echo $?)
  case $rc in
    0|2) ;;  # allowed or refused
    124) echo "FAIL $name: over 2 s"; fail=1 ;;
    *) echo "FAIL $name: exit $rc"; fail=1 ;;
  esac
}
jcmd() { printf '{"tool_name":"Bash","tool_input":{"command":"%s"}}' "$1"; }

long=$(for _ in $(seq 9000); do printf 'git '; done)
within commit-trailer commit-trailer-guard.py "$(jcmd "$long")"

long=$(for _ in $(seq 2000); do printf 'gh repo create org/name '; done)
within private-repo private-repo-guard.py "$(jcmd "$long")"
long=$(for _ in $(seq 4000); do printf 'gh pr merge 7 -R org/name; '; done)
within private-repo-merges private-repo-guard.py "$(jcmd "$long")"
within private-repo-words private-repo-guard.py "$(jcmd "echo merge$(printf ' a%.0s' {1..60000})")"

long=$(for _ in $(seq 2000); do printf 'swarm add /tmp/x/briefs/b.md '; done)
within brief-format brief-format-lint.py "$(jcmd "$long")"

within pattern-kill-digits pattern-kill-guard.py "$(jcmd "echo pkill $(printf '1%.0s' {1..60000})")"
for bit in '((' '((x(y)' '$(' '\"$(a(b)' "\`" '((a)' 'for p in $(' 'cat <<E ' "'" '${' 'cat <<E | bash '; do
  within "pattern-kill $bit" pattern-kill-guard.py "$(jcmd "echo pkill $(for _ in {1..4000}; do printf '%s ' "$bit"; done)")"
done
within pattern-kill-eval pattern-kill-guard.py "$(jcmd "eval echo $(printf '$(pgrep x) %.0s' {1..8000})")"
within pattern-kill-bodies pattern-kill-guard.py "$(jcmd "cat <<EOF$(printf ' | bash%.0s' {1..200})\\n# pgrep\\n$(printf 'echo x\\n%.0s' {1..10000})EOF")"
within pattern-kill-assign pattern-kill-guard.py "$(jcmd "echo pgrep; $(printf 'a=$(x) %.0s' {1..7500})env")"
within pattern-kill-deep pattern-kill-guard.py "$(jcmd "$(printf 'ssh h %.0s' {1..600})cat <<EOF\\npkill x\\nEOF")"

if [ "$fail" = 0 ]; then echo "test-guards-speed: PASS"; else echo "test-guards-speed: FAIL"; exit 1; fi
