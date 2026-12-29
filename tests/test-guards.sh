#!/usr/bin/env bash
# Guard hooks: one block and one allow case per PreToolUse guard (plus the named brief patterns).
set -u
# shellcheck disable=SC1090,SC1091
. "$(dirname "$0")/lib/no-live-model.sh"
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
G="$ROOT/hooks/guards"
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
fail=0
run() { # name want(block|allow) script json
  local name=$1 want=$2 script=$3 json=$4 err rc
  err=$(printf '%s' "$json" | python3 "$G/$script" 2>&1 >/dev/null); rc=$?
  if [ "$want" = block ]; then
    case "$err" in
      "") echo "FAIL $name: block had no reason (rc=$rc)"; fail=1 ;;
      *$'\n'*) echo "FAIL $name: block reason is not one line: $err"; fail=1 ;;
      *) [ "$rc" -eq 2 ] || { echo "FAIL $name: block rc=$rc, want 2"; fail=1; } ;;
    esac
  elif [ "$rc" -ne 0 ] || [ -n "$err" ]; then
    echo "FAIL $name: want allow, got rc=$rc err='$err'"; fail=1
  fi
}
jcmd() { printf '{"tool_name":"Bash","tool_input":{"command":"%s"}}' "$1"; }
jwrite() { printf '{"tool_name":"Write","tool_input":{"file_path":"%s","content":"%s"}}' "$1" "$2"; }

# pattern-kill-guard
run pkill-f block pattern-kill-guard.py "$(jcmd 'pkill -f until')"
run killall block pattern-kill-guard.py "$(jcmd 'killall python')"
run pgrep-xargs block pattern-kill-guard.py "$(jcmd 'pgrep -f foo | xargs kill')"
run xargs-procsub block pattern-kill-guard.py "$(jcmd 'xargs kill < <(pgrep -f foo)')"
run xargs-procsub-allow allow pattern-kill-guard.py "$(jcmd 'xargs kill < <(grep x pids)')"
run procsub-runs block pattern-kill-guard.py "$(jcmd 'cat < <(pkill -f x)')"
run procsub-runs2 block pattern-kill-guard.py "$(jcmd 'cat < <(echo hi; killall node)')"
run procsub-pipe block pattern-kill-guard.py "$(jcmd 'cat <(pgrep foo) | xargs kill')"
run procsub-done allow pattern-kill-guard.py "$(jcmd 'cat < <(pgrep foo); echo 1 | xargs kill')"
run procsub-pid allow pattern-kill-guard.py "$(jcmd 'kill 12345 < <(pgrep foo)')"
run procsub-word allow pattern-kill-guard.py "$(jcmd 'xargs kill < <(grep pgrep.txt list)')"
run pkill-name block pattern-kill-guard.py "$(jcmd 'pkill -9 python3')"
run pkill-plain block pattern-kill-guard.py "$(jcmd 'pkill sshd')"
run kill-pid allow pattern-kill-guard.py "$(jcmd 'kill 12345')"
run pgrep-read allow pattern-kill-guard.py "$(jcmd 'pgrep -f foo')"
run pgrep-while block pattern-kill-guard.py "$(jcmd 'pgrep -f foo | while read -r p; do kill $p; done')"
run pgrep-while-bin block pattern-kill-guard.py "$(jcmd 'pgrep -f foo | while read -r p; do /bin/kill \"$p\"; done')"
run pgrep-while-usrbin block pattern-kill-guard.py "$(jcmd 'pgrep -f foo | while read -r p; do /usr/bin/kill \"$p\"; done')"
run pgrep-heredoc-cat allow pattern-kill-guard.py "$(jcmd 'pgrep x | while read p; do cat <<'\''EOF'\''\nkill $p\nEOF\ndone')"
run pgrep-heredoc-dot block pattern-kill-guard.py "$(jcmd 'pgrep x | while read p; do . /dev/stdin <<'\''EOF'\''\nkill $p\nEOF\ndone')"
run pgrep-heredoc-sudo-s block pattern-kill-guard.py "$(jcmd 'pgrep x | while read p; do sudo -s <<'\''EOF'\''\nkill $p\nEOF\ndone')"
run pgrep-while-lines block pattern-kill-guard.py "$(jcmd 'pgrep -f foo | sort -n | while IFS= read -r p\ndo\n  kill -9 $p\ndone')"
run pgrep-while-eol block pattern-kill-guard.py "$(jcmd 'pgrep -f foo |\nwhile read -r p; do kill $p; done')"
run pgrep-while-eol-blank block pattern-kill-guard.py "$(jcmd 'pgrep -f foo |\n\nwhile read -r p; do kill $p; done')"
run kill0-loop allow pattern-kill-guard.py "$(jcmd 'pgrep -f foo | while read -r p; do kill -0 $p; done')"
run killl-loop allow pattern-kill-guard.py "$(jcmd 'pgrep -f foo | while read -r p; do kill -l $p; done')"
run kill0-then-kill block pattern-kill-guard.py "$(jcmd 'pgrep -f foo | while read -r p; do kill -0 $p; kill $p; done')"
run pgrep-while-print allow pattern-kill-guard.py "$(jcmd 'pgrep -f foo | while read -r p; do echo $p; done; kill $PID')"
run pgrep-other-loop allow pattern-kill-guard.py "$(jcmd 'pgrep -f foo | head; while read -r x; do kill $PID; done <pids')"
run pgrep-search allow pattern-kill-guard.py "$(jcmd 'rg pgrep|while|kill hooks/')"
run pgrep-while-echo allow pattern-kill-guard.py "$(jcmd 'pgrep -f foo | while read -r p; do echo never kill $p; done')"
run pgrep-while-amp block pattern-kill-guard.py "$(jcmd 'pgrep -f foo 2>&1 | { while read -r p; do for i in 1; do :; done; kill $p; done; }')"
long=$(for _ in {1..5500}; do printf 'pgrep a | while b\\n'; done)
start=$SECONDS
run pgrep-long allow pattern-kill-guard.py "$(jcmd "$long")"
(( SECONDS - start < 8 )) || { echo "FAIL pgrep-long: took $((SECONDS - start))s"; fail=1; }
run pgrep-or-loop allow pattern-kill-guard.py "$(jcmd 'pgrep -f foo || while sleep 1; do kill -0 $PID; done')"
run shell-any-case block pattern-kill-guard.py '{"tool_name":"BASH","tool_input":{"command":"pkill -f until"}}'
run ss-listing-loop block pattern-kill-guard.py "$(jcmd 'PIDS=$(ss -ltnp | awk '\''NR>1 {print $NF}'\'' | cut -d, -f2 | cut -d= -f2); ss -ltnp | grep '\'':8080 '\''; for p in $PIDS; do kill $p; done')"
run ss-listing-while block pattern-kill-guard.py "$(jcmd 'ss -ltnp | awk '\''{print $NF}'\'' | while read p; do kill $p; done')"
run lsof-unfiltered block pattern-kill-guard.py "$(jcmd 'kill $(lsof -ti)')"
run lsof-port-allow allow pattern-kill-guard.py "$(jcmd 'kill $(lsof -ti :8080)')"
run ss-port-allow allow pattern-kill-guard.py "$(jcmd 'ss -ltnp '\''sport = :8080'\'' | while read p; do kill $p; done')"
run ss-port-kill-allow allow pattern-kill-guard.py "$(jcmd 'kill $(ss -ltnp '\''sport = :8080'\'' | awk '\''{print $NF}'\'')')"
run lsof-backtick-block block pattern-kill-guard.py "$(jcmd 'kill `lsof -ti`')"
run lsof-backtick-port-allow allow pattern-kill-guard.py "$(jcmd 'kill `lsof -ti :8080`')"
run ss-backtick-for block pattern-kill-guard.py "$(jcmd 'for p in `ss -ltnp`; do kill $p; done')"
run ss-backtick-assign block pattern-kill-guard.py "$(jcmd 'P=`ss -ltnp`; kill $P')"
run ss-backtick-shell block pattern-kill-guard.py "$(jcmd 'bash -c '\''kill `ss -ltnp`'\''')"
run ss-grep-invert block pattern-kill-guard.py "$(jcmd 'ss -ltnp | grep -v :22 | xargs kill')"
run ss-grep-invert-port allow pattern-kill-guard.py "$(jcmd 'ss -ltnp | grep -v :22 | grep :8080 | xargs kill')"

