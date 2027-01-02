#!/usr/bin/env bash
# The shared git hook with real commits in throwaway repos.
set -euo pipefail
ROOT="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"
TMP=$(mktemp -d); trap 'rm -rf -- "$TMP"' EXIT
fail() { echo "FAIL: $*" >&2; exit 1; }
export HOME=$TMP/home GIT_CONFIG_NOSYSTEM=1 XDG_CONFIG_HOME=$TMP/home/.config
mkdir -p "$HOME"
H=$TMP/githooks
CRSS_GITHOOKS_DIR=$H CRSS_BIN_DIR=$TMP/bin CRSS_UNIT_DIR=$TMP/units CRSS_CLAUDE_DIR=$TMP/claude CRSS_INSTALL_ANY_REF=1 \
  bash "$ROOT/scripts/install.sh" --apply >"$TMP/install.log" 2>&1 || { cat "$TMP/install.log"; fail install; }
git config --global user.name t; git config --global user.email t@example.com
git config --global init.defaultBranch main; git config --global core.hooksPath "$H"

R=$TMP/repo; git init -q "$R"; cd "$R"
msg() { git log -1 --format=%B; }
url=https://claude.ai/code/session_01ABCdef

printf 'subject\n\nbody  with   spacing\n\nCo-Authored-By: X <x@example.com>\n' >"$TMP/plain"
git commit -q --allow-empty -F "$TMP/plain"
git cat-file commit HEAD | sed '1,/^$/d' | cmp -s - "$TMP/plain" || fail "normal message changed"

git commit -q --allow-empty -m "two" -m "see $url for more" -m "Co-Authored-By: X <x@example.com>
Claude-Session: $url"
[[ $(msg) == $'two\n\nsee  for more\n\nCo-Authored-By: X <x@example.com>' ]] || fail "link or trailer left: $(msg)"

git commit -q --allow-empty -m "three" -m "$url"
[[ $(msg) == three ]] || fail "link-only paragraph: $(msg)"

git commit -q --allow-empty -m "unrelated https://example.com/docs/claude.ai/code/session_01ABCdef and https://notclaude.ai/code/session_01ABCdef"
[[ $(msg) == "unrelated https://example.com/docs/claude.ai/code/session_01ABCdef and https://notclaude.ai/code/session_01ABCdef" ]] || fail "unrelated URL changed: $(msg)"

git commit -q --allow-empty -m "$(printf 'dash\n-claude.ai/code/session_01ABCdef\nhttps://claude.ai/code/session_A/claude.ai/code/session_B')"
[[ $(msg) == "dash" ]] || fail "attached-dash or adjacent links left: $(msg)"

git commit -q --allow-empty -m "Claude-Session: $url" || fail "a message that is only a link blocked the commit"

git checkout -q -b side; git commit -q --allow-empty -m side; git checkout -q main; git commit -q --allow-empty -m main2
git merge -q --no-ff -m "merge side" -m "Claude-Session: $url" side
[[ $(msg) == "merge side" && $(git rev-list --parents -1 HEAD | wc -w) == 3 ]] || fail "merge commit: $(msg)"

git worktree add -q -b wt "$TMP/wt"
git -C "$TMP/wt" commit -q --allow-empty -m "in worktree" -m "Claude-Session: $url"
[[ $(git -C "$TMP/wt" log -1 --format=%B) == "in worktree" ]] || fail worktree

# the repo's own hooks still run, with their arguments, stdin and exit status
git init -q --bare "$TMP/remote.git"; git remote add origin "$TMP/remote.git"
printf '#!/bin/sh\necho "$1" >"%s"; cat >>"%s"\n' "$TMP/pushed" "$TMP/pushed" >.git/hooks/pre-push; chmod +x .git/hooks/pre-push
git push -q origin main
[[ $(head -1 "$TMP/pushed") == origin ]] && grep -q 'refs/heads/main' "$TMP/pushed" || fail "pre-push did not run"
printf '#!/bin/sh\nexit 1\n' >.git/hooks/pre-commit; chmod +x .git/hooks/pre-commit
! git commit -q --allow-empty -m refused 2>/dev/null || fail "the repo's pre-commit was skipped"
! git -C "$TMP/wt" commit -q --allow-empty -m refused 2>/dev/null || fail "pre-commit skipped in worktree"
rm .git/hooks/pre-commit

# a repo that had its own core.hooksPath keeps it as crss.hooksPath
mkdir .githooks
printf '#!/bin/sh\necho own >>"$1"\n' >.githooks/commit-msg; chmod +x .githooks/commit-msg
git config crss.hooksPath .githooks
git commit -q --allow-empty -m four -m "Claude-Session: $url"
[[ $(msg) == $'four\n\nown' ]] || fail "crss.hooksPath hook: $(msg)"
git config crss.hooksPath "$H"
git commit -q --allow-empty -m five || fail "hooks path pointing back at itself"

# a trailer-only message with a host comment character other than # is still comment-only
git config core.commentChar ';'
cat >"$TMP/ed" <<'EOF'
#!/bin/sh
printf '%s\n' '; Please enter the commit message for your changes.' 'Claude-Session: https://claude.ai/code/session_01ABCdef' >"$1"
EOF
chmod +x "$TMP/ed"
GIT_EDITOR="$TMP/ed" git commit -q --allow-empty || fail "custom commentChar aborted the commit"
git config --unset core.commentChar

# a symlinked message file is left alone, not rewritten through the link
printf 'keep\nClaude-Session: %s\n' "$url" >"$TMP/victim"
cp "$TMP/victim" "$TMP/victim.expected"
ln -s "$TMP/victim" "$TMP/linkmsg"
python3 -I "$H/strip-session-links.py" "$TMP/linkmsg"
cmp -s "$TMP/victim" "$TMP/victim.expected" || fail "stripper rewrote a symlink target"

# the stripper failing never blocks a commit
git config --unset crss.hooksPath
rm "$H/strip-session-links.py"
git commit -q --allow-empty -m six || fail "missing stripper blocked a commit"
printf 'raise SystemExit(1)\n' >"$H/strip-session-links.py"
git commit -q --allow-empty -m seven || fail "broken stripper blocked a commit"
echo PASS
