#!/usr/bin/env bash
# End-to-end test, part 3: reap, precompact sweep and the bus mirror.
set -uo pipefail
# shellcheck disable=SC1091
# shellcheck source=tests/lib/crss-test-setup.sh
. "$(dirname "$0")/lib/crss-test-setup.sh"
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
out=$(timeout 10 "$C" reap --dry-run 2>&1); rc=$?
check "reap: an unknown option as NAME is refused at once" bash -c '[ "$1" = 1 ] && [[ $2 == *"reap: unknown option: --dry-run"* ]]' _ "$rc" "$out"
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
check "spawn --worktree: a reused merged branch starts at origin/main" [ "$(git -C "$(wt r3)" rev-parse HEAD)" = "$(git -C "$T/repo" rev-parse origin/main)" ]
"$C" spawn r4 "$T/repo" --worktree >/dev/null; git -C "$(wt r4)" commit -q --allow-empty -m unmerged
"$C" reap r4 >/dev/null
out=$("$C" spawn r4 "$T/repo" --worktree 2>&1); rc=$?
check "spawn --worktree: an unmerged kept branch is refused with how to proceed" bash -c '[ "$1" = 1 ] && [[ $2 == *"unmerged commits"* && $2 == *"branch -D session/r4"* ]] && grep -qx REAPED=1 "$3/r4.env"' _ "$rc" "$out" "$CRSS_STATE"
"$C" spawn r5 "$T/repo" --worktree >/dev/null; echo keep >"$(wt r5)/keep"; "$C" reap r5 >/dev/null
"$C" spawn r5 "$T/repo" --worktree >/dev/null
check "spawn --worktree: reuses a kept worktree on a merged branch" bash -c "[ -f '$(wt r5)/keep' ] && [ -e '$CRSS_STATE/r5.env' ]"
"$C" reap r5 >/dev/null
echo base-version >"$T/repo/keep"; git -C "$T/repo" add keep; git -C "$T/repo" commit -q -m tracked-keep; git -C "$T/repo" push -q origin main
"$C" spawn r5 "$T/repo" --worktree >/dev/null
check "spawn --worktree: reuse does not overwrite an untracked file the base tracks" [ "$(cat "$(wt r5)/keep")" = keep ]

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
git -C "$T/plain" worktree add -q -b lane/rv-demo-swarm "$T/plain-rv" main
git -C "$T/plain-rv" commit -q --allow-empty -m "review fix"
"$C" reap "$T/plain-rv" >/dev/null
check "reap path: a clean review worktree with local-only commits is removed, its branch kept" bash -c "[ ! -d '$T/plain-rv' ] && git -C '$T/plain' rev-parse -q --verify lane/rv-demo-swarm >/dev/null"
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
# a submodule path recorded without a .gitmodules entry: git cannot list it, its folder is empty
git -C "$T/super" rm -q --cached .gitmodules && git -C "$T/super" commit -q -m "drop .gitmodules"
git -C "$T/super" worktree add -q -b s4 "$T/s4" main; echo mine >"$T/s4/sm/file"
out=$("$C" reap "$T/s4")
check "reap path: unlisted submodule folder with a file kept" bash -c '[ -f "$1/sm/file" ] && [[ $2 == *"sm is not empty"* ]]' _ "$T/s4" "$out"
rm -f "$T/s4/sm/file"
"$C" reap "$T/s4" >/dev/null
check "reap path: unlisted empty submodule folder removed" [ ! -d "$T/s4" ]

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
setup '55 minutes'; CRSS_PRECOMPACT_SKIP="x pc*" "$C" compact-idle pc1 >/dev/null 2>&1; check "sweep: CRSS_PRECOMPACT_SKIP takes PREFIX*" [ "$(n0)" = 0 ]
CRSS_NO_PRECOMPACT_SWEEP=1 "$C" compact-idle pc1 >/dev/null 2>&1; check "sweep: CRSS_NO_PRECOMPACT_SWEEP is honoured" [ "$(n0)" = 0 ]
CRSS_NO_PRECOMPACT=1 "$C" compact-idle pc1 >/dev/null 2>&1; check "sweep: CRSS_NO_PRECOMPACT is honoured" [ "$(n0)" = 0 ]
"$C" up pc1 >/dev/null 2>&1; sleep 2; check "sweep: crss up NAME does not sweep" [ "$(n0)" = 0 ]
"$C" up >/dev/null 2>&1; check "sweep: crss up with no names does" wait_for 5 '[ "$(n0)" = 1 ]'
"$C" pin pc1 >/dev/null 2>&1; setup '55 minutes'; "$C" compact-idle >/dev/null 2>&1; check "sweep: a pinned session is compacted too" wait_for 5 '[ "$(n0)" = 1 ]'; "$C" unpin pc1 >/dev/null 2>&1
sweep '55 minutes' 90000; check "sweep: its threshold is 80k tokens" [ "$(n0)" = 1 ]
sweep '55 minutes' 70000; check "sweep: 70k tokens is left alone" [ "$(n0)" = 0 ]
setup '55 minutes' 90000; CRSS_PRECOMPACT_TOKENS=100000 "$C" compact-idle pc1 >/dev/null 2>&1; check "sweep: CRSS_PRECOMPACT_TOKENS alone still sets it" [ "$(n0)" = 0 ]
setup '2 hours' 90000; "$C" send pc1 "mid size" >/dev/null 2>&1; check "send: 90k tokens is not compacted" [ "$(n0)" = 0 ]
touch "$FAKE_LOG.slow"; sweep '55 minutes'; rm -f "$FAKE_LOG.slow"; check "sweep: a paste drawn 2 s late is still submitted" wait_for 5 '[ "$(n0)" = 1 ]'
boxed() { setup "$@"; tmux -L "$SOCK" send-keys -t =ah_pc1: -l /compact; wait_for 5 '[[ $(tmux -L "$SOCK" capture-pane -p -t =ah_pc1:) == *"/compact"* ]]'; }
boxed '3 hours'; out=$("$C" compact-idle pc1 2>&1); check "sweep: a /compact left in the box is submitted, however long idle" wait_for 5 '[ "$(n0)" = 1 ]'
check "sweep: it says it submitted it" grep -q '^pc1: submitted the /compact left in its input box$' <<<"$out"
boxed '5 minutes'; "$C" compact-idle pc1 >/dev/null 2>&1; check "sweep: a /compact typed just now is left alone" [ "$(n0)" = 0 ]
out=$("$C" send pc1 "after stuck" 2>&1); rc=$?
check "send: a /compact left in the box is submitted, then the message goes in alone" bash -c '[ "$1$2" = 01 ] && [ "$(tail -1 "$3")" = "\"after stuck\"" ]' _ "$rc" "$(n0)" "$FAKE_LOG"
idle pc1; "$C" send pc1 hold-busy >/dev/null 2>&1; tmux -L "$SOCK" send-keys -t =ah_pc1: -l /compact; wait_for 5 '[[ $(tmux -L "$SOCK" capture-pane -p -t =ah_pc1:) == *"/compact"* ]]'
out=$("$C" send pc1 "not onto it" 2>&1); rc=$?
check "send: a message is never typed onto a /compact in the box" bash -c '[ "$1" = 2 ] && ! grep -q "not onto it" "$2"' _ "$rc" "$FAKE_LOG"
tmux -L "$SOCK" send-keys -t =ah_pc1: Enter; sleep 1; "$C" send pc1 release-busy >/dev/null 2>&1; idle pc1
touch "$FAKE_LOG.nocompact"; boxed '5 minutes'; out=$(CRSS_PRECOMPACT_WAIT=60 timeout 20 "$C" send pc1 "not now" 2>&1); rc=$?; rm -f "$FAKE_LOG.nocompact"
check "send: a compact that fails refuses at once instead of waiting it out" bash -c '[ "$1" = 2 ] && [[ $2 == *"did not finish"* ]]' _ "$rc" "$out"
idle pc1; "$C" send pc1 park >/dev/null 2>&1; wait_for 10 '[ "$(st pc1)" != busy ]'; bigline 200000; touch -d '-55 minutes' "$PF"
N0=$(ncompact); "$C" compact-idle pc1 >/dev/null 2>&1; check "sweep: a parked session is left alone" [ "$(n0)" = 0 ]
tmux -L "$SOCK" send-keys -t =ah_pc1: -l /compact; wait_for 5 '[[ $(tmux -L "$SOCK" capture-pane -p -t =ah_pc1:) == *"/compact"* ]]'
"$C" compact-idle pc1 >/dev/null 2>&1; check "sweep: a /compact left in a parked session's box is submitted" wait_for 5 '[ "$(n0)" = 1 ]'
tmux -L "$SOCK" send-keys -t =ah_pc1: -l /compact; wait_for 5 '[[ $(tmux -L "$SOCK" capture-pane -p -t =ah_pc1:) == *"/compact"* ]]'
out=$("$C" send pc1 "to parked" 2>&1); rc=$?; check "send: also before a message to a parked session" bash -c '[ "$1$2" = 02 ] && [ "$(tail -1 "$3")" = "\"to parked\"" ]' _ "$rc" "$(n0)" "$FAKE_LOG"
boxed '5 minutes'; "$C" send pc1 --key ck1 /compact >/dev/null 2>&1; check "send --key: /compact submits the one already in the box" wait_for 5 '[ "$(n0)" = 1 ]'
# a busy session is not faked here: status_of reads busy only mid-turn, which the fake holds for 2 s
unset CRSS_PRECOMPACT_WAIT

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
check "bus mirror: numbered parts preserve all text" awk -F'|' '
  $3=="bs1" && $4~/^part / {n++; if(length($4)>4000 || !sub("^part " n "/2 ", "", $4)) bad=1; msg=msg $4}
  END {exit (bad || n!=2 || length(msg)!=5000 || msg~/[^x]/)}' "$BUSLOG"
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
check "bus mirror: missing id gives one diagnostic" grep -qx "bus #3: bus row not acked" "$T/err"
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
check "bus mirror: unregistered delivery audited" [ "$rc:$out:$(tail -2 "$BUSLOG")" = "0:delivered:BUS|post|audit|to=bs8 outcome=delivered hi|note|orch
BUS|ack|audit|msg-test17" ]
printf 'not json\n' >"$HOME/.config/agent-host/mailbox-owners.json"
out=$("$C" send bs1 malformed 2>/dev/null); rc=$?
check "bus mirror: malformed registry falls back to audit" [ "$rc:$out:$(tail -2 "$BUSLOG")" = "0:delivered:BUS|post|audit|to=bs1 outcome=delivered malformed|note|orch
BUS|ack|audit|msg-test17" ]
rm -f "$HOME/.config/agent-host/mailbox-owners.json"
printf '%s\n' "$big" 'password=example' >"$T/private"
"$C" send bs9 --file "$T/private" >/dev/null 2>&1; rc=$?
check "bus mirror: missing registry, refused file withheld and acked" [ "$rc:$(tail -2 "$BUSLOG")" = "2:BUS|post|audit|to=bs9 outcome=refused body withheld|note|orch
BUS|ack|audit|msg-test17" ]
exit $F