# only a word the shell runs counts
while IFS= read -r c; do run "kill-runs: $c" block pattern-kill-guard.py "$(jcmd "$c")"; done <<'E'
sudo -n pkill x
sudo -s pkill x
sudo -u bob /usr/bin/pkill x
cd /x && timeout 5 pkill -f y
X=1 killall node
if true; then pkill x; fi
echo hi; pkill x
bash -c 'pkill -f x'
bash -lc \"sleep 1; killall x\"
ssh -i key host 'pkill -f x'
ssh host pkill x
eval 'pkill x'
echo \"$(pkill x)\"
bash <<EOF\npkill x\nEOF
kill $(pgrep -f x)
kill -9 \"$(pgrep -f x)\"
pgrep x | grep -v 1 | xargs -r kill -9
pgrep x | xargs -I {} kill {}
'pkill' x
p\\kill x
$'pkill' x
p$'k'ill x
$'\\x70kill' x
$\"pkill\" x
(pkill x)
pkill -P 123 -f x
pkill -P 123 x
f() { pkill x; }
cat <<EOF >f\nsafe\nEOF\npkill x
echo $((1 << 2))\npkill x
bash <<< 'pkill -f x'
trap 'pkill -f x' EXIT
echo \"$(printf \"%s\" x; pkill x)\"
for p in $(pgrep -f x); do kill $p; done
for p in `pgrep x`\ndo\nsudo -n kill $p\ndone
pgrep x | while read p; do sudo -n kill $p; done
sudo --user root pkill x
su -c 'pkill -f x' root
env -S 'pkill -f x'
x=1 pgrep x | while read p; do kill $p; done
setsid pgrep x | while read p; do kill $p; done
timeout 5 pgrep x | while read p; do nice -n 5 kill $p; done
sh -c \"kill \"$(pgrep x)\"\"
eval \"kill \"$(pgrep x)\"\"
eval \"cd /x; kill \"$(pgrep x)\"\"
while read p; do kill \"$p\"; done < <(pgrep -f x)
while read p; do kill $p; done <<< \"$(pgrep x)\"
cat <<EOF | bash\npkill -f x\nEOF
cat <<'EOF' | ssh host sudo bash\npkill -f x\nEOF
pgrep x | xargs -I{} sh -c 'kill {}'
trap -- 'pkill -f x' EXIT
bash -euo pipefail <<EOF\npkill x\nEOF
ssh host bash -s <<'EOF'\npkill x\nEOF
cat <<'EOF' | bash -se -- -n\npkill x\nEOF
sudo -u root pgrep x | while read p; do kill $p; done
while read p; do kill $p; done <<< \"$(sudo -n pgrep x)\"
E
while IFS= read -r c; do run "kill-named: $c" allow pattern-kill-guard.py "$(jcmd "$c")"; done <<'E'
rg pkill hooks/
rg -n 'pkill|killall' .
echo no pkill -f, killall or pgrep loop
git commit -m 'guard: no pkill; killall is out'
cat >brief.md <<'EOF'\nnever run\npkill -f x\nEOF
cat >brief.md <<EOF\npkill -f x\nEOF
command -v pkill
which killall
ls # pkill x
case $x in pkill) echo a;; esac
echo x > pkill
grep -c 'pgrep x | xargs kill' f; kill $PID
pgrep x | xargs kill -0
ssh host 'echo pkill'
P=$(pgrep -f x); echo $P
pkill -V 2>/dev/null
pkill -TERM -P 123
kill -0 $(pgrep -f x)
tools=(pkill pgrep\nkillall); echo a
echo \"pgrep\" | while read l; do kill $l; done
cat <<EOF\n\tEOF\npkill x\nEOF
for p in $(pgrep -f x); do echo $p; done; kill $PID
x=1 pgrep x | while read p; do echo $p; done; kill $PID
sh -c \"kill $PID\" $(pgrep x)
sh -c \"echo \"$(pgrep x)\"\"
eval \"kill $PID; echo \"$(pgrep x)\"\"
while read p; do echo $p; done < <(pgrep x); kill $PID
while read p; do kill $p; done <pids; pgrep x
cat <<EOF | tee brief.md\npkill -f x\nEOF
cat <<EOF >brief.md\npkill -f x\nEOF\nbash run.sh
pgrep x | xargs sh -c 'echo $1; kill -0 $1' _
pgrep x | xargs sh -c 'echo $1; kill $PID' _
cat <<'EOF' | ssh host 'cat >brief.md'\npkill x\nEOF
ssh host 'cat >brief.md' <<'EOF'\npkill x\nEOF
bash post.sh <<'EOF'\npkill x\nEOF
ssh host <<'EOF' 'cat >brief.md'\npkill x\nEOF
bash post.sh -fsSL <<'EOF'\npkill x\nEOF
bash -n <<< 'pkill x'
bash -c 'cat >brief.md' <<< 'pkill x'
while read p; do kill $p; done <pids >\"log-$(pgrep x)\"
E

