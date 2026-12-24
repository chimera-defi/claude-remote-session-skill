#!/usr/bin/env bash
# crss lanes, lint-brief and notify wrappers over swarm.
set -uo pipefail
ROOT=$(cd "$(dirname "$0")/.." && pwd); C=$ROOT/scripts/crss.sh
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
F=0
check() { if "${@:2}"; then echo "PASS: $1"; else echo "FAIL: $1"; F=1; fi; }
export HOME=$T/home CRSS_STATE=$T/state CRSS_CONFIG=$T/none CRSS_TMUX=true CRSS_NO_SYSTEMD=1
mkdir -p "$HOME/.claude/sessions" "$CRSS_STATE"

cat >"$T/routing.json" <<'JSON'
{"lanes": {"alpha": {"cap": 2}, "beta": {"cap": 0}, "gamma": {"cap": 5}},
 "kinds": {}, "repos": {}, "quota": {}, "schedule": {}}
JSON
cat >"$T/METERS.md" <<'MD'
# read me
alpha daily=40 weekly=10 at=2026-12-21 05:00Z
gamma rolling=7 weekly=3
MD
out=$(CRSS_ROUTING=$T/routing.json CRSS_METERS=$T/METERS.md "$C" lanes 2>&1); rc=$?
check "lanes: one line per lane with cap and meter" bash -c '[ "$1" = 0 ] && [ "$(wc -l <<<"$2")" = 3 ] && grep -q "^alpha *cap=2 *meters=daily=40 weekly=10 at=2026-12-21 05:00Z$" <<<"$2" && grep -q "^beta *cap=0 *meters=-$" <<<"$2" && grep -q "^gamma *cap=5 *meters=rolling=7 weekly=3$" <<<"$2"' _ "$rc" "$out"
out=$(CRSS_ROUTING=$T/nope.json "$C" lanes 2>&1); rc=$?
check "lanes: missing routing file is refused" bash -c '[ "$1" = 1 ] && [[ $2 == *"no routing file"* ]]' _ "$rc" "$out"
for j in '[1]' '{"lanes": ["alpha"]}' '{'; do
  printf '%s\n' "$j" >"$T/bad.json"
  out=$(CRSS_ROUTING=$T/bad.json "$C" lanes 2>&1); rc=$?
  check "lanes: malformed routing $j is one error line" bash -c '[ "$1" = 1 ] && [ "$(wc -l <<<"$2")" = 1 ] && [[ $2 == *"cannot read"* ]]' _ "$rc" "$out"
done

cat >"$T/swarm" <<'SH'
#!/usr/bin/env bash
printf '%s\n' "$*" >>"$FAKE_LOG"
case ${1:-} in
  lint-brief) echo "ok $2"; exit "${FAKE_LINT_RC:-0}";;
  notify) echo "swarm-notify $*";;
  pulse) echo "swarm-pulse $*";;
esac
SH
chmod +x "$T/swarm"
cat >"$T/card-lint.py" <<'PY'
import os, sys
open(os.environ["FAKE_LOG"], "a").write("card-lint " + " ".join(sys.argv[1:]) + "\n")
print("LIMIT demo.md:1: only use | only use the tool")
print("LIMITS total=1")
PY
printf 'cwd: /tmp\nlane: any\nFix the thing and test it.\n' >"$T/b.md"
: >"$T/log"
out=$(CRSS_SWARM=$T/swarm CRSS_CARD_LINT=$T/card-lint.py FAKE_LOG=$T/log "$C" lint-brief "$T/b.md" 2>&1); rc=$?
check "lint-brief: runs swarm lint-brief and card-lint --limits, prints hits" bash -c '[ "$1" = 0 ] && [[ $2 == *"ok $3"* && $2 == *"LIMIT demo.md:1"* && $2 == *"LIMITS total=1"* ]] && [ "$(sed -n 1p "$4")" = "lint-brief $3" ] && [ "$(sed -n 2p "$4")" = "card-lint --limits $3" ]' _ "$rc" "$out" "$T/b.md" "$T/log"
: >"$T/log"
out=$(CRSS_SWARM=$T/swarm CRSS_CARD_LINT=$T/card-lint.py FAKE_LOG=$T/log FAKE_LINT_RC=1 "$C" lint-brief "$T/b.md" 2>&1); rc=$?
check "lint-brief: a swarm lint failure sets exit 1 but card-lint still runs" bash -c '[ "$1" = 1 ] && [ "$(wc -l <"$3")" = 2 ]' _ "$rc" "$out" "$T/log"
out=$(CRSS_SWARM=$T/swarm "$C" lint-brief "$T/missing.md" 2>&1); rc=$?
check "lint-brief: missing brief is refused" bash -c '[ "$1" = 1 ] && [[ $2 == *"cannot read"* ]]' _ "$rc" "$out"

