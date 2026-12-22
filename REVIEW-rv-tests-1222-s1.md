# rv lane: read-only review of the TESTS part of post-fix diff origin/main..HEAD

Scope: only `git diff origin/main..HEAD -- tests/` = tests/test-costate.sh (+21), tests/test-crss-review-queue.sh (+10), tests/test-crss-swarm-parity.sh (+41), 72 insertions, 0 deletions, purely additive. HEAD f70f9f1 on lane/fx-r2-guard-1222-s1, base origin/main 8bf792b, worktree clean. Every command below re-run by me; nothing taken from summaries.

## What I ran
- `bash tests/test-crss-review-queue.sh` → ok, exit 0, all 5 checks PASS (run twice, identical).
- `bash tests/test-costate.sh` → PASS, exit 0 (run twice).
- `bash tests/test-crss-swarm-parity.sh` → ok, exit 0, all 18 checks PASS (run twice).
- `shellcheck -S warning tests/test-costate.sh tests/test-crss-review-queue.sh tests/test-crss-swarm-parity.sh` → clean; full `shellcheck -S warning scripts/*.sh tests/*.sh` → exit 0.
- `bash tests/test-no-host-leaks.sh` → PASS (generic checks; no private CRSS_LEAK_DENYLIST overlay on this host, so CI's generic set is what ran).
- `bash tests/test-no-live-model.sh` → PASS.
- Pre-fix regression probe (scratch repo in /tmp/opencode, repo untouched): branch session/demo ahead + reviewable, main checked out, fake swarm logging calls. With `git show f70f9f1^:scripts/crss.sh` the old guard queues: rc=0, out `rv-demo`, swarm log `add /dev/stdin --id rv-demo`. With HEAD scripts/crss.sh: rc=1, `crss: review: session/demo is not checked out in a worktree`, swarm log empty (0 bytes).
- Manual refusal messages: `crss review session/empty` (not ahead) → rc=1 `crss: review: session/empty is not ahead of main`, log empty; whitespace-only refusal asserted in-test rc=1 `*no reviewable diff*` with empty log.
- Full `tests/test-*.sh` loop: every test passes except `tests/test-crss.sh`, which hangs (timeout 124) identically on base origin/main 8bf792b in a scratch clone → pre-existing environment hang, out of scope, not caused by these test changes.

## Findings
- Refusals match scripts/crss.sh cmd_review guard and fire before any queue. Die order in cmd_review (scripts/crss.sh:1256-1258 worktree, :1265 not-ahead, :1278 no-reviewable-diff) precedes swarm add (:1284). Each refusal check asserts rc=1 + message substring + `[ ! -s "$T/log" ]`, i.e. no queue is genuinely pinned, not just the exit code. Exact guard message for the headline case verified by hand: `crss: review: session/demo is not checked out in a worktree`.
- The no-worktree refusal pins the fix: the test's branch is ahead with a reviewable diff and the branch has no worktree, so only the guard can refuse it; pre-fix probe queues, post-fix refuses with empty swarm log — the new test fails without the fix. The checked-out twin (first check, session/demo in its worktree) still queues rv-demo with `add /dev/stdin --id rv-demo`, so the guard is pinned in both directions.
- test-costate additions pin real defaults, all matching scripts/costate: LAND_READY default `<LAUNCHER_LEDGER>/swarm/land_ready.py` (`ready: 1 READY branches` after unset COSTATE_LAND_READY with $T/swarm/land_ready.py present), DB default `$CRSS_HOME/state.sqlite` (`box-a seq 42 unacked 1` with CRSS_HOME overlay copy), and the empty-env run pins exit 0, `bus:` with no mailbox lines (no `seq`), `asks: ?`, `ready: ?`.
- test-crss-swarm-parity gc additions pin cmd_gc behavior and strings exactly: listing `%-16s %-5s %-6s %s` (`^down1 *down .*no worktree$`), kept messages `kept (idle …, not over N days)` / `kept (no transcript, age unknown)` / `kept (worktree not removable)`, dies `--reap needs --days N` and `--force is not supported`; env-file kept/removed assertions match cmd_gc branches (recent kept, idle-old removed, idle + missing DIR removed, empty DIR kept, dirty worktree keeps session and worktree). Listing-leaves-resumable pins that listing never reaps. rc=0/rc=1 asserted on the runs themselves.
- No host leaks: test-no-host-leaks PASS over tracked files including the three; added lines use $T/$HOME variables and fake UUIDs only, no host paths, emails, github URLs, or dated rulings.
- No live-model runs: test-no-live-model PASS; the scenarios drive fake swarm / tmux-down / card-lint fixtures and fixture land_ready.py only; no `claude -p`, `codex exec`, `opencode run`, or curl-to-anthropic patterns in the three files, and no model invocation at runtime (gc/review/costate paths call none).

## Real defects
None found in scope. Style skipped per brief; nothing else in the repo touched (report committed with `git add -f` only).

VERDICT: land — tests-only, additive diff that passes twice, and its refusals pin the cmd_review no-worktree guard with no queue (pre-fix probe queues, so the test fails without the fix); commands: bash tests/test-crss-review-queue.sh; bash tests/test-costate.sh; bash tests/test-crss-swarm-parity.sh; shellcheck -S warning tests/test-costate.sh tests/test-crss-review-queue.sh tests/test-crss-swarm-parity.sh; bash tests/test-no-host-leaks.sh; bash tests/test-no-live-model.sh; git show f70f9f1^:scripts/crss.sh (scratch probe of the old guard)
