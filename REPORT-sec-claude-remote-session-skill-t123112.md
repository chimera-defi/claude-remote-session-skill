# Security pass — sec-claude-remote-session-skill-t123112 (swarm)

Reviewed the files changed since the last pass: `scripts/costate`, `scripts/install.sh`,
`tests/test-bus-audit.sh`, `tests/test-install-deps.sh` (AGENTS.md/CLAUDE.md read first).
The previous pass's reviewed fixes are already landed in `aab22e3` (read_regular strict/replace
split, install.sh `-L $stop` guard, bus-audit hook-output assertions, install-deps LOG2) — not redone.

## Found and fixed (commit `bf4e3f9`)

**costate hangs on a FIFO or device at the coordination DB.** `unacked()` called
`sqlite3.connect(f"file:{DB}?mode=ro", uri=True)` with no file-type check, while every other
reader in the script (`read_regular`) refuses a FIFO/device precisely so "a FIFO or device must
not hang the desk state" (scripts/costate:31 docstring). Reproduced end to end:

    mkfifo $CRSS_HOME/state.sqlite   # default DB when CRSS_AUDIT_BUS_DIR/COORD_DB unset
    timeout 6 env CRSS_HOME=... COSTATE_MAILBOXES=x python3 scripts/costate   # exit 124, hung

Same for `COORD_DB=/dev/zero` (device) and a symlink to a FIFO: blocked/hung before the fix.
Fix: `scripts/costate` `unacked()` stats the DB first and returns unknown (`unacked ?`) unless
`stat.S_ISREG`, before `sqlite3.connect`; missing DB keeps the old `?` (tests/test-costate.sh:97
pins `COORD_DB=$T/none.sqlite ... unacked ?` and still passes).

Proof: `bash tests/test-costate.sh` → PASS (includes the new FIFO case below). Old code exits
124 under `timeout 10` in that case, new code exits 0. What the test does NOT cover: a
race where the FIFO replaces the DB between the stat and sqlite's open, and non-local
filesystems where open itself blocks.

Test added (the one allowed): `tests/test-costate.sh` FIFO-at-COORD_DB case — `mkfifo`,
`timeout 10 env COORD_DB=$T/fifo-db ... costate box-a`, asserts rc 0 and `unacked ?`.

## Reviewed, no flaw reproduced (change nothing)

- `scripts/install.sh`: `refuse_target` passes a symlink-to-directory, but every consumer is
  symlink-safe empirically: `one()` apply does `rm -f` the symlink then `install -D` (symlink
  itself removed, dir untouched); `checked()` backs up a symlink dst with `cp -P` (never
  dereferenced — `ln -L ... || cp -p` fallback only runs for non-symlink dst), `install` unlinks
  a pre-existing symlink at `dst.new.$$` (verified: symlink replaced by regular file, victim
  untouched), and `mv -fT -- new dst` replaces a symlink-to-dir with the file (verified rc 0).
  `live_mode` for `-L $dst` comes from the source (install.sh:90), so a directory's mode is
  never copied onto a guard. Dirty-tree guard pathspec `scripts agents systemd hooks` misses
  untracked `.claude`, but the only `.claude` deployable is the tracked
  `.claude/commands/create-session.md`, whose tracked dirt is caught by the pathspec-less
  `git diff --quiet HEAD --`; untracked files under `.claude` deploy nothing. No consequence,
  left alone.
- `tests/test-bus-audit.sh`, `tests/test-install-deps.sh`: fixture stubs only; `test-install-deps.sh`
  → ok (rc 0), `test-bus-audit.sh` → PASS.

## Commands run

    bash tests/test-costate.sh            # PASS (with new FIFO case)
    bash tests/test-bus-audit.sh          # PASS: bus audit
    bash tests/test-install-deps.sh       # ok install-deps
    shellcheck -S warning scripts/install.sh tests/test-costate.sh tests/test-bus-audit.sh tests/test-install-deps.sh  # clean
    python3 -m py_compile scripts/costate # ok
    bash tests/test-install.sh            # FAILS environmentally: fatal: bad revision 'origin/main'
                                          # (test-install.sh:94 `git log origin/main -1` unsuppressed; this sandbox
                                          # checkout has no origin remote at all). Pre-existing, unrelated to the
                                          # changed files; not run further, whole suite not run per brief.

## Left undone

Full suite (`boxrun ... pytest` / all `tests/test-*.sh` loop) not run — narrow tests only, per
brief; `tests/test-install.sh` blocked by the missing origin/main remote in this sandbox.
Branch kept local, no push/PR.