: >"$T/log"
out=$(CRSS_SWARM=$T/swarm FAKE_LOG=$T/log "$C" notify add pfx --to box 2>&1); rc1=$?
CRSS_SWARM=$T/swarm FAKE_LOG=$T/log "$C" notify ls >/dev/null 2>&1; rc2=$?
CRSS_SWARM=$T/swarm FAKE_LOG=$T/log "$C" notify rm pfx >/dev/null 2>&1; rc3=$?
check "notify: add/ls/rm pass through to swarm notify" bash -c '[ "$1$2$3" = 000 ] && [ "$(sed -n 1p "$4")" = "notify add pfx --to box" ] && [ "$(sed -n 2p "$4")" = "notify ls" ] && [ "$(sed -n 3p "$4")" = "notify rm pfx" ] && [[ $5 == *"swarm-notify notify add pfx --to box"* ]]' _ "$rc1" "$rc2" "$rc3" "$T/log" "$out"
out=$(CRSS_SWARM=$T/nope "$C" notify ls 2>&1); rc=$?
check "notify: missing swarm CLI is refused" bash -c '[ "$1" = 1 ] && [[ $2 == *"swarm CLI not found"* ]]' _ "$rc" "$out"
: >"$T/log"
out=$(CRSS_SWARM=$T/swarm FAKE_LOG=$T/log "$C" pulse --json --lane alpha --hours 3 2>&1); rc=$?
check "pulse: read-only flags pass through to swarm pulse" bash -c '[ "$1" = 0 ] && [ "$(sed -n 1p "$2")" = "pulse --json --lane alpha --hours 3" ] && [[ $3 == *"swarm-pulse pulse --json --lane alpha --hours 3"* ]]' _ "$rc" "$T/log" "$out"
out=$(CRSS_SWARM=$T/nope "$C" pulse 2>&1); rc=$?
check "pulse: missing swarm CLI is refused" bash -c '[ "$1" = 1 ] && [[ $2 == *"swarm CLI not found"* ]]' _ "$rc" "$out"

