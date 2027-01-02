---
name: gstack-session-spawn
description: "Use to start, message, list, restart or retire long-lived Claude sessions on this host (tmux + Remote Control, visible in the Claude app). Triggers: spawn a session, new session for <repo>, send/hand this to <session>, restart the fleet, reap a finished session."
---

# crss: long-lived Claude sessions

One script, `crss`, runs every long-lived session. Each is a tmux session `ah_NAME` running
`claude --remote-control` in a restart loop; it shows in the Claude app under Remote sessions
and comes back after a crash or reboot.

State is one file per session, `~/.local/state/crss/NAME.env` (folder, launch arguments,
conversation id). No registry, no per-session units: `crss-up.timer` runs
`crss up` at boot and every 5 minutes; it starts any session whose file exists and whose tmux
session doesn't, and compacts a big idle session once just before its 1-hour cache expires.

## Commands

```bash
crss spawn NAME DIR [--model M] [--effort E] [--title T] [--worktree] [--code-mode] [--brief FILE] [--via-swarm [--lane L] [--wait]] [-- extra claude args]
crss send NAME "text"            # or: crss send NAME --file brief.md; add --key K (say a job id) to retry until exit 0, even after a kill: one key is pasted once per session
crss ls [NAME...] [--json]       # name, status (idle|busy|shell|parked|waiting|down|?), version, conversation id, folder, title; exit 2 if a NAME is no session. `--json` adds `by`: who spawned it (a session NAME or title, else the raw id; empty if unknown)
crss ls --all [--hours N] [--tmp]  # also conversations no crss session has: "- STATE AGE SID DIR TITLE [entrypoint, pid]"
crss adopt SID NAME [DIR]        # run one of those as crss session NAME (SID: the id or its first 8+ characters)
crss peek NAME [LINES]           # "NAME STATUS TITLE" line + last LINES (30) non-blank pane lines; exit 2 if no such session
crss term [--run] [--cwd DIR] [--title T] [CMD...]  # a shell for the person with CMD typed in it (--run: started), as the Desktop app's Terminal panel gives its own sessions; prints term-N and the ssh line that opens it. Read it with crss peek term-N, close it with crss term --close term-N
crss wait NAME... [--timeout S] [--notify MAILBOX]  # until each is idle or parked, on a dialog, or down; exit 0 all idle or parked, 1 timeout, 2 other (a NAME that is no session is refused at once)
crss ls/peek/wait/send/reap NAME  # a NAME that is no crss session passes through to the same swarm command when it is a swarm job id
crss restart NAME... | --all [--wait-idle]
crss up [NAME...]                # start what should be running and isn't
crss compact-idle [NAME...]      # compact a big idle session once, 50-57 min idle, while its cache is warm (crss up with no names does it)
crss reap NAME [--force] [--unpin] [--why TEXT]
crss pin NAME|'PREFIX*' [--why TEXT] | crss unpin NAME   # a pinned session is left alone by reap, gc, restart --all and /clear; idle compaction still runs
crss gc [--reap --days N]        # list down sessions with transcript age and worktree state; --reap removes only those idle over N days (dirty or unpushed worktrees kept)
crss review BRANCH               # queue a swarm review brief for a branch checked out in a worktree and ahead of its base
crss fable --uses [--since D] [--file F]  # fable-usage.md rows since D (MM-DD or YYYY-MM-DD)
crss handoff show --section S [FILE]      # print one section of a HANDOFF.md (default ./HANDOFF.md)
crss tasks --open [--owner X] [--limit N]   # open rows from launcher-ledger/TASKS.tsv or TASKS.md (~3 KB, not the whole file)
crss asks --open [--owner X] [--id N|6xx] [--limit N]   # open asks from ASKS_OPEN.json
crss fleet --mine [--owner X] [--limit N]   # open FLEET_TASKS rows assigned to this session
crss repeats --desk P [--limit N]           # repeated operator rules for a desk (P/K/S/F)
crss tool NAME                              # rows of tool-index.md matching NAME
crss lanes                                  # lanes, caps and meters from routing.json and the swarm METERS.md, one line per lane
crss lint-brief FILE                        # run swarm lint-brief and card-lint --limits on a brief, print hits
crss notify add PREFIX [--to MAILBOX] | ls | rm PREFIX   # thin wrapper over swarm notify (landed_notify watches)
crss pulse [--json] [--lane LANE] [--hours HOURS]         # swarm pulse, read-only
```

