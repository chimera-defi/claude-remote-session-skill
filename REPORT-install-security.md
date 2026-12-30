# Security pass: scripts/install.sh (input validation, permissions)

Scope: scripts/install.sh only, plus its callers (tests/test-install.sh, tests/test-git-hook.sh,
scripts/crss.sh messages). Branch lane/supply-claude-remote-session-skill-scripts-install-sh-20261230-swarm,
base origin/main e54f960e.

## What I found

One real defect, already fixed and committed on this branch by the earlier run: commit
d97cc17db27521ab756b4ddba7f81f8ada8fee4a "install: replace a symlink target without reading,
printing or copying its mode". I re-reproduced it against origin/main's scripts/install.sh
(scenario: hooks/guards/_hook.py is a symlink to a setuid copy of an old repo version, run
--apply with CRSS_INSTALL_ANY_REF=1 and temp CRSS_* dirs):

- pre-fix: the guard came back `4755 regular file` (mode copied from the symlink target via
  stat -Lc / install -m "$(stat -Lc %a ...)") and the target's contents were printed in the
  UPDATE diff; ln -L hardlinked the target into guards-backup.
- post-fix (d97cc17d): same scenario gives `664 regular file` (mode from the repo source,
  target never read for mode or diff, backup is cp -P of the link itself, mv -fT).
  Target dir untouched; leak.txt beside it unread.

Commands that prove it: `bash tests/test-install.sh` -> "ok install" (exit 0);
`shellcheck -S warning scripts/install.sh tests/test-install.sh` -> clean.
The scenario runs above were done in /tmp copies, nothing outside this worktree touched.

## Leftover from the earlier run, finished

- `bash tests/test-install.sh` (the narrowest test covering install.sh) passes.
- `bash tests/test-no-host-leaks.sh` passes without the host denylist.
- With the host denylist (`CRSS_LEAK_DENYLIST=.../leak-denylist.txt bash tests/test-no-host-leaks.sh`)
  it FAILS on scripts/whoowns:16 `agent-host-chat-control` (default BUS_DB path). That line is
  identical on origin/main (git show origin/main:scripts/whoowns line 16), pre-existing, outside
  this module; per "this module only" I changed nothing there.
- Full AGENTS loop `for t in tests/test-*.sh` beyond test-install.sh / test-no-host-leaks.sh:
  not run (brief: narrowest test, module only, under one hour).

## Probes that did NOT reproduce a defect (changed nothing)

- symlink-to-directory targets: refuse_target lets them past the directory message, but every
  path replaces only the link (rm -f the link / ln -sfn with -n / mv -fT), target directory and
  its contents untouched (checked /tmp/probe/bin/new-session -> crss-compat, targetdir/f kept).
- empty CRSS_BIN_DIR/CRSS_UNIT_DIR fall back to the defaults (`${VAR:-...}` null-default), no
  root-path installs.
- FIFO and symlink-to-FIFO targets refused before any read (covered by tests/test-install.sh
  lines 105-114, pass).
- dirty-tree / ref guards: tracked edits anywhere are caught by `git diff --quiet HEAD --`
  (no pathspec); the pathspec on the untracked scan misses .claude, but no deployable there is
  untracked, so nothing uncommitted deploys.
- setuid on a regular live guard is kept ("live mode kept" per CLAUDE.md and tests/test-install.sh
  line 80); contract unchanged, not flagged.

## What is left

Nothing code-side: d97cc17d is the fix, verified; worktree clean except this report.
Out-of-module: the denylist hit at scripts/whoowns:16 (pre-existing on origin/main) is unfixed
by scope; full-suite AGENTS loop and PR/merge steps were not run per brief (keep branch local,
no push).