# commit-trailer-guard
run commit-clean allow commit-trailer-guard.py "$(jcmd "git commit -m 'Co-Authored-By: model'")"
run commit-session block commit-trailer-guard.py "$(jcmd "git commit -m 'Claude-Session: abc'")"
run commit-link block commit-trailer-guard.py "$(jcmd "git commit -m 'see https://claude.ai/code/session_abc'")"
run pr-footer allow commit-trailer-guard.py "$(jcmd "gh pr create --body 'Co-Authored-By: model'")"
run merge-m block commit-trailer-guard.py "$(jcmd "git merge --no-ff -m 'Claude-Session: abc'")"

# message and body files written by an earlier call are read too
printf 'fix\n\nClaude-Session: abc\n' >"$T/body.md"; printf 'fix\n' >"$T/clean.md"; mkdir -p "$T/sub"; cp "$T/body.md" "$T/sub/b.md"
jcwd() { printf '{"tool_name":"Bash","cwd":"%s","tool_input":{"command":"%s"}}' "$T" "$1"; }
run file-F block commit-trailer-guard.py "$(jcwd 'git commit -F body.md')"
run file-eq block commit-trailer-guard.py "$(jcwd 'git commit --file=body.md')"
run file-bundled block commit-trailer-guard.py "$(jcwd 'git commit -aF body.md')"
cp "$T/body.md" "$T/File.md"
run file-attached block commit-trailer-guard.py "$(jcwd 'git commit -FFile.md')"
run file-body block commit-trailer-guard.py "$(jcwd 'gh pr create --title fix#12 --body-file body.md')"
run file-edit block commit-trailer-guard.py "$(jcwd 'gh pr edit 3 -F body.md')"
run file-cd block commit-trailer-guard.py "$(jcwd 'cd sub && git commit -F b.md')"
run file-C block commit-trailer-guard.py "$(jcwd 'git -C sub commit -F b.md')"
run file-C-twice block commit-trailer-guard.py "$(jcwd 'git -C sub add x && git -C sub commit -F b.md')"
HOME="$T" run file-var block commit-trailer-guard.py "$(jcwd 'git commit -F $HOME/body.md')"
run merge-F block commit-trailer-guard.py "$(jcwd 'git merge --no-ff x -F body.md')"
run merge-Fatt block commit-trailer-guard.py "$(jcwd 'git merge --no-ff x -FFile.md')"
run merge-file block commit-trailer-guard.py "$(jcwd 'git merge --no-ff x --file=body.md')"
run merge-plain allow commit-trailer-guard.py "$(jcwd 'git merge --no-ff x')"
run file-clean allow commit-trailer-guard.py "$(jcwd 'git commit -F clean.md')"
run file-missing allow commit-trailer-guard.py "$(jcwd 'git commit -F nothing.md')"
run file-stdin allow commit-trailer-guard.py "$(jcwd 'git commit -F -')"
# message files written through the edit tools
run msg-write block commit-trailer-guard.py "$(jwrite /r/.git/COMMIT_EDITMSG 'Claude-Session: abc')"
run msg-write-clean allow commit-trailer-guard.py "$(jwrite /r/.git/COMMIT_EDITMSG 'Co-Authored-By: model')"
run msg-write-other allow commit-trailer-guard.py "$(jwrite /r/notes.md 'Claude-Session: abc')"
run msg-edit block commit-trailer-guard.py '{"tool_name":"Edit","tool_input":{"file_path":"/r/.git/MERGE_MSG","old_string":"x","new_string":"Claude-Session: abc"}}'
run msg-edit-removes allow commit-trailer-guard.py '{"tool_name":"Edit","tool_input":{"file_path":"/r/.git/MERGE_MSG","old_string":"Claude-Session: abc","new_string":""}}'
run msg-multiedit block commit-trailer-guard.py '{"tool_name":"MultiEdit","tool_input":{"file_path":"/r/.git/SQUASH_MSG","edits":[{"old_string":"x","new_string":"Claude-Session: abc"}]}}'