**Code Mode:** `--code-mode` starts the session with Claude Code's experimental Code Mode
(`CLAUDE_CODE_EXPERIMENTAL_CODE_MODE=1`, Claude Code 2.1.323 or newer) and without
`--remote-control` (started with that flag, a session runs without Code Mode). The first Code Mode
start on a machine asks for a one-time confirmation: answer it once in a terminal (`CLAUDE_CODE_EXPERIMENTAL_CODE_MODE=1 claude`)
before spawning workers. The choice is remembered in the state file, so
every restart resumes it the same way (a Code Mode conversation resumes only with Code Mode on).
Costs: not visible in the Claude app or phone, cannot be moved to the Desktop app, no Claude in
Chrome or computer use. `crss ls` marks it `[code-mode]`; send, peek, wait, restart and reap work
on the tmux pane and need no Remote Control. Good for worker sessions nobody talks to from the phone.

**Names:** NAME is for `crss` and tmux (`ah_NAME`). In the app, a session is listed by its
title. By default Claude titles each session itself (`crss ls` shows the title in its last
column), and the title survives `crss restart`. `--title T` sets the first title; `CRSS_NAMES=plain` (config file or environment, read
at spawn) names it `ah-NAME` instead. A session whose state file has no `NAMES=auto` line is an `ah-NAME` session. Rename a live
one: `crss send NAME "/rename New title"`. On an `ah-NAME` session the rename lasts until its next
restart; to keep it, add the line `NAMES=auto` to its state file first (a loop started by an older
`crss` reads that line only after its tmux session is recreated). `crss SUB --help` prints the one usage block for every command and exits 0 without running SUB.

Use `crss wait` and `crss peek` instead of a sleep loop or a raw `tmux capture-pane`. Idle means the
turn ended (and, for a session spawned with `--brief`, that the brief was sent), not that the task
is done: read the report or the result before you rely on it. `parked` is a finished turn that
left a background command running (a waiter): `wait` counts it as done, and a message sent to it
starts a turn at once.

`crss ls` also lists `ah_*` sessions started by other tools: `send` reaches them, `restart` and
`reap` don't.

**Sessions started elsewhere** (the Desktop app, a plain `claude`): their transcripts are on this
machine too, so `crss ls --all` lists the ones with a message in the last 30 hours (`--hours N`)
as `ended`, `cut` (stopped mid-turn) or `live` (a running claude still has it, or its last
message is under 2 minutes old), and `crss adopt SID NAME` resumes one in tmux so `crss send` reaches
it when the app that started it is away. `adopt` refuses a `live` one (and one written to in the last 2 minutes): two claudes on one transcript garble it, so stop the named
pid first, and don't reopen an adopted conversation in the app. The rules are `others()` and
`cmd_adopt` in `scripts/crss.sh`, pinned by section 8 of `tests/test-crss-b.sh`.

- **spawn:** NAME is lowercase letters, digits and dashes, starting with a letter or digit. `--via-swarm` queues a swarm brief for DIR through `swarm add /dev/stdin --id NAME` instead of starting a session: `--brief FILE` (or the task after `--`), optional `--lane L` (default `any`), `source:` set from the caller, wake registered with `swarm notify add NAME --to CALLER`; returns at once unless `--wait` passes through `swarm wait NAME --json`. `--worktree` makes
  `~/.claude/worktrees/NAME` on branch `session/NAME` from `origin/main` (from `HEAD` when the repo
  has no `origin/main`); use it for any session that commits in a shared repo. `--brief` is the first prompt: a finish line, a stop rule and the
  anti-patterns that apply, not steps (`handoff/SKILL.md`). Launch arguments start from
  `CRSS_DEFAULT_ARGS` in `~/.config/crss/crss.env` (`CRSS_MODEL` there is the model when none is named); `--model` and `--effort` are spawn flags, other
  claude flags (`--advisor`, `--disallowedTools`) go after `--`, for example
  `--model sonnet --effort low -- --advisor claude-opus-5-5` (choosing a model:
  `references/spawn-guide.md`; env knobs: `examples/crss-overlay/README.md#env-knobs`). Local spawns
  are paced: at least `CRSS_SPAWN_GAP` seconds apart (default 2, `0` disables), with concurrent
  spawns serialized so a burst does not hit the provider at once.
