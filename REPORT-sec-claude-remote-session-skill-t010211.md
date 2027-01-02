# Security pass — claude-remote-session-skill (lane/sec-claude-remote-session-skill-t010211-swarm)

Reviewed the files changed since the last pass: tests/test-workspace-audit-lanes.sh, tests/test-crss-c.sh,
hooks/tg-approve/index.html, tests/test-tg-approve-web.sh, hooks/git/strip-session-links.py, tests/test-git-hook.sh,
scripts/coland, scripts/costate, scripts/whoowns, tests/test-whoowns.sh, scripts/workspace-audit.py.

## Found and fixed

**whoowns opened the bus DB read-write (or a different file) when WHOOWNS_BUS_DB contains '#' or '?'.**
scripts/whoowns:187 interpolated BUS_DB raw into `file:{BUS_DB}?mode=ro`. Reproduced before the fix:

    mkdir /tmp/repro; sqlite3 db path /tmp/repro/board#db.sqlite with table coordination_messages, chmod 444
    WHOOWNS_BUS_DB=/tmp/repro/board#db.sqlite scripts/whoowns --dups 24
    -> "whoowns: no bus rows: ... no such table" rc=1, and /tmp/repro/board (8192 bytes) was CREATED read-write:
    the URI fragment swallowed "?mode=ro" and the filename, so sqlite opened/created a different file read-write.
    Plain path without '#': rc=0, correct rows. A '?' would likewise truncate the filename and read another DB read-write.

Fix (commit 04ba88d, same shape as costate's 377c2d5, which was already merged and left whoowns unfixed):
scripts/whoowns:187 -> `sqlite3.connect(Path(BUS_DB).resolve().as_uri() + "?mode=ro", uri=True)` plus `from pathlib import Path`.
Re-ran the repro: rc=0, no side file created, correct DB read; read-write open is impossible because mode=ro now survives encoding.

Test that shows it: tests/test-whoowns.sh — PASS (rc=0), including its FIFO/hang and bad --dups cases.
What it does NOT cover: a '#'/'?' bus path end to end (my repro above is that check; no repo test pins URI encoding for whoowns — costate's fix 377c2d5 also shipped without one).

## Reviewed, nothing reproduced (existing fixes already cover them)

- hooks/tg-approve/index.html expiry: d45cb37 bounds expires to /^\\d{1,12}$/ so Number(expires)*1000 cannot be Infinity;
  tests/test-tg-approve-web.sh PASS (overflowing expiry rejected, valid accepted). What it does not cover: a real Telegram
  WebApp context / server-side deadline — server side is hooks/tg-approve/__init__.py decide() (not in the changed set) which
  still enforces self.deadline and key binding; the page is UI-only and fail-closed (review().catch leaves Deny).
- hooks/git/strip-session-links.py: d2c362f (attached-dash/chained links) and db9a277 (core.commentChar empty-result guard)
  both present; tests/test-git-hook.sh PASS rc=0. comment_prefix falls back to b"#" on any git-config failure (timeout caught).
  Not covered: word-continuation cases like foo-claude.ai/... stay unstripped by the (?<![\\w./-]) lookbehind — by design (host
  continuation), reproduced as unchanged behaviour, not a leak of a bare link.
- scripts/coland aa1183c: lane guards (no "-" prefix, lane != base, tag regex, dirty-tree refusal) present; sandbox result
  diff only adds done.add(b) bookkeeping. Nothing reproduced.
- scripts/costate 377c2d5: URI encoding present at scripts/costate:115; settings() bash-sourced crss.env passes COSTATE_CFG
  quoted, expansion is data not code. Nothing reproduced.
- scripts/workspace-audit.py a099f15 + tests/test-workspace-audit-lanes.sh f269d71: clean() applied to repo/scratch/stale
  names and to the displayed branch command; here-string greps comply with the no-pipe-into-grep-q rule.
  tests/test-workspace-audit-lanes.sh PASS rc=0 (control chars/newline do not escape; sanitized names present).
  Not covered: pipe characters in names can still shape markdown table cells (report-only cosmetic).
- tests/test-crss-c.sh 79105e2: wait_for polling used correctly with check() (tests/lib/check.sh runs "${@:2}"); nothing reproduced.
- tests/test-whoowns.sh f91729f: nan/inf/-5/1e300 refused without traceback; PASS.

Commands run: bash tests/test-whoowns.sh (rc=0), bash tests/test-git-hook.sh (rc=0), bash tests/test-tg-approve-web.sh (PASS),
bash tests/test-security-pass.sh (rc=0), timeout 300 bash tests/test-workspace-audit-lanes.sh (ok, rc=0),
python3 -m py_compile on the changed python scripts (OK). Full suite not run on this host per brief (boxrun only).
python3 -m py_compile on the changed python scripts (OK). shellcheck not run (changed .sh tests were exercised directly instead).

## Left undone
- Nothing else reproduced in the changed set; no redeploy (nothing in scripts/install.sh's table changed by my commit).
- Commit 04ba88d is local to this worktree branch, not pushed/merged per brief.
