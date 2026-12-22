# Review: ovn2 vs ovn3 against main (base 51b1e04)

Each branch tested in a detached worktree: `bash -n scripts/crss.sh`, its new test,
`tests/test-install.sh`, `tests/test-no-host-leaks.sh`, `shellcheck -S warning`. Then ovn3 was
merged into ovn2 in a scratch worktree, conflict resolved, `bash -n` + both new tests + shellcheck re-run.

| branch | tests | conflict with main/other | verdict / exact fix |
|---|---|---|---|
| lane/ovn2-1221-swarm | PASS: bash -n; test-crss-swarm-parity.sh; test-install.sh; test-no-host-leaks.sh; shellcheck clean | main: clean (cut from main). other: conflicts with ovn3 in `scripts/crss.sh` at the new `cmd_*` block after `cmd_reap`; usage and dispatch auto-merge | land (first). If merged second: keep `cmd_lanes`/`cmd_lint_brief`/`cmd_notify` and `cmd_review`, and add the missing closing `}` after `swarm_cli notify "$@"` (git shares `cmd_notify`'s brace with `cmd_review`'s as common context); then `bash -n` + both tests. |
| lane/ovn3-1221-swarm | PASS: bash -n; test-crss-review-cmd.sh; test-install.sh; test-no-host-leaks.sh; shellcheck clean | main: clean (cut from main). other: same single conflict hunk with ovn2 in `scripts/crss.sh` | fix-first (if landing second): rebase/merge on ovn2 and resolve the hunk by keeping both function blocks and adding the closing `}` for `cmd_notify`; verified in scratch merge (`bash -n`, test-crss-swarm-parity.sh, test-crss-review-cmd.sh, shellcheck). If ovn3 lands first, ovn2 applies the same brace fix. |

## Other findings

- No hard-coded `/home/youruser` paths and no secrets/tokens in either diff; path defaults use `$HOME`/`$XDG_CONFIG_HOME`.
- Duplicated code: `cmd_review` repeats the `command -v` + `swarm_cli notify add ... --to "$by"` wake block from `spawn_via_swarm` (base `scripts/crss.sh:233-236`); non-blocking, a shared queue+wake helper would remove it. `cmd_lint_brief`/`cmd_notify` also repeat the `command -v` check already inside `swarm_cli`.
- Minor (non-blocking): `cmd_lanes`'s Python catches `OSError`/`ValueError` but a routing JSON with a non-object root or `"lanes"` list raises `AttributeError` (traceback, exit 1); ovn3 adds no README/SKILL entry for `crss review`.