cat >"$T/tmux-down" <<'SH'
#!/usr/bin/env bash
case ${1:-} in has-session) exit 1 ;; esac
exit 0
SH
chmod +x "$T/tmux-down"
mkdir -p "$HOME/.claude/projects/p" "$T/down-dir" "$T/dirty"
git -C "$T/dirty" init -q
printf x >"$T/dirty/untracked"
recent=11111111-1111-4111-8111-111111111111
old=22222222-2222-4222-8222-222222222222
dirty=33333333-3333-4333-8333-333333333333
gone=44444444-4444-4444-8444-444444444444
goneold=55555555-5555-4555-8555-555555555555
nodir=66666666-6666-4666-8666-666666666666
notx=77777777-7777-4777-8777-777777777777
for s in "$recent" "$old" "$dirty" "$gone" "$goneold" "$nodir"; do printf '{"type":"assistant"}\n' >"$HOME/.claude/projects/p/$s.jsonl"; done
touch -d '10 days ago' "$HOME/.claude/projects/p/$old.jsonl" "$HOME/.claude/projects/p/$dirty.jsonl" "$HOME/.claude/projects/p/$goneold.jsonl"
printf 'DIR=%s\nSID=%s\n' "$T/down-dir" "$recent" >"$CRSS_STATE/down1.env"
printf 'DIR=%s\nSID=%s\n' "$T/down-dir" "$old" >"$CRSS_STATE/down2.env"
printf 'DIR=%s\nWT=%s\nSID=%s\n' "$T/down-dir" "$T/dirty" "$dirty" >"$CRSS_STATE/down3.env"
printf 'DIR=%s\nSID=%s\n' "$T/gone" "$gone" >"$CRSS_STATE/down4.env"
printf 'DIR=%s\nSID=%s\n' "$T/gone" "$goneold" >"$CRSS_STATE/down5.env"
printf 'DIR=\nSID=%s\n' "$nodir" >"$CRSS_STATE/down6.env"
printf 'DIR=%s\nSID=%s\n' "$T/gone" "$notx" >"$CRSS_STATE/down7.env"
out=$(CRSS_TMUX=$T/tmux-down "$C" gc 2>&1); rc=$?
check "gc: lists a down session with transcript age and worktree state" bash -c '[ "$1" = 0 ] && grep -q "^down1 *down .*no worktree$" <<<"$2"' _ "$rc" "$out"
check "gc: listing leaves a down session resumable" [ -e "$CRSS_STATE/down1.env" ]
out=$(CRSS_TMUX=$T/tmux-down "$C" gc --reap --days 7 2>&1); rc=$?
check "gc --reap --days 7: a recent down session survives" bash -c '[ "$1" = 0 ] && [ -e "$2" ] && grep -q "^down1: kept" <<<"$3"' _ "$rc" "$CRSS_STATE/down1.env" "$out"
check "gc --reap --days 7: an idle down session is removed" [ ! -e "$CRSS_STATE/down2.env" ]
check "gc --reap --days 7: a recent session whose DIR is missing is kept" bash -c '[ -e "$1" ] && grep -q "^down4: kept" <<<"$2"' _ "$CRSS_STATE/down4.env" "$out"
check "gc --reap --days 7: a recent session with an empty DIR is kept" bash -c '[ -e "$1" ] && grep -q "^down6: kept" <<<"$2"' _ "$CRSS_STATE/down6.env" "$out"
check "gc --reap --days 7: an idle session whose DIR is missing is removed" [ ! -e "$CRSS_STATE/down5.env" ]
check "gc --reap --days 7: a missing DIR and no transcript is kept" bash -c '[ -e "$1" ] && grep -q "^down7: kept (no transcript" <<<"$2"' _ "$CRSS_STATE/down7.env" "$out"
check "gc --reap --days 7: a dirty worktree keeps the session and worktree" bash -c '[ -e "$1" ] && [ -d "$2" ] && grep -q "^down3: kept (worktree not removable)" <<<"$3"' _ "$CRSS_STATE/down3.env" "$T/dirty" "$out"

