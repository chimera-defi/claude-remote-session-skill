# Security pass — changed files since last pass

Scope reviewed: `tests/test-crss-ledger.sh`, `REPORT-rv-sec-claude-remote-session-skill-20270101.md`,
`scripts/crss-records.py`, `scripts/workspace-audit.py`, `tests/test-crss-a.sh`.

## Already fixed before this pass (verified, not redone)
- `a19cb6a` fixed pane/transcript escape and Unicode-control leaks in `scripts/crss-records.py`
  (DCS/C1 string terminators, CSI params, Unicode bidi/line controls); `tests/test-crss-a.sh:84`
  pins the DCS/C1 check. Re-checked with a pane byte sweep: no ESC or C1 bytes survive.
- `3259356` pinned `CRSS_NOW` in the repeats fixtures of `tests/test-crss-ledger.sh`; test passes.

## Finding fixed in `e7ab6b9`
`scripts/workspace-audit.py` emitted orphan-process `cmd=` and bus summaries with the raw
`prog(argv)` basename. A process whose argv[0] basename starts with `python` (or equals `node`)
and still matches `kind()` can embed newlines/ESC in argv[0]; `--procs` printed them raw, the full
run wrote them into `WORKSPACE_AUDIT.md`, and `post_procs` sent them in the bus summary.
Reproduced with a fixture `/proc` entry `argv[0]="python3\nFAKE \x1b[31mRED" -m http.server`:
output contained a real newline and ESC. Fixed by passing `prog(...)` through the existing
`clean()` in both output sites; added one fixture check to `tests/test-workspace-audit-procs.sh`
(ESC absent, controls become spaces).

## Checked and not changed
- `crss-records.py pane` keeps C0/DEL bytes in its own output, but `crss peek` only feeds it
  `tmux capture-pane -p -e`; a real tmux capture of CR/BS/BEL/DEL/NUL already renders them away,
  so the raw-C0 path is not reachable end to end. `trust()` replaces `~/.claude.json` atomically,
  preserves mode, and only adds a repo root when the worktree is listed by git. `index` skips
  symlinked env files and cannot inject new rows.
- `workspace-audit.py` reaping is pidfd-based with cmdline/start-time recheck and owner/unit
  checks; `_mk_private` only chmods realpaths under home; bus posts pass args without a shell.
- Test files `test-crss-ledger.sh` / `test-crss-a.sh`: no security surface.

## Commands run
- `bash tests/test-crss-ledger.sh` -> PASS
- `bash tests/test-workspace-audit-procs.sh` -> `ok workspace-audit-procs` (fails on parent without fix)
- `bash tests/test-workspace-audit-lanes.sh` -> `ok workspace-audit-lanes`
- `python3 -m py_compile scripts/workspace-audit.py scripts/crss-records.py`
- `shellcheck -S warning tests/test-workspace-audit-procs.sh tests/test-crss-ledger.sh tests/test-crss-a.sh` -> clean
- Ad-hoc fixture reproduction of argv control-char injection; tmux capture C0 test; pane byte sweep.

## Not run
- Full suite / `boxrun` (not available here).
- Full `tests/test-crss-a.sh` (long; previously timed out at 900s; its pane checks are covered by
  the earlier review and the byte sweep above).

VERDICT: fix — argv[0] control-char injection in workspace-audit orphan output fixed in e7ab6b9.