# private-repo-guard
run repo-bare block private-repo-guard.py "$(jcmd 'gh repo create org/name')"
run repo-public block private-repo-guard.py "$(jcmd 'gh repo create --public org/name')"
run repo-private allow private-repo-guard.py "$(jcmd 'gh repo create --private org/name')"
run repo-view allow private-repo-guard.py "$(jcmd 'gh pr view 1')"

# private-repo-guard: a merge honours landing.hold (stand-in hold reader; SWARM_REAL=dir runs the real one)
H=$T/hold; mkdir -p "$H/bin" "$H/swarm/current/src/swarm/core/landing" "$H/tree"
touch "$H/swarm/current/src/swarm/__init__.py" "$H/swarm/current/src/swarm/core/__init__.py" "$H/swarm/current/src/swarm/core/landing/__init__.py"
cat > "$H/swarm/current/src/swarm/core/landing/restack.py" <<'PY'
from datetime import datetime
def _active_holds(entries, now):
    out = {}
    for e in entries:
        until = datetime.fromisoformat(e["until"].replace("Z", "+00:00")).timestamp()
        if now <= until:
            out[(e["repo"], e["branch"]) if "branch" in e else e["repo"]] = {**e, "until": until}
    return out
def _hold_for(holds, repo, branch):
    names = {branch, branch.replace("lane/rv-", "lane/")}
    return holds.get(repo) or next((holds[(repo, b)] for b in names if (repo, b) in holds), None)
PY
for r in frozen partly past open; do
  git init -q -b main "$H/tree/$r"; git -C "$H/tree/$r" remote add origin "https://github.com/fakeorg/$r.git"
  git -C "$H/tree/$r" -c user.name=t -c user.email=t@t commit -q --allow-empty -m base
