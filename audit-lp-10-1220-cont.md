# Architecture audit — lp-10-1220-cont

Read: README.md, scripts/crss.sh, scripts/crss-ledger.py, scripts/pr-watch.py.

## Summary (250 words)

This repo is a single-host session supervisor for Claude Code, built as one 1,030-line Bash
script (`scripts/crss.sh`) plus small Python helpers. Its only durable state is one sourced env
file per session under `$XDG_STATE_HOME/crss` (DIR, SID, ARGS, optional WT/BRIEF/TITLE), written
atomically (mktemp, mode 0600, mv) and guarded by a flock during spawn so two callers cannot race
the same name. Each session is a detached tmux session `ah_NAME` whose only job is
`crss _loop NAME`: it repeatedly launches `claude --remote-control` with `--session-id` on first
run and `--resume $SID` afterwards, so a crash, `/exit` or reboot resumes the same conversation.
Worktree mode cuts `session/NAME` from `origin/main`.

Liveness and status are not stored; they are inferred. The script reads
`~/.claude/sessions/*.json` records, walks the pane's process tree (`cpid`), matches pids against
`/proc` start times to reject reused pids, and derives busy/shell/parked from record status plus
the transcript tail, where parked means the record says shell but the last real message ended
with `stop_reason end_turn`. `crss-up.timer` re-runs `crss up` every five minutes, starting
missing sessions and compacting big idle ones before their 1h prompt cache expires;
`pr-watch.timer` polls `gh` and digests changes to the bus.

Everything user-facing is TUI automation: paste via tmux buffers, guards for dialogs, non-empty
input boxes and pre-compaction, then heuristic confirmation. Python siblings handle ledger
queries, the compat shim, audits and hooks; `install.sh` diffs then deploys.

## Risk: send delivery is heuristic, with no idempotency token

`cmd_send` (scripts/crss.sh:752-762) confirms a paste by polling about 40 times: a status flip to
busy/shell, a session-id change, a title match, or a transcript `<command-name>` tag. A fast
session that accepts the message and returns to idle between polls, or one already busy with an
identical queued message, produces `UNVERIFIED` (exit 1) even though the text was delivered.
Callers that treat exit 1 as "not delivered" and retry will double-deliver a brief, because
nothing travels with the message to make the second paste detectable as a duplicate. Suggested
mitigation: embed a short per-paste token and have the poll (and the operator) match on it, or
have callers dedupe on exit 1 instead of retrying blindly.
