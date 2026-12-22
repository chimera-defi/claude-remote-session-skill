# Review: lane/co-orch-costate, lane/co-orch-coland (frozen diff)

**Verdict: costate = LAND. coland = FIX-FIRST.**

No `main` ref exists in this snapshot; reviewed against `refs/swarm/head` (both branches fork from `8f3276f`). Neither branch conflicts with main.

| Branch | Test result | Conflict w/ main | Verdict |
|---|---|---|---|
| lane/co-orch-costate | PASS test-costate; PASS test-crss-ledger, test-install, test-no-host-leaks | no | **LAND** |
| lane/co-orch-coland | PASS test-coland (after a `cp` error); PASS test-install, test-routing-example; **FAIL test-no-host-leaks (5 hits)** | no | **FIX-FIRST**: de-hardcode home paths; merge into `<base>` only; make the test hermetic |

## Findings

### coland (blocking)

- `scripts/coland:22,23,38` and `tests/test-coland.sh:19` hardcode `/home/youruser/...`. This is a public repo: `test-no-host-leaks.sh` fails with 5 hits. Fix: `os.path.expanduser("~/...")`, and `CRSS_HOME` (default `~/.config/crss`) for `routing.json` per `docs/SWARM_ARCHITECTURE.md:88`.
- `scripts/coland:148` (`git merge --ff-only sha`) merges into whatever branch is checked out, not `a.base`. Reproduced: repo on `lane1`, base `main` -> exit 0 and a receipt saying "landed ... on main", but `main` stayed at `210dc60` while `lane1` was fast-forwarded to the merge. Fix: `git checkout <base>` (or refuse unless `HEAD == a.base`) before the ff, then re-check `rev-parse <base>`.
- `tests/test-coland.sh:19` copies `land_ready.py` from the host. When it is missing (CI, this host) the `cp` fails, the test still PASSes through `mark_landed`'s ImportError fallback, so the real `land_ready` integration is never exercised. Fix: write a stub `land_ready.py` into `$S` (as `tests/test-costate.sh` does) and assert both paths; add a wrong-branch case and a failing-test case.
- `scripts/coland:141` merges the PR immediately after creating it, without waiting for CI; the whole `--pr` path is untested (no test at all). Fix: wait for checks (`gh pr checks --watch`) or `gh pr merge --auto`.
- `scripts/coland:73-76` pokes `land_ready.LANDED_F/LANDED` internals; an `AttributeError` is not caught. Prefer a public API or the file fallback.
- Minor: `scripts/coland:107,109` worktree creation is outside the `try` (uncaught traceback); `scripts/coland:123` `TimeoutExpired` is not a `RuntimeError`.

### costate (non-blocking)

- `scripts/costate:55-69` duplicates the open-ask parsing in `scripts/crss-ledger.py:127-159`; consider shelling out to `crss-ledger asks --open` to avoid drift.
- `scripts/costate:26` `LAND_READY` ignores a `LAUNCHER_LEDGER` override; `scripts/costate:27` mailbox defaults are host-specific.

### Landing notes

- The two branches conflict with **each other** on `CLAUDE.md` and `scripts/install.sh` (same table row / same install line). Land one, rebase the other.
- `test-coverage-gaps` fails identically on `refs/swarm/head` (pre-existing, environment-dependent) - not caused by either branch.