done
git -C "$H/tree/frozen" worktree add -q -b lane/f1-swarm "$H/tree/frozen-wt"
git -C "$H/tree/partly" checkout -q -b lane/p1-swarm
python3 - "$H" <<'PY'
import json, os, sys
h = os.path.realpath(sys.argv[1])
hold = lambda repo, until="2999-01-01T00:00:00Z", **k: {"repo": f"{h}/tree/{repo}", "owner": "alpha-owner-1221", "until": until, "why": "frozen for a test", **k}
json.dump({"landing": {"hold": [hold("frozen"), hold("partly", branch="lane/p1-swarm"), hold("past", "2020-01-01T00:00:00Z")]}}, open(h + "/routing.json", "w"))
PY
printf '#!/bin/sh\necho "${FAKE_SESSION:-ah_other-1}"\n' > "$H/bin/tmux"
cat > "$H/bin/gh" <<'SH'
#!/bin/sh
case "$3" in 1) echo lane/p1-swarm ;; 2) echo lane/rv-p1-swarm ;; 3) echo lane/p2-swarm ;; *) exit 1 ;; esac
SH
chmod +x "$H/bin/tmux" "$H/bin/gh"
held() { # name want cwd command
  local j; j=$(python3 -c 'import json, sys; print(json.dumps({"tool_name": "Bash", "cwd": sys.argv[1], "tool_input": {"command": sys.argv[2]}}))' "$3" "$4")
  PATH="$H/bin:$PATH" TMUX_PANE=%0 CRSS_TMUX="$H/bin/tmux" COLAND_SWARM="${SWARM_REAL:-$H/swarm}" COLAND_ROUTING="$H/routing.json" run "hold-$1" "$2" private-repo-guard.py "$j"
}
held repo-api block "$T" 'gh api -X PUT repos/fakeorg/frozen/pulls/7/merge -f merge_method=merge -f sha=abc'
held repo-api-quoted block "$T" "set -e; x=\$(gh api --method=PUT 'repos/fakeorg/'frozen'/pulls/7/merge' --jq .sha)"
held repo-pr-R block "$T" 'gh pr checks 7 --watch && gh pr merge 7 --merge -R fakeorg/frozen'
held repo-pr-url block "$T" 'gh pr merge https://github.com/fakeorg/frozen/pull/7 --merge'
held repo-pr-worktree block "$H/tree/frozen-wt" 'gh pr merge --merge'
held repo-pr-cd block "$T" "cd $H/tree/frozen && gh pr merge 7 --merge"
held repo-nested block "$T" "bash -c 'gh pr merge 7 -R fakeorg/frozen'"
held repo-in-quotes block "$T" 'echo "$(gh pr merge 7 -R fakeorg/frozen)"'
held repo-loop block "$T" 'for r in open frozen; do gh api -X PUT repos/fakeorg/$r/pulls/7/merge; done'
held repo-coland block "$T" "coland $H/tree/frozen main t1 lane/a lane/b --pr"
held repo-kland block "$T" "kland $H/tree/frozen lane/a --local"
held branch-number block "$T" 'gh pr merge 1 --merge -R fakeorg/partly'
held branch-api block "$T" 'gh api -X PUT /repos/fakeorg/partly/pulls/1/merge'
held branch-review block "$T" 'gh pr merge 2 --merge -R fakeorg/partly'
held branch-name block "$T" 'gh pr merge lane/p1-swarm --merge -R fakeorg/partly'
held branch-current block "$H/tree/partly" 'gh pr merge --merge'
held branch-coland block "$T" "coland $H/tree/partly main t1 lane/p2-swarm lane/p1-swarm"
held branch-unread block "$T" 'gh pr merge 9 --merge -R fakeorg/partly'
held branch-other allow "$T" 'gh pr merge 3 --merge -R fakeorg/partly'
held repo-env block "$T" 'GH_REPO=fakeorg/frozen gh pr merge 7 --merge'
held repo-subshell block "$H/tree/frozen" '(cd /tmp && pwd); gh pr merge 7 --merge 2>&1'
held repo-redirect block "$T" 'gh api -X PUT repos/fakeorg/frozen/pulls/7/merge>/dev/null'
held repo-comment block "$T" 'gh pr merge 7 -R fakeorg/frozen # -R elsewhere/open'
held branch-redirect block "$T" 'gh pr merge lane/p1-swarm>/dev/null --merge -R fakeorg/partly'
held branch-current-redirect block "$H/tree/partly" 'gh pr merge --merge 2>/dev/null'
held repo-comment-flag block "$T" 'gh pr merge 7 -R fakeorg/frozen --merge # see --help'
held repo-subst block "$T" 'gh pr merge 7 --match-head-commit $(git rev-parse HEAD) -R fakeorg/frozen'
held repo-api-subst block "$T" 'gh api -X PUT -f sha=$(cd /tmp; git rev-parse HEAD) repos/fakeorg/frozen/pulls/7/merge'
held repo-api-env block "$T" 'export GH_REPO=fakeorg/frozen; gh api -X PUT repos/{owner}/{repo}/pulls/7/merge'
held subst-cd block "$H/tree/frozen" 'x=$(cd /tmp && pwd) && gh pr merge 7 --merge'
run hold-surrogate allow private-repo-guard.py '{"tool_name":"Bash","cwd":"/tmp","tool_input":{"command":"cd ~\ud800; gh pr merge 7"}}'
HOME=$H/tree held repo-cd-home block "$T" 'cd "$HOME/frozen" && gh pr merge 7'
held repo-braced-var block "$T" 'repo=frozen; gh api -X PUT "repos/fakeorg/${repo}/pulls/7/merge"'
held repo-coland-env block "$T" "COLAND_TEST=./tests/run.sh coland $H/tree/frozen main t1 lane/a --pr"
held repo-cd-subst block "$H/tree/frozen" 'cd "$(git rev-parse --show-toplevel)" && gh pr merge 7'
held repo-cd-subst-bare block "$H/tree/frozen" 'cd $(git rev-parse --show-toplevel) && gh pr merge 7'
held repo-comment-lines block "$H/tree/frozen" $'# Don\'t squash\ngh pr merge 7 --merge\n# Don\'t delete the branch'
held repo-cd-dashes block "$T" "cd -- $H/tree/frozen && gh pr merge 7"
held repo-export-scope block "$H/tree/frozen" '(export GH_REPO=elsewhere/open; gh pr list); gh pr merge 7'
held repo-coland-nice block "$T" "nice -n 19 coland $H/tree/frozen main t1 lane/a"
held tool-search allow "$H/tree/frozen" 'rg -n kland README.md docs; cat coland a b c d'
held unset-repo allow "$H/tree/open" 'export GH_REPO=fakeorg/frozen; unset GH_REPO; gh pr merge 7'
run hold-odd-cwd allow private-repo-guard.py '{"tool_name":"Bash","cwd":"/tmp\u0000","tool_input":{"command":"gh pr merge 7"}}'
FAKE_SESSION=ah_alpha-9999 held namesake block "$T" 'gh pr merge 7 -R fakeorg/frozen'
held list-and-help allow "$H/tree/frozen" 'gh pr list --search merge; gh pr merge --help'
held expired allow "$T" 'gh pr merge 7 --merge -R fakeorg/past'
held not-held allow "$T" 'gh api -X PUT repos/fakeorg/open/pulls/7/merge'
held other-org allow "$T" 'gh pr merge 7 -R elsewhere/frozen'
held read-only allow "$T" 'gh api repos/fakeorg/frozen/pulls/7/merge; gh pr view 7 -R fakeorg/frozen --json mergeable'
cp -r "$H/swarm" "$H/broken"
printf 'def _hold_for(*a):\n    raise KeyError("why")\n' >> "$H/broken/current/src/swarm/core/landing/restack.py"
SWARM_REAL=$H/broken held crash-create block "$T" 'gh pr merge 3 -R fakeorg/partly; gh repo create org/name'
held mention allow "$H/tree/frozen" 'git commit -m "gh pr merge 7 comes later"; rg "gh pr merge" .'
held heredoc allow "$H/tree/frozen" $'cat > brief.md <<\'EOF\'\ngh pr merge 7 --merge\nEOF'
FAKE_SESSION=ah_alpha-owner-1221 held owner allow "$T" 'gh pr merge 7 -R fakeorg/frozen'
FAKE_SESSION=ah_alpha-desk held owner-desk allow "$T" 'gh pr merge 1 -R fakeorg/partly'
SWARM_REAL=$T/none held no-swarm allow "$T" 'gh pr merge 7 -R fakeorg/frozen'

