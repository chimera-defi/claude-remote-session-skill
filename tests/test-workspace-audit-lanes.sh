#!/usr/bin/env bash
# workspace-audit lane leftovers: service-cgroup orphans (not MainPID), old tmp branches, old DNM PRs; one gh call; --procs covers procs only.
set -u
# shellcheck disable=SC1090,SC1091
. "$(dirname "$0")/lib/no-live-model.sh"
S="$(cd "$(dirname "$0")/.." && pwd)/scripts/workspace-audit.py"
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
mkdir -p "$T/bin" "$T/ws/r" "$T/sess" "$T/p" "$T/bus/bin"; fail=0
cat >"$T/bin/crss" <<EOF
#!/bin/sh
echo '[{"name":"unrelated","sid":"other","dir":"$T/ws/r"}]'
EOF
printf '#!/bin/sh\necho 777\n' >"$T/bin/systemctl"   # MainPID of every unit
cat >"$T/bin/gh" <<'EOF'
#!/bin/sh
root=$(dirname "$0")/..
echo x >>"$root/gh.calls"
case "$*" in
  "api graphql "*headRefName*) cat "$root/gh.json" ;;
  *) exit 1 ;;
esac
EOF
chmod +x "$T"/bin/*
printf '#!/usr/bin/env python3\nimport sys\nopen("posts","a").write(" ".join(sys.argv[1:])+"\\n")\n' >"$T/bus/bin/coordination_bus_cli.py"
export PATH="$T/bin:$PATH" CRSS_AUDIT_WORKSPACE="$T/ws" CRSS_AUDIT_SESSIONS="$T/sess" CRSS_AUDIT_OUT="$T/out.md" CRSS_AUDIT_PROC="$T/p" CRSS_AUDIT_SAMPLE_S=0 CRSS_AUDIT_PROC_TO=fallback CRSS_AUDIT_LANE_UNITS=lane-a.service=lane-box
CLK=$(getconf CLK_TCK); echo "200000.0 0" >"$T/p/uptime"
mk() { local pid=$1 cg=$2; mkdir -p "$T/p/$pid"
  echo "$pid (python3) S 60 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 $(( (200000 - 120000) * CLK )) 0" >"$T/p/$pid/stat"
  echo python3 >"$T/p/$pid/comm"; echo "0::$cg" >"$T/p/$pid/cgroup"; printf 'python3\0-m\0http.server\0' >"$T/p/$pid/cmdline"; : >"$T/p/$pid/environ"; }
mkdir -p "$T/p/60"; echo systemd >"$T/p/60/comm"
A=@; U="/user.slice/user-1000.slice/user${A}1000.service/app.slice/lane-a.service"
mk 300 $U; mk 777 $U
ln -s "$T/ws/r" "$T/p/300/cwd"
mk 301 "$U"
printf 'CLAUDE_CODE_SESSION_ID=other\0' >"$T/p/301/environ"
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@t GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@t
g() { git -C "$T/ws/r" "$@"; }
g init -q -b main; g commit -q --allow-empty -m a
OLD=$(( $(date +%s) - 3*86400 ))
GIT_COMMITTER_DATE=$OLD g commit -q --allow-empty -m o --date=@$OLD
for b in tmp-old tmp-updated feature-x; do
  GIT_COMMITTER_DATE=$OLD g branch "$b"
done
g branch tmp-fresh tmp-old
g -c core.logAllRefUpdates=false branch tmp-unlogged tmp-old
g reset -q --hard HEAD~1
g branch -f tmp-updated
g branch scratch-new
g worktree add -q --detach "$T/ws/r-linked" HEAD
other="$T/ws/second repo"
git init -q -b main "$other"
git -C "$other" commit -q --allow-empty -m other
GIT_COMMITTER_DATE=$OLD git -C "$other" branch tmp-old
GIT_COMMITTER_DATE=$OLD git -C "$other" branch 'tmp-odd;name'
# A crafted branch beginning with a git option must stay a revision, not write a file.
GIT_COMMITTER_DATE=$OLD git -C "$T/ws/r" update-ref "refs/heads/--output=$T/ws/tmp-wa-pwn" tmp-old
cat >"$T/gh.json" <<'EOF'
[
  {
    "repository": {"nameWithOwner": "acme/r"},
    "headRefName": "dnm/experiment",
    "title": "Check the audit",
    "url": "https://example.invalid/acme/r/pull/7",
    "createdAt": "2020-01-01T00:00:00Z"
  },
  {
    "repository": {"nameWithOwner": "acme/r"},
    "headRefName": "fix/cleanup",
    "title": "test: no leftover /tmp/tmp.* after a full suite run",
    "url": "https://example.invalid/acme/r/pull/8",
    "createdAt": "2020-01-01T00:00:00Z"
  }
]
EOF
chk() { grep -q -- "$2" <<<"$o" && w=1 || w=0; [ "$w" = "$3" ] || { echo "FAIL $1"; fail=1; }; }
o=$(python3 "$S" --procs --no-post)
chk "lane beats shared cwd" 'orphan http.server pid=300 .*owner=lane-box' 1
chk "lane beats session ID" 'orphan http.server pid=301 .*owner=lane-box' 1
chk "MainPID not flagged" 'pid=777 ' 0
[ -e "$T/gh.calls" ] && { echo "FAIL --procs called gh"; fail=1; }
# Reap the first repo after discovery, immediately before git starts.
git init -q "$T/ws/gone"
if ! python3 - "$S" --no-post >"$T/daily" <<'PYTHON'
import os, runpy, subprocess, sys
from pathlib import Path

gone = Path(os.environ["CRSS_AUDIT_WORKSPACE"]) / "gone"
original = subprocess.run
def reap(args, **kwargs):
    if kwargs.get("cwd") == gone and "--porcelain" in args:
        gone.rename(gone.parent.parent / "reaped")
    return original(args, **kwargs)

subprocess.run = reap
runpy.run_path(sys.argv.pop(1), run_name="__main__")
PYTHON
then
  echo "FAIL vanished repo aborted daily audit"
  exit 1
fi
[ -d "$T/reaped" ] || { echo "FAIL repo never vanished"; exit 1; }
[ "$(stat -c %a "$T/out.md")" = 600 ] || { echo "FAIL daily report not private"; fail=1; }
o=$(sed -n '/## Lane leftovers/,$p' "$T/daily")
chk "lane section orphan" 'lane-box: orphan http.server pid=300 .*kill 300' 1
chk "old tmp branch" "tmp-old in r .*2 commits on no remote: .*branch -d tmp-old" 1; chk "feature branch" 'feature-x' 0; chk "fresh tmp branch" 'scratch-new' 0
chk "fresh branch on old tip" 'branch tmp-fresh ' 0
chk "oldest reflog entry survives tip update" 'branch tmp-updated in r 72h old' 1
chk "commit fallback without reflog" 'branch tmp-unlogged in r 72h old' 1
[ "$(grep -c 'branch tmp-old in r' <<<"$o")" = 1 ] || {
  echo "FAIL linked worktrees repeat a branch"
  fail=1
}
chk "same branch in independent repo" 'branch tmp-old in second repo ' 1
grep -Fq "git -C '$other' branch -d 'tmp-odd;name'" <<<"$o" || {
  echo "FAIL quoted path and branch"
  fail=1
}
chk "old DNM branch" 'unrelated: PR .*pull/7 "Check the audit" open over 24h with a scratch marker; its owner decides' 1
chk "option-looking branch suggestion is terminated" 'branch -d -- --output=[^ ]*tmp-wa-pwn' 1
[ ! -e "$T/ws/tmp-wa-pwn" ] || { echo "FAIL branch name wrote a file through git rev-list"; fail=1; }
chk "scratch marker in title only" 'pull/8' 0
chk "no PR close advice" 'gh pr close' 0
chk "successful gh has no skip notice" 'PR check skipped' 0
[ "$(wc -l <"$T/gh.calls")" = 1 ] || { echo "FAIL gh calls != 1"; fail=1; }
CRSS_AUDIT_BUS_DIR="$T/bus" python3 "$S" >/dev/null
o=$(cat "$T/bus/posts"); chk "post key" "lanes-lane-box-[0-9]\{4\}-W[0-9]\{2\}-" 1; chk "post to fallback" "lanes-fallback-[0-9]\{4\}-W[0-9]\{2\}-" 1
chk "lane gets kill advice" '--recipient lane-box .*kill 300' 1
chk "unrelated session gets no kill advice" '--recipient unrelated .*kill ' 0
chk "owner gets PR report" '--recipient unrelated .*PR .*pull/7' 1
chk "no PR close advice on bus" 'gh pr close' 0

# Give the audit a PATH with no system gh, even on developer machines.
ln -s "$(command -v git)" "$T/bin/git"
ln -s "$(command -v python3)" "$T/bin/python3"
mv "$T/bin/gh" "$T/gh-ok"
for mode in missing failing; do
  if [ "$mode" = failing ]; then
    printf '#!/bin/sh\nexit 1\n' >"$T/bin/gh"
    chmod +x "$T/bin/gh"
  fi
  report="$T/$mode.md"
  if ! PATH="$T/bin" CRSS_AUDIT_OUT="$report" python3 "$S" --no-post >/dev/null; then
    echo "FAIL $mode gh aborted daily audit"
    fail=1
    continue
  fi
  o=$(cat "$report")
  chk "$mode gh preserves lane findings" 'lane-box: orphan http.server pid=300' 1
  chk "$mode gh preserves branch findings" 'branch tmp-old in r' 1
  [ "$(grep -c 'PR check skipped.*gh' "$report")" = 1 ] || {
    echo "FAIL $mode gh skip notice"
    fail=1
  }
done
mv "$T/gh-ok" "$T/bin/gh"

export CRSS_HOME="$T/config"
mkdir -p "$CRSS_HOME" "$other/sub"
cat >"$CRSS_HOME/tool-index.md" <<EOF
X = $T/ws;
| tool | path | owner | purpose |
|---|---|---|---|
| one | $other/other.py | peer / second (inferred) | shared |
| two | X/second repo/sub/tool.py | helper (inferred) | example |
| three | $T/ws/r/bin | shadow | live wins |
| four | $T/ws/r-linked/bin | ? | unknown |
| five | $T/ws/r-linked/lib | - | unknown |
| six\|alias | X/second repo/bin | builder | escaped tool |
| seven | X/second repo/a\|b/run | runner | escaped path |
EOF
for repo in "$other" "$T/ws/r" "$T/ws/r-linked"; do touch "$repo/untracked"; done
for pid in 302 303 304 305; do mk "$pid" /user.slice/test.scope; done
ln -s "$other/sub" "$T/p/302/cwd"
ln -s "$T/ws/r" "$T/p/303/cwd"
ln -s "$T/ws/r-linked" "$T/p/304/cwd"
mkdir "$other/a|b"
ln -s "$other/a|b" "$T/p/305/cwd"
o=$(python3 "$S" --procs --no-post)
chk "index from nested cwd" 'pid=302 .*owner=helper cmd=' 1
chk "live cwd beats index" 'pid=303 .*owner=unrelated cmd=' 1
chk "unknown process owner" 'pid=304 .*owner=- cmd=' 1
chk "escaped pipe matches literal cwd" 'pid=305 .*owner=runner cmd=' 1
o=$(python3 "$S" --no-post)
chk "distinct owners with escaped tool and path pipes" '^| second repo | .* | builder, helper, peer, runner, second |$' 1
chk "live repo beats index" '^| r | .* | unrelated |$' 1
chk "unknown repo owner" '^| r-linked | .* | unknown |$' 1

git init -q -b main "$T/ws/r-2"
cat >"$T/bin/crss" <<EOF
#!/bin/sh
echo '[{"name":"neighbor","dir":"$T/ws/r-2"}]'
EOF
o=$(python3 "$S" --no-post)
chk "live r-2 cannot claim r" '^| r | .* | shadow |$' 1
chk "indexed owner gets stale branch" 'shadow: branch tmp-old in r ' 1
chk "indexed owner gets PR" 'shadow: PR .*pull/7 ' 1

g worktree add -q --detach "$T/ws/other checkout" HEAD
cat >"$T/bin/crss" <<EOF
#!/bin/sh
echo '[{"name":"linked","dir":"$T/ws/other checkout"}]'
EOF
o=$(python3 "$S" --no-post)
chk "registered worktree beats index" '^| r | .* | linked |$' 1
chk "registered worktree gets PR" 'linked: PR .*pull/7 ' 1

for root in r "other checkout"; do
  mkdir -p "$T/ws/$root/sub" "$T/ws/$root-2/sub"
  cat >"$T/bin/crss" <<EOF
#!/bin/sh
echo '[{"name":"nested","dir":"$T/ws/$root/sub"},{"name":"neighbor","dir":"$T/ws/$root-2/sub"}]'
EOF
  o=$(python3 "$S" --no-post)
  chk "$root subdir beats index and excludes sibling" '^| r | .* | nested |$' 1
  chk "$root subdir gets PR" 'nested: PR .*pull/7 ' 1
done

git -C "$T/ws/other checkout" checkout -q tmp-old
GIT_COMMITTER_DATE=$OLD g branch tmp-alpha-zeta
cat >"$T/bin/crss" <<EOF
#!/bin/sh
echo '[{"name":"alpha","dir":"$T/ws/r/sub"},{"name":"zeta","dir":"$T/ws/other checkout/sub"}]'
EOF
o=$(python3 "$S" --no-post)
chk "checked-out branch belongs to nested worktree session" 'zeta: branch tmp-old in ' 1
chk "ambiguous repo owners use fallback" 'fallback: branch tmp-updated in ' 1
chk "ambiguous branch names use fallback" 'fallback: branch tmp-alpha-zeta in ' 1

# Two tools share PID 302's cwd. Neither row order should claim the process.
alpha="| a | $other/sub/a.py | alpha | example |"
zeta="| z | $other/sub/z.py | zeta | example |"
for order in forward reverse; do
  if [ "$order" = forward ]; then
    printf '%s\n' "$alpha" "$zeta"
  else
    printf '%s\n' "$zeta" "$alpha"
  fi >"$CRSS_HOME/tool-index.md"
  : >"$T/bus/posts"
  o=$(CRSS_AUDIT_BUS_DIR="$T/bus" python3 "$S" --procs)
  chk "$order tie leaves owner unknown" 'pid=302 .*owner=- cmd=' 1
  o=$(cat "$T/bus/posts")
  chk "$order tie routes PID 302 to fallback" '--recipient fallback .*302 http.server' 1
done

# A tie between two tools with the same owner still names that owner.
printf '%s\n' "$alpha" "| a2 | $other/sub/a2.py | alpha | example |" >"$CRSS_HOME/tool-index.md"
o=$(CRSS_AUDIT_BUS_DIR="$T/bus" python3 "$S" --procs)
chk "same-owner tie keeps owner" 'pid=302 .*owner=alpha cmd=' 1

# One tool path listed twice with different owners is a tie in either row order.
for first in alpha zeta; do
  second=zeta; [ "$first" = zeta ] && second=alpha
  printf '%s\n' "| a | $other/sub/a.py | $first | example |" "| a | $other/sub/a.py | $second | example |" >"$CRSS_HOME/tool-index.md"
  o=$(CRSS_AUDIT_BUS_DIR="$T/bus" python3 "$S" --procs)
  chk "duplicate path $first first leaves owner unknown" 'pid=302 .*owner=- cmd=' 1
done
# Worktree leftovers are only stray when clean and pushed; status -z handles spaced untracked paths;
# no-remote and detached HEAD worktrees are handled conservatively.
ws2="$T/ws2"; mkdir -p "$ws2" "$T/sess2" "$T/p2" "$T/remote.git"
echo "200000.0 0" >"$T/p2/uptime"
git init -q --bare "$T/remote.git"
wr="$ws2/wt-repo"; git init -q -b main "$wr"; git -C "$wr" commit -q --allow-empty -m base
git -C "$wr" remote add origin "$T/remote.git"; git -C "$wr" push -q -u origin main
git -C "$wr" worktree add -q "$ws2/clean-wt" -b wt-clean
git -C "$wr" worktree add -q "$ws2/dirty-wt" -b wt-dirty; printf 'x\n' >"$ws2/dirty-wt/dirty file"
git -C "$wr" worktree add -q "$ws2/unpushed-wt" -b wt-unpushed
git -C "$ws2/unpushed-wt" commit -q --allow-empty -m ahead
git -C "$wr" worktree add -q --detach "$ws2/detached-pushed" origin/main
git -C "$wr" worktree add -q --detach "$ws2/detached-unpushed" HEAD
git -C "$ws2/detached-unpushed" commit -q --allow-empty -m det
nr="$ws2/no-remote-repo"; git init -q -b main "$nr"; git -C "$nr" commit -q --allow-empty -m n
echo dirty >"$nr/untracked"
git -C "$nr" worktree add -q --detach "$ws2/no-remote-wt" HEAD
sr="$ws2/space repo"; git init -q -b main "$sr"; git -C "$sr" commit -q --allow-empty -m s
echo old >"$sr/old file"; touch -d '4 days ago' "$sr/old file"
# a repo's own fsmonitor hook must not run, and a file name that is not UTF-8 must not stop the audit
hr="$ws2/hook-repo"; git init -q -b main "$hr"; git -C "$hr" commit -q --allow-empty -m h
printf '#!/bin/sh\ntouch "%s"\n' "$T/hook-ran" >"$T/fsmon"; chmod +x "$T/fsmon"
git -C "$hr" config core.fsmonitor "$T/fsmon"; : >"$hr/$(printf 'bad\377name')"; touch -d '4 days ago' "$hr/$(printf 'bad\377name')"
out2="$T/out2.md"
if ! CRSS_AUDIT_WORKSPACE="$ws2" CRSS_AUDIT_SESSIONS="$T/sess2" CRSS_AUDIT_PROC="$T/p2" CRSS_AUDIT_OUT="$out2" CRSS_AUDIT_SAMPLE_S=0 python3 "$S" --no-post >"$T/daily2" 2>"$T/err2"; then
  echo "FAIL ws2 audit exited: $(cat "$T/err2")"
  fail=1
fi
[ ! -e "$T/hook-ran" ] || { echo "FAIL the audit ran a repo's fsmonitor hook"; fail=1; }
grep -q '^| hook-repo |' "$out2" || { echo "FAIL repo with a non-UTF-8 file name missing from the report"; fail=1; }
r2=$(grep '^| hook-repo |' "$out2")
case "$r2" in *"| 1 | 1 | 0 | 0 | - |"*) ;; *) echo "FAIL non-UTF-8 untracked file not counted old: $r2"; fail=1 ;; esac
r2=$(grep '^| wt-repo |' "$out2")
case "$r2" in *"| 0 | 0 | 0 | 2 | - |"*) ;; *) echo "FAIL dirty/unpushed worktrees counted stray: $r2"; fail=1 ;; esac
r2=$(grep '^| no-remote-repo |' "$out2")
case "$r2" in *"| 1 | 0 | 0 | 0 | - |"*) ;; *) echo "FAIL no-remote worktree counted stray: $r2"; fail=1 ;; esac
r2=$(grep '^| space repo |' "$out2")
case "$r2" in *"| 1 | 1 | 0 | 0 | - |"*) ;; *) echo "FAIL spaced untracked path not counted old: $r2"; fail=1 ;; esac

# Git metadata is fetched once per repository/worktree group, and reflogs once for all branches.
mkdir -p "$T/gitlog" "$T/ws3" "$T/sess3" "$T/p3"
echo "200000.0 0" >"$T/p3/uptime"
cat >"$T/gitlog/git" <<EOF
#!/bin/sh
( while [ "\$1" = -c ]; do shift 2; done; echo "\$*" ) >>"$T/git.calls"
exec "$(command -v git)" "\$@"
EOF
chmod +x "$T/gitlog/git"
cr="$T/ws3/calls-repo"; git init -q -b main "$cr"; git -C "$cr" commit -q --allow-empty -m a
for b in tmp-a tmp-b tmp-c; do GIT_COMMITTER_DATE=$OLD git -C "$cr" branch "$b"; done
git -C "$cr" worktree add -q --detach "$T/ws3/calls-wt" HEAD
: >"$T/git.calls"
PATH="$T/gitlog:$T/bin:$PATH" CRSS_AUDIT_WORKSPACE="$T/ws3" CRSS_AUDIT_SESSIONS="$T/sess3" CRSS_AUDIT_PROC="$T/p3" CRSS_AUDIT_OUT="$T/out3.md" CRSS_AUDIT_SAMPLE_S=0 python3 "$S" --no-post >/dev/null 2>"$T/err3" || { echo "FAIL calls audit: $(cat "$T/err3")"; fail=1; }
for want in "reflog show" "worktree list" "for-each-ref" "rev-parse --git-common-dir"; do
  n=$(grep -c "^$want" "$T/git.calls")
  [ "$n" = 1 ] || { echo "FAIL repeated git $want calls: $n"; fail=1; }
done

# A valid session row with null dir must not crash the worktree stray scan.
cat >"$T/bin/crss" <<'EOF'
#!/bin/sh
echo '[{"name":"nulldir","sid":"x","dir":null}]'
EOF
chmod +x "$T/bin/crss"
o=$(python3 "$S" --no-post 2>&1); rc=$?
[ "$rc" = 0 ] && ! grep -q Traceback <<<"$o" || { echo "FAIL null session dir: rc=$rc out=$o"; fail=1; }

# Malformed crss rows must not crash the audit; non-finite numeric knobs are rejected.
cat >"$T/bin/crss" <<'EOF'
#!/bin/sh
printf '%s\n' "$FAKE_CRSS_JSON"
EOF
chmod +x "$T/bin/crss"
for bad in '[1]' '[{"dir":"/x"}]' '[{"name":1}]'; do
  out=$(FAKE_CRSS_JSON="$bad" python3 "$S" --procs --no-post 2>&1); rc=$?
  [ "$rc" = 0 ] && ! grep -q Traceback <<<"$out" || { echo "FAIL malformed crss row ($bad): rc=$rc out=$out"; fail=1; }
done
out=$(CRSS_AUDIT_SAMPLE_S=nan python3 "$S" --procs --no-post 2>&1); rc=$?
[ "$rc" = 2 ] && grep -q 'bad CRSS_AUDIT_SAMPLE_S' <<<"$out" || { echo "FAIL non-finite sample knob: rc=$rc out=$out"; fail=1; }
# Malformed crss rows are treated as unavailable instead of crashing the audit.
printf '#!/bin/sh\necho '"'"'[{"name":5,"dir":null}]'"'"'\n' >"$T/bin/crss"
chmod +x "$T/bin/crss"
o=$(python3 "$S" --procs --no-post 2>&1); rc=$?
[ "$rc" = 0 ] || { echo "FAIL malformed crss row exit $rc: $o"; fail=1; }
grep -q Traceback <<<"$o" && { echo "FAIL malformed crss row traceback: $o"; fail=1; }
# Non-finite numeric knobs are rejected with exit 2 instead of crashing time.sleep.
o=$(CRSS_AUDIT_SAMPLE_S=nan python3 "$S" --procs --no-post 2>&1); rc=$?
[ "$rc" = 2 ] || { echo "FAIL non-finite sample exit $rc: $o"; fail=1; }
grep -q Traceback <<<"$o" && { echo "FAIL non-finite sample traceback: $o"; fail=1; }
# A failed `crss ls` must be named in the report: stale dirs and stray worktrees are otherwise read as facts.
printf '#!/bin/sh\nexit 1\n' >"$T/bin/crss"
o=$(python3 "$S" --no-post 2>&1)
grep -q 'crss ls failed or returned no sessions' <<<"$o" || { echo "FAIL report silent on failed crss ls: $o"; fail=1; }
# A long post must fit the bus limit, and a rejected post must fail the run (a same-day key conflict must not).
mkdir -p "$T/ws4/big" "$T/bus2/bin"
printf '#!/bin/sh\necho '"'"'[{"name":"own","dir":"%s/ws4/big"}]'"'"'\n' "$T" >"$T/bin/crss"; chmod +x "$T/bin/crss"
cat >"$T/bus2/bin/coordination_bus_cli.py" <<'EOF'
import os, sys
a = sys.argv
to, s, mode = a[a.index("--recipient") + 1], a[a.index("--summary") + 1], os.environ.get("STUB", "limit")
if mode == "conflict": print("IDEMPOTENCY_CONFLICT"); sys.exit(1)
if mode == "reject" or len(s) > 4000: print("INVALID_INPUT"); sys.exit(1)
open("posts", "a").write(to + " " + s + "\n")
EOF
big="$T/ws4/big"; git init -q -b main "$big"; git -C "$big" commit -q --allow-empty -m a
for i in $(seq 1 40); do GIT_COMMITTER_DATE=$OLD git -C "$big" branch "tmp-leftover-$i"; done
bus() { CRSS_AUDIT_BUS_DIR="$T/bus2" CRSS_AUDIT_WORKSPACE="$T/ws4" CRSS_AUDIT_OUT="$T/out4.md" python3 "$S" "$@" >/dev/null 2>&1; }
bus; rc=$?
[ "$rc" = 0 ] || { echo "FAIL long post run rc=$rc"; fail=1; }
grep -q "^own Lane leftovers (40).*(cut, [0-9]* chars; full list: $T/out4.md)$" "$T/bus2/posts" || { echo "FAIL long post not accepted by the bus"; fail=1; }
# An unchanged list keeps its key as it ages, so the bus refuses the repeat; a new leftover gets a new key.
lane_key() { : >"$T/bus/posts"; CRSS_AUDIT_BUS_DIR="$T/bus" CRSS_AUDIT_WORKSPACE="$T/ws4" CRSS_AUDIT_OUT="$T/out4.md" python3 "$S" >/dev/null 2>&1; grep -o 'lanes-own-[^ ]*' "$T/bus/posts"; }
k1=$(lane_key); a1=$(grep -o 'tmp-leftover-1 in big [0-9]*h' "$T/bus/posts")
sed -i "s/ $OLD / $((OLD - 86400)) /" "$big"/.git/logs/refs/heads/tmp-leftover-*
k2=$(lane_key); a2=$(grep -o 'tmp-leftover-1 in big [0-9]*h' "$T/bus/posts")
c1=$(printf '%s' "$k1" | sed -E 's/-[0-9]{4}-W[0-9]{2}-/-W-/'); c2=$(printf '%s' "$k2" | sed -E 's/-[0-9]{4}-W[0-9]{2}-/-W-/')
[ -n "$k1" ] && [ -n "$a1" ] && [ "$a1" != "$a2" ] && [ "$c1" = "$c2" ] || { echo "FAIL aged list changed its key: $k1 ($a1) / $k2 ($a2)"; fail=1; }
GIT_COMMITTER_DATE=$OLD git -C "$big" branch tmp-leftover-41
k3=$(lane_key); c3=$(printf '%s' "$k3" | sed -E 's/-[0-9]{4}-W[0-9]{2}-/-W-/'); [ -n "$k3" ] && [ "$c3" != "$c1" ] || { echo "FAIL new leftover kept the old key: $k3"; fail=1; }
long="$T/$(printf 'd%.0s' $(seq 1 230))"; mkdir -p "$long"
CRSS_AUDIT_BUS_DIR="$T/bus2" CRSS_AUDIT_WORKSPACE="$T/ws4" CRSS_AUDIT_OUT="$long/out.md" python3 "$S" >/dev/null 2>&1 || { echo "FAIL long report path pushes the post over the limit"; fail=1; }
for args in "" --procs; do
  # shellcheck disable=SC2086
  STUB=reject bus $args; rc=$?
  [ "$rc" = 1 ] || { echo "FAIL rejected post must fail the run ${args:-daily}: rc=$rc"; fail=1; }
  # shellcheck disable=SC2086
  STUB=conflict bus $args; rc=$?
  [ "$rc" = 0 ] || { echo "FAIL key conflict must not fail the run ${args:-daily}: rc=$rc"; fail=1; }
done
# Control characters and newlines in repo, scratch or stale folder names must not reach the report raw.
ws5="$T/ws5"; sess5="$T/sess5"; mkdir -p "$ws5" "$sess5" "$T/p5"
echo "200000.0 0" >"$T/p5/uptime"
evil5=$ws5/$(printf 'evil\033[31mRED'); mkdir -p "$evil5/.git" "$evil5/$(printf 'tmp\nFAKE')" 
mkdir -p "$sess5/$(printf 'old\033[2JBOOM')"; touch -d '9 days ago' "$sess5/$(printf 'old\033[2JBOOM')" 
printf '#!/bin/sh\necho '"'"'[]'"'"'\n' >"$T/bin/crss"; chmod +x "$T/bin/crss"
out5="$T/out5.md"
o5=$(CRSS_AUDIT_WORKSPACE="$ws5" CRSS_AUDIT_SESSIONS="$sess5" CRSS_AUDIT_PROC="$T/p5" CRSS_AUDIT_OUT="$out5" CRSS_AUDIT_SAMPLE_S=0 python3 "$S" --no-post 2>&1)
if grep -q $'\033' <<<"$o5"; then echo "FAIL control characters escaped into audit stdout"; fail=1; fi
if grep -q $'\033' "$out5"; then echo "FAIL control characters escaped into audit report"; fail=1; fi
if grep -q '^FAKE' <<<"$o5"; then echo "FAIL newline in scratch folder injected a report line"; fail=1; fi
grep -qF '| evil [31mRED |' "$out5" && grep -qF '| tmp FAKE |' "$out5" || { echo "FAIL sanitized repo/scratch name missing from report"; fail=1; }
grep -qxF 'old [2JBOOM' "$out5" || { echo "FAIL stale session folder name not sanitized"; fail=1; }

[ $fail = 0 ] && echo "ok workspace-audit-lanes"; exit $fail
