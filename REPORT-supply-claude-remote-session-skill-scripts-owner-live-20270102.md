# REPORT — bug hunt in scripts/owner-live (branch lane/supply-claude-remote-session-skill-scripts-owner-live-20270102-swarm)

## Existing fix check
`git log --all --oneline -- scripts/owner-live tests/test-owner-live.sh` shows six merged commits
(dee0c0b, cb25192, 6657ef5, 1d48808, 64e8f6c, 16e9d36), all reachable from `main`; no unmerged
`lane/*` commit touches owner-live, so there was no existing fix to report instead of redoing.
No deployed copy exists (`~/.local/bin/owner-live` absent), nothing to diff.

## What I found and fixed
Defect: a live session whose suffix is **Feb 29** (`base-0229`) is scored with the leap-year month
starts (`doy = offsets[1] + 29 - 1 = 59`, i.e. March 1) in **non-leap** years, so a two-year-old
Feb 29 session ranks as roughly new and outranks genuinely newer sessions.

Reproduced before the fix (fake `crss` fixture, OWNER_LIVE_TODAY=2026-05-01, live `b-0229`
(created 2024-02-29, 792 days old) and `b-0113` (2026-01-13, 108 days old)):

    CRSS_BIN=/tmp/olb OWNER_LIVE_TODAY=2026-05-01 python3 scripts/owner-live b   -> b-0229  (wrong)

Fix (commit **c656276** "owner-live: score a Feb 29 name by days since the last Feb 29, not as
March 1", scripts/owner-live only, +11 lines): when the MMDD token is `0229`, score it by
`(today - last Feb 29 <= today).days`, searching back at most 9 years; the key keeps the same
`(True, -days, order)` shape so undated-below-dated, the wrap rule for future dates and the
order tie-break are untouched. Leap-year behaviour is unchanged (today 2028-02-29 still picks
`b-0229`, today 2028-03-05 still picks `b-0301`).

After the fix the same repro prints `b-0113` (exit 0).

## Proof commands
- `bash tests/test-owner-live.sh` -> `PASS test-owner-live` (covers exact match, down-skip,
  json nulls, new-year wrap, today-dated-first; **does not** cover any Feb 29 name, multi-base
  stderr/stdout split, or a bad OWNER_LIVE_TODAY).
- `bash tests/test-untested-edges.sh` -> PASS (owner-live part: unicode-digit name does not
  crash; does not cover Feb 29).
- `bash tests/test-whoowns.sh` -> exit 0, 24 PASS lines, no FAIL (caller `scripts/whoowns`
  search() uses `ol.resolve`/`ol.live_names`; does not exercise Feb 29 either).
- End-to-end CLI repro above, before and after c656276.
- Property fuzz (60000 random todays 2026–2028, random MMDD names incl. day 29–31, suffixes):
  0 strict misrankings after the fix against a true-calendar "days since last occurrence"
  oracle; before the fix every strict diff involved a `0229` name.
- `python3 -m py_compile scripts/owner-live` ok.

## What I did not run
Full `shell-tests` loop and `shellcheck` were not run (brief: narrowest proof only; owner-live is
Python, the touched file is not a shell script). Full suite via `boxrun` not run on this host.
No new test was committed (at most one allowed; the existing tests plus the manual repro cover
the change, and test-owner-live.sh's fixture has no Feb 29 name — the one gap).

## Left undone
Branch kept local, not pushed, no PR, no merge (brief). No redeploy: `scripts/install.sh` was
not run; there is no `~/.local/bin/owner-live` on this host to refresh. No reviewer named in a
PR body (none created). `OWNER_LIVE_TODAY=<garbage>` still raises a raw ValueError traceback
(exit 1) — noted, not fixed: the knob is test-internal and the brief asks for one defect.