# broker-order-guard
run broker-submit block broker-order-guard.py "$(jcmd 'python broker.py place_order AAPL 1')"
run broker-stage block broker-order-guard.py "$(jcmd 'python broker.py stage_order AAPL')"
run broker-cancel block broker-order-guard.py "$(jcmd 'python broker.py cancel_order 7')"
run broker-whatif block broker-order-guard.py "$(jcmd 'python broker.py what_if AAPL')"
run broker-tool block broker-order-guard.py '{"tool_name":"mcp__broker__place_order","tool_input":{}}'
run broker-approval block broker-order-guard.py "$(jcmd 'python trade.py --approval EXECUTION_APPROVED_HUMAN')"
run broker-request-eq block broker-order-guard.py "$(jcmd 'curl --request=POST https://api.example/orders')"
run broker-place-async block broker-order-guard.py "$(jcmd 'python broker.py place_order_async AAPL')"
run broker-modify-id block broker-order-guard.py "$(jcmd 'python broker.py modify_order_by_id 7')"
run broker-quote allow broker-order-guard.py "$(jcmd 'python broker.py quote AAPL')"
run broker-status allow broker-order-guard.py "$(jcmd 'python broker.py account_status')"
run broker-positions allow broker-order-guard.py "$(jcmd 'python broker.py positions')"

# broker-order-guard: private broker name is loaded from the overlay denylist, failing closed without it
mkdir -p "$T/overlay"
printf '# host-private terms\nprivbroker\n/home/[a-z]+\n' >"$T/overlay/leak-denylist.txt"
jptool() { printf '{"tool_name":"mcp__%s__orders_place_now","tool_input":{}}' "$1"; }
CRSS_HOME="$T/overlay" run broker-private-term block broker-order-guard.py "$(jptool privbroker)"
CRSS_LEAK_DENYLIST="$T/overlay/leak-denylist.txt" run broker-private-file block broker-order-guard.py "$(jptool privbroker)"
CRSS_HOME="$T/none" run broker-fail-closed block broker-order-guard.py "$(jptool privbroker)"
CRSS_HOME="$T/overlay" run broker-private-other allow broker-order-guard.py "$(jptool othername)"
denylist=${CRSS_LEAK_DENYLIST:-${CRSS_HOME:-${XDG_CONFIG_HOME:-$HOME/.config}/crss}/leak-denylist.txt}
if [ -f "$denylist" ]; then
  i=0
  while IFS= read -r term; do
    i=$((i + 1)); CRSS_LEAK_DENYLIST="$denylist" run "broker-denylist-$i" block broker-order-guard.py "$(jptool "$term")"
  done < <(CRSS_LEAK_DENYLIST="$denylist" python3 -c 'import runpy, sys; sys.path.insert(0, sys.argv[1]); print(*(runpy.run_path(sys.argv[1] + "/broker-order-guard.py")["private_terms"]() or []), sep="\n")' "$G" </dev/null)
fi

# swarm-queue-guard
run swarm-opencode block swarm-queue-guard.py "$(jcmd "opencode$(printf ' ')run brief.md")"
jocmd() { jcmd "${1//OCRUN/opencode$(printf ' ')run}"; } # spelled apart for test-no-live-model.sh
# quoting the phrase is not running it; executing it in any of these forms still is
run quote-grep allow swarm-queue-guard.py "$(jocmd 'grep -rn \"OCRUN\" README.md')"
run quote-rg allow swarm-queue-guard.py "$(jocmd "rg 'x|OCRUN' docs")"
run quote-grep-c allow swarm-queue-guard.py "$(jocmd 'grep -c \"OCRUN\" f')"
run quote-commit allow swarm-queue-guard.py "$(jocmd "git commit -m 'docs: never call OCRUN directly'")"
run quote-after-shell allow swarm-queue-guard.py "$(jocmd 'bash t.sh; grep \"OCRUN\" f')"
i=0
for c in 'OCRUN x' 'timeout 600 OCRUN x' 'env X=1 OCRUN x' '/usr/bin/OCRUN x' 'true && OCRUN x' 'cat b | OCRUN' 'nohup OCRUN x' \
  "bash -c 'OCRUN x'" "/bin/bash -lc 'OCRUN x'" "bash -euc 'OCRUN x'" "eval 'OCRUN x'" 'echo $(OCRUN x)' 'echo \"$(OCRUN x)\"' \
  'xargs OCRUN' 'tmux new-session -d \"OCRUN x\"' 'ssh host \"OCRUN x\"' 'echo a#b && OCRUN x' \
  "bash -cl 'OCRUN x'" "bash -c -- 'OCRUN x'" "bash <<< 'OCRUN x'" "env -S 'OCRUN x'"; do
  i=$((i + 1)); run "exec-$i" block swarm-queue-guard.py "$(jocmd "$c")"
done
# multi-line commands: heredoc text nothing executes and a newline after a shell call are not execution
jml() { python3 -c 'import json,sys; print(json.dumps({"tool_name":"Bash","tool_input":{"command":sys.argv[1].replace("OCRUN","opencode"+" run")}}))' "$1"; }
i=0
for c in $'bash t.sh\ngit commit -m \'docs: never call OCRUN directly\'' \
  $'bash tests/test-guards.sh\nrg \'OCRUN\' docs' \
  $'git commit -m "$(cat <<\'EOF\'\nnever call OCRUN directly\nEOF\n)"' \
  $'gh pr create --body "$(cat <<\'EOF\'\nnever call OCRUN directly\nEOF\n)"' \
  $'cat > n.md <<\'EOF\'\nnever call OCRUN directly\nEOF'; do
  i=$((i + 1)); run "mention-$i" allow swarm-queue-guard.py "$(jml "$c")"
