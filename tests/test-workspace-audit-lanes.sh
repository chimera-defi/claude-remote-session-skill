#!/usr/bin/env bash
# workspace-audit lane leftovers: service-cgroup orphans (not MainPID), old tmp branches, old DNM PRs; one gh call; --procs covers procs only.
set -u
S="$(cd "$(dirname "$0")/.." && pwd)/scripts/workspace-audit.py"
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
mkdir -p "$T/bin" "$T/ws/r" "$T/sess" "$T/p" "$T/bus/bin"; fail=0
printf '#!/bin/sh\necho "[]"\n' >"$T/bin/crss"
printf '#!/bin/sh\necho 777\n' >"$T/bin/systemctl"   # MainPID of every unit
printf '#!/bin/sh\necho x >>"%s/gh.calls"\ncat "%s/gh.json"\n' "$T" "$T" >"$T/bin/gh"; chmod +x "$T"/bin/*
printf '#!/usr/bin/env python3\nimport sys\nopen("posts","a").write(" ".join(sys.argv[1:])+"\\n")\n' >"$T/bus/bin/coordination_bus_cli.py"
export PATH="$T/bin:$PATH" CRSS_AUDIT_WORKSPACE="$T/ws" CRSS_AUDIT_SESSIONS="$T/sess" CRSS_AUDIT_OUT="$T/out.md" CRSS_AUDIT_PROC="$T/p" CRSS_AUDIT_SAMPLE_S=0 CRSS_AUDIT_PROC_TO=fallback CRSS_AUDIT_LANE_UNITS=lane-a.service=lane-box
CLK=$(getconf CLK_TCK); echo "200000.0 0" >"$T/p/uptime"
mk() { local pid=$1 cg=$2; mkdir -p "$T/p/$pid"
  echo "$pid (python3) S 60 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 $(( (200000 - 120000) * CLK )) 0" >"$T/p/$pid/stat"
  echo python3 >"$T/p/$pid/comm"; echo "0::$cg" >"$T/p/$pid/cgroup"; printf 'python3\0-m\0http.server\0' >"$T/p/$pid/cmdline"; : >"$T/p/$pid/environ"; }
mkdir -p "$T/p/60"; echo systemd >"$T/p/60/comm"
A=@; U="/user.slice/user-1000.slice/user${A}1000.service/app.slice/lane-a.service"
mk 300 $U; mk 777 $U
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@t GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@t
g() { git -C "$T/ws/r" "$@"; }
g init -q -b main; g commit -q --allow-empty -m a
OLD=$(( $(date +%s) - 3*86400 ))
for b in tmp-old feature-x; do g branch $b; done; g branch scratch-new
GIT_COMMITTER_DATE=$OLD g commit -q --allow-empty -m o --date=@$OLD; g branch -f tmp-old; g branch -f feature-x
g reset -q --hard HEAD~1; g branch -f scratch-new
printf '[{"repository":{"nameWithOwner":"acme/r"},"title":"DNM: x","url":"https://example.invalid/acme/r/pull/7","createdAt":"2020-01-01T00:00:00Z"},{"repository":{"nameWithOwner":"acme/r"},"title":"Fix y","url":"https://example.invalid/acme/r/pull/8","createdAt":"2020-01-01T00:00:00Z"}]' >"$T/gh.json"
chk() { grep -q -- "$2" <<<"$o" && w=1 || w=0; [ "$w" = "$3" ] || { echo "FAIL $1"; fail=1; }; }
o=$(python3 "$S" --procs --no-post)
chk "lane orphan flagged" 'orphan http.server pid=300 .*owner=lane-box' 1; chk "MainPID not flagged" 'pid=777 ' 0
[ -e "$T/gh.calls" ] && { echo "FAIL --procs called gh"; fail=1; }
o=$(python3 "$S" --no-post | sed -n '/## Lane leftovers/,$p')
chk "lane section orphan" 'lane-box: orphan http.server pid=300 .*kill 300' 1
chk "old tmp branch" "tmp-old in r .*2 commits on no remote: .*branch -d tmp-old" 1; chk "feature branch" 'feature-x' 0; chk "fresh tmp branch" 'scratch-new' 0
chk "old DNM PR" 'gh pr close 7 -R acme/r' 1; chk "normal PR" 'pull/8' 0
[ "$(wc -l <"$T/gh.calls")" = 1 ] || { echo "FAIL gh calls != 1"; fail=1; }
CRSS_AUDIT_BUS_DIR="$T/bus" python3 "$S" >/dev/null
o=$(cat "$T/bus/posts"); chk "post key" "lanes-lane-box-$(date +%Y%m%d)" 1; chk "post to fallback" "lanes-fallback-$(date +%Y%m%d)" 1
[ $fail = 0 ] && echo "ok workspace-audit-lanes"; exit $fail
