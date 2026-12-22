# Review: pre_wake_filter pass rows and contiguous cursor (293368f..HEAD)

VERDICT: land

One reason: the two commits do what their messages say and their tests pass, and the one real
regression in the new contiguous-cursor logic (a permanently stalled `last_seq` plus unbounded
`delivered` growth behind an acked row that leaves the request) is fixed in this worktree with a
failing-before/passing-after regression test.

## What the frozen diff does

- `839b05b` lets mailbox rows that are `decision_request` or that name a session bypass the wake
  caps and be woken immediately.
- `9a6f9a5` tightens that: `_pass_row` matches only the exact keys `session`, `session_name`,
  `named_session` with non-empty string values (`scripts/pre_wake_filter.py:88`); the mailbox cursor
  becomes a contiguous prefix (`_advance_floor`/`_next_floor`/`_mcommit`,
  `scripts/pre_wake_filter.py:143-172`) instead of `max(sent)`; and a failed pass send is queued once
  and retried (`_queue_rows`, `scripts/pre_wake_filter.py:120`).

Checked against the intent: `_pass_row` rejects `session_id`, `from_session`, `target_session`,
`sessions`, `session_count`, `session: ""` and `session: 123` (test_18); a pass wake keeps a more
specific urgent reason such as `closing_receipt` (test_19); pass rows wake under a hard cap while a
normal row stays pending (test_17); a failed pass send is retried without duplicating the queued row
(test_20); dry-run leaves state untouched (test_21); and a pass row does not advance the cursor over
a lower row that is still pending (test_22). The contiguous cursor also removes a real loss case the
old `max(sent)` had: a high pass row can no longer skip a lower unhandled row.

## Findings

### 1. Fixed: contiguous cursor can stall forever behind an acked row

`scripts/pre_wake_filter.py:143-150` only walks `handled`, and acked sequence numbers were only
supplied for the tick in which the acked row appeared (`acked_seqs`, previously computed after the
`all_acked` early return). If an acked row appears in a request that produces no wake (for example
the `all_acked` skip) and then disappears from later requests, that gap never closes:
`last_seq` stays put forever and every later delivery accumulates in `delivered`, which is only
pruned when the floor advances (`scripts/pre_wake_filter.py:169-170`). The old `max(sent)` logic
did not have this state growth.

Reproduced before the fix: send row 1, see row 2 only as acked, then send rows 3-5; `last_seq`
stays 1 and `delivered` keeps growing. A 200-seed, 300-tick simulation peaked at 223 retained
`delivered` entries. Fixed by folding acked sequence numbers into `delivered` as soon as they are
seen (`scripts/pre_wake_filter.py:215-219`), so a later wake can close the gap; the same simulation
now peaks at 1 after drain and still shows zero duplicate and zero lost deliveries.

### 2. Non-blocking: `_advance_floor` floor==0 heuristic

`scripts/pre_wake_filter.py:145`: on the first wake the walk starts at the lowest known
handled/pending sequence, so a lower row that has never appeared in any request is still skipped.
This matches the old `max(sent)` behaviour, so it is not a regression; the state cannot know about
a row it has never seen.

### 3. Non-blocking: a failed pass send can be attempted twice in one tick

After an immediate send fails the row is queued, and the batch path can try the same pending row
again in the same tick. Not a double delivery (the failed wake is never committed), just a second
attempt. Left alone.

### 4. Pre-existing, not from this diff

`tests/test-no-host-leaks.sh` fails at HEAD on two review reports committed by other lanes
(`REVIEW-co-orch.md:16`, `review-ovn23.md:14` both contain the literal absolute home path). It
fails identically with this diff stashed.

## Commands run

- `bash tests/test-pre-wake-filter.sh` -> PASS (23/23)
- `git stash push scripts/pre_wake_filter.py && bash tests/test-pre-wake-filter.sh` -> FAIL
  (`test_23_acked_row_leaving_request_does_not_stall_cursor`), then PASS after the fix
- `shellcheck -S warning tests/test-pre-wake-filter.sh scripts/*.sh` -> clean
- `bash tests/test-no-host-leaks.sh` -> FAIL (pre-existing, see finding 4)
- random mailbox simulation (300 ticks, stable rows, sends succeed): 0 duplicate sends, 0 rows
  lost after drain, `delivered` bounded