done
i=0
for c in $'bash <<EOF\nOCRUN x\nEOF' \
  $'cat <<EOF | ssh host bash\nOCRUN x\nEOF' \
  $'bash -c "$(cat <<EOF\nOCRUN x\nEOF\n)"' \
  $'bash -c "$(cat <<\'EOF\'\nOCRUN x\nEOF\n)"' \
  $'bash -c "\n$(cat <<\'EOF\'\nOCRUN x\nEOF\n)"' \
  $'ssh host \'cd /x; . env\' <<EOF\nOCRUN x\nEOF' \
  $'cat <<EOF\n$(OCRUN x)\nEOF' \
  $'true\nOCRUN x' \
  $'cat > n.md <<\'EOF\'\ntext\nEOF\nOCRUN x' \
  $'echo $((1<<n))\nOCRUN x' \
  $'bash \\\n -c \'OCRUN x\''; do
  i=$((i + 1)); run "multi-exec-$i" block swarm-queue-guard.py "$(jml "$c")"
done
run swarm-add allow swarm-queue-guard.py "$(jcmd 'swarm add /tmp/brief.md')"
run swarm-queue-write block swarm-queue-guard.py "$(jcmd 'cp /tmp/brief.md /tmp/x/.sessions/launcher-ledger/swarm/queue/x.md')"
run swarm-queue-write2 block swarm-queue-guard.py "$(jcmd 'echo x > swarm/queue/x.md')"
run swarm-queue-wtool block swarm-queue-guard.py "$(jwrite '/tmp/x/.sessions/launcher-ledger/swarm/queue/x.md' 'x')"
run swarm-queue-read allow swarm-queue-guard.py "$(jcmd 'cat /tmp/x/.sessions/launcher-ledger/swarm/queue/x.md')"

# a trailing redirect must not hide the copy destination
run swarm-queue-redir block swarm-queue-guard.py "$(jcmd 'cp /tmp/brief.md swarm/queue/ 2>&1')"
run swarm-queue-redir2 block swarm-queue-guard.py "$(jcmd 'mv /tmp/brief.md swarm/queue/x.md >/dev/null')"
run swarm-queue-read-redir allow swarm-queue-guard.py "$(jcmd 'cp swarm/queue/x.md /tmp/y 2>&1')"
run other-queue-file allow swarm-queue-guard.py "$(jcmd 'date > logs/queue.log; sed -i s/a/b/ src/queue.py')"
run swarm-queue-tdir block swarm-queue-guard.py "$(jcmd 'cp -t swarm/queue /tmp/b.md')"
run swarm-queue-dslash block swarm-queue-guard.py "$(jcmd 'cp a swarm//queue/x.md')"

# brief-format-lint
printf 'cwd: /tmp/work\nlane: any\nTask: do a small thing.\nLine budget: 20 lines.\nTest: bash tests/test-x.sh\n' >"$T/good.md"
printf 'cwd: /tmp/work\nlane: deepseek\nTask: x\nLine budget: 5\nTest: true\n' >"$T/pinned.md"
printf 'cwd: /tmp/work\nlane: any\nTask: x\nTest: true\n' >"$T/nobudget.md"
printf 'cwd: /tmp/work\nlane: any\nTask: x\nLine budget: 5\n' >"$T/notest.md"
printf 'cwd: tmp/work\nlane: any\nTask: x\nLine budget: 5\nTest: true\n' >"$T/rel.md"
{ printf 'cwd: /tmp/work\nlane: any\nTask: x\nLine budget: 5\nTest: true\n'; for i in 1 2 3 4 5 6 7 8 9 10 11; do printf 'line %s\n' "$i"; done; } >"$T/long.md"
run brief-good allow brief-format-lint.py "$(jcmd "swarm add $T/good.md")"
run brief-pinned allow brief-format-lint.py "$(jcmd "swarm add $T/pinned.md")"
run brief-nobudget allow brief-format-lint.py "$(jcmd "swarm add $T/nobudget.md")"
run brief-notest allow brief-format-lint.py "$(jcmd "swarm add $T/notest.md")"
run brief-rel block brief-format-lint.py "$(jcmd "swarm add $T/rel.md")"
run brief-long allow brief-format-lint.py "$(jcmd "swarm add $T/long.md")"
# relative brief paths resolve against the tool call cwd and `cd`
mkdir -p "$T/briefs" "$T/sub"
printf 'cwd: tmp/work\nlane: any\nTask: x\n' >"$T/briefs/rel.md"
printf 'cwd: /tmp/work\nTask: x\n' >"$T/nolane.md"
printf 'cwd: /tmp/work\nlane: any\n' >"$T/nobody.md"
run brief-script-in-briefs allow brief-format-lint.py "$(python3 -c 'import json,sys; print(json.dumps({"tool_name":"Write","cwd":sys.argv[1],"tool_input":{"file_path":"briefs/check.py","content":"print(1)"}}))' "$T")"
run brief-nolane block brief-format-lint.py "$(jcmd "swarm add $T/nolane.md")"
run brief-nobody block brief-format-lint.py "$(jcmd "swarm add $T/nobody.md")"
run brief-write-rel block brief-format-lint.py "$(python3 -c 'import json,sys; print(json.dumps({"tool_name":"Write","cwd":sys.argv[1],"tool_input":{"file_path":"briefs/rel.md","content":open(sys.argv[1]+"/briefs/rel.md").read()}}))' "$T")"
printf 'cwd: tmp/work\nlane: any\nTask: x\n' >"$T/sub/b.md"
run brief-cd-rel block brief-format-lint.py "$(jcwd 'cd sub && swarm add b.md')"
run brief-nl-cd block brief-format-lint.py "$(jcwd 'echo x\ncd sub\nswarm add b.md')"
run brief-arg-rel block brief-format-lint.py "$(jcwd 'swarm add sub/b.md')"

