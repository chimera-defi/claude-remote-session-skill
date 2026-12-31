# claude-remote-session-skill

A [gstack](https://github.com/garrytan/gstack)-compatible Claude Code skill for long-lived Claude
sessions on a Linux host, reachable from any device through Claude Code Remote Control.

Background and write-ups: [Chimeric Labs research articles](https://chimericlabs.xyz/research/wren/).

The session manager is one script, `scripts/crss.sh`. Each session is a tmux session `ah_NAME`
running `claude --remote-control` in a restart loop that resumes the same conversation after a
crash, restart or reboot. State is one env file per session in `~/.local/state/crss/`;
`crss-up.timer` runs `crss up` at boot and every 5 minutes, which starts any session that should
run and isn't and compacts a big idle one once before its cache expires. It then retries the cleanup
of sessions `crss reap` marked but kept, once idle over 7 days. The repo also ships a
compatibility shim (`scripts/crss-compat.sh`), ledger row queries (`scripts/crss-ledger.py`), launcher and
audit tools (`scripts/rook-report.py`, `scripts/workspace-audit.py`, `scripts/pr-watch.py`, `scripts/cf2.py`, `scripts/owner-live`, `scripts/whoowns`, `scripts/reap-idle-report.sh`), a Stop hook
(`hooks/guards/end-turn.py`: cleanup, footer, lint and open-row push in one block), systemd units and an example host overlay (`examples/`).

```bash
crss spawn my-lane ~/workspace/my-repo --model sonnet --worktree --brief brief.md
crss spawn sw1 ~/workspace/my-repo --via-swarm --brief brief.md   # queue a swarm brief instead of a session
crss send my-lane --file next-task.md     # delivered | queued | held (exit 0), UNVERIFIED (1), refused (2); --now pastes at once
crss ls                                   # name, status, version, conversation id, folder, title
crss wait my-lane                         # until it is idle or parked; crss peek my-lane shows its screen
crss restart --all --wait-idle            # onto a new claude binary, same conversations
crss reap my-lane                         # keeps any worktree with unpushed or uncommitted work
crss gc                                   # list down sessions with transcript age and worktree state
crss gc --reap --days 7                   # remove only down sessions idle over 7 days; dirty or unpushed worktrees are kept
crss review session/my-lane               # queue a swarm review of a checked-out branch
crss lanes                                # lanes, caps and meters from routing.json and swarm METERS.md
crss lint-brief brief.md                  # swarm lint-brief + card-lint --limits
crss notify add sw1 --to my-mailbox       # swarm notify watches: add PREFIX --to MAILBOX | ls | rm PREFIX
crss pulse --json                         # swarm pulse, read-only: lanes, caps and meters
crss fable --uses --since 12-01           # fable-usage.md rows since D (MM-DD or YYYY-MM-DD)
```

Commands, receipts and safety rules: [`SKILL.md`](SKILL.md).

## Requirements and install

Linux with systemd user services, tmux, jq, git, python3, and the Claude Code CLI on `PATH`.
Runtime and test apt packages are declared in `deps/apt.txt`; install them with the command in
[`deps/README`](deps/README), which updates the apt index first. `scripts/install-deps.sh` does the same
and also installs `gh` from GitHub's official apt repository (do not assume a distro package).

```bash
git clone https://github.com/chimera-defi/claude-remote-session-skill.git
cd claude-remote-session-skill
export PATH="$HOME/.local/bin:$PATH"   # add to ~/.bashrc so new shells find crss
mkdir -p ~/.claude/skills
ln -sT "$PWD" ~/.claude/skills/gstack-session-spawn
```

If the link already exists, check its target before continuing. From the checkout, follow
[Setup](SKILL.md#setup) to install the script and timer. Connect from Claude Code → Remote
sessions; the session is listed under the title in `crss ls` ([names](SKILL.md#commands)).

## Layout

| Path | For |
|---|---|
| `CLAUDE.md` (`AGENTS.md` is a symlink to it) | agents working on this repo: what done means, anti-patterns, deploy table |
| `SKILL.md` | spawning and operating sessions |
| `scripts/` | `crss.sh`; `crss-records.py`, which reads Claude's session records and transcripts for it; `crss-ledger.py` for ledger queries; `suggest-next.py` for `crss suggest`; `costate`; `coland`; `crss-compat.sh` for the old command names; `asks.py` (deployed as `asks`); `install.sh`; `install-deps.sh`; `cf2.py`, `owner-live`, `pre_wake_filter.py`, `pr-watch.py`, `reap-idle-report.sh`, `rook-report.py`, `workspace-audit.py` |
| `systemd/` | units and timers for `crss-up`, `workspace-audit`, `workspace-audit-procs`, `pr-watch` |
| `hooks/` | the swarm status hint and the one `Stop` hook (`guards/end-turn.py`), and the Telegram approval plugin prototype |
| `.claude/commands/` | the `/create-session` slash command |
| `examples/crss-overlay/` | host-local overlay docs and env knobs |
| `tests/` | shell tests for `crss`, the hooks and tools, plus the public-repo leak check |
| `docs/` | how `crss` and the swarm runner fit together |
| `handoff/` | routing a task to another session and writing its brief |
| `references/` | spawn guide, orchestration flow, troubleshooting, research deliverables, Telegram approvals |
| `agents/` | subagent definitions deployed to `~/.claude/agents/` (diff before `install`) |

## License

MIT