- **Names**: `send` also takes a session's title, a registry old name or an older dated name (`x-1214` reaches the one live
  `x-1226`, never `x-desk`); `crss resolve NAME` prints which session that is.
- **send** holds a session's routine message to a mailbox the watcher carries (registered, or a session it
  took on itself): it stays unread on the bus and goes out with the
  mailbox watcher's next wake (`held`, exit 0; a caller that set `CRSS_NO_BUS_MIRROR` gets `UNVERIFIED: held`, exit 1).
  `--now` (or `CRSS_SEND_NOW=1`) pastes at once, as do timers, slash commands, text starting BLOCKER or QUESTION or
  ending `?`, and a new session's first message. Otherwise it pastes the text as one message and presses Enter; status comes from Claude's session
  record. `delivered` (exit 0): idle or parked went to busy or shell, a `/rename T` shows as the title, the conversation id changed (as after `/clear`), or a local slash command such as `/mcp ...` wrote to the transcript (its output line follows, indented). `queued` (0): it was busy or running a shell
  command. `UNVERIFIED` (1): nothing changed; `crss peek NAME` before resending. Refused
  (2): no such session, down or starting, a dialog is open (`waiting`), or the message could not
  be sent (empty or unreadable, the compact did not finish, or the paste failed).
- **restart** moves sessions onto the installed `claude` and keeps the conversation. It skips busy
  sessions unless `--wait-idle`, and skips a parked one or one with in-session scheduled tasks (exiting would stop
  them): ask a parked session to stop its background command first. After a batch, tell each session its wakeups and crons died with the old process. Run
  `crss restart --all --wait-idle` after `claude update`; an install alone doesn't touch running
  sessions. `/clear` and in-TUI `/resume` change the conversation id; `crss ls` and `crss up` follow it.
- **reap** refuses a busy session unless `--force`, removes the worktree only when nothing is
  uncommitted or unpushed (ignored files are archived to `~/backups/reaped-worktree-ignored/`
  first; over 2 GB of them keeps the worktree), and never deletes a branch.
  The session is stopped either way. A kept worktree keeps its state file, marked reaped: run `reap`
  again once it is clean and pushed, or `crss up NAME` to resume the session.

## Handing work to another session