# wide-search-guard: $T/led/swarm/work is heavy; searches run from $T/led unless the command says otherwise
mkdir -p "$T/crss" "$T/led"; printf '# job copies\n%s/led/swarm/work\ngrep %s/led/logs\n' "$T" "$T" >"$T/crss/heavy-dirs.txt"
wide() { # name want command
  local json; json=$(python3 -c 'import json,sys; print(json.dumps({"tool_name":"Bash","cwd":sys.argv[1],"tool_input":{"command":sys.argv[2]}}))' "$T/led" "$3")
  CRSS_HOME="$T/crss" run "wide-$1" "$2" wide-search-guard.py "$json"
}
wide grep-dot block 'grep -rn PATTERN .'
wide grep-default block 'grep -rn PATTERN 2>/dev/null | head'
wide grep-parent block "grep -rlE 'a|b' $T"
wide grep-heavy block 'timeout 60 grep -r x swarm/work/'
wide grep-glob block 'grep -rn x swarm/*'
wide grep-value block 'grep -A 3 -re x --include "*.py" swarm'
wide grep-cd block 'cd swarm && grep -r x .'
wide grep-lines block $'cd swarm\ngrep -r x .'
wide grep-subst block 'echo "$(grep -rl x .)"'
wide grep-shell block "bash -c 'grep -r x .'"
wide grep-exclude allow 'grep -rn x . --exclude-dir=work --exclude-dir=logs'
wide grep-half block 'grep -rn x . --exclude-dir=work'
wide grep-brace allow 'grep -rn x . --exclude-dir={work,logs}'
wide grep-brace2 allow 'grep -rn --exclude-dir={work,logs,.git} x .'
wide grep-brace-miss block 'grep -rn x . --exclude-dir={work,out}'
wide grep-exclude2 allow 'grep -rn --exclude-dir work --exclude-dir=log* x .'
wide grep-job allow 'grep -rn x swarm/work/job1'
wide grep-other allow 'grep -rn x swarm/queue notes'
wide grep-cd-out allow 'cd /tmp/elsewhere && grep -r x .'
wide grep-subshell block '(cd /tmp/elsewhere && ls); grep -r x .'
wide grep-files allow 'grep -n x *.md'
wide grep-pipe allow 'ls | grep run'
wide grep-quoted allow "git commit -m 'never run grep -rn x .'"
wide grep-heredoc allow $'cat > note.md <<\'EOF\'\ngrep -rn x .\nEOF\nls'
wide grep-unknown allow 'grep -rn x "$DIR"'
wide rg allow 'rg -n x .'
wide find-root block 'find / -name foo.py'
wide find-dot block 'find . -name foo.py | head'
wide find-deep block 'find . -maxdepth 9 -name foo.py'
wide grep-only-grep block 'grep -r x logs'
wide grep-only-find allow 'find logs -name foo.py'
wide find-depth allow 'find . -maxdepth 2 -name foo.py'
wide find-prune allow "find . -path '*/work' -prune -o -name foo.py -print"
wide find-prune2 allow 'find . \( -name work -o -name out \) -prune -o -type f -print'
wide find-job allow 'find swarm/work/job1 -name foo.py'
wide history block 'git grep -n x $(git rev-list --all)'
wide git-grep allow 'git grep -n x'
wide history-tick block 'git -C repo grep x `git rev-list --all`'
wide history-quoted block 'git grep x "$(git rev-list --all -- src)"'
wide history-one allow 'git grep -n x $(git rev-list -1 HEAD)'
wide history-max allow 'git grep -n x $(git rev-list --all --max-count=3) -- src'
wide history-branches block 'git grep -n x $(git rev-list --branches)'
wide history-tags block 'git grep -n x $(git rev-list --tags -- src)'
wide history-remotes block 'git grep -n x `git rev-list --remotes=origin`'
wide history-unpushed allow 'git grep -n x $(git rev-list --branches --not --remotes)'
wide history-not-nothing block 'git grep -n x $(git rev-list --all --not)'
wide history-parent-dir block 'git grep -n x $(git -C ../repo rev-list --all -- ../src)'
wide history-range allow 'git grep -n x $(git rev-list --branches main..HEAD)'
wide history-branch-max allow 'git grep -n x $(git rev-list --branches -20)'
wide history-glob block 'git grep -n x $(git rev-list --glob=refs/*)'
wide history-text allow "git commit -m 'guard: refuse git grep \$(git rev-list --all)'"
wide history-log allow 'git log --grep=fix $(git rev-list -5 HEAD)'
wide find-prune-parent allow 'find . -path ./swarm -prune -o -name x -print'
wide find-odd-depth block 'find . -maxdepth ² -name a'
wide comment allow 'ls # ok; grep -r x .'
wide herestring block $'cat <<<EOF\ngrep -r x .'
wide heredoc-open block $'echo $((1<<n))\ngrep -r x .'
# long input stays fast: each of these once took over 20 s
long() { wide "long-$1" allow "$(python3 -c "$2")"; }
SECONDS=0
long history 'print("echo \"" + "git x grep "*8000 + "\"")'
long lines 'print("grep x f <<a" + "\n"*90000 + "b")'
long heredocs 'print("grep x f; cat " + "<<a "*25000)'
[ "$SECONDS" -lt 30 ] || { echo "FAIL long commands took $SECONDS s"; fail=1; }
CRSS_HOME="$T/none" run wide-no-config allow wide-search-guard.py "$(jcwd 'grep -rn x /')"

if [ "$fail" -eq 0 ]; then echo "test-guards: PASS"; else echo "test-guards: FAIL"; exit 1; fi