# gc reaps through the same steps as crss reap: marked before anything goes, ignored files archived
cat >"$T/tmux-race" <<'SH'
#!/usr/bin/env bash
# has-session: down at first, and up from the FAKE_UP_FROM-th call for a session; logs the state file's mark
n=${3#=ah_}; f=$CRSS_STATE/$n.env
m=gone; [ ! -f "$f" ] || m=$(grep -c '^REAPED=1$' "$f")
echo "$1 $n mark=$m wt=$([ -d "$FAKE_WTS/$n" ] && echo yes || echo no)" >>"$FAKE_LOG"
case $1 in has-session) [ "$(grep -c "^has-session $n " "$FAKE_LOG")" -ge "${FAKE_UP_FROM:-99}" ]; exit ;; esac
exit 0
SH
chmod +x "$T/tmux-race"
G=$T/gitmain; W=$T/wts; mkdir -p "$W"
git init -q -b main "$G"; git -C "$G" config user.email t@t; git -C "$G" config user.name T
printf 'out/\n' >"$G/.gitignore"; git -C "$G" add .gitignore; git -C "$G" commit -qm base
git init -q --bare "$T/remote.git"; git -C "$G" remote add origin "$T/remote.git"; git -C "$G" push -q origin main
mkwt() { # NAME SID: a down session, idle 10 days, with a clean pushed worktree holding one ignored file
  git -C "$G" worktree add -q -b "session/$1" "$W/$1" main; mkdir "$W/$1/out"; echo keep >"$W/$1/out/result"
  printf 'DIR=%s\nWT=%s\nSID=%s\n' "$W/$1" "$W/$1" "$2" >"$CRSS_STATE/$1.env"
  printf '{"type":"assistant"}\n' >"$HOME/.claude/projects/p/$2.jsonl"; touch -d '10 days ago' "$HOME/.claude/projects/p/$2.jsonl"
}
export FAKE_WTS=$W FAKE_LOG=$T/log
mkwt clean1 88888888-8888-4888-8888-888888888888; : >"$T/log"
out=$(CRSS_TMUX=$T/tmux-race "$C" gc --reap --days 7 2>&1); rc=$?
check "gc --reap: a clean pushed worktree and its state file go, the branch stays" bash -c '[ "$1" = 0 ] && [ ! -e "$2" ] && [ ! -e "$3" ] && git -C "$4" show-ref -q --verify refs/heads/session/clean1 && grep -q "^clean1: reaped (idle 10d)$" <<<"$5"' _ "$rc" "$CRSS_STATE/clean1.env" "$W/clean1" "$G" "$out"
check "gc --reap: ignored files are archived first" bash -c 'a=$(ls "$1"/clean1-*.tgz) && [ "$(tar -xzOf "$a" out/result)" = keep ]' _ "$HOME/backups/reaped-worktree-ignored"
check "gc --reap: marked before the second look and before tmux stops, worktree still there" bash -c 'printf "%s\n" "has-session clean1 mark=0 wt=yes" "has-session clean1 mark=1 wt=yes" "kill-session clean1 mark=1 wt=yes" "kill-session clean1 mark=gone wt=no" | cmp -s - <(grep " clean1 " "$1")' _ "$T/log"
mkwt race1 99999999-9999-4999-8999-999999999999; : >"$T/log"
out=$(FAKE_UP_FROM=2 CRSS_TMUX=$T/tmux-race "$C" gc --reap --days 7 2>&1); rc=$?
check "gc --reap: a session the timer starts meanwhile is kept, unmarked and not stopped" bash -c '[ "$1" = 0 ] && [ -e "$2/out/result" ] && [ -f "$3" ] && ! grep -q "^REAPED=" "$3" && ! grep -q "^kill-session race1 " "$4" && grep -q "^race1: kept (started meanwhile)$" <<<"$5"' _ "$rc" "$W/race1" "$CRSS_STATE/race1.env" "$T/log" "$out"
git -C "$G" worktree lock "$W/race1"
out=$(CRSS_TMUX=$T/tmux-race "$C" gc --reap --days 7 2>&1); rc=$?
check "gc --reap: a worktree git will not remove keeps the session, unmarked" bash -c '[ "$1" = 0 ] && [ -d "$2" ] && [ -f "$3" ] && ! grep -q "^REAPED=" "$3" && grep -q "^race1: kept (worktree not removable)" <<<"$4"' _ "$rc" "$W/race1" "$CRSS_STATE/race1.env" "$out"
echo REAPED=1 >>"$CRSS_STATE/race1.env"
CRSS_TMUX=$T/tmux-race "$C" gc --reap --days 7 >/dev/null 2>&1
check "gc --reap: a mark crss reap left stays when gc keeps the session" [ "$(grep -c '^REAPED=1$' "$CRSS_STATE/race1.env")" = 1 ]
# a closed output pipe or a signal ends gc between its mark and its answer: the kept session must not stay marked
sed -i '/^REAPED=/d' "$CRSS_STATE/race1.env"
mkdir "$T/state2"; cp "$CRSS_STATE/race1.env" "$T/state2/"; mkfifo "$T/pipe"
( exec 9<>"$T/pipe" 8>"$T/pipe" 9>&-; CRSS_STATE=$T/state2 CRSS_TMUX=$T/tmux-race "$C" gc --reap --days 7 >&8 2>/dev/null ); rc=$?
check "gc --reap: a closed output pipe leaves no mark on a kept session" bash -c '[ "$1" != 0 ] && [ -d "$2" ] && ! grep -q "^REAPED=" "$3"' _ "$rc" "$W/race1" "$T/state2/race1.env"
# the state file's session id can be old while a claude still works in the worktree under a new one
mkwt stale1 aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa; sleep 300 & lp=$!
printf '{"pid":%s,"sessionId":"bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb","cwd":"%s"}\n' "$lp" "$W/stale1/out" >"$HOME/.claude/sessions/$lp.json"
out=$(CRSS_TMUX=$T/tmux-race "$C" gc --reap --days 7 2>&1)
check "gc --reap: a worktree a live claude works in under a new session id is kept" bash -c '[ -e "$1/out/result" ] && [ -f "$2" ] && ! grep -q "^REAPED=" "$2" && ! grep -q "^stale1: reaped" <<<"$3"' _ "$W/stale1" "$CRSS_STATE/stale1.env" "$out"
out=$(CRSS_TMUX=$T/tmux-race "$C" reap stale1 2>&1)
check "reap: that worktree is kept too, with the pid named" bash -c '[ -e "$1/out/result" ] && [ -f "$2" ] && grep -q "claude $4 is still running" <<<"$3"' _ "$W/stale1" "$CRSS_STATE/stale1.env" "$out" "$lp"
kill "$lp"; wait "$lp" 2>/dev/null
out=$(CRSS_TMUX=$T/tmux-race "$C" reap stale1 2>&1)
check "reap: with that claude gone it is removed" bash -c '[ ! -e "$1" ] && [ ! -e "$2" ]' _ "$W/stale1" "$CRSS_STATE/stale1.env"
echo 'exit 0' >"$CRSS_STATE/aa-exit.env"
out=$(CRSS_TMUX=$T/tmux-down "$C" gc 2>&1)
check "gc: a state file that exits is skipped and the rest is listed" bash -c 'grep -q "^aa-exit: bad env file, skipped" <<<"$1" && grep -q "^down1 " <<<"$1"' _ "$out"
rm -f "$CRSS_STATE/aa-exit.env"
# a crss up that read the state file before the mark still opens a pane: its _loop must start nothing
loop1() { printf 'DIR=%s\nSID=x\nCMD=(bash -c "touch %s/ran; rm -f %s/loop1.env")\n%s\n' "$T" "$T" "$CRSS_STATE" "$1" >"$CRSS_STATE/loop1.env"; CRSS_PAUSE=0 timeout 20 "$C" _loop loop1; }
loop1 REAPED=1; rc=$?
check "_loop: a pane opened after gc's mark starts nothing and ends" bash -c '[ "$1" = 0 ] && [ ! -e "$2/ran" ] && [ -f "$3" ]' _ "$rc" "$T" "$CRSS_STATE/loop1.env"
rm -f "$CRSS_STATE/loop1.env"; timeout 20 "$C" _loop loop1; rc=$?
check "_loop: a pane whose state file is gone ends without writing one" bash -c '[ "$1" = 0 ] && [ ! -e "$2" ]' _ "$rc" "$CRSS_STATE/loop1.env"
loop1 ''; rc=$?
check "_loop: the same session without the mark runs" bash -c '[ "$1" = 0 ] && [ -e "$2/ran" ]' _ "$rc" "$T"

