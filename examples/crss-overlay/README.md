# crss host-local overlay

The tool and these docs are public and generic. Everything host-specific (operator, escalation
channel, project index, which model fills which role) lives outside the repo in the overlay folder.
`CRSS_HOME` is the name the docs and tests use for that folder, by default
`${XDG_CONFIG_HOME:-$HOME/.config}/crss`. `crss` itself never reads `CRSS_HOME`, only `$CRSS_CONFIG`
(`scripts/workspace-audit.py` reads it for `tool-index.md`, `scripts/costate` for its defaults):

- `local.md`: prose for a human or agent to read before spawning or writing a kickoff. No script
  reads it; an always-on rules pointer loads it.
- `crss.env`: settings `crss` sources (`CRSS_STATE`, `CRSS_DEFAULT_ARGS`, exported environment such
  as the auto-compact window). Read from `CRSS_CONFIG` (default `~/.config/crss/crss.env`). See
  `SKILL.md` "Setup".
- `staffing.md` (optional): which model fills each role on this host
  ([roles](../../references/orchestration-flow.md#roles)).
- `leak-denylist.txt`: optional host-private terms that must never reach this public repo, one ERE
  per line (`#` comments and blanks ignored; add a TAB and comma-separated path globs to exempt
  paths). Only `tests/test-no-host-leaks.sh` reads it; the command is in `CLAUDE.md` "What done
  means". CI never sets it. Fix a hit in the repo file, not in the denylist.

Put your host instructions in `local.md`. This example creates missing files
and preserves existing rules. If `crss-host.md` exists, check that it imports
`local.md` and add the import once if needed.

```sh
mkdir -p ~/.config/crss ~/.claude/rules
touch ~/.config/crss/local.md
if [ ! -e ~/.claude/rules/crss-host.md ] && [ ! -L ~/.claude/rules/crss-host.md ]; then
  echo '@~/.config/crss/local.md' > ~/.claude/rules/crss-host.md
fi
```

Keep `crss-host.md` tiny since it loads into every session. Host facts never go in `SKILL.md`,
`references/`, a script or a test here.

## Env knobs

The variables `crss` and `crss-compat` read. `crss` takes each from `crss.env` or from the
environment of the command you run (except `CRSS_CONFIG`, which must be in the environment). The restart loop runs
inside the tmux pane and gets only `CRSS_STATE` and `CRSS_CONFIG` from the command that started it,
so set `CRSS_CLAUDE`, `CRSS_REMOTE_CONTROL`, `CRSS_BACKOFF` and `CRSS_PAUSE` in `crss.env`: exported in your shell they don't
reach it. The loop sources `crss.env` once, so a change there applies when the tmux session is
recreated (end `ah_NAME`, then `crss up NAME`). `crss-compat` reads only the environment, except
`CRSS_MODEL`, `CRSS_WORKSPACE` and `CRSS_SESSIONS`, which it takes from `crss.env` first.

| Variable | Read by | Effect (default) |
|---|---|---|
| `CRSS_CONFIG` | `crss`, `crss-compat` | the env file sourced first (`~/.config/crss/crss.env`) |
| `CRSS_STATE` | `crss` | folder for per-session state files (`${XDG_STATE_HOME:-~/.local/state}/crss`) |
| `CRSS_DEFAULT_ARGS` | `crss spawn`, `crss adopt` | launch arguments every new session starts with; copied into the session's state file at spawn |
| `CRSS_SPAWN_GAP` | `crss spawn` | minimum seconds between local spawns; `0` disables (2) |
| `CRSS_MODEL` | `crss spawn`, `crss-compat` | host default model when none is named (no `--model` flag, after `--` or in `CRSS_DEFAULT_ARGS`); `new-session` uses it for untiered sessions (unset: `claude` picks; `new-session`: Opus) |
| `CRSS_CLAUDE` | restart loop | the claude command (`claude`) |
| `CRSS_REMOTE_CONTROL` | restart loop | `1` (default): sessions run with `--remote-control` and show in the Claude app; any other value: without it, so they don't |
| `CRSS_TMUX` | `crss` | the tmux command (`env -u TMUX tmux`: always the default server) |
| `CRSS_NO_SYSTEMD` | `crss` | set to skip `systemd-run` scoping of new tmux sessions |
| `CRSS_NAMES` | `crss spawn`, `crss adopt` | `auto` (default): Claude titles the session; `plain`: it is named `ah-NAME`. Any other value is an error; `--title` forces `auto`. `auto` is written to the state file as `NAMES=auto`; a state file without it (older sessions) keeps `ah-NAME` |
| `CRSS_BY` | `crss spawn`, `crss adopt` | overrides the recorded spawner (else `CLAUDE_CODE_SESSION_ID`, else the systemd unit), shown as `by` in `crss ls --json` |
| `CRSS_CGROUP` | `crss spawn`, `crss adopt` | cgroup file to read the caller's unit from (`/proc/self/cgroup`) |
| `CRSS_POLL` | `crss wait` | seconds between status polls (2) |
| `CRSS_BUSY_POLL` | `crss restart --wait-idle` | seconds between polls of a busy session (15) |
| `CRSS_BACKOFF` | restart loop | seconds to wait after a launch that failed within 30 s (300) |
| `CRSS_PAUSE` | restart loop | seconds to wait between normal restarts (5) |
| `CRSS_NO_PRECOMPACT` | `crss` | set to skip both compacts: before a send and the timer sweep |
| `CRSS_NO_PRECOMPACT_SWEEP` | `crss` | set to skip only the timer sweep |
| `CRSS_NO_BUS_MIRROR` | `crss send` | set to keep no bus row of a send. The routing rules are at the top of `scripts/bus-audit.py` |
| `CRSS_MAILBOX_OWNERS` | `crss send` | the mailbox watcher's registry (`~/.config/agent-host/mailbox-owners.json`) |
| `CRSS_PRECOMPACT_SKIP` | `crss` | space-separated session names both compacts leave alone |
| `CRSS_PRECOMPACT_IDLE` | `crss send` | seconds idle before a send compacts first (3600) |
| `CRSS_PRECOMPACT_TOKENS` | `crss` | context tokens above which a session is big enough to compact (120000 before a send) |
| `CRSS_PRECOMPACT_SWEEP_TOKENS` | `crss up`, `crss compact-idle` | the same for the sweep (`CRSS_PRECOMPACT_TOKENS` if set, else 80000) |
| `CRSS_PRECOMPACT_WAIT` | `crss send` | seconds to wait for that compact before refusing the send (900) |
| `CRSS_PRECOMPACT_SWEEP_FROM` | `crss up`, `crss compact-idle` | seconds idle when the sweep starts considering a session (3000) |
| `CRSS_PRECOMPACT_SWEEP_TO` | `crss up`, `crss compact-idle` | seconds idle after which the sweep stops (3420) |
| `CRSS_SUGGEST` | `crss suggest` | `haiku` or `codex`: the model that writes suggested replies; `0` (default): off |
| `CRSS_SUGGEST_PUSH` | `crss suggest --push` | command that shows the replies, run as `COMMAND NAME [REPLY...]`; with no reply, clear what it showed for the last turn (unset: the hook does nothing) |
| `CRSS_SUGGEST_OPEN_MIN` | `crss suggest --push` | minutes after a message from the Claude app during which a session counts as open (60) |
| `CRSS_SUGGEST_WAIT` | `crss suggest --push` | seconds to wait before reading the answer, so other Stop hooks and a quick reply come first (10) |
| `CRSS_TERM_HOST` | `crss term` | `user@host` in the ssh line it prints (this user at `hostname -f`) |
| `CRSS_TERM_PUSH` | `crss term` | command that shows the shell to the person, run as `COMMAND NAME TITLE SSH-LINE` (unset: only printed) |
| `CRSS_NOW` | `crss fable` | reference date for yearless `MM-DD` arguments and ledger rows (today UTC) |
| `CRSS_SWARM` | `crss` swarm delegation, `lint-brief`, `notify` | swarm CLI to call (`swarm`) |
| `CRSS_ROUTING` | `crss lanes` | routing file (`$SWARM_ROUTING`, else `$CRSS_HOME/routing.json`) |
| `CRSS_METERS` | `crss lanes` | swarm meters file (`~/.sessions/launcher-ledger/swarm/METERS.md`) |
| `CRSS_CARD_LINT` | `crss lint-brief` | card-lint script (`~/.claude/skills/card-audit/card-lint.py`, else `card-lint` on PATH) |
| `CLAUDE_SESSION_MODEL` | `crss-compat` | if set, `new-session` launches with this model instead of the one its tier picks |
| `CRSS_BIN` | `crss-compat` | path of the `crss` script it calls (the `crss` next to it) |
| `CRSS_WORKSPACE` | `crss-compat` | base folder `new-session` resolves a folder name under (`~/workspace`) |
| `CRSS_SESSIONS` | `crss-compat` | base folder for `new-session FOLDER sessions` and its starts log (`~/.sessions`) |
| `ROOK_REPORT_CLUSTERS` | `rook-report` | groups for session names, `Cluster=prefix,Cluster=prefix`, first match wins; the environment comes before `crss.env` (none: every session is in Other) |

`costate` takes these from the environment, else from `crss.env`:

| Variable | Effect (default) |
|---|---|
| `COSTATE_MAILBOXES` | space-separated mailboxes a bare `costate` shows (none) |
| `COORD_DB` | bus database (`$CRSS_AUDIT_BUS_DIR/state/state.sqlite` when that is set, else `$CRSS_HOME/state.sqlite`) |
| `LAUNCHER_LEDGER` | ledger folder with `ASKS_OPEN.json` (`~/.sessions/launcher-ledger`) |
| `COSTATE_STATE_ROOT` | folder with `MAILBOX/bus.seq` files (`~/.sessions`) |
| `COSTATE_LAND_READY` | list of landable branches, tab-separated, READY in the sixth column (`$LAUNCHER_LEDGER/swarm/LAND_READY.tsv`) |

## Swarm routing (`$CRSS_HOME/routing.json`)

One file decides where queued work runs: `lanes` (tool, model, gateway, `privacy` public|safe|any, session `cap`, `time_limit_s`, `cost` note), `kinds` (build, review, scan, browser, plan, each an ordered lane list with fallback), `repos` (workspace root plus public, safe and private repo lists, shared folders and the extra private folders), `quota.go_stop_percent` (where paid work yields) and `schedule` (sessions in flight, step, spacing, run limits). Start from [`routing.example.json`](routing.example.json): rename the lanes to the providers you have, set `cap` to 0 to switch one off, and keep private repos out of any lane whose privacy is `public`. A lane with `privacy: public` only runs in repos listed under `public` or `safe`, because its provider may keep requests. The loader fails loudly on a missing or malformed file; there are no code defaults. Docs that show the routing are generated from this file, not edited by hand.
