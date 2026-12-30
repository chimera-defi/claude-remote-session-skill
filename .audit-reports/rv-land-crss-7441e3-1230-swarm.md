# Review: e54f960e9c..HEAD

Branch: lane/rv-land-crss-7441e3-1230-swarm
Commit: c3120d00cd9e04f6fda619acf8ab32b44b4b4bc8 (crss-compat: no reports-back line for a waiting launcher)

Was the asked thing done: yes. `scripts/crss-compat.sh:95` adds `[ "$lstat" != waiting ]`
to the guard that prepends the `Launcher: ... session-send ... --file F` line to a
new-session brief. `scripts/crss.sh:1103` refuses `crss send` with exit 2 when status is
`waiting` (and `session-send` forwards there), so the old line advertised a dead channel.
The new test in `tests/test-crss-compat.sh` stubs `wtg` as `waiting` and asserts no
`Launcher:` line, and still verifies idle launchers get the line.

Check change grid: old vs new on statuses idle, parked, busy, shell, waiting, down,
absent, unknown. Only `waiting` changed: line -> none. No case became more permissive.
The test does NOT cover live `crss send` refusal (relied on source read of crss.sh:1103)
or launchers whose status is `unknown` (unchanged: still gets the line).

Tests run: `bash tests/test-crss-compat.sh` (PASS, whole file); base comparison by
running the new test file against an archive of e54f960e9c (FAIL at the new waiting
assertion); `shellcheck -S warning scripts/crss-compat.sh tests/test-crss-compat.sh`
(clean); `bash tests/test-no-host-leaks.sh` (PASS). Not run: full suite / boxrun.
New addresses/hosts/users/key files: none.

VERDICT: land - waiting launchers cannot receive sends, the guard matches, tests pass, no defect found.
