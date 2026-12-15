# claude-remote-session-skill

A [gstack](https://github.com/garrytan/gstack)-compatible Claude Code skill for long-lived Claude
sessions on a Linux host, reachable from any device through Claude Code Remote Control.

The core session manager is one script, `scripts/crss.sh`. Each session is a tmux session `ah_NAME`
running `claude --remote-control` in a restart loop that resumes the same conversation after a crash,
restart or reboot. State is one env file per session in `~/.local/state/crss/`; `crss-up.timer`
runs `crss up` at boot and every 5 minutes, which starts any
session that should run and isn't and compacts a big idle one once before its cache expires.
The repo also ships a compatibility shim (`scripts/crss-compat.sh`), the launcher and audit tools
(`scripts/rook-report.py`, `scripts/workspace-audit.py`, `scripts/pr-watch.py`), a Stop hook
(`hooks/`), systemd units and an example host overlay (`examples/`).

```bash
crss spawn my-lane ~/workspace/my-repo --model sonnet --worktree --brief brief.md
crss send my-lane --file next-task.md     # delivered | queued (exit 0), UNVERIFIED (1), refused (2)
crss ls                                   # name, status, version, conversation id, folder, title
crss wait my-lane                         # until it is idle; crss peek my-lane shows its screen
crss restart --all --wait-idle            # onto a new claude binary, same conversations
crss reap my-lane                         # keeps any worktree with unpushed or uncommitted work
```

Commands, receipts and safety rules: [`SKILL.md`](SKILL.md).

## Requirements and install

Linux with systemd user services, tmux, jq, git, python3, and the Claude Code CLI on `PATH`.

```bash
git clone https://github.com/chimera-defi/claude-remote-session-skill.git
cd claude-remote-session-skill
mkdir -p ~/.claude/skills
ln -sT "$PWD" ~/.claude/skills/gstack-session-spawn
export PATH="$HOME/.local/bin:$PATH"   # add to ~/.bashrc so new shells find crss
```

If the link already exists, check its target before continuing. From the checkout, follow
[Setup](SKILL.md#setup) to install the script and timer. Connect from Claude Code → Remote
sessions; the session is listed under the title in `crss ls` ([names](SKILL.md#commands)).

## Layout

| Path | For |
|---|---|
| `CLAUDE.md` (`AGENTS.md` symlink) | agents working on this repo: what done means, anti-patterns, deploy table |
| `SKILL.md` | spawning and operating sessions |
| `scripts/` | `crss.sh`, `crss-compat.sh` (old command names), `rook-report.py`, `workspace-audit.py`, `pr-watch.py` |
| `systemd/` | units and timers for `crss up`, the workspace audits and `pr-watch` |
| `hooks/` | Claude Code `Stop` hook (`chrome-tabs-stop.py`) and the Telegram approval plugin prototype (`tg-approve/`) |
| `examples/crss-overlay/` | example host-local overlay (`CRSS_HOME` docs and env knobs) |
| `.claude/commands/` | `/create-session` slash command |
| `tests/` | end-to-end tests (fake Claude TUI, Stop hook, tools) and the public-repo leak check |
| `handoff/` | routing a task to another session and writing its brief |
| `references/` | spawn guide, orchestration flow, troubleshooting, deliverables, Telegram approvals |
| `agents/` | subagent definitions deployed to `~/.claude/agents/` (diff before `install`) |

## License

MIT
