# Troubleshooting

For a silent session run `crss ls NAME`, then `crss peek NAME` and match the shape:

| Pane or status | Shape | Section |
|---|---|---|
| `/clear to save NNNk tokens`, long idle | bloat | [Compact or recycle](#compact-or-recycle) |
| `UserPromptSubmit operation blocked by hook` | hook wedge | [Hook wedge](#hook-wedge) |
| numbered options, `↑/↓ to navigate`, trust dialog; `crss ls` says `waiting` | stuck on a menu | [Menu](#stuck-on-a-menu) |
| `crss ls` says `?` | tmux up, claude starting or in crash backoff (up to 300 s) | wait; `crss up` does nothing |
| `crss ls` says `down` | tmux session gone | `crss up NAME` |
| every session silent, `Login expired` | dead login | [Dead login](#dead-login) |
| a session is not in `crss ls` at all | started outside crss (Desktop app, plain `claude`) | [Started outside crss](#started-outside-crss) |

## Started outside crss

`crss ls --all` adds a `-` row for each recent conversation no crss session has: `cut` stopped
mid-turn, `ended` finished its turn, `live` still has a running claude or its last message is
under 2 minutes old (a running one's pid and status are in the brackets; an app-started one can sit
`live` and `idle` with nobody able to message it while the app's machine is away). `crss adopt
SID NAME` makes an `ended` or `cut` one a crss session; for a `live` one, stop the named pid first. `--tmp` adds headless (`sdk-cli`) runs and temp folders. Rules and
tests: `others()` and `cmd_adopt` in `scripts/crss.sh`, section 8 of `tests/test-crss-b.sh`.

## Compact or recycle

- **Compact:** `crss send NAME "/compact"` only when the status is `idle` (a busy session queues it
  mid-workflow). Judge completion by the transcript's `type:"system"` entry with
  `subtype:"compact_boundary"`, not by pane text. Transcript bytes are not tokens; never quote them
  as a saving.
- **Check size before routing.** A `/clear to save NNNk tokens` hint with six figures in the pane means
  bloated. Don't send a one-shot into a bloated, stale session (the next message pays full price to
  reload the prefix): extract the facts, recycle it, and hand a compact brief to a fresh spawn.
- **Just before the cache expires.** The prompt cache has a 1-hour sliding TTL. A `/compact` on a warm
  session reads the context from cache; after the TTL it reads it at full input price. The `crss up`
  timer compacts a big idle session once, between 50 and 57 minutes idle. Earlier is waste: a session
  that resumes inside the hour reads its cache at about 0.1x.
- **Automatic:** besides that sweep, `crss send` compacts first when the session is idle, its last message
  is over an hour old and its last answer used 120k+ tokens, then sends (refuses with exit 2 if the compact
  does not finish). Off: `CRSS_NO_PRECOMPACT=1` (both), `CRSS_NO_PRECOMPACT_SWEEP=1` (sweep only), or list
  names or `PREFIX*` in `CRSS_PRECOMPACT_SKIP` (a pin does not skip compaction); knobs `CRSS_PRECOMPACT_IDLE`, `_TOKENS`, `_WAIT`, `_SWEEP_TOKENS`, `_SWEEP_FROM`, `_SWEEP_TO`.
  Rules and tests: `precompact()` and `cmd_compact_idle()` in `scripts/crss.sh`, section 9 of `tests/test-crss-c.sh`.
- **Recycle:** commit what should survive (`git -C DIR add -A && git -C DIR commit -m "WIP: before recycle"`),
  `crss reap NAME`, `crss spawn NAME-2 DIR --brief next-brief.md`. Put the prior branch and
  in-progress work in the brief. A `--worktree` name stays taken while its `session/NAME` branch exists.
- **Before reaping a session in a plain folder** (reap only guards worktrees), check `git status`,
  `git log HEAD --not --remotes`, `git remote` and untracked files yourself. Never judge pushed work
  with `git log @{u}..`: with no upstream it prints nothing.
- **Worktrees:** never `git worktree remove` a session worktree (it deletes ignored files) or
  `tmux kill-session` a session you mean to retire (the timer restarts it, into a missing directory if
  the worktree is gone). Use `crss reap`, which archives ignored files first. A worktree made outside
  crss (a plain `git worktree add`) goes the same way: `crss reap /absolute/path` checks it (clean,
  unlocked, no process with its working folder inside, HEAD on main/master or a remote branch) and archives and removes it,
  branch kept; rebuildable folders (.venv, node_modules, __pycache__, .pytest_cache) are left out of
  that archive. Never delete `session/*` branches; they keep a reaped session's commits reachable.
- **Don't paste onto a draft.** An idle prompt can hold an unsent draft or dim autosuggest text;
  `tmux capture-pane -p -e -t =ah_NAME:` shows dim as `ESC[2m` (placeholder, safe) versus real text;
  `crss peek` prints plain text, so it can't tell them apart.
  `crss send` checks status only, not the input box; the timer's sweep skips a pane whose `❯` line
  holds anything but dim text (`box_is` in `scripts/crss.sh`); after pasting it presses Enter only if the box then holds just `/compact`.

### Auto-compact

Settings `autoCompactEnabled` and `autoCompactWindow`, flag `--autocompact`, in-session
`/autocompact`. If the host's `~/.claude/settings.json` `env` sets `CLAUDE_CODE_AUTO_COMPACT_WINDOW`,
the flag and `--settings` forms are ignored; only the same variable exported in the launch
environment wins. For crss sessions export it in `~/.config/crss/crss.env`. A pane's loop sources that
file once, so `crss restart` doesn't apply a change: end the tmux session `ah_NAME`, then run
`crss up NAME` (the conversation resumes). `effectiveWindow` is the window minus 20000;
`CLAUDE_AUTOCOMPACT_PCT_OVERRIDE=P` moves the trigger to `min(floor(effectiveWindow*P/100), effectiveWindow-13000)`
tokens. Check any figure with
`claude -p ok -d config,settings,compact --debug-file F`, then `grep effectiveWindow F`.

## Hook wedge

A `UserPromptSubmit` or `PreToolUse` hook that throws (missing script, no fail-open guard) rejects
every prompt or tool call; resending cannot help. `crss ls` may show `idle` while `crss send` says
`UNVERIFIED`. Diagnose: `cat <rundir>/.claude/settings.json`. Recover: copy out the session's work
from its folder, `crss reap NAME`, respawn with a brief carrying the branch and task list. Hooks on
those two events must fail open (`[ -x script ] && script || exit 0`).

## Stuck on a menu

`crss send` refuses a `waiting` session because pasted text plus Enter would answer the dialog.
Recover without a reap: `tmux send-keys -t =ah_NAME: Down` and `crss peek NAME` to prove the widget is
live (peek cannot send keys, so tmux stays here); move to the wanted option (`Enter` toggles a checkbox, it does not submit); `Right` to
Submit, then `Enter` ("1. Submit answers"). Peek again after each key.

The workspace-trust dialog is also `waiting`, and its default is "No, exit" (CLI 2.1.285). crss
pre-accepts trust before each launch (`trust` in `scripts/crss.sh`, pinned by `tests/test-crss-c.sh`)
and prints `could not pre-trust` if it can't.

## A new session never appears on the phone

Remote Control registers only when `ANTHROPIC_BASE_URL` is absent or on `api.anthropic.com`; a proxy
base URL silently disables it. Launch with a small `--settings` file setting
`{"env":{"ANTHROPIC_BASE_URL":"https://api.anthropic.com"}}` via `CRSS_DEFAULT_ARGS`. Pass exactly
one `--settings` flag: a later one replaces an earlier one. Check the live process carries it
(`ps`). Lane-wide `permissions.deny` entries go in that same file.

In the app, a crss session is listed by the title in `crss ls`, or `ah-NAME` when spawned with
`CRSS_NAMES=plain` or before titles. A session started from the phone is not a crss session (no
tmux, env file or restart loop). For
anything long-lived, run `crss spawn` from it. Its model is the account default unless the server's environment
sets `ANTHROPIC_MODEL`; there is no per-spawn choice. Permissions follow the server's
`--permission-mode`. It is a different trust case from an unattended lane, so choose
`bypassPermissions` only on purpose. To start sessions from the phone, run one
`claude remote-control --name N --spawn worktree --capacity 4` per directory under a unit that
survives logout; check `claude remote-control --help` for current flags. `--spawn worktree` leaves
CLI-made worktrees behind: check each for unlanded work (`git status`, `git log HEAD --not --remotes`)
before removing it. A crashed session can leave a stale entry in the app's list; remove it in the
app, `crss reap` doesn't touch it.

## Prompt suggestions missing in the app

- The suggestion is a model call that stays silent when the next step is not obvious; check the TUI
  line first (`tmux capture-pane -p -e -t =ah_NAME:`, dim `ESC[2m` on the `❯` line; `crss peek` strips escapes).
- **Back-off:** after 20 unused suggestions in one interactive process the CLI writes
  `promptSuggestionUnusedStreak: 20` to `~/.claude.json` and stops suggesting, host-wide. Unattended
  `--remote-control` sessions feed it. Check `jq .promptSuggestionUnusedStreak ~/.claude.json`;
  reset it to 0 after a backup.
- To keep unattended sessions out of the counter, pass a `--settings` file whose `env` sets
  `CLAUDE_CODE_ENABLE_PROMPT_SUGGESTION` to `"0"` through `CRSS_DEFAULT_ARGS`. Don't add
  `--prompt-suggestions` (print mode only). `CRSS_DEFAULT_ARGS` is copied into a session's `ARGS=` at
  spawn: for an existing session edit `ARGS=` in `NAME.env` under `CRSS_STATE`, then `crss restart NAME`.

- **On a phone:** the app draws no suggestion. `crss suggest --push` as a Stop hook hands up to three
  replies for each session you are talking to from the app to `$CRSS_SUGGEST_PUSH` (settings: [Env knobs](../examples/crss-overlay/README.md#env-knobs)):
  `{"type": "command", "command": "crss suggest --push", "async": true, "timeout": 120}`. `async`
  keeps it from holding up the turn; it prints nothing and never blocks.

## Dead login

Sessions share `~/.claude/.credentials.json`. When the refresh token dies, every session fails
after the access token expires, and idle sessions log nothing. Exact errors: `Failed to
authenticate: OAuth session expired and could not be refreshed` and `Login expired · Please run
/login`. Detect by grepping recent transcripts (`~/.claude/projects/*/*.jsonl`) for those strings;
never read the credentials file. `crss ls` looks healthy in this state. Fix: the account owner runs
`/login` once in any `claude` pane; then `crss send NAME "login restored; continue"` to each stalled
lane. A spend-limit stop (`You've hit your monthly spend limit`) is different and recovers when the
limit is raised. On that or a Claude 429, stop and report the exact error; spawn no fallback Claude model,
since all of them drain the same cap.
