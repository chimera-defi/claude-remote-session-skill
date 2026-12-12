# Telegram approvals for Claude Code (offline prototype)

A synchronous PermissionRequest hook sends one prompt to the existing Hermes
Telegram gateway over a Linux Unix socket. The gateway holds one request in
memory and returns a decision on that connection. The initial budget was 200 Python lines,
60 lines for a static Mini App and 120 lines of tests. The page uses 71 lines
so the phone can show the full input without rounding numbers.

Claude Code already supports [channel permission relays](https://code.claude.com/docs/en/channels).
This design keeps the existing bot and adds an explicit expiry with a
[PermissionRequest decision](https://code.claude.com/docs/en/hooks#permissionrequest-decision-control).
The hook only covers requests Claude actually raises. It cannot disable local
answers, other hooks, permission rules or bypass mode. Use an isolated test
session with no competing permission relay before considering rollout.

## Wiring for a future trial

* Keep the gateway's existing Telegram client. The Hermes plugin in
  `hooks/tg-approve/` belongs under the gateway’s `plugins/` directory. It uses
  `operator_identity()` from the sibling `hooks/wren-approve/handler.py`.
  Require one positive private home ID matching the sole authorized user.
  Like notify-op, bind the outgoing Telegram message ID to its request.
  Its plain-text CLI cannot attach keyboards and can forward failures to the
  bus. Never route permission text through it or accept Wren's text codes.
* Run the hook with `python3 -I /absolute/path/to/tg-approve/__init__.py`
  on PermissionRequest, synchronously, with a host timeout above 60 s
  (e.g. 75 s). Keep the existing bypass delete refusal. Errors, busy gateway,
  missing answers and expiry all produce deny. A killed hook cannot return
  JSON and Claude may still display its own prompt.
* Default to [inline buttons](https://core.telegram.org/bots/api#callbackquery).
  For a [Mini App](https://core.telegram.org/bots/webapps#keyboard-button-mini-apps)
  trial, serve the HTML on trusted HTTPS and set TG_APPROVE_APP in the
  gateway to that URL. A reply keyboard opens the app because sendData
  requires that launch mode. Its service message carries the decision.
  Opening the page never sends a decision. A stale keyboard cannot decide
  a fresh request.

## Trust and limits

The gateway verifies a private human sender. Each button identifies one fresh
random challenge and its exact prompt. Inline taps also require the original
message ID. Only the first matching answer counts, on the original connection,
before both monotonic deadlines. No permission updates or replayable decision
files. Requires Python 3.11+ and the same trusted Linux user for both processes.
A compromised local account, bot, Telegram client or Mini App host is outside
this model. Telegram identifies an account and cannot prove physical presence.

Use only non-sensitive fixtures. Telegram sees the full input, session and
working directory. The Mini App URL fragment contains the same data in base64,
readable by page scripts. No redaction or secret detection. Oversized prompts
deny instead of being clipped. Do not enable on unrestricted sessions.

Run `bash tests/test-tg-approve.sh` for offline transport checks. Before live use,
verify both decisions, expiry and cancellation on a disposable phone session,
including client fragment handling and the existing delete refusal.
