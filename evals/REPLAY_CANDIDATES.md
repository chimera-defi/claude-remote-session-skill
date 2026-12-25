# Replay candidates

Proven by exporting the parent with `git archive`, overlaying only the fix's changed
test files, running the named test file once at `nice -n 19`, then running the same
file on the fix tree. No source or test files were changed.

## c2fddc4d27a11cdd3de90c2d1097166734e37109

- Fix: `c2fddc4d27a11cdd3de90c2d1097166734e37109`
- Parent: `721750eea68239b579bbefb1024fe4d00b264f3c`
- Test file: `tests/test-chrome-tabs-stop.sh`
- Command: `bash tests/test-chrome-tabs-stop.sh`
- Failing test: `gone-close-quoted`
- Source: `hooks/chrome-tabs-stop.py:66-69`

A failed close-tab call whose error content is structured rather than a plain
string is not recognized as the "tab already gone" error, so the Stop hook still
blocks even though the tab is closed.

## 6d7712eb366cade6d59358f4bc6afc1acdfdd1b7

- Fix: `6d7712eb366cade6d59358f4bc6afc1acdfdd1b7`
- Parent: `9d5ebc377f61de7cb3af38266b2be4a76ae9c025`
- Test file: `tests/test-chrome-tabs-stop.sh`
- Command: `bash tests/test-chrome-tabs-stop.sh`
- Failing tests: `failed-create`, `failed-navigate`, `failed-close`
- Source: `hooks/chrome-tabs-stop.py:51-79, 86, 109`

Failed Chrome tool calls in the transcript are treated the same as successful
ones: a failed create/navigate can leave the hook blocking, and a failed close
can make the hook believe the tabs are closed and miss the block.

## dc067ef316fc5269e1f2f9c8e4dca4ed520b8bbd

- Fix: `dc067ef316fc5269e1f2f9c8e4dca4ed520b8bbd`
- Parent: `5e082105736e07480a09b2fab3570e0f8e4b399b`
- Test file: `tests/test-guards.sh`
- Command: `bash tests/test-guards.sh`
- Failing test: `merge-m`
- Source: `hooks/guards/commit-trailer-guard.py:9-13`

A `git merge -m` or `git merge --message` commit message containing a forbidden
trailer is allowed through because the guard only scans ordinary `git commit`
and `gh pr` invocations.

## 5e082105736e07480a09b2fab3570e0f8e4b399b

- Fix: `5e082105736e07480a09b2fab3570e0f8e4b399b`
- Parent: `240a9ac58aef96b5b6f45f13ba51ec5c9e755aab`
- Test file: `tests/test-guards.sh`
- Command: `bash tests/test-guards.sh`
- Failing test: `swarm-queue-tdir`
- Source: `hooks/guards/swarm-queue-guard.py:48-59, 77`

Writes into the swarm queue using `cp`/`mv`/`install`/`ln` with `-t` or
`--target-directory` bypass the guard, which only checks the final operand.

## 6657ef5ba813629651d9c2c0e7beded8959e5d5e

- Fix: `6657ef5ba813629651d9c2c0e7beded8959e5d5e`
- Parent: `1dea219120b7120b00dbda890afc968b6b0bceb0`
- Test files: `tests/test-owner-live.sh`, `tests/test-crss-ledger.sh`
- Commands: `bash tests/test-owner-live.sh`; `bash tests/test-crss-ledger.sh`
- Failing tests: `January beats last December, undated below dated`;
  `fleet --owner wins over --mine`; `fleet --owner hides mine`
- Source: `scripts/owner-live:10, 41-44, 49-50`;
  `scripts/crss-ledger.py:277-281`

Owner resolution ranks dates only by month/day, so a January date sorts below last
December and undated names can outrank dated ones. The fleet view ignores
`--owner` when `--mine` is also present or no owner is given.

## af290ff5a9940535a79cc50b34f6e7159f01a429

- Fix: `af290ff5a9940535a79cc50b34f6e7159f01a429`
- Parent: `d5ffd50f24a4ed8272f21d52c0081cda470a63cf`
- Test file: `tests/test-reap-idle-report.sh`
- Command: `bash tests/test-reap-idle-report.sh`
- Failing check: transcript slug for `under-score` missing from report output
- Source: `scripts/reap-idle-report.sh:67`

A project directory containing characters other than `/` and `.` (for example
an underscore) maps to a transcript slug the report fails to find, so idle
sessions in that project are omitted.

## 2b36ea416826e9e6b24524b751d11269f03cd942

- Fix: `2b36ea416826e9e6b24524b751d11269f03cd942`
- Parent: `46f93bc2652e7191204b000509b78e0493b4a142`
- Test file: `tests/test-rook-report.sh`
- Command: `bash tests/test-rook-report.sh`
- Failing tests: `open_status count`, `partial row listed`, `short row listed`
- Source: `scripts/rook-report.py:209-227`

Markdown rows that are short or lack a leading pipe are omitted from the ask
report, and the open count disagrees with the explicit `open_status` recorded
for the asks.

## eff96be21bf8a4622668719c45a670a320b9015a

- Fix: `eff96be21bf8a4622668719c45a670a320b9015a`
- Parent: `719f930fae73365a74574982ff1e9d4b208246d2`
- Test file: `tests/test-crss-input.sh`
- Command: `bash tests/test-crss-input.sh`
- Failing test: `restart: a typed draft is left unsubmitted and /exit is not pasted`
- Source: `scripts/crss.sh:1161-1162`

Restarting a session when the input box already contains a typed draft submits
the draft together with `/exit` instead of leaving the draft untouched and
refusing to restart.

## 66fd9bae3550bd782b22c416b8caaae1616d8a81

- Fix: `66fd9bae3550bd782b22c416b8caaae1616d8a81`
- Parent: `e5ca8695b53775e40e9ed92931c6b4e66e7db149`
- Test file: `tests/test-asks-db.sh`
- Command: `bash tests/test-asks-db.sh`
- Failing test: `capped open reports the total`
- Source: `scripts/asks.py:1211, 1216-1217`

An `open --limit` that caps the ask list prints the rows shown as the open
count instead of the total open asks, so a capped list undercounts.

## Counts

- Candidate commits inspected: 34 (from recent `tests`/`scripts` history,
  excluding the two forbidden ranges and docs/data/version-only changes).
- Proof runs attempted: 9.
- Proven: 9.
- The other inspected commits were not proof-run once nine candidates were proven, or were left out because their
  only tests are the long `tests/test-crss-{a,b,c}.sh` suites.
