# Review rv2: lane/sec-claude-remote-session-skill-t010119-swarm @ 6ea7c39a28789c9edf9202143859ca7c4dbfaca2 vs origin/main

Asked thing: "end-turn: do not follow a symlinked rows state file" — done. `keep_going` (hooks/guards/end-turn.py:406-448) now opens the rows state file with O_NOFOLLOW via a dir_fd on the state dir, refuses non-regular files before reading and writing, creates the file 0600 / state dir 0700, and reads with errors="replace". No address, host, user or key file name is added by the diff.

## Tests
- `bash tests/test-end-turn.sh` on the branch head: PASS (exit 0). The PASS covers the symlink case only as "quiet output, victim still ORIGINAL, symlink still a symlink"; it does NOT cover dedup-after-symlink, dangling targets, FIFOs, permission edges or the state-dir symlink.
- Base code (origin/main end-turn.py + this test file): `bash tests/test-end-turn.sh` → exit 1, exactly `FAIL symlink-rows-state: got '{...keep going: ...77 planted}'` and `FAIL symlink rows state followed`. Bug shown on base by its own new test; victim was appended through the symlink (grid sym-nomark old victim=ORIGINAL|d321d6f7ccf98b51|). No alternate demonstration needed.
- `shellcheck -S warning tests/test-end-turn.sh` ok; `python3 -m py_compile hooks/guards/end-turn.py` ok.

## Broken case, changed behaviour, named command and result
Planted `ln -s victim symstate/rows-S1`, ran the hook with `END_TURN_STATE=symstate END_TURN_ROWS='echo 77 planted'` on session S1:
- old: block footer pushed AND mark appended into victim (victim=ORIGINAL|d321d6f7ccf98b51|), symlink followed.
- new: quiet, victim=ORIGINAL, symlink intact. Same shape as tests/test-end-turn.sh:53-56, which passes on the branch.

## Old-vs-new grid (same 15-case grid, both versions; every changed answer)
Same answer (old==new): absent file (push, but file mode 644→600, dir 700), regular-nomark (push+append), regular-mark (quiet dedup), sym-mark (quiet both), selfloop, dirfile, unreadable chmod 000, empty, badutf8-without-mark, state-dir-is-a-file.
Changed answers, each explained:
1. sym-nomark symlink→victim: old push + wrote mark through the symlink into victim (data write outside state dir); new quiet, victim untouched, symlink kept. The fix.
2. dangling symlink: old push + O_CREAT followed it and created the target file at the symlink destination containing the mark (nope-created=[d321d6f7ccf98b51]); new quiet, nothing created, symlink intact.
3. END_TURN_STATE itself a symlink: old followed it, push + rows file created through it; new refuses keep_going entirely → quiet, nothing written through the symlinked dir. Conservative over-broad refusal (rows reminder silently disabled while state dir is a symlink), fail-safe, no leak; noted, not a defect.
4. FIFO at rows-S1: old hung the hook (grid rc=124 under `timeout 4`, reproducible; prod self-recovers via the 12s SIGALRM); new O_NONBLOCK returns instantly, quiet.
5. write-only rows file (chmod 200): old push every turn + appended mark despite unreadable file (read crash lost dedup); new quiet, no write.
6. invalid-utf8 rows file containing the mark: old strict decode crashed the read → dedup lost, push every turn + duplicate mark appended each turn (file grows); new errors="replace" dedups → quiet, no duplicate.
Not covered by the commit's claim, unchanged old→new: a hardlink at rows-S1 still writes the mark through to the linked file in both versions (same-user threat inside a 0700 state dir); the diff does not claim hardlinks.

No unasked check, gate or lint added by the diff; the test addition is the asked behaviour's own test.

Commands run: `bash tests/test-end-turn.sh` (branch PASS, base exit 1 symlink FAILs), `shellcheck -S warning tests/test-end-turn.sh`, `python3 -m py_compile hooks/guards/end-turn.py`, 15-case old/new grid via /tmp/opencode/grid/run.sh plus dangling/fifo/badutf8-mark/write-only/hardlink spot runs. Full suite not run on this host per job rules; only the touched test file ran.
