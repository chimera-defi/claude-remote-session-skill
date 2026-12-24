# Continue asks793-crss-reconcile-1222-s1: r2 review guard + adversarial pass on the frozen diff

VERDICT: land the guard fix (a029d8c on lane/crss-reconcile-1222-r2). The r2 train is not mergeable into this sandbox's main as-is (15 conflicting files), so #366 needs that resolution; nothing else in the frozen diff blocks.

## Findings
- scripts/crss.sh:1256 (r2): cmd_review now dies `review: $br is not checked out in a worktree` instead of falling back to `$top`. tests/test-crss-review-queue.sh 5/5 (was 4/5: worktree check FAIL), shellcheck clean; test-crss-review, test-crss-swarm-parity, test-crss-input, test-coland also pass.
- No remote in this sandbox: the brief's non-force push is the local ref update; lane/crss-reconcile-1222-r2 is now a029d8c (was 78194ee). No swarm CLI: rv briefs could not be queued, so this review stands in for them.
- PRs 359-365: every merge commit is an ancestor of r2 78194ee, but none is in sandbox main 6a72b42; they land only with #366.
- REVIEW-part-docs-1222.md is in no ref of this snapshot; its "land" verdict cannot be confirmed here.
- Stale-base damage: merging r2 into 6a72b42 conflicts in 15 files (scripts/crss.sh, pre_wake_filter.py, workspace-audit.py, crss-ledger.py, costate, coland, tg-approve/, brief-format-lint.py, README, SKILL, several tests). Resolve, never merge blind; the real PR base may be older.
- Silent deletions: none found. The 364 deleted lines are refactors with replacements (spawn's resumed-REAPED check scripts/crss.sh:489-509 widened, paste_to rc 2/3, env_ok moved); no guard was dropped.
- Untested paths: tests/test-coland.sh:19 still copies the host land_ready.py and silently exercises only the ImportError fallback when absent; scripts/coland:178 merges the PR right after create (MERGED state checked afterwards, no CI wait).
- Minor: scripts/crss.sh:1251-1256 trusts the porcelain path without a `-d` check; a prunable worktree entry would still queue an rv with a dead cwd.