If a live session owns the area (`whoowns "TOPIC"`, `crss ls`), `crss send` it the brief; otherwise `crss spawn` with
`--brief`. Check the result yourself: a report is a claim, not proof. Check the target's size before
you send ([troubleshooting](references/troubleshooting.md#compact-or-recycle)). Routing judgment: the
`handoff` skill.

**Browser routing.** Use built-in search or fetch for public text. For clicks, screenshots or
console checks, use `browse` via Aside when connected, or its headless fallback for isolated work.
When a task needs the operator’s signed-in Chrome, follow `operator-chrome` and use the
`claude-in-chrome` tools to drive that browser. Close the tabs you opened.

## Old command names

`new-session`, `session-send`, `session-handoff ready`, `session-doctor reap` and `session-preserve`
(retired: it only prints a notice) are symlinks to `crss-compat` for outside callers. The ones
that take a session (`session-send`, `session-handoff ready`, `session-doctor reap`) accept
`ah_NAME` or `ah-NAME`; `new-session` takes a folder. Don't use them in new work.

## What not to do

- Don't hand-roll tmux sessions or systemd units for agents; only `crss spawn` and `crss adopt`
  write the state file that `up`, `restart` and `reap` need.
- Don't `tmux kill-session` a session you mean to retire: its state file brings it back within 5
  minutes. Use `crss reap`.
- Don't delete `session/*` branches or run `git worktree remove` on a session worktree
  ([why](references/troubleshooting.md#compact-or-recycle)).

## Setup

From the checkout root, add `~/.local/bin` to your PATH and install the files.

```bash
export PATH="$HOME/.local/bin:$PATH"   # add to ~/.bashrc so new shells find crss
mkdir -p ~/.local/bin ~/.config/systemd/user
install -m 755 scripts/crss.sh ~/.local/bin/crss
install -m 755 scripts/crss-records.py ~/.local/bin/crss-records   # session records and transcripts; crss needs it
install -m 755 scripts/suggest-next.py ~/.local/bin/suggest-next   # for crss suggest
install -m 755 scripts/crss-ledger.py ~/.local/bin/crss-ledger   # for crss tasks/asks/fleet/repeats/tool/lanes/fable/handoff
install -m 755 scripts/cf2.py ~/.local/bin/cf2
install -m 755 scripts/owner-live ~/.local/bin/owner-live
install -m 755 scripts/whoowns ~/.local/bin/whoowns   # who already owns a topic; crss send hints with it
install -m 644 systemd/crss-up.service systemd/crss-up.timer ~/.config/systemd/user/
```

For legacy callers, install the compatibility script and create the missing
links listed in [Deploying](CLAUDE.md#deploying). Check existing links first.

```bash
install -m 755 scripts/crss-compat.sh ~/.local/bin/crss-compat
for cmd in new-session session-send session-handoff session-doctor session-preserve; do
  ln -sT crss-compat "$HOME/.local/bin/$cmd"
done
```

To activate automatic session recovery, enable the timer. Lingering lets the
user manager start at boot.

```bash
systemctl --user daemon-reload && systemctl --user enable --now crss-up.timer
loginctl enable-linger "$USER"   # start at boot without a login
```

`~/.config/crss/crss.env` is sourced by `crss`, for example:

```bash
CRSS_DEFAULT_ARGS="--dangerously-skip-permissions --exclude-dynamic-system-prompt-sections"
export CLAUDE_CODE_AUTO_COMPACT_WINDOW=234000
```

Between Claude sessions on one machine, the SendMessage tool with `to: "uds:<socket>"` delivers
directly (the socket is `messagingSocketPath` in `~/.claude/sessions/<pid>.json`).

## Launcher report

`python3 scripts/rook-report.py [fleet|clusters|timers|timercost|money|prs|branches|asks|blockers|forgotten|all]` prints one report for the launcher: sessions by cluster (state, model, idle, title, spawner), roll-up with open ASKS per cluster, the next dated timers and whether they wake a session, 48 h timer wake cost, cash/order to-dos, open PRs with check state (`gh`), sessions with unpushed or dirty git work, open ASKS and overdue deadlines, unchecked operator to-dos, and forgotten items. It changes nothing in the fleet or the repo (it runs `asks-open` to refresh a stale `ASKS_OPEN.json`); it reads `crss ls --json`, the ledger folder (`LAUNCHER_LEDGER`, default `~/.sessions/launcher-ledger`), `CRSS_STATE` and `systemctl --user`. Every ledger item ends with its source file:line. Test: `tests/test-rook-report.sh`.

## Ledger queries

`crss fable --uses [--since D] [--file F]` prints matching dated rows of the fable ledger next to `CRSS_CONFIG` (or `F`). `crss handoff show --section S [FILE]` prints one HANDOFF.md section, including its subsections. `crss lanes` reads `routing.json` (`CRSS_ROUTING`) and the swarm `METERS.md` (`CRSS_METERS`); `crss lint-brief FILE` runs `swarm lint-brief` (`CRSS_SWARM`) and `card-lint.py --limits` (`CRSS_CARD_LINT`); `crss notify` passes add/ls/rm to `swarm notify`; `crss pulse` passes to `swarm pulse`, read-only. `cf2 now --claims [--limit N] [--file F]` prints a compact claim index of claudefolio-2 `NOW.md` (line, section, label, gist). Tests: `tests/test-crss-query.sh`.