out=$(CRSS_TMUX=$T/tmux-down "$C" gc --reap 2>&1); rc=$?
check "gc: --reap without --days is refused" bash -c '[ "$1" = 1 ] && [[ $2 == *"--reap needs --days"* ]]' _ "$rc" "$out"
out=$(CRSS_TMUX=$T/tmux-down "$C" gc --force 2>&1); rc=$?
check "gc: --force is refused" bash -c '[ "$1" = 1 ] && [[ $2 == *"--force is not supported"* ]]' _ "$rc" "$out"

u=$ROOT/systemd/crss-up.service
check "crss-up.service: gc reaps after up, failure ignored, no --force" bash -c '
  mapfile -t e < <(grep "^ExecStart=" "$1")
  [ ${#e[@]} = 2 ] || exit 1
  case ${e[0]} in *"crss up") ;; *) exit 1 ;; esac
  g=${e[1]}
  case $g in ExecStart=-*) ;; *) exit 1 ;; esac
  case $g in *"crss gc --reap --days 7"*) ;; *) exit 1 ;; esac
  case $g in *--force*) exit 1 ;; esac
  exit 0' _ "$u"

mkdir -p "$T/bin"
REAL_NICE=$(command -v nice); REAL_IONICE=$(command -v ionice || true)
[ -z "$REAL_IONICE" ] || ionice -c3 true 2>/dev/null || REAL_IONICE=
cat >"$T/bin/nice" <<SH
#!/usr/bin/env bash
printf 'nice %s\n' "\$*" >>"\${FAKE_LOG:-/dev/null}"
exec $REAL_NICE "\$@"
SH
chmod +x "$T/bin/nice"
if [ -n "$REAL_IONICE" ]; then
  cat >"$T/bin/ionice" <<SH
