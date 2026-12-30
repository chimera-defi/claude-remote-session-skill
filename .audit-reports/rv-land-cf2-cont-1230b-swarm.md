# Review: e54f960e9c..c2c2f329f8e409d119fbbe230b819f054a004c12
Branch: lane/rv-land-cf2-cont-1230b-swarm; sha c2c2f329f8e409d119fbbe230b819f054a004c12.
Was the asked thing done: yes. cf2 validates the opened fd with fstat after one O_NONBLOCK open, and a MemoryError while reading NOW.md exits 1 with a clean error.
PASS `bash tests/test-crss-query.sh` -> `ok crss-query`; covers normal claims/limits/env/headings/missing-file CLI behavior, not FIFO/race or huge-file behavior.
PASS `bash tests/test-install.sh` -> `ok install`; covers install handling of cf2 as a target, not cf2 parsing or either bug.
Broken case 1: 512MiB sparse file under `(ulimit -v 262144; timeout 10 uv run --no-project python CF2 now --claims --file HUGE)`; base e54f960e rc1 traceback ending `MemoryError`, head rc1 `cf2: HUGE is too large to read`.
Broken case 2: a harness made os.stat report a regular file while PATH was a FIFO (the stat/open race); `timeout 2 uv run --no-project python racecheck.py ...` gave base rc124/no output, head rc1 `cf2: not a regular file`. Direct FIFO also rc1 with that error on head.
No new regression tests were added, so there were no new tests to rerun on base; the two base failures above show both bugs another way.
Old/new validator grid (good/empty/missing/dir/fifo/symlinks/dangling/dev-null/dev-zero/unreadable/binary/proc-version): identical rc/output. Unix socket and symlink-to-socket stayed rc1 but stderr changed from `not a regular file` to `cannot read ... No such device or address` because open now precedes type validation; no case became accepted.
No original report file is present in the range and no other check is cited. Main advanced only in unrelated files after the base. No new addresses, hosts, users or key-file names.
Not run: full shell suite/boxrun (no code fix committed here).
VERDICT: land - both claimed fixes are demonstrated and no blocking defect found; commands: bash tests/test-crss-query.sh; bash tests/test-install.sh; uv run --no-project python memory/FIFO harnesses; old/new validator-grid harness.
