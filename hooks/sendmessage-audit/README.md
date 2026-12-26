# SendMessage audit

The installed `bus-audit --hook` command reads Claude Code PostToolUse JSON
and posts to the audit mailbox. With `bus` on PATH, merge this into
`~/.claude/settings.json` to opt in. Installation leaves settings unchanged.

```json
{
  "hooks": {
    "PostToolUse": [{
      "matcher": "^SendMessage$",
      "hooks": [{
        "type": "command",
        "command": "\"$HOME/.local/bin/bus-audit\" --hook",
        "timeout": 20
      }]
    }]
  }
}
```