#!/usr/bin/env bash
printf 'ionice %s\n' "\$*" >>"\${FAKE_LOG:-/dev/null}"
exec $REAL_IONICE "\$@"
SH
  chmod +x "$T/bin/ionice"
fi
cat >"$T/pace.sh" <<SH
#!/usr/bin/env bash
printf '%s %s %s %s\n' "\${OMP_NUM_THREADS:-u}" "\${OPENBLAS_NUM_THREADS:-u}" "\${MKL_NUM_THREADS:-u}" "\${UV_CONCURRENT_BUILDS:-u}" >"\$1"
rm -f "\$CRSS_STATE/\$2.env"
SH
chmod +x "$T/pace.sh"
printf 'DIR=%s\nSID=x\nCMD=(bash %s/pace.sh %s/pace1.out pace1)\n' "$T" "$T" "$T" >"$CRSS_STATE/pace1.env"
: >"$T/log"
PATH="$T/bin:$PATH" CRSS_PAUSE=0 FAKE_LOG=$T/log timeout 20 "$C" _loop pace1; rc=$?
check "pacing: spawned session work runs niced with the thread caps set" bash -c '
  [ "$1" = 0 ] || exit 1
  [ "$(cat "$2")" = "2 2 2 2" ] || exit 1
  grep -q -- "-n 10" "$3" || exit 1
  if [ -n "$4" ]; then grep -q "ionice -c3" "$3" || exit 1; fi
  exit 0' _ "$rc" "$T/pace1.out" "$T/log" "$REAL_IONICE"
printf 'DIR=%s\nSID=x\nCMD=(bash %s/pace.sh %s/pace2.out pace2)\n' "$T" "$T" "$T" >"$CRSS_STATE/pace2.env"
: >"$T/log"
PATH="$T/bin:$PATH" CRSS_PAUSE=0 FAKE_LOG=$T/log OMP_NUM_THREADS=7 timeout 20 "$C" _loop pace2; rc=$?
check "pacing: a caller-set OMP_NUM_THREADS is kept" bash -c '[ "$1" = 0 ] && [ "$(cat "$2")" = "7 2 2 2" ]' _ "$rc" "$T/pace2.out"

cat >"$T/bin/claude" <<'SH'
#!/usr/bin/env bash
printf '%s %s %s %s\n' "${OMP_NUM_THREADS:-u}" "${OPENBLAS_NUM_THREADS:-u}" "${MKL_NUM_THREADS:-u}" "${UV_CONCURRENT_BUILDS:-u}" >"$PACE_CLAUDE_OUT"
rm -f "$CRSS_STATE/pacecl.env"
SH
chmod +x "$T/bin/claude"
printf '%s\n' '{}' >"$HOME/.claude.json"
printf 'DIR=%s\nSID=x\nARGS=()\nENVS=()\n' "$T" >"$CRSS_STATE/pacecl.env"
: >"$T/log"
PATH="$T/bin:$PATH" CRSS_PAUSE=0 FAKE_LOG=$T/log PACE_CLAUDE_OUT=$T/pacecl.out timeout 20 "$C" _loop pacecl; rc=$?
check "pacing: the claude launch is niced with the thread caps set" bash -c '
  [ "$1" = 0 ] || exit 1
  [ "$(cat "$2")" = "2 2 2 2" ] || exit 1
  if [ -n "$4" ]; then grep -q "^nice -n 10 ionice -c3 env " "$3" || exit 1
  else grep -q "^nice -n 10 env " "$3" || exit 1; fi
  exit 0' _ "$rc" "$T/pacecl.out" "$T/log" "$REAL_IONICE"

[ "$F" = 0 ] && echo "ok test-crss-swarm-parity" || exit 1
